import Foundation
import SwifttyConfig
import Testing
@testable import SwifttyJS

/// config.js's `swiftty.configure` supplies the settings; config.jsonc is
/// the fallback (docs/specs/javascript.md §2.3).
@Suite
struct ScriptedSettingsTests {
  private struct Directory {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString,
      isDirectory: true
    )
    var settings: URL { url.appendingPathComponent("config.jsonc") }
    var script: URL { url.appendingPathComponent("config.js") }

    init() throws {
      try FileManager.default.createDirectory(
        at: url,
        withIntermediateDirectories: true
      )
    }

    func write(_ text: String, to file: URL) throws {
      try text.write(to: file, atomically: true, encoding: .utf8)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
  }

  @Test
  func configuredSettingsReplaceTheJSONCFile() throws {
    let directory = try Directory()
    defer { directory.remove() }
    try directory.write(#"{"font": {"size": 11}}"#, to: directory.settings)
    try directory.write(
      """
      swiftty.events.registerKeybinding('ignored', () => {});
      swiftty.ui.setBadge('no UI here');
      swiftty.configure({font: {family: 'Menlo', size: 18}, copy_on_select: true});
      """,
      to: directory.script
    )
    let loaded = try ScriptedSettings.load(from: directory.settings)
    #expect(loaded.config.font.size == 18)
    #expect(loaded.config.copyOnSelect)
    #expect(loaded.script == directory.script)
    #expect(loaded.scriptError == nil)
    #expect(ScriptedSettings.isScripted(directory.settings))
  }

  @Test
  func aScriptThatNeverConfiguresLeavesTheJSONCFile() throws {
    let directory = try Directory()
    defer { directory.remove() }
    try directory.write(#"{"font": {"size": 11}}"#, to: directory.settings)
    try directory.write(
      "swiftty.filter.onStdout(s => s);",
      to: directory.script
    )
    let loaded = try ScriptedSettings.load(from: directory.settings)
    #expect(loaded.config.font.size == 11)
    #expect(loaded.script == nil)
    #expect(loaded.scriptError == nil)
    #expect(!ScriptedSettings.isScripted(directory.settings))
  }

  /// A script that throws, never finishes or configures invalid settings
  /// falls back to the JSONC file, and says why.
  @Test(arguments: [
    (
      "swiftty.configure({font: {size: 20}}); throw Error('half saved');",
      "half saved"
    ), ("swiftty.configure({font: {sise: 20}});", "[font.sise]"),
    ("swiftty.configure({font: {size: 'big'}});", "[font.size]"),
    ("swiftty.configure([]);", "settings object"),
    ("for (;;) {}", "time limit"),
  ])
  func brokenScriptsFallBackToTheJSONCFile(
    script: String,
    reason: String
  ) throws {
    let directory = try Directory()
    defer { directory.remove() }
    try directory.write(#"{"font": {"size": 11}}"#, to: directory.settings)
    try directory.write(script, to: directory.script)
    let loaded = try ScriptedSettings.load(from: directory.settings)
    #expect(loaded.config.font.size == 11)
    #expect(loaded.script == nil)
    let error = try #require(loaded.scriptError)
    #expect(error.contains(directory.script.path))
    #expect(error.contains(reason))
    let (reported, problems) = ScriptedSettings.loadReporting(
      from: directory.settings
    )
    #expect(reported.config.font.size == 11)
    #expect(problems == [error])
  }

  /// Background readers accept keys a newer build added, from either file.
  @Test
  func backgroundReadersIgnoreUnknownScriptedKeys() throws {
    let directory = try Directory()
    defer { directory.remove() }
    try directory.write(
      "swiftty.configure({font: {size: 15}, from_a_newer_build: 1});",
      to: directory.script
    )
    #expect(
      try ScriptedSettings.load(from: directory.settings, unknownKeys: .ignore)
        .config.font.size == 15
    )
    #expect(
      try ScriptedSettings.load(from: directory.settings).scriptError?
        .contains("from_a_newer_build") == true
    )
    // The app rejects these settings and uses the JSONC file, so edits to
    // it are allowed.
    #expect(!ScriptedSettings.isScripted(directory.settings))
  }

  /// The cache is keyed by both files' contents: other files the script
  /// reads count only once one of them changes.
  @Test
  func cachedLoadsRerunTheScriptOnlyWhenEitherFileChanges() throws {
    let directory = try Directory()
    defer { directory.remove() }
    let other = directory.url.appendingPathComponent("other.jsonc")
    try directory.write(#"{"size": 12}"#, to: other)
    try directory.write(
      "swiftty.configure({font: {size: swiftty.jsonc.read('other.jsonc').size}});",
      to: directory.script
    )
    let load = { try ScriptedSettings.cachedLoad(from: directory.settings) }
    #expect(try load().config.font.size == 12)
    try directory.write(#"{"size": 13}"#, to: other)
    #expect(try load().config.font.size == 12)
    #expect(
      try ScriptedSettings.load(from: directory.settings).config.font.size == 13
    )
    try directory.write(#"{}"#, to: directory.settings)
    #expect(try load().config.font.size == 13)
    try directory.write(
      "swiftty.configure({font: {size: 14}});",
      to: directory.script
    )
    #expect(try load().config.font.size == 14)
  }

  /// Workers run automation from the settings file's directory.
  @Test
  func automationRunsBesideTheSelectedSettings() {
    let home = URL(fileURLWithPath: "/home/someone", isDirectory: true)
    #expect(
      JavaScriptConfiguration.directory(environment: [:], home: home).path
        == "/home/someone/.config/swiftty"
    )
    #expect(
      JavaScriptConfiguration.directory(
        environment: ["XDG_CONFIG_HOME": "/dots"],
        home: home
      )
      .path == "/dots/swiftty"
    )
    #expect(
      JavaScriptConfiguration.directory(
        environment: [
          ConfigDiscovery.environmentKey: "/elsewhere/settings.jsonc",
          "XDG_CONFIG_HOME": "/dots",
        ],
        home: home
      )
      .path == "/elsewhere"
    )
  }

  @Test
  func aScriptCanLayerOverTheJSONCFile() throws {
    let directory = try Directory()
    defer { directory.remove() }
    try directory.write(
      #"{"font": {"family": "Menlo", "size": 11}, "copy_on_select": true}"#,
      to: directory.settings
    )
    try directory.write(
      """
      const base = swiftty.jsonc.read('config.jsonc');
      swiftty.configure({...base, font: {...base.font, size: 16}});
      """,
      to: directory.script
    )
    let config = try ScriptedSettings.load(from: directory.settings).config
    #expect(config.font.family == "Menlo")
    #expect(config.font.size == 16)
    #expect(config.copyOnSelect)
  }

  /// config.js alone is a configuration; without either file, or when
  /// both fail, the defaults apply.
  @Test
  func aScriptNeedsNoJSONCFile() throws {
    let directory = try Directory()
    defer { directory.remove() }
    let home = directory.url.appendingPathComponent("home")
    let environment = ["XDG_CONFIG_HOME": directory.url.path]
    let swiftty = directory.url.appendingPathComponent("swiftty")
    try FileManager.default.createDirectory(
      at: swiftty,
      withIntermediateDirectories: true
    )
    let resolve = {
      try ScriptedSettings.resolve(
        arguments: [],
        environment: environment,
        home: home
      )
    }
    #expect(try resolve() == nil)
    let script = swiftty.appendingPathComponent("config.js")
    try directory.write("swiftty.configure({font: {size: 13.5}});", to: script)
    let url = try #require(try resolve())
    #expect(url == swiftty.appendingPathComponent("config.jsonc"))
    #expect(try ScriptedSettings.load(from: url).config.font.size == 13.5)

    try directory.write("throw Error('broken')", to: script)
    let loaded = try ScriptedSettings.load(from: url)
    #expect(loaded.config == .default)
    #expect(loaded.scriptError?.contains("broken") == true)
  }

  /// The provisioned starter script runs cleanly for settings and, with
  /// its example commented out, leaves config.jsonc in effect.
  @Test
  func theStarterScriptLeavesTheJSONCFile() throws {
    let directory = try Directory()
    defer { directory.remove() }
    _ = try JavaScriptConfiguration.provision(at: directory.url)
    try directory.write(#"{"font": {"size": 11}}"#, to: directory.settings)
    let loaded = try ScriptedSettings.load(from: directory.settings)
    #expect(loaded.scriptError == nil)
    #expect(loaded.script == nil)
    #expect(loaded.config.font.size == 11)
  }

  /// An explicit settings file is still required to exist.
  @Test
  func aMissingSettingsFileWithoutAScriptThrows() throws {
    let directory = try Directory()
    defer { directory.remove() }
    #expect(throws: (any Error).self) {
      try ScriptedSettings.load(from: directory.settings)
    }
    let (loaded, problems) = ScriptedSettings.loadReporting(
      from: directory.settings
    )
    #expect(loaded.config == .default)
    #expect(problems.count == 1)
  }

  @Test
  func scriptedErrorsHaveNoSourcePosition() {
    let error = ConfigError(
      url: URL(fileURLWithPath: "/c/config.js"),
      line: 0,
      column: 0,
      codingPath: ["font", "size"],
      detail: "bad"
    )
    #expect(error.message == "/c/config.js: [font.size] bad")
  }
}
