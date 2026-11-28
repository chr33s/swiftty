import Darwin
import Foundation

/// Fixture executables that macOS's exec gate scans only once.
///
/// The first exec of every new unsigned executable makes `syspolicyd` run
/// a Gatekeeper scan (signature check plus an online lookup). Creating a
/// fresh script per test case, and deleting it right after, ran thousands
/// of scans per suite; a file deleted mid-scan crashes `syspolicyd`, and
/// execs then stall before dyld until it recovers, for every process on
/// the machine. These files are keyed by content, created by atomic
/// rename and never deleted, so each distinct fixture is scanned once.
public enum TestExecutable {
  /// A cached executable with exactly `contents` (mode 0700).
  public static func file(_ contents: String) throws -> URL {
    let bytes = Array(contents.utf8)
    let url = directory.appendingPathComponent(String(fnv1a(bytes), radix: 16))
    if let existing = try? Data(contentsOf: url), Array(existing) == bytes {
      return url
    }
    // Publish with link(2), which never replaces: a file another process
    // may be executing (and the gate scanning) is never swapped or deleted.
    let temporary = directory.appendingPathComponent(
      ".\(url.lastPathComponent).\(getpid()).\(UUID().uuidString)"
    )
    try Data(bytes).write(to: temporary)
    defer { unlink(temporary.path) }
    guard chmod(temporary.path, 0o700) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    if Darwin.link(temporary.path, url.path) != 0, errno != EEXIST {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    // A concurrent writer won; its bytes are these (or a hash collision).
    guard let published = try? Data(contentsOf: url), Array(published) == bytes
    else { throw POSIXError(.EEXIST) }
    return url
  }

  /// A symbolic link at `location` to the cached executable for `contents`,
  /// for tests that need the command at a particular path or name.
  @discardableResult
  public static func link(_ contents: String, at location: URL) throws -> URL {
    try FileManager.default.createSymbolicLink(
      at: location,
      withDestinationURL: try file(contents)
    )
    return location
  }

  /// The per-user temp directory, not $TMPDIR: tests point TMPDIR at their
  /// own workspaces, and the cache must be one location for the machine user.
  private static let directory: URL = {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
    let base =
      length > 0 && length <= buffer.count
      ? URL(
        // `length` counts the terminating NUL.
        fileURLWithPath: String(
          decoding: buffer.prefix(length - 1).map { UInt8(bitPattern: $0) },
          as: UTF8.self
        ),
        isDirectory: true
      ) : FileManager.default.temporaryDirectory
    let url = base.appendingPathComponent(
      "swiftty-test-executables",
      isDirectory: true
    )
    try? FileManager.default.createDirectory(
      at: url,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    return url
  }()

  private static func fnv1a(_ bytes: [UInt8]) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in bytes {
      hash ^= UInt64(byte)
      hash &*= 0x0000_0100_0000_01b3
    }
    return hash
  }
}
