import CryptoKit
import Foundation
import SwifttyConfig
import Synchronization

/// Settings from `config.js`, with `config.jsonc` as the fallback
/// (docs/specs/javascript.md §2.3). Every reader of the settings file uses
/// this, so the app, workers, the gateway, `swifttyd` and `swmux` agree.
///
/// The script beside the settings file runs in a context of its own: only
/// what it passes to `swiftty.configure` is kept. Panes, events and UI
/// actions do nothing there; the workspace service runs the same file for
/// automation.
public enum ScriptedSettings {
  public struct Loaded: Sendable {
    public var config: SwifttyConfig
    /// The script the settings came from; nil when they came from the
    /// JSONC file or are the defaults.
    public var script: URL?
    /// Why the script's settings were not used: it failed to run, or what
    /// it configured is invalid. The JSONC file was used instead.
    public var scriptError: String?
  }

  /// The settings file this process selects: `--config`, then
  /// `$SWIFTTY_CONFIG`, then the XDG default when it, or `config.js`
  /// beside it, exists. Nil without either: the defaults apply.
  public static func resolve(
    arguments: [String] = CommandLine.arguments,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
  ) throws -> URL? {
    if let url = try ConfigDiscovery.resolve(
      arguments: arguments,
      environment: environment,
      home: home
    ) {
      return url
    }
    let url = ConfigDiscovery.defaultURL(environment: environment, home: home)
    let script = ConfigDiscovery.scriptURL(for: url)
    return FileManager.default.fileExists(atPath: script.path) ? url : nil
  }

  /// `config.js`'s settings when the script beside `url` calls
  /// `swiftty.configure`; otherwise the JSONC file at `url`. A missing file
  /// throws, as `ConfigLoader.load` does, unless the script exists.
  public static func load(
    from url: URL,
    unknownKeys: ConfigLoader.UnknownKeys = .reject
  ) throws -> Loaded {
    let scripted = script(beside: url, unknownKeys: unknownKeys)
    if let loaded = scripted.loaded { return loaded }
    if scripted.exists, !FileManager.default.fileExists(atPath: url.path) {
      return Loaded(config: .default, scriptError: scripted.error)
    }
    return Loaded(
      config: try ConfigLoader.load(from: url, unknownKeys: unknownKeys),
      scriptError: scripted.error
    )
  }

  /// `load`, for a reader that reports problems rather than failing: an
  /// unusable settings file leaves the defaults, and every reason is
  /// listed, the script's first.
  public static func loadReporting(
    from url: URL
  ) -> (loaded: Loaded, problems: [String]) {
    let scripted = script(beside: url, unknownKeys: .reject)
    if let loaded = scripted.loaded { return (loaded, []) }
    var problems = scripted.error.map { [$0] } ?? []
    if scripted.exists, !FileManager.default.fileExists(atPath: url.path) {
      return (Loaded(config: .default, scriptError: scripted.error), problems)
    }
    do {
      let config = try ConfigLoader.load(from: url)
      return (Loaded(config: config, scriptError: scripted.error), problems)
    } catch {
      problems.append(
        (error as? ConfigError)?.message
          ?? "\(url.path): \(error.localizedDescription)"
      )
      return (Loaded(config: .default, scriptError: scripted.error), problems)
    }
  }

  /// Whether the script beside `url` supplies the settings, so edits to
  /// the JSONC file would have no effect. Read as the app reads it
  /// (`loadReporting`): a script whose settings the app rejects leaves the
  /// JSONC file in use, and editable.
  public static func isScripted(_ url: URL) -> Bool {
    script(beside: url, unknownKeys: .reject).loaded != nil
  }

  /// The script beside `url`: its settings, or why they are unusable.
  private static func script(
    beside url: URL,
    unknownKeys: ConfigLoader.UnknownKeys
  ) -> (exists: Bool, loaded: Loaded?, error: String?) {
    let script = ConfigDiscovery.scriptURL(for: url)
    guard FileManager.default.fileExists(atPath: script.path) else {
      return (false, nil, nil)
    }
    do {
      guard let config = try evaluate(script, unknownKeys: unknownKeys) else {
        return (true, nil, nil)
      }
      return (true, Loaded(config: config, script: script), nil)
    } catch {
      return (
        true, nil,
        (error as? ConfigError)?.message ?? "\(script.path): \(error)"
      )
    }
  }

  /// `load`, reusing the last result for `url` while the JSONC file and
  /// the script beside it are unchanged: for readers on hot paths (each
  /// new pane's preferred shell) that would otherwise start a VM and run
  /// the script every time. Changes to other files the script reads
  /// (`swiftty.jsonc.read`) are seen once either file changes.
  public static func cachedLoad(
    from url: URL,
    unknownKeys: ConfigLoader.UnknownKeys = .reject
  ) throws -> Loaded {
    let key = CacheKey(
      url: url,
      rejectsUnknownKeys: unknownKeys == .reject,
      settings: digest(url),
      script: digest(ConfigDiscovery.scriptURL(for: url))
    )
    if let hit = cache.withLock({ $0[key.slot] }), hit.key == key {
      return hit.loaded
    }
    let loaded = try load(from: url, unknownKeys: unknownKeys)
    cache.withLock { $0[key.slot] = (key, loaded) }
    return loaded
  }

  private struct CacheKey: Hashable, Sendable {
    var url: URL
    var rejectsUnknownKeys: Bool
    var settings: String?
    var script: String?
    /// One entry per file and mode: a changed file replaces its result.
    var slot: String { "\(rejectsUnknownKeys) \(url.path)" }
  }

  private static let cache = Mutex<[String: (key: CacheKey, loaded: Loaded)]>(
    [:])

  /// SHA-256 of a file's text; nil when it is missing or unreadable.
  private static func digest(_ url: URL) -> String? {
    guard let text = try? ConfigLoader.readText(from: url) else { return nil }
    return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }
      .joined()
  }

  /// `resolve`, then `load`; the defaults without a settings file.
  public static func load(
    arguments: [String] = CommandLine.arguments,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
    unknownKeys: ConfigLoader.UnknownKeys = .reject
  ) throws -> Loaded {
    guard
      let url = try resolve(
        arguments: arguments,
        environment: environment,
        home: home
      )
    else { return Loaded(config: .default) }
    return try load(from: url, unknownKeys: unknownKeys)
  }

  /// Runs `script` for its settings; nil when it never configures any.
  static func evaluate(
    _ script: URL,
    unknownKeys: ConfigLoader.UnknownKeys
  ) throws -> SwifttyConfig? {
    let source = try ConfigLoader.readText(from: script)
    let runtime = JavaScriptRuntime(
      configurationDirectory: script.deletingLastPathComponent()
    )
    try runtime.evaluate(source, sourceURL: script)
    guard let json = runtime.configuredSettings() else { return nil }
    return try ConfigLoader.decodeScripted(
      json,
      from: script,
      unknownKeys: unknownKeys
    )
  }
}
