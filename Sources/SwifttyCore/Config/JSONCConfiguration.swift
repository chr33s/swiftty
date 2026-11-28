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
    applyFont(jsonc.font)
    if let colors = jsonc.colors { self.colors = ColorSet(colors) }
    minimumContrast = jsonc.minimumContrast ?? minimumContrast
    customShader = jsonc.customShader.map {
      ($0 as NSString).expandingTildeInPath
    }
    cursorOpacity = jsonc.cursorOpacity ?? cursorOpacity
    cursorClickToMove = jsonc.cursorClickToMove ?? cursorClickToMove
    linkURL = jsonc.linkURL ?? linkURL
    scrollbackLimit = jsonc.terminal.scrollbackLimitBytes ?? scrollbackLimit
    scrollbackCompression =
      jsonc.terminal.scrollbackCompression ?? scrollbackCompression
    rectangleChecksumReport =
      jsonc.terminal.rectangleChecksumReport ?? rectangleChecksumReport
    workingDirectory = jsonc.terminal.workingDirectory.map {
      ["home", "inherit"].contains($0)
        ? $0 : ($0 as NSString).expandingTildeInPath
    }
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

  private mutating func applyFont(_ font: FontConfig) {
    fontFamily = font.family
    fontSize = font.size
    adjustCellHeight.fraction = font.lineHeight - 1
    if let width = font.cellWidth { adjustCellWidth.fraction = width - 1 }
    fontFamilyBold = font.familyBold
    fontFamilyItalic = font.familyItalic
    fontFamilyBoldItalic = font.familyBoldItalic
    fontStyle = FaceStyle(font.style)
    fontStyleBold = FaceStyle(font.styleBold)
    fontStyleItalic = FaceStyle(font.styleItalic)
    fontStyleBoldItalic = FaceStyle(font.styleBoldItalic)
    fontFeatures = font.features ?? []
    fontVariations = font.variations ?? [:]
    fontSyntheticBold = font.syntheticBold ?? true
    fontSyntheticItalic = font.syntheticItalic ?? true
    fontSyntheticBoldItalic = font.syntheticBoldItalic ?? true
  }

  public static func createConfigurationTemplate(at url: URL) throws {
    try ConfigLoader.generateTemplate(at: url)
  }
}

extension FaceStyle {
  /// `"default"` and nil are the family's default face.
  init(_ face: FontFaceConfig?) {
    switch face {
    case nil, .named("default"): self = .default
    case .named(let name): self = .named(name)
    case .disabled: self = .disabled
    }
  }
}

extension ColorSet {
  /// The loader has validated every color and palette index.
  init(_ config: ColorsConfig) {
    self.init()
    foreground = config.foreground.flatMap(ConfigColor.parse)
    background = config.background.flatMap(ConfigColor.parse)
    cursor = config.cursor.flatMap(ConfigColor.parse)
    cursorText = config.cursorText.flatMap(ConfigColor.parse)
    selectionForeground = config.selectionForeground.flatMap(ConfigColor.parse)
    selectionBackground = config.selectionBackground.flatMap(ConfigColor.parse)
    for (key, value) in config.palette ?? [:] {
      if let index = ConfigColor.paletteIndex(key),
        let rgb = ConfigColor.parse(value)
      {
        palette[index] = rgb
      }
    }
  }
}
