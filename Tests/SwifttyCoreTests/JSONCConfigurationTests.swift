import Foundation
import SwifttyConfig
import Testing
@testable import SwifttyCore

struct JSONCConfigurationTests {
  @Test
  func loadsAndBoundsTheMouseScrollMultiplier() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: true
    )
    let url = directory.appendingPathComponent("config.jsonc")
    try #"{ "mouse_scroll_multiplier": 1 }"#
      .write(to: url, atomically: true, encoding: .utf8)
    let config = Configuration.load(from: url)
    #expect(config.diagnostics.isEmpty)
    #expect(config.mouseScrollMultiplier == 1)

    try #"{ "mouse_scroll_multiplier": 0 }"#
      .write(to: url, atomically: true, encoding: .utf8)
    let rejected = Configuration.load(from: url)
    #expect(!rejected.diagnostics.isEmpty)
    #expect(
      rejected.mouseScrollMultiplier
        == Configuration.defaultMouseScrollMultiplier
    )
  }

  @Test
  func loadsAndEditsJSONCWithoutLosingOtherSettings() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: true
    )
    let url = directory.appendingPathComponent("config.jsonc")
    try """
    {
      // Spec example, including the workspace action.
      "font": {"family":"Menlo", "size":14, "line_height":1.15,},
      "window": {"opacity":0.92, "blur":false, "padding":12, "width":1000, "height":700},
      "terminal": {"shell":"/tmp/a shell's executable", "scrollback_limit":50000},
      "keybindings": [
        {"trigger":"cmd+k", "action":"clear_screen"},
        {"trigger":"cmd+t", "action":"new_tab"},
      ],
    }
    """
    .write(to: url, atomically: true, encoding: .utf8)
    let config = Configuration.load(from: url)
    #expect(config.diagnostics.isEmpty)
    #expect(config.fontSize == 14)
    #expect(abs(config.adjustCellHeight.fraction - 0.15) < 0.00001)
    #expect(config.backgroundBlur == 0)
    #expect(config.windowPaddingX == 12)
    #expect(config.windowWidth == 1000)
    #expect(config.windowHeight == 700)
    #expect(config.scrollbackLimitLines == 50_000)
    #expect(
      config.keybindings.trigger(for: .workspace(.newTab))
        == KeyTrigger(parsing: "cmd+t")
    )
    #expect(
      config.sessionConfiguration().command?.last
        == "exec -l '/tmp/a shell'\\''s executable'"
    )
    try ConfigurationEditor.edit(url) {
      $0.font.size = 18
      $0.theme = "Swiftty Light"
      $0.copyOnSelect = true
      $0.cursor = .bar
      $0.blink = .off
      $0.mouseHideWhileTyping = true
    }
    let saved = Configuration.load(from: url)
    #expect(saved.diagnostics.isEmpty)
    #expect(saved.fontSize == 18)
    #expect(saved.theme?.light == "Swiftty Light")
    #expect(saved.copyOnSelect)
    #expect(saved.mouseHideWhileTyping)
    #expect(saved.cursorStyle == .bar)
    #expect(saved.cursorStyleBlink == false)
    #expect(saved.windowWidth == 1000)
    #expect(saved.scrollbackLimitLines == 50_000)
    #expect(saved.keybindings == config.keybindings)
    try ConfigurationEditor.edit(url) {
      $0.font.size = FontConfig.default.size
      $0.window.opacity = WindowConfig.default.opacity
      $0.theme = nil
    }
    let reset = Configuration.load(from: url)
    #expect(reset.fontSize == 13)
    #expect(reset.backgroundOpacity == 0.95)
    #expect(reset.theme == nil)
    let before = try Data(contentsOf: url)
    #expect(throws: (any Error).self) {
      try ConfigurationEditor.edit(url) { $0.font.size = .nan }
    }
    #expect(try Data(contentsOf: url) == before)
  }

  @Test
  func tabPositionLoadsSavesAndRejectsUnknownValues() throws {
    #expect(Configuration.parse("{}").tabPosition == .top)
    let left = Configuration.parse(#"{"window":{"tabs":"left"}}"#)
    #expect(left.diagnostics.isEmpty)
    #expect(left.tabPosition == .left)
    let bad = Configuration.parse(#"{"window":{"tabs":"right"}}"#)
    #expect(!bad.diagnostics.isEmpty)
    #expect(bad.tabPosition == .top)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".jsonc"
    )
    defer { try? FileManager.default.removeItem(at: url) }
    try ConfigurationEditor.edit(url) { $0.window.tabs = "left" }
    #expect(Configuration.load(from: url).tabPosition == .left)
    try ConfigurationEditor.edit(url) { $0.window.tabs = "top" }
    #expect(Configuration.load(from: url).tabPosition == .top)
    // The default is left out of the file.
    #expect(!(try String(contentsOf: url, encoding: .utf8)).contains("tabs"))
  }

  @Test
  func invalidFileReportsOriginalPositionAndIsNotOverwritten() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".jsonc"
    )
    defer { try? FileManager.default.removeItem(at: url) }
    let source = "/* comment\nsecond line */\n{\"font\":{\"size\":\"large\"}}"
    try source.write(to: url, atomically: true, encoding: .utf8)
    let loaded = Configuration.load(from: url)
    #expect(loaded.diagnostics.first?.contains(":3:17:") == true)
    #expect(throws: (any Error).self) {
      try ConfigurationEditor.edit(url) { $0.font.size = 18 }
    }
    #expect(try String(contentsOf: url, encoding: .utf8) == source)
  }

  /// The documented JSONC defaults (schema.json) are the terminal's
  /// defaults everywhere: the Mac app resolves its file and the mobile
  /// apps their stored model through `Configuration(jsonc:)`, and code
  /// that builds `Configuration()` directly must not differ.
  @Test
  func defaultModelMatchesTheDefaultConfiguration() {
    let resolved = Configuration(jsonc: .default)
    #expect(resolved.diagnostics.isEmpty)
    for config in [resolved, Configuration()] {
      #expect(config.fontFamily == "Menlo")
      #expect(config.fontSize == 13)
      // `font.line_height` 1.2: cells 20% taller than the font's line.
      #expect(abs(config.adjustCellHeight.fraction - 0.2) < 0.00001)
      #expect(config.adjustCellHeight.points == 0)
      #expect(config.adjustCellWidth == Configuration.CellAdjustment())
      #expect(config.windowPaddingX == 8 && config.windowPaddingY == 8)
      #expect(config.scrollbackLimitLines == 10_000)
      #expect(config.scrollbackLimit == 10_000_000)
      #expect(config.backgroundOpacity == 0.95)
      #expect(config.backgroundBlur == 20)
      #expect(config.sessionConfiguration().scrollbackLimitRows == 10_000)
    }
    #expect(resolved.adjustCellHeight == Configuration().adjustCellHeight)
  }
}
