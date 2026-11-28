import Foundation
import SwifttyConfig

/// Settings edits change the JSONC model (`SwifttyConfig`) directly and
/// atomically save canonical JSON. The saved model is validated as a file
/// load would validate it, so an invalid edit throws `ConfigError` and
/// writes nothing.
public enum ConfigurationEditor {
  /// Applies `change` to `text`'s model and returns the canonical file.
  public static func editing(
    _ text: String,
    _ change: (inout SwifttyConfig) -> Void
  ) throws -> String {
    var config = try ConfigLoader.decode(text)
    change(&config)
    return String(
      decoding: try ConfigLoader.encodeMinimal(canonical(config), over: text),
      as: UTF8.self
    )
  }

  /// Reads and validates the existing file before writing through its symlink.
  /// A missing file is created; malformed existing files are never overwritten.
  public static func edit(
    _ url: URL,
    _ change: (inout SwifttyConfig) -> Void
  ) throws {
    var config: SwifttyConfig
    var original: String?
    do {
      let text = try ConfigurationFile.read(
        url,
        maxBytes: Configuration.maxFileBytes
      )
      config = try ConfigLoader.decode(text, from: url)
      original = text
    } catch CocoaError.fileReadNoSuchFile { config = .default }
    change(&config)
    try ConfigLoader.save(canonical(config), to: url, over: original)
  }

  /// Settings that mean the same as leaving the key out: top tabs and
  /// updates all off. Everything else at its default is omitted by
  /// `ConfigLoader.encodeMinimal` unless the file already named it.
  private static func canonical(_ config: SwifttyConfig) -> SwifttyConfig {
    var config = config
    if config.window.tabs == TabPosition.top.rawValue {
      config.window.tabs = nil
    }
    if config.updates == .default { config.updates = nil }
    return config
  }
}
