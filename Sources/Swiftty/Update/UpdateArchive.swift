import Compression
import Foundation

/// Checks a downloaded update zip before and after `ditto` unpacks it
/// (docs/specs/apple.md §U.5). The checksum only proves the zip is the one the
/// release published, so a tampered release could ship hostile entries.
/// `ditto -x -k` already keeps `/` and `..` names inside the destination
/// and does not write through a symlink it created, but it does create
/// symlinks pointing anywhere, and it streams local headers, so entries
/// hidden from the central directory are extracted too. Everything here is
/// therefore checked against both.
enum UpdateArchive {
  static func unsafe(_ reason: String) -> UpdateError {
    UpdateError("The update archive is unsafe: \(reason).", rejected: true)
  }

  /// Rejects the zip unless every entry is a plain relative path under one
  /// top-level `.app` (or `__MACOSX`) and every symlink stays inside that
  /// app. Only stored and deflated entries without encryption or Zip64 are
  /// read; `ditto -c -k` never writes anything else for an app this size.
  static func inspect(_ archive: URL) throws {
    let data = try Data(contentsOf: archive, options: .alwaysMapped)
    let entries = try ZipEntries(data).entries
    var app: String?
    var seen: Set<String> = []
    var links: Set<String> = []
    for entry in entries {
      let parts = try components(entry.name)
      let top = parts[0]
      // AppleDouble metadata: `--sequesterRsrc` puts it in `__MACOSX`,
      // otherwise beside each item as `._<name>`; ditto turns either back
      // into extended attributes.
      let metadata =
        top == "__MACOSX"
        || (parts.count == 1 && top.hasPrefix("._") && entry.type == .file)
      if !metadata {
        guard top.hasSuffix(".app"), parts.count > 1 || entry.isDirectory else {
          throw unsafe("\(entry.name) is outside the app")
        }
        guard app == nil || app == fold(top) else {
          throw unsafe("it holds more than one app")
        }
        app = fold(top)
      }
      let key = fold(parts.joined(separator: "/"))
      guard seen.insert(key).inserted else {
        throw unsafe("\(entry.name) appears twice")
      }
      switch entry.type {
      case .file, .directory: break
      case .symlink:
        guard !metadata, parts.count > 1,
          staysInside(link: parts.dropFirst(), target: try entry.target(data))
        else { throw unsafe("\(entry.name) links outside the app") }
        links.insert(key)
      case .other: throw unsafe("\(entry.name) is not a file or directory")
      }
    }
    for key in seen {
      var prefix = Substring(key)
      while let slash = prefix.lastIndex(of: "/") {
        prefix = prefix[..<slash]
        if links.contains(String(prefix)) {
          throw unsafe("\(key) is inside a symlink")
        }
      }
    }
  }

  /// After extraction: no symlink anywhere in `directory` leaves `app`.
  static func checkExtracted(_ directory: URL, app: URL) throws {
    let manager = FileManager.default
    guard let walk = manager.enumerator(atPath: directory.path) else {
      throw unsafe("it could not be read after extraction")
    }
    let appName = app.lastPathComponent
    while let relative = walk.nextObject() as? String {
      guard
        walk.fileAttributes?[.type] as? FileAttributeType == .typeSymbolicLink
      else { continue }
      let parts = relative.split(separator: "/")
      let target = try manager.destinationOfSymbolicLink(
        atPath: directory.appendingPathComponent(relative).path
      )
      guard parts.count > 1, parts[0] == appName,
        staysInside(link: parts.dropFirst(), target: target)
      else { throw unsafe("\(relative) links outside the app") }
    }
  }

  /// Whether a symlink at `link` (its path below the app) to `target`
  /// resolves inside the app. Leading `..` may climb no higher than the
  /// app; `..` after a name is refused, since that name may itself be a
  /// symlink and `..` would then climb from wherever it points.
  static func staysInside(link: ArraySlice<Substring>, target: String) -> Bool {
    guard !link.isEmpty, !target.isEmpty, !target.hasPrefix("/"),
      !target.contains("\0")
    else { return false }
    var depth = link.count - 1
    var descended = false
    for part in target.split(separator: "/") {
      switch part {
      case ".": continue
      case "..":
        depth -= 1
        if descended || depth < 0 { return false }
      default: descended = true
      }
    }
    return true
  }

  /// The path's components; refuses absolute, empty, `.` and `..` ones.
  static func components(_ name: String) throws -> [Substring] {
    var path = Substring(name)
    if path.hasSuffix("/") { path = path.dropLast() }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0"),
      !parts.isEmpty,
      parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
    else { throw unsafe("\(name) is not a plain relative path") }
    return parts
  }

  /// APFS and HFS+ are normally case- and normalization-insensitive.
  static func fold(_ path: some StringProtocol) -> String {
    path.decomposedStringWithCanonicalMapping.lowercased()
  }
}

/// The entries of a zip, read from its central directory and confirmed
/// against the local headers that `ditto` actually extracts: they must
/// match one for one and cover every byte before the central directory.
private struct ZipEntries {
  enum Kind { case file, directory, symlink, other }

  struct Entry {
    let name: String
    let type: Kind
    let method: Int
    let dataOffset: Int
    let compressedSize: Int
    let size: Int

    var isDirectory: Bool { type == .directory }

    /// A symlink's target: its contents, stored or deflated.
    func target(_ data: Data) throws -> String {
      guard size > 0, size <= Int(PATH_MAX) else {
        throw UpdateArchive.unsafe("\(name) has an invalid link")
      }
      let raw = data.subdata(in: dataOffset ..< dataOffset + compressedSize)
      guard !raw.isEmpty else {
        throw UpdateArchive.unsafe("\(name) has an invalid link")
      }
      let bytes: Data
      switch method {
      case 0: bytes = raw
      case 8:
        var out = [UInt8](repeating: 0, count: size)
        let written = raw.withUnsafeBytes { source in
          compression_decode_buffer(
            &out,
            size,
            source.bindMemory(to: UInt8.self).baseAddress!,
            raw.count,
            nil,
            COMPRESSION_ZLIB
          )
        }
        bytes = Data(out.prefix(written))
      default: throw UpdateArchive.unsafe("\(name) uses an unknown method")
      }
      guard bytes.count == size, let text = String(data: bytes, encoding: .utf8)
      else { throw UpdateArchive.unsafe("\(name) has an invalid link") }
      return text
    }
  }

  let entries: [Entry]

  init(_ data: Data) throws {
    let reader = Reader(data: data)
    let malformed = UpdateArchive.unsafe("it is not a well-formed zip")
    // End of central directory, with no comment and nothing after it.
    let end = data.count - 22
    guard end >= 0, try reader.u32(end) == 0x0605_4b50,
      try reader.u16(end + 20) == 0
    else { throw malformed }
    let count = try reader.u16(end + 10)
    let directorySize = try reader.u32(end + 12)
    let directory = try reader.u32(end + 16)
    guard try reader.u16(end + 4) == 0, try reader.u16(end + 6) == 0,
      try reader.u16(end + 8) == count
    else { throw malformed }
    guard count != 0xFFFF, directory != 0xFFFF_FFFF else {
      throw UpdateArchive.unsafe("Zip64 archives are not supported")
    }
    guard directory + directorySize == end else { throw malformed }

    var entries: [Entry] = []
    var central = directory
    var local = 0
    for _ in 0 ..< count {
      guard try reader.u32(central) == 0x0201_4b50 else { throw malformed }
      let madeBy = try reader.u16(central + 4) >> 8
      let flags = try reader.u16(central + 8)
      let method = try reader.u16(central + 10)
      let crc = try reader.u32(central + 16)
      let compressedSize = try reader.u32(central + 20)
      let size = try reader.u32(central + 24)
      let nameLength = try reader.u16(central + 28)
      let next =
        central + 46 + nameLength + (try reader.u16(central + 30))
        + (try reader.u16(central + 32))
      let mode = try reader.u32(central + 38) >> 16
      let name = try reader.bytes(central + 46, nameLength)
      guard flags & 1 == 0, compressedSize != 0xFFFF_FFFF, size != 0xFFFF_FFFF,
        try reader.u32(central + 42) == local
      else { throw malformed }

      // The local header ditto streams must describe the same entry.
      guard try reader.u32(local) == 0x0403_4b50,
        try reader.u16(local + 6) == flags, try reader.u16(local + 8) == method,
        try reader.u16(local + 26) == nameLength,
        try reader.bytes(local + 30, nameLength) == name
      else { throw malformed }
      if flags & 8 == 0 {
        guard try reader.u32(local + 14) == crc,
          try reader.u32(local + 18) == compressedSize,
          try reader.u32(local + 22) == size
        else { throw malformed }
      }
      let dataOffset = local + 30 + nameLength + (try reader.u16(local + 28))
      local = dataOffset + compressedSize
      if flags & 8 != 0 {
        local += try reader.u32(local) == 0x0807_4b50 ? 16 : 12
      }
      guard local <= directory, let text = String(data: name, encoding: .utf8)
      else { throw malformed }

      let type: Kind
      switch (madeBy == 3 ? mode & 0o170000 : 0, text.hasSuffix("/")) {
      case (0o040000, _), (0, true): type = .directory
      case (0o100000, false), (0, false): type = .file
      case (0o120000, false): type = .symlink
      default: type = .other
      }
      entries.append(
        Entry(
          name: text,
          type: type,
          method: method,
          dataOffset: dataOffset,
          compressedSize: compressedSize,
          size: size
        )
      )
      central = next
    }
    // Nothing hidden between the last entry and the central directory.
    guard local == directory, central == end else { throw malformed }
    self.entries = entries
  }

  private struct Reader {
    let data: Data
    func bytes(_ offset: Int, _ count: Int) throws -> Data {
      guard offset >= 0, count >= 0, offset <= data.count - count else {
        throw UpdateArchive.unsafe("it is not a well-formed zip")
      }
      return data.subdata(in: offset ..< offset + count)
    }
    func u16(_ offset: Int) throws -> Int {
      let b = try bytes(offset, 2)
      return Int(b[b.startIndex]) | Int(b[b.startIndex + 1]) << 8
    }
    func u32(_ offset: Int) throws -> Int {
      try u16(offset) | u16(offset + 2) << 16
    }
  }
}
