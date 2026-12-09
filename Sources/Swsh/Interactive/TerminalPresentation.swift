#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Passive terminal metadata always goes to /dev/tty, never redirected command
/// data.
struct TerminalPresentation {
  let terminal: TerminalControl
  let enabled: Bool

  func prompt() throws {
    guard enabled else { return }
    if let cwd = getcwd(nil, 0) {
      defer { free(cwd) }
      let path = UnsafeRawBufferPointer(start: cwd, count: strlen(cwd))
      let encoded =
        path.map { byte -> String in
          if (65 ... 90).contains(byte) || (97 ... 122).contains(byte)
            || (48 ... 57).contains(byte)
            || [47, 45, 46, 95, 126].contains(byte)
          {
            return String(UnicodeScalar(byte))
          }
          let digits = Array("0123456789ABCDEF".utf8)
          return String(
            decoding: [37, digits[Int(byte >> 4)], digits[Int(byte & 15)]],
            as: UTF8.self
          )
        }
        .joined()
      try terminal.write(Array("\u{1B}]7;file://localhost\(encoded)\u{7}".utf8))
    }
    try terminal.write(Array("\u{1B}]133;A\u{7}".utf8))
  }

  /// Reports the command line (OSC 633 ; E, in VS Code's escaping) before
  /// output starts, so a host need not read it back from the screen.
  func command(_ line: [UInt8] = []) throws {
    guard enabled else { return }
    var bytes = Array("\u{1B}]633;E;".utf8)
    var text = line
    while text.last == 10 || text.last == 13 { text.removeLast() }
    let digits = Array("0123456789abcdef".utf8)
    for byte in text.prefix(4096) {
      switch byte {
      case 92: bytes += [92, 92]
      case 59, 0 ... 32, 127:
        bytes += [92, 120, digits[Int(byte >> 4)], digits[Int(byte & 15)]]
      default: bytes.append(byte)
      }
    }
    bytes += Array("\u{7}\u{1B}]133;C\u{7}".utf8)
    try terminal.write(bytes)
  }

  func finished(_ status: Int32) throws {
    if enabled { try terminal.write(Array("\u{1B}]133;D;\(status)\u{7}".utf8)) }
  }
}
