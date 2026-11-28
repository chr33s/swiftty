import Foundation
import SwifttyConfig
import SwifttyCore

/// `swiftty --configure-roaming [--host NAME] [--bind ADDR] [--port N]`
/// (Scripts/install.sh --roaming): writes config.jsonc's `roaming` section
/// through the typed editor, keeping the rest of the file's settings. An
/// existing section keeps every value not given; a new one starts from
/// `0.0.0.0`, UDP 51222 and `<LocalHostName>.local`. The file is the one the
/// durable gateway reads (`$SWIFTTY_CONFIG`, else the XDG default); the
/// gateway reads it at launch, so the caller restarts it.
enum RoamingSetupCommand {
  static let usage =
    "usage: swiftty --configure-roaming [--host NAME] [--bind ADDR] [--port N]"

  static func run(
    _ arguments: [String],
    environment: [String: String] = ProcessInfo.processInfo.environment,
    defaultHost: () -> String? = LocalConnectionInfo.localHostName
  ) -> Int32 {
    var host: String?
    var bind: String?
    var port: Int?
    var rest = arguments[...]
    while let option = rest.popFirst() {
      guard let value = rest.popFirst(), !value.hasPrefix("--") else {
        return fail(usage, status: 64)
      }
      switch option {
      case "--host": host = value
      case "--bind": bind = value
      case "--port":
        guard let number = Int(value), RoamingConfig.portRange.contains(number)
        else {
          return fail("--port must be an integer from 1 to 65535", status: 64)
        }
        port = number
      default: return fail(usage, status: 64)
      }
    }
    // Without `--config`, resolving never throws.
    let url =
      LocalConnectionInfo.roamingConfigurationURL(environment: environment)
      ?? ConfigDiscovery.defaultURL(environment: environment)
    var result: RoamingConfig?
    do {
      try ConfigurationEditor.edit(url) { config in
        var roaming =
          config.roaming
          ?? RoamingConfig(
            bindAddress: "0.0.0.0",
            advertisedHost: host ?? defaultHost() ?? "localhost"
          )
        if let host { roaming.advertisedHost = host }
        if let bind { roaming.bindAddress = bind }
        if let port { roaming.port = port }
        config.roaming = roaming
        result = roaming
      }
    } catch {
      return fail(
        (error as? ConfigError)?.message ?? "\(url.path): \(error)",
        status: 1
      )
    }
    guard let result else { return 1 }
    print(
      "roaming: \(result.advertisedHost), \(result.bindAddress):\(result.port)/udp in \(url.path)"
    )
    return 0
  }

  private static func fail(_ message: String, status: Int32) -> Int32 {
    FileHandle.standardError.write(Data("swiftty: \(message)\n".utf8))
    return status
  }
}
