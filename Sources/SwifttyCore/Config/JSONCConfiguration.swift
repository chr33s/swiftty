import Foundation
import SwifttyConfig

extension Configuration {
  /// The selected JSONC file, or the default destination for a new file.
  public static var activeURL: URL {
    (try? ConfigDiscovery.resolve()) ?? defaultURL
  }

  public static func load() -> Configuration {
    do {
      if let url = try ConfigDiscovery.resolve() { return load(from: url) }
      return Configuration(jsonc: .default)
    } catch {
      var config = Configuration(jsonc: .default)
      config.diagnostics = [error.localizedDescription]
      return config
    }
  }

  /// Every explicitly selected file is JSONC, regardless of its extension.
  public static func load(from url: URL) -> Configuration {
    do {
      let text = try ConfigurationFile.read(url, maxBytes: maxFileBytes)
      return Configuration(jsonc: try ConfigLoader.decode(text, from: url))
    } catch {
      var config = Configuration(jsonc: .default)
      config.diagnostics = [
        (error as? ConfigError)?.message
          ?? "\(url.path): \(error.localizedDescription)"
      ]
      return config
    }
  }

  /// The runtime configuration for a file's model: each field maps to its
  /// typed runtime value (the loader has validated them).
  public init(jsonc: SwifttyConfig) {
    self.init()
    source = jsonc
    fontFamily = jsonc.font.family
    fontSize = jsonc.font.size
    adjustCellHeight.fraction = jsonc.font.lineHeight - 1
    backgroundOpacity = jsonc.window.opacity
    backgroundBlur = jsonc.window.blur ? 20 : 0
    windowWidth = jsonc.window.width
    windowHeight = jsonc.window.height
    windowPaddingX = jsonc.window.padding
    windowPaddingY = jsonc.window.padding
    scrollbackLimitLines = jsonc.terminal.scrollbackLimit
    if let limit = jsonc.terminal.imageStorageLimit {
      imageStorageLimit = limit
    }
    if let variant = jsonc.terminal.imagesOnCellular {
      imagesOnCellular = variant
    }
    preferredShell = jsonc.terminal.preferredShell
    shellProfiles = jsonc.terminal.shellProfiles
    if let shell = jsonc.terminal.shell {
      command =
        "shell:'" + shell.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    tabPosition = jsonc.window.tabs.flatMap(TabPosition.init(rawValue:)) ?? .top
    if let value = jsonc.theme {
      if let selection = ThemeSelection(parsing: value) {
        theme = selection
      } else {
        diagnostics.append("theme: invalid value \(value)")
      }
    }
    switch SwifttyConfig.Cursor(cursorStyle: jsonc.cursorStyle) {
    case .terminal: (cursorStyle, cursorHollow) = (nil, false)
    case .block: (cursorStyle, cursorHollow) = (.block, false)
    case .bar: (cursorStyle, cursorHollow) = (.bar, false)
    case .underline: (cursorStyle, cursorHollow) = (.underline, false)
    case .hollowBlock: (cursorStyle, cursorHollow) = (.block, true)
    }
    cursorStyleBlink = jsonc.cursorStyleBlink
    copyOnSelect = jsonc.copyOnSelect
    mouseHideWhileTyping = jsonc.mouseHideWhileTyping
    updates = jsonc.updates ?? .default
    if let multiplier = jsonc.mouseScrollMultiplier {
      mouseScrollMultiplier = multiplier
    }
    for binding in jsonc.keybindings {
      if let problem = keybindings.apply("\(binding.trigger)=\(binding.action)")
      {
        diagnostics.append("keybindings: \(problem)")
      }
    }
  }

  public static func createConfigurationTemplate(at url: URL) throws {
    try ConfigLoader.generateTemplate(at: url)
  }
}
