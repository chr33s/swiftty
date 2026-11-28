/// Strict RFC 4648 base64 with required padding and zero trailing bits:
/// one encoding per value. Foundation's decoder accepts nonzero trailing
/// bits, so wire formats that compare encodings use this instead.
package enum Base64 {
  @usableFromInline
  static let alphabet = Array(
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8
  )

  @inlinable
  package static func encode(_ bytes: [UInt8]) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity((bytes.count + 2) / 3 * 4)
    var i = 0
    while i < bytes.count {
      let n = min(3, bytes.count - i)
      var v = UInt32(bytes[i]) << 16
      if n > 1 { v |= UInt32(bytes[i + 1]) << 8 }
      if n > 2 { v |= UInt32(bytes[i + 2]) }
      out.append(alphabet[Int(v >> 18 & 63)])
      out.append(alphabet[Int(v >> 12 & 63)])
      out.append(n > 1 ? alphabet[Int(v >> 6 & 63)] : 0x3D)
      out.append(n > 2 ? alphabet[Int(v & 63)] : 0x3D)
      i += 3
    }
    return out
  }

  /// A complete value: it must end on a group boundary.
  @inlinable
  package static func decode(_ bytes: some Collection<UInt8>) -> [UInt8]? {
    var stream = Stream()
    guard let out = stream.feed(bytes), stream.finish() else { return nil }
    return out
  }

  /// Decodes one stream split across packets at arbitrary boundaries.
  package struct Stream {
    @usableFromInline
    var bits: UInt32 = 0
    @usableFromInline
    var sextets = 0
    @usableFromInline
    var padding = 0

    @inlinable
    package init() {}

    /// Nil for invalid input. A padded group ends the stream; anything
    /// after it in the same packet is invalid, but the next packet starts
    /// a fresh stream.
    @inlinable
    package mutating func feed(_ input: some Collection<UInt8>) -> [UInt8]? {
      var out: [UInt8] = []
      out.reserveCapacity(input.count / 4 * 3 + 3)
      var ended = false
      for c in input {
        guard !ended else { return nil }
        if c == 0x3D {
          guard sextets + padding >= 2 else { return nil }
          padding += 1
          guard sextets + padding == 4 else { continue }
          // Strict: the bits after the last whole byte must be zero.
          if sextets == 2 {
            guard bits & 0xF == 0 else { return nil }
            out.append(UInt8(bits >> 4))
          } else {
            guard bits & 0x3 == 0 else { return nil }
            out.append(UInt8(bits >> 10))
            out.append(UInt8(bits >> 2 & 0xFF))
          }
          (bits, sextets, padding) = (0, 0, 0)
          ended = true
          continue
        }
        guard padding == 0, let value = Self.value(c) else { return nil }
        bits = bits << 6 | value
        sextets += 1
        if sextets == 4 {
          out.append(UInt8(bits >> 16))
          out.append(UInt8(bits >> 8 & 0xFF))
          out.append(UInt8(bits & 0xFF))
          (bits, sextets) = (0, 0)
        }
      }
      return out
    }

    /// Whether the stream ended on a group boundary.
    @inlinable
    package func finish() -> Bool { sextets == 0 && padding == 0 }

    @inlinable
    static func value(_ c: UInt8) -> UInt32? {
      switch c {
      case 0x41 ... 0x5A: UInt32(c - 0x41)
      case 0x61 ... 0x7A: UInt32(c - 0x61 + 26)
      case 0x30 ... 0x39: UInt32(c - 0x30 + 52)
      case 0x2B: 62
      case 0x2F: 63
      default: nil
      }
    }
  }
}
