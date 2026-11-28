import Foundation
import SwifttyConfig

/// The direct client's configuration: the same JSONC model (`SwifttyConfig`)
/// the Mac app reads from config.jsonc. iOS, iPadOS, visionOS and tvOS have
/// no configuration file, so each device keeps the model's canonical JSON in
/// its `UserDefaults`, never synced; the Mac app's Remote Hosts window uses
/// config.jsonc instead (`RoamingAppModel.macApp`).
enum DeviceConfigStore {
  static let defaultsKey = "config"

  /// The stored model; a missing or invalid value is the defaults.
  static func load(from defaults: UserDefaults) -> SwifttyConfig {
    guard let data = defaults.data(forKey: defaultsKey),
      let config = try? ConfigLoader.decode(String(decoding: data, as: UTF8.self))
    else { return .default }
    return config
  }

  /// Saves `config` when it validates; an invalid model is not stored.
  static func save(_ config: SwifttyConfig, to defaults: UserDefaults) {
    if let data = try? ConfigLoader.encode(config) {
      defaults.set(data, forKey: defaultsKey)
    }
  }
}
