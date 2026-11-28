import Foundation

public enum ConfigDiscovery {
  /// Selects a configuration file explicitly, like `--config`, for
  /// processes without command-line options of their own: the durable
  /// gateway (set in its launchd job), `swifttyd` and test fixtures.
  public static let environmentKey = "SWIFTTY_CONFIG"

  /// The script beside a settings file. When it calls `swiftty.configure`
  /// its settings replace the file's (docs/specs/javascript.md §2.3).
  public static func scriptURL(for settings: URL) -> URL {
    settings.deletingLastPathComponent().appendingPathComponent("config.js")
  }

  public static func defaultURL(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
  ) -> URL {
    let root =
      environment["XDG_CONFIG_HOME"]
      .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
      ?? home.appendingPathComponent(".config")
    return root.appendingPathComponent("swiftty/config.jsonc")
  }

  /// `--config`, then `$SWIFTTY_CONFIG`, then the XDG default. An explicit
  /// path wins even when missing: the loader must report that error.
  public static func resolve(
    arguments: [String] = CommandLine.arguments,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
  ) throws -> URL? {
    if let index = arguments.firstIndex(of: "--config") {
      guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--"),
        !arguments[index + 1].isEmpty
      else {
        throw ConfigError(
          url: defaultURL(environment: environment, home: home),
          source: "",
          offset: 0,
          detail: "--config requires a path"
        )
      }
      return URL(
        fileURLWithPath: (arguments[index + 1] as NSString).expandingTildeInPath
      )
    }
    if let path = environment[environmentKey], !path.isEmpty {
      return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }
    let url = defaultURL(environment: environment, home: home)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  public static func load(
    arguments: [String] = CommandLine.arguments,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
  ) throws -> SwifttyConfig {
    guard
      let url = try resolve(
        arguments: arguments,
        environment: environment,
        home: home
      )
    else { return .default }
    return try ConfigLoader.load(from: url)
  }
}
