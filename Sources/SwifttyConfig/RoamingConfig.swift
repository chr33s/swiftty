import Foundation

/// The `roaming` section: where the durable SwiftMux gateway listens for
/// remote (RST/1) clients and what it advertises in grants
/// (docs/specs/roaming.md §4). Its presence enables roaming; the gateway and
/// `swifttyd` read it at launch. Keys, certificates and pairing state never
/// live here: they stay in the owner-only state directory and the keychain.
public struct RoamingConfig: Codable, Equatable, Hashable, Sendable {
  /// Project default, not an assigned service port.
  public static let defaultPort = 51222
  public static let portRange = 1 ... 65_535

  /// Local address the QUIC/UDP listener binds (`0.0.0.0`, a LAN or VPN
  /// address).
  public var bindAddress: String
  public var port: Int
  /// Host name or address placed in grants for clients to connect to. A
  /// literal address avoids `.local` names some networks resolve poorly.
  public var advertisedHost: String
  /// Owner-only directory holding the control socket and the host's keys;
  /// nil is the shared default. Relative paths resolve against the
  /// configuration file's directory.
  public var stateDirectory: String?

  public init(
    bindAddress: String,
    port: Int = Self.defaultPort,
    advertisedHost: String,
    stateDirectory: String? = nil
  ) {
    self.bindAddress = bindAddress
    self.port = port
    self.advertisedHost = advertisedHost
    self.stateDirectory = stateDirectory
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case bindAddress = "bind_address"
    case port
    case advertisedHost = "advertised_host"
    case stateDirectory = "state_directory"
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    bindAddress = try values.decode(String.self, forKey: .bindAddress)
    port =
      try values.decodeIfPresent(Int.self, forKey: .port) ?? Self.defaultPort
    advertisedHost = try values.decode(String.self, forKey: .advertisedHost)
    stateDirectory = try values.decodeIfPresent(
      String.self,
      forKey: .stateDirectory
    )
  }

  /// A host name or address the listener and grants can carry.
  static func validHost(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 255 && !value.utf8.contains(0)
      && !value.contains(where: \.isWhitespace)
  }
}
