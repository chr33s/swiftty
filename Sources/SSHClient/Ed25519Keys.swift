import Crypto
import Foundation

/// App-managed Ed25519 client keys (spec §2, §5.3).
public enum SSHEd25519Key {
  /// A fresh key from the system CSPRNG.
  public static func generate() -> Curve25519.Signing.PrivateKey {
    Curve25519.Signing.PrivateKey()
  }

  /// OpenSSH `authorized_keys` line: `ssh-ed25519 <base64> [comment]`.
  /// Control characters and newlines in the comment are removed so the
  /// line cannot inject extra entries or options.
  public static func authorizedKeysLine(
    for key: Curve25519.Signing.PublicKey,
    comment: String? = nil
  ) -> String {
    let line = publicKeyLine(key)
    guard let comment else { return line }
    let cleaned = String(
      String.UnicodeScalarView(
        comment.unicodeScalars.filter {
          $0.value >= 0x20 && $0.value != 0x7F
            && !(0x80 ... 0x9F).contains($0.value)
        }
      )
    )
    .trimmingCharacters(in: .whitespaces)
    return cleaned.isEmpty ? line : line + " " + cleaned
  }

  /// `ssh-ed25519 <base64 blob>` (RFC 8709: string "ssh-ed25519",
  /// string key).
  static func publicKeyLine(_ key: Curve25519.Signing.PublicKey) -> String {
    var blob = [UInt8]()
    func appendString(_ bytes: [UInt8]) {
      let n = UInt32(bytes.count)
      blob += [
        UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF),
        UInt8(n & 0xFF),
      ]
      blob += bytes
    }
    appendString(Array("ssh-ed25519".utf8))
    appendString(Array(key.rawRepresentation))
    return "ssh-ed25519 " + Data(blob).base64EncodedString()
  }

  /// OpenSSH `SHA256:` fingerprint of the public key.
  public static func fingerprint(of key: Curve25519.Signing.PublicKey) -> String
  { SSHPublicKeyFormat.fingerprint(openSSHPublicKey: publicKeyLine(key)) ?? "" }
}
