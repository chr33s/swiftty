import Foundation
import SwifttyConfig
import SwifttyCore
import SwifttyJS

extension Configuration {
  /// The app's settings: what `config.js` passes to `swiftty.configure`,
  /// else config.jsonc (docs/specs/javascript.md §2.3). Problems with either
  /// are diagnostics; a broken script falls back to the JSONC file.
  static func loadSettings() -> Configuration {
    do {
      guard let url = try ScriptedSettings.resolve() else {
        return Configuration(jsonc: .default)
      }
      return loadSettings(from: url)
    } catch {
      var config = Configuration(jsonc: .default)
      config.diagnostics = [error.localizedDescription]
      return config
    }
  }
}

extension Configuration {
  /// The settings for the JSONC file at `url` and the `config.js` beside it.
  static func loadSettings(from url: URL) -> Configuration {
    let (loaded, problems) = ScriptedSettings.loadReporting(from: url)
    var config = Configuration(jsonc: loaded.config)
    config.settingsScript = loaded.script
    config.diagnostics = problems
    return config
  }
}

/// Edits config.jsonc's settings, unless `config.js` supplies them: then
/// the file's settings are unused, so the change is refused.
enum SettingsFile {
  struct ScriptedError: LocalizedError, CustomStringConvertible {
    let script: URL
    var description: String {
      "Settings come from \(script.path) (swiftty.configure); change them there."
    }
    var errorDescription: String? { description }
  }

  static func edit(_ url: URL, _ change: (inout SwifttyConfig) -> Void) throws {
    if ScriptedSettings.isScripted(url) {
      throw ScriptedError(script: ConfigDiscovery.scriptURL(for: url))
    }
    try ConfigurationEditor.edit(url, change)
  }
}
