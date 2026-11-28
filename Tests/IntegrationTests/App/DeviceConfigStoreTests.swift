import Foundation
@testable import RoamingApp
import SwifttyConfig
import SwifttyCore
import Testing

/// The direct client's settings are the shared JSONC model.
@Suite
struct DeviceConfigStoreTests {
  @Test
  func storedModelResolvesLikeTheFile() {
    var custom = SwifttyConfig.default
    custom.font = FontConfig(family: "Courier", size: 16)
    custom.theme = "Swiftty Dark"
    custom.window.opacity = 0.85
    custom.cursor = .hollowBlock
    custom.blink = .off
    custom.copyOnSelect = true
    let config = Configuration(jsonc: custom)
    #expect(config.fontFamily == "Courier")
    #expect(config.fontSize == 16)
    #expect(config.theme?.configurationValue == "Swiftty Dark")
    #expect(config.backgroundOpacity == 0.85)
    #expect(config.cursorStyle == .block)
    #expect(config.cursorHollow == true)
    #expect(config.cursorStyleBlink == false)
    #expect(config.copyOnSelect == true)
    #expect(config.diagnostics.isEmpty)
  }

  @Test
  func modelPersistsPerDeviceAndRejectsInvalidValues() throws {
    let suite = "terminal-config-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(DeviceConfigStore.load(from: defaults) == .default)
    var custom = SwifttyConfig.default
    custom.font.family = "Monaco"
    custom.font.size = 15
    custom.cursor = .bar
    custom.blink = .on
    DeviceConfigStore.save(custom, to: defaults)
    #expect(DeviceConfigStore.load(from: defaults) == custom)
    // An invalid model is not stored; the last valid one stays.
    var invalid = custom
    invalid.font.size = 0
    DeviceConfigStore.save(invalid, to: defaults)
    #expect(DeviceConfigStore.load(from: defaults) == custom)
    defaults.set(Data("{".utf8), forKey: DeviceConfigStore.defaultsKey)
    #expect(DeviceConfigStore.load(from: defaults) == .default)
  }

  @Test
  @MainActor
  func appModelResolvesItsStoredConfiguration() throws {
    let suite = "terminal-config-model-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var stored = SwifttyConfig.default
    stored.font.size = 18
    DeviceConfigStore.save(stored, to: defaults)
    let hosts = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString
    )
    defer { try? FileManager.default.removeItem(at: hosts) }
    let model = RoamingAppModel(
      profile: .profile(for: .mobile),
      store: ConnectionStore(
        fileURL: hosts.appendingPathComponent("hosts.json")
      ),
      settingsDefaults: defaults
    )
    #expect(model.config == stored)
    #expect(model.terminalConfiguration.fontSize == 18)
    model.config.copyOnSelect = true
    #expect(model.terminalConfiguration.copyOnSelect)
    #expect(DeviceConfigStore.load(from: defaults).copyOnSelect)
    // The Mac app's model follows its config.jsonc and stores nothing.
    var source = SwifttyConfig.default
    source.connection.forceIPv4 = true
    var file = Configuration(jsonc: source)
    file.fontSize = 21
    model.followConfiguration(file)
    #expect(model.terminalConfiguration.fontSize == 21)
    #expect(model.config.connection.forceIPv4)
    model.config.copyOnSelect = false
    #expect(model.terminalConfiguration.fontSize == 21)
    #expect(DeviceConfigStore.load(from: defaults).copyOnSelect)
  }

  /// Terminal › Reset to Defaults restores what that screen shows and
  /// leaves the Connection section and other settings alone.
  @Test
  func terminalResetLeavesOtherSectionsAlone() {
    var config = SwifttyConfig.default
    config.font.family = "Courier"
    config.font.size = 18
    config.font.lineHeight = 1.4
    config.theme = "Swiftty Light"
    config.window.opacity = 0.5
    config.cursor = .bar
    config.blink = .on
    config.copyOnSelect = true
    config.connection.autoReconnect = false
    config.connection.forceIPv4 = true
    config.connection.probeInterval = 120
    let defaults = SwifttyConfig.default.terminalDisplay
    #expect(config.terminalDisplay != defaults)
    config.terminalDisplay = defaults
    #expect(config.terminalDisplay == defaults)
    var expected = SwifttyConfig.default
    expected.font.lineHeight = 1.4
    expected.connection = config.connection
    #expect(config == expected)
    #expect(!config.connection.autoReconnect)
    #expect(config.connection.forceIPv4)
    #expect(config.connection.probeInterval == 120)
  }

  @Test
  func availableFontsAndThemesArePopulated() {
    let fonts = TerminalSettingsOptions.availableMonospaceFontFamilies()
    #expect(fonts.contains("Menlo"))
    #expect(!fonts.contains("Helvetica"))
    let themes = TerminalSettingsOptions.availableThemes()
    #expect(themes.contains("Swiftty Dark"))
    #expect(themes.contains("Swiftty Light"))
  }
}
