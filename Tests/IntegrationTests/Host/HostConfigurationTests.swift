#if os(macOS)
import Darwin
import Foundation
import ScreenProtocol
import SwifttyConfig
import Testing

@testable import TerminalHost

/// The roaming host settings are config.jsonc's `roaming` section, selected
/// as the gateway and `swifttyd` select it (`$SWIFTTY_CONFIG`, else the XDG
/// default; never `--config`).
@Suite(.timeLimit(.minutes(1)))
struct HostConfigurationTests {
  /// Writes a config.jsonc with `roaming` (and comments, as users write it).
  private func write(_ roaming: [String: Any]?, to file: URL) throws {
    let object: [String: Any] = roaming.map { ["roaming": $0] } ?? [:]
    let json = try JSONSerialization.data(withJSONObject: object)
    try Data(("// roaming host\n" + String(decoding: json, as: UTF8.self)).utf8)
      .write(to: file)
  }

  private func roaming(stateDirectory: String? = nil) -> [String: Any] {
    var object: [String: Any] = [
      "bind_address": "127.0.0.1", "advertised_host": "owned.example",
    ]
    object["state_directory"] = stateDirectory
    return object
  }

  @Test(arguments: [
    "state", "directory with spaces/子", "../state", ".", "./state",
    "state%23#?", "~state",
  ])
  func relativeStateUsesTheConfigurationDirectory(_ path: String) throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let parent = directory.appendingPathComponent("configuration")
    try FileManager.default.createDirectory(
      at: parent,
      withIntermediateDirectories: false
    )
    let file = parent.appendingPathComponent("config.jsonc")
    try write(roaming(stateDirectory: path), to: file)
    let loaded = try #require(try HostConfiguration.load(from: file))
    let expected = parent.appendingPathComponent(path).standardizedFileURL
    #expect(loaded.stateDirectory == expected.path)
    #expect(loaded.stateDirectoryURL.path == expected.path)
    #expect(loaded.stateDirectory?.hasPrefix("/") == true)
    let socket = expected.appendingPathComponent("control.sock").path
    #expect(loaded.socketPath == socket)
    #expect(
      try HostConfiguration.resolvedSocketPath(environment: [
        ConfigDiscovery.environmentKey: file.path
      ]) == socket
    )
  }

  @Test(arguments: [false, true])
  func absoluteAndDefaultStateRetainTheirLocations(_ useDefault: Bool) throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("config.jsonc")
    let state = directory.appendingPathComponent("absolute state")
    try write(roaming(stateDirectory: useDefault ? nil : state.path), to: file)
    let loaded = try HostConfiguration.load(from: file)
    #expect(
      loaded
        == HostConfiguration(
          bindAddress: "127.0.0.1",
          advertisedHost: "owned.example",
          stateDirectory: useDefault ? nil : state.path
        )
    )
    #expect(
      loaded?.stateDirectoryURL.path
        == (useDefault ? ControlDirectory.defaultURL.path : state.path)
    )
  }

  @Test
  func directConstructionAndMutationUseTheSharedRoamingBase() {
    var raw = HostConfiguration(
      bindAddress: "127.0.0.1",
      advertisedHost: "owned.example",
      stateDirectory: "relative-state"
    )
    #expect(
      raw.stateDirectoryURL.path
        == ControlDirectory.defaultURL.appendingPathComponent("relative-state")
        .path
    )
    raw.stateDirectory = "other-state"
    #expect(
      raw.stateDirectoryURL.path
        == ControlDirectory.defaultURL.appendingPathComponent("other-state")
        .path
    )
  }

  @Test
  func theSectionNeedsAnExplicitBindAddressAndHost() throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("config.jsonc")
    try write(
      ["bind_address": "192.168.1.5", "advertised_host": "192.168.1.8"],
      to: file
    )
    let loaded = try #require(try HostConfiguration.load(from: file))
    #expect(loaded.port == 51222)
    #expect(loaded.bindAddress == "192.168.1.5")
    #expect(loaded.advertisedHost == "192.168.1.8")
    for missing in ["bind_address", "advertised_host"] {
      var object = roaming()
      object[missing] = nil
      try write(object, to: file)
      #expect(throws: ConfigError.self) {
        try HostConfiguration.load(from: file)
      }
    }
  }

  @Test(
    arguments: ["state_directory", "bind_address", "advertised_host"],
    ["", "prefix\0suffix"]
  )
  func emptyOrNulFieldsCannotSelectAControlSocket(
    _ field: String,
    _ value: String
  ) throws { try expectInvalid(field, value) }

  @Test(arguments: [0, -1, 65_536])
  func outOfRangePortsAreRejected(_ port: Int) throws {
    try expectInvalid("port", port)
  }

  private func expectInvalid(_ field: String, _ value: Any) throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("config.jsonc")
    var object = roaming(stateDirectory: "state")
    object[field] = value
    try write(object, to: file)
    #expect(throws: ConfigError.self) { try HostConfiguration.load(from: file) }
    #expect(throws: ConfigError.self) {
      try HostConfiguration.resolvedSocketPath(environment: [
        ConfigDiscovery.environmentKey: file.path
      ])
    }
  }

  @Test
  func serviceAndHelperSelectTheSameFile() throws {
    let home = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: home) }
    // No file at the default: no roaming, and the default socket.
    #expect(try HostConfiguration.load(environment: [:], home: home) == nil)
    #expect(
      try HostConfiguration.resolvedSocketPath(environment: [:], home: home)
        == HostConfiguration.defaultSocketPath
    )
    let xdg = home.appendingPathComponent(".config/swiftty/config.jsonc")
    try FileManager.default.createDirectory(
      at: xdg.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try write(roaming(stateDirectory: "xdg-state"), to: xdg)
    #expect(
      try HostConfiguration.load(environment: [:], home: home)?.stateDirectory
        == xdg.deletingLastPathComponent().appendingPathComponent("xdg-state")
        .standardizedFileURL.path
    )
    let explicit = home.appendingPathComponent("explicit.jsonc")
    try write(roaming(stateDirectory: "explicit-state"), to: explicit)
    let environment = [
      ConfigDiscovery.environmentKey: explicit.path,
      "XDG_CONFIG_HOME": home.appendingPathComponent("elsewhere").path,
    ]
    #expect(
      try HostConfiguration.resolvedSocketPath(
        environment: environment,
        home: home
      )
        == home.appendingPathComponent("explicit-state/control.sock")
        .standardizedFileURL.path
    )
    // A file without a section disables roaming; status asks the default.
    try write(nil, to: explicit)
    #expect(
      try HostConfiguration.load(environment: environment, home: home) == nil
    )
  }

  /// The gateway and `swifttyd` read `roaming` from a config.js that
  /// configures settings, with or without a config.jsonc beside it.
  @Test
  func scriptedRoamingSettingsReachTheServiceAndHelper() throws {
    let home = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: home) }
    let directory = home.appendingPathComponent(".config/swiftty")
    try FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: true
    )
    let script = directory.appendingPathComponent("config.js")
    try Data(
      """
      swiftty.configure({roaming: {
        bind_address: '127.0.0.1', advertised_host: 'scripted.example',
        state_directory: 'scripted-state',
      }});
      """
      .utf8
    )
    .write(to: script)
    let expected = directory.appendingPathComponent("scripted-state")
      .standardizedFileURL
    let loaded = try #require(
      try HostConfiguration.load(environment: [:], home: home)
    )
    #expect(loaded.advertisedHost == "scripted.example")
    #expect(loaded.stateDirectory == expected.path)
    #expect(
      try HostConfiguration.resolvedSocketPath(environment: [:], home: home)
        == expected.appendingPathComponent("control.sock").path
    )
    // The script's settings win over the file beside it.
    try write(
      roaming(stateDirectory: "file-state"),
      to: directory.appendingPathComponent("config.jsonc")
    )
    #expect(
      try HostConfiguration.load(environment: [:], home: home)?.stateDirectory
        == expected.path
    )
  }

  @Test
  func selectionErrorsCannotSelectAnotherControlSocket() throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("config.jsonc")
    let environment = [ConfigDiscovery.environmentKey: file.path]
    // An explicitly selected missing, malformed, oversized, unreadable or
    // nonregular file must not turn into a request to the default service.
    #expect(throws: (any Error).self) {
      try HostConfiguration.resolvedSocketPath(environment: environment)
    }
    try Data("{".utf8).write(to: file)
    #expect(throws: ConfigError.self) {
      try HostConfiguration.resolvedSocketPath(environment: environment)
    }
    try Data(repeating: 0x20, count: ConfigLoader.maxFileBytes + 1)
      .write(to: file)
    #expect(throws: ConfigError.self) {
      try HostConfiguration.resolvedSocketPath(environment: environment)
    }
    #expect(throws: ConfigError.self) {
      try HostConfiguration.resolvedSocketPath(environment: [
        ConfigDiscovery.environmentKey: directory.path
      ])
    }
    try write(roaming(stateDirectory: directory.path), to: file)
    #expect(chmod(file.path, 0) == 0)
    #expect(throws: (any Error).self) {
      try HostConfiguration.resolvedSocketPath(environment: environment)
    }
    #expect(chmod(file.path, 0o600) == 0)
    #expect(
      try HostConfiguration.resolvedSocketPath(environment: environment)
        == directory.appendingPathComponent("control.sock").path
    )
  }

  @Test
  func helperReachesTheSocketSelectedByTheLoadedRelativeConfiguration()
    async throws
  {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("config.jsonc")
    try write(roaming(stateDirectory: "state"), to: file)
    let agent = try #require(try HostConfiguration.load(from: file))
    try ControlDirectory.prepare(agent.stateDirectoryURL)
    let reply = try BootstrapEnvelope.encode(BootstrapResponse.sessions([]))
    let server = try ControlSocketServer(directory: agent.stateDirectoryURL) {
      _ in reply
    }
    try server.start()
    defer { server.stop() }
    let helper = try HostConfiguration.resolvedSocketPath(environment: [
      ConfigDiscovery.environmentKey: file.path
    ])
    #expect(helper == server.path)
    let request = try BootstrapEnvelope.encode(
      BootstrapRequest(operation: .list)
    )
    let received = BootstrapService.forward(
      envelope: request,
      socketPath: helper
    )
    #expect(
      try BootstrapEnvelope.decode(BootstrapResponse.self, from: received)
        == .sessions([])
    )
  }
}
#endif
