import Darwin
import Foundation

/// Schema-independent JSONC parsing shared by terminal settings and automation.
/// Returned bytes are validated, strict JSON; strings are never executed.
public enum JSONCParser {
  public static let maxFileBytes = 1024 * 1024

  public static func parse(
    _ source: String,
    from url: URL = URL(fileURLWithPath: "config.jsonc")
  ) throws -> Data { try JSONCDocument(source, from: url).data }

  public static func load(from url: URL) throws -> Data {
    try parse(readSource(from: url), from: url)
  }

  /// Reads at most `maxFileBytes` from a regular file. The type is checked
  /// on the open descriptor, not the path: a FIFO or device swapped in
  /// after a path check would otherwise block a background reader
  /// (swifttyd, the gateway, workers) forever. Symlinks resolve first; the
  /// resolved path is opened without following another.
  static func readSource(from url: URL) throws -> String {
    func notRegular() -> ConfigError {
      ConfigError(
        url: url,
        source: "",
        offset: 0,
        detail: "Configuration must be a regular file"
      )
    }
    let path = url.resolvingSymlinksInPath().path
    guard url.isFileURL, !path.utf8.contains(0) else { throw notRegular() }
    let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else {
      let code = errno
      if code == ENOENT {
        throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: url])
      }
      // ELOOP: the resolved path became a symlink after resolution.
      if code == ELOOP { throw notRegular() }
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    guard info.st_mode & S_IFMT == S_IFREG else { throw notRegular() }
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    // Sized from fstat, one byte over, so a file that grew since is
    // noticed; the buffer then grows, but never past one byte over the
    // limit, which detects an oversized file without reading all of it.
    // Background readers poll, so reads stay proportional to the file.
    // Short reads and EINTR continue.
    let limit = maxFileBytes + 1
    var bytes = [UInt8](
      repeating: 0,
      count: min(limit, max(0, Int(info.st_size)) + 1)
    )
    var count = 0
    while true {
      if count == bytes.count {
        guard bytes.count < limit else { break }
        bytes.append(
          contentsOf: repeatElement(
            0,
            count: min(limit, bytes.count * 2) - bytes.count
          )
        )
      }
      let n = bytes.withUnsafeMutableBytes {
        Darwin.read(fd, $0.baseAddress! + count, $0.count - count)
      }
      if n > 0 {
        count += n
      } else if n == 0 {
        break
      } else if errno != EINTR {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    }
    let data = Data(bytes.prefix(count))
    guard data.count <= maxFileBytes else {
      throw ConfigError(
        url: url,
        source: "",
        offset: 0,
        detail: "Configuration exceeds \(maxFileBytes) bytes"
      )
    }
    guard let source = String(data: data, encoding: .utf8) else {
      throw ConfigError(
        url: url,
        source: "",
        offset: 0,
        detail: "Configuration must be UTF-8"
      )
    }
    return source
  }
}

struct JSONCDocument {
  let data: Data
  let index: JSONSourceIndex

  init(_ source: String, from url: URL) throws {
    do {
      data = try JSONCSanitizer.sanitizeChecked(source)
      index = try JSONSourceIndex(data)
    } catch let error as SourceFailure {
      throw ConfigError(
        url: url,
        source: source,
        offset: error.offset,
        detail: error.message
      )
    }
  }
}
