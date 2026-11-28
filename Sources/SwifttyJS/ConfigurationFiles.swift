import Foundation
import SwifttyConfig

/// Editor support is bundled with the application; no package manager is
/// needed.
public enum JavaScriptConfiguration {
  /// The directory of the settings file processes without options select
  /// (`$SWIFTTY_CONFIG`, else `${XDG_CONFIG_HOME:-~/.config}/swiftty`), so
  /// the `config.js` workers run for automation is the one whose
  /// `swiftty.configure` supplies the settings.
  public static var defaultDirectory: URL { directory() }

  static func directory(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
  ) -> URL {
    let selected =
      (try? ConfigDiscovery.resolve(
        arguments: [],
        environment: environment,
        home: home
      )) ?? nil
    return
      (selected
      ?? ConfigDiscovery.defaultURL(environment: environment, home: home))
      .deletingLastPathComponent()
  }

  /// Refresh host-owned declarations, preserving both user-editable files.
  public static func provision(
    at directory: URL = defaultDirectory
  ) throws -> URL {
    let files = FileManager.default
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    for name in ["swiftty.d.ts", "jsconfig.json", "config.js"] {
      let destination = directory.appendingPathComponent(name)
      if name != "swiftty.d.ts", files.fileExists(atPath: destination.path) {
        continue
      }
      let source = Bundle.module.resourceURL!
        .appendingPathComponent("Resources/\(name)")
      let data = try Data(contentsOf: source)
      try data.write(to: destination, options: .atomic)
    }
    return directory.appendingPathComponent("config.js")
  }
}
