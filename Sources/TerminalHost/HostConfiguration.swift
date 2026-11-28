#if os(macOS)
import Foundation
import ScreenProtocol
import SwifttyConfig
import SwifttyJS

/// Roaming configuration of the SwiftMux service (spec §4): the `roaming`
/// section of the user's settings (`RoamingConfig`; `config.js`, else
/// config.jsonc). The bind address and
/// advertised endpoint are explicit; nothing changes firewall policy.
public struct HostConfiguration: Sendable, Hashable {
  /// Project default, not an assigned service port.
  public static let defaultPort = UInt16(RoamingConfig.defaultPort)

  /// Local address the QUIC/UDP listener binds (e.g. `0.0.0.0`, a LAN or
  /// VPN address).
  public var bindAddress: String
  public var port: UInt16
  /// Host name or address placed in grants for clients to connect to.
  public var advertisedHost: String
  /// Owner-only state directory holding the control socket. A loaded
  /// configuration resolves relative paths against its file's directory;
  /// directly constructed configurations use the shared roaming directory.
  public var stateDirectory: String?

  public init(
    bindAddress: String,
    port: UInt16 = Self.defaultPort,
    advertisedHost: String,
    stateDirectory: String? = nil
  ) {
    self.bindAddress = bindAddress
    self.port = port
    self.advertisedHost = advertisedHost
    self.stateDirectory = stateDirectory
  }

  /// A validated `roaming` section (`ConfigLoader`) read from
  /// `configurationURL`.
  public init(_ roaming: RoamingConfig, configurationURL: URL) {
    self.init(
      bindAddress: roaming.bindAddress,
      port: UInt16(clamping: roaming.port),
      advertisedHost: roaming.advertisedHost,
      stateDirectory: roaming.stateDirectory.map {
        Self.directoryURL(
          $0.hasPrefix("~/") ? ($0 as NSString).expandingTildeInPath : $0,
          relativeTo: configurationURL.absoluteURL.deletingLastPathComponent()
        )
        .path
      }
    )
  }

  public var stateDirectoryURL: URL {
    stateDirectory.map {
      Self.directoryURL($0, relativeTo: ControlDirectory.defaultURL)
    } ?? ControlDirectory.defaultURL
  }

  private static func directoryURL(_ path: String, relativeTo base: URL) -> URL
  {
    let directory = URL(fileURLWithPath: base.path, isDirectory: true)
    return URL(fileURLWithPath: path, isDirectory: true, relativeTo: directory)
      .absoluteURL
  }

  public var socketPath: String {
    stateDirectoryURL.appendingPathComponent("control.sock").path
  }

  /// The control socket of a service without a `roaming` section.
  public static var defaultSocketPath: String {
    ControlDirectory.defaultURL.appendingPathComponent("control.sock").path
  }
}

extension HostConfiguration {
  /// The `roaming` section of the configuration both `swiftmux-gateway` and
  /// `swifttyd bootstrap` select, so they agree on the control socket:
  /// `$SWIFTTY_CONFIG`, else
  /// `${XDG_CONFIG_HOME:-~/.config}/swiftty/config.jsonc`
  /// (`ScriptedSettings`, so `config.js` beside it applies; neither takes
  /// `--config`). Nil when the default file and script are absent or
  /// there is no `roaming` section. A missing explicit file
  /// and an invalid configuration throw.
  public static func load(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
  ) throws -> HostConfiguration? {
    guard
      let url = try ScriptedSettings.resolve(
        arguments: [],
        environment: environment,
        home: home
      )
    else { return nil }
    return try load(from: url)
  }

  /// The `roaming` section of one configuration file, or of the
  /// `config.js` beside it that configures settings; nil without one.
  public static func load(from url: URL) throws -> HostConfiguration? {
    try ScriptedSettings.load(from: url, unknownKeys: .ignore).config.roaming
      .map { HostConfiguration($0, configurationURL: url) }
  }

  /// Control socket selected by the bootstrap helper's configuration.
  /// Without a `roaming` section, status may still ask the default service
  /// whether roaming is available; load failures propagate to the caller.
  public static func resolvedSocketPath(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
  ) throws -> String {
    try load(environment: environment, home: home)?.socketPath
      ?? defaultSocketPath
  }
}
#endif
