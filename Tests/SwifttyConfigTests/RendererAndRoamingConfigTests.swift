import Foundation
import Testing
@testable import SwifttyConfig

/// The renderer options and the `roaming` section config.jsonc carries.
struct RendererAndRoamingConfigTests {
  static let full = """
    {
      "font": {
        "family": "JetBrains Mono", "cell_width": 1.1,
        "family_bold": "JetBrains Mono ExtraBold", "family_italic": "Iosevka",
        "family_bold_italic": "Iosevka Heavy",
        "style": "Medium", "style_bold": "default", "style_italic": false,
        "style_bold_italic": "Heavy Italic",
        "features": ["-calt", "ss01", "cv05=2"],
        "variations": { "wght": 450, "wdth": 87.5 },
        "synthetic_bold": false, "synthetic_italic": true,
        "synthetic_bold_italic": false,
      },
      "colors": {
        "foreground": "#c0c0c0", "background": "000", "cursor": "red",
        "cursor_text": "#123", "selection_foreground": "white",
        "selection_background": "#334455",
        "palette": { "0": "#101010", "255": "grey" },
      },
      "minimum_contrast": 4.5,
      "custom_shader": "~/shaders/crt.metal",
      "cursor_opacity": 0.6,
      "cursor_click_to_move": false,
      "link_url": false,
      "terminal": {
        "scrollback_limit_bytes": 2000000, "scrollback_compression": false,
        "working_directory": "~/src", "rectangle_checksum_report": true,
      },
      // The owner's Wi-Fi address: mbp.local broke QUIC roaming.
      "roaming": {
        "bind_address": "0.0.0.0", "port": 4000,
        "advertised_host": "192.168.1.8", "state_directory": "roaming-state",
      },
    }
    """

  @Test
  func decodesEveryRendererOptionAndRoamingSection() throws {
    let config = try ConfigLoader.decode(Self.full)
    let font = config.font
    #expect(font.cellWidth == 1.1)
    #expect(font.familyBold == "JetBrains Mono ExtraBold")
    #expect(font.familyItalic == "Iosevka")
    #expect(font.familyBoldItalic == "Iosevka Heavy")
    #expect(font.style == .named("Medium"))
    #expect(font.styleBold == .named("default"))
    #expect(font.styleItalic == .disabled)
    #expect(font.styleBoldItalic == .named("Heavy Italic"))
    #expect(font.features == ["-calt", "ss01", "cv05=2"])
    #expect(font.variations == ["wght": 450, "wdth": 87.5])
    #expect(font.syntheticBold == false)
    #expect(font.syntheticItalic == true)
    #expect(font.syntheticBoldItalic == false)
    #expect(
      config.colors
        == ColorsConfig(
          foreground: "#c0c0c0",
          background: "000",
          cursor: "red",
          cursorText: "#123",
          selectionForeground: "white",
          selectionBackground: "#334455",
          palette: ["0": "#101010", "255": "grey"]
        )
    )
    #expect(config.minimumContrast == 4.5)
    #expect(config.customShader == "~/shaders/crt.metal")
    #expect(config.cursorOpacity == 0.6)
    #expect(config.cursorClickToMove == false)
    #expect(config.linkURL == false)
    #expect(config.terminal.scrollbackLimitBytes == 2_000_000)
    #expect(config.terminal.scrollbackCompression == false)
    #expect(config.terminal.workingDirectory == "~/src")
    #expect(config.terminal.rectangleChecksumReport == true)
    #expect(
      config.roaming
        == RoamingConfig(
          bindAddress: "0.0.0.0",
          port: 4000,
          advertisedHost: "192.168.1.8",
          stateDirectory: "roaming-state"
        )
    )
    // Saving round-trips every value through canonical JSON.
    let saved = try ConfigLoader.encode(config)
    #expect(
      try ConfigLoader.decode(String(decoding: saved, as: UTF8.self)) == config
    )
  }

  @Test
  func omittedOptionsStayOutOfSavedFiles() throws {
    let config = try ConfigLoader.decode("{}")
    #expect(config.colors == nil && config.roaming == nil)
    #expect(config.font.features == nil && config.font.style == nil)
    let saved = String(decoding: try ConfigLoader.encode(config), as: UTF8.self)
    for key in [
      "colors", "roaming", "minimum_contrast", "custom_shader",
      "cursor_opacity", "cursor_click_to_move", "link_url", "features",
      "variations", "cell_width", "synthetic_bold", "family_bold", "style",
      "scrollback_limit_bytes", "working_directory",
      "rectangle_checksum_report",
    ] { #expect(!saved.contains("\"\(key)\""), "\(key)") }
  }

  @Test
  func roamingPortDefaultsAndBindAndHostAreRequired() throws {
    let config = try ConfigLoader.decode(
      #"{"roaming":{"bind_address":"127.0.0.1","advertised_host":"h.local"}}"#
    )
    #expect(config.roaming?.port == 51222)
    #expect(config.roaming?.stateDirectory == nil)
    for missing in ["bind_address", "advertised_host"] {
      let other = missing == "bind_address" ? "advertised_host" : "bind_address"
      let error = try #require(throws: ConfigError.self, "\(missing)") {
        try ConfigLoader.decode(#"{"roaming":{"\#(other)":"x"}}"#)
      }
      #expect(error.codingPath == ["roaming", missing])
    }
  }

  /// Each invalid value names its coding path and what is accepted.
  @Test(arguments: [
    (
      #"{"font":{"features":["calt","toolong"]}}"#, "font.features.1",
      "font feature"
    ),
    (
      #"{"font":{"variations":{"wg":1}}}"#, "font.variations.wg",
      "four-character"
    ), (#"{"font":{"style":false}}"#, "font.style", "cannot be disabled"),
    (#"{"font":{"style_bold":""}}"#, "font.style_bold", "name a face"),
    (#"{"font":{"style_bold":true}}"#, "font.style_bold", "name or false"),
    (#"{"font":{"family_bold":""}}"#, "font.family_bold", "must not be empty"),
    (#"{"font":{"cell_width":0}}"#, "font.cell_width", "positive"),
    (##"{"colors":{"cursor":"#12"}}"##, "colors.cursor", "Invalid color '#12'"),
    (#"{"colors":{"palette":{"256":"red"}}}"#, "colors.palette.256", "\"255\""),
    (#"{"colors":{"palette":{"01":"red"}}}"#, "colors.palette.01", "\"255\""),
    (
      #"{"colors":{"palette":{"3":"nope"}}}"#, "colors.palette.3",
      "Invalid color"
    ), (#"{"minimum_contrast":22}"#, "minimum_contrast", "between 1 and 21"),
    (#"{"minimum_contrast":0.5}"#, "minimum_contrast", "between 1 and 21"),
    (#"{"cursor_opacity":1.5}"#, "cursor_opacity", "between 0 and 1"),
    (#"{"custom_shader":"crt.metal"}"#, "custom_shader", "absolute or ~/"),
    (
      #"{"terminal":{"scrollback_limit_bytes":-1}}"#,
      "terminal.scrollback_limit_bytes", "nonnegative"
    ),
    (
      #"{"terminal":{"working_directory":"src"}}"#,
      "terminal.working_directory", "home or inherit"
    ),
    (
      #"{"roaming":{"bind_address":"","advertised_host":"h"}}"#,
      "roaming.bind_address", "Bind address"
    ),
    (
      #"{"roaming":{"bind_address":"0.0.0.0","advertised_host":"a b"}}"#,
      "roaming.advertised_host", "Advertised host"
    ),
    (
      #"{"roaming":{"bind_address":"0.0.0.0","advertised_host":"h","port":0}}"#,
      "roaming.port", "between 1 and 65535"
    ),
    (
      #"{"roaming":{"bind_address":"0.0.0.0","advertised_host":"h","state_directory":""}}"#,
      "roaming.state_directory", "nonempty"
    ),
    (#"{"colors":{"bold":"red"}}"#, "colors.bold", "Unknown configuration key"),
    (
      #"{"roaming":{"bind_address":"0.0.0.0","advertised_host":"h","host":"x"}}"#,
      "roaming.host", "Unknown configuration key"
    ),
    (
      #"{"font":{"feature":["calt"]}}"#, "font.feature",
      "Unknown configuration key"
    ),
  ])
  func invalidValuesReportTheirPath(
    _ source: String,
    _ path: String,
    _ detail: String
  ) throws {
    let error = try #require(throws: ConfigError.self) {
      try ConfigLoader.decode(source)
    }
    #expect(error.codingPath.joined(separator: ".") == path)
    #expect(error.detail.contains(detail), "\(error.detail)")
    #expect(error.line == 1)
  }

  @Test
  func errorsPointAtTheOffendingLine() throws {
    let error = try #require(throws: ConfigError.self) {
      try ConfigLoader.decode(
        """
        {
          "colors": {
            "palette": { "7": "#zzzzzz" },
          },
        }
        """
      )
    }
    #expect(error.line == 3)
    #expect(error.message.contains("[colors.palette.7]"))
  }

  @Test
  func colorStringsAndPaletteIndices() {
    #expect(ConfigColor.parse("#abc") == 0xAABBCC)
    #expect(ConfigColor.parse("A0B1C2") == 0xA0B1C2)
    #expect(ConfigColor.parse("Magenta") == 0xFF00FF)
    #expect(ConfigColor.parse("#abcd") == nil)
    #expect(ConfigColor.parse("") == nil)
    #expect(ConfigColor.paletteIndex("0") == 0)
    #expect(ConfigColor.paletteIndex("255") == 255)
    for invalid in ["", "-1", "256", "+3", " 3", "1000", "x"] {
      #expect(ConfigColor.paletteIndex(invalid) == nil, "\(invalid)")
    }
  }

  @Test
  func discoveryPrefersConfigThenEnvironmentThenXDG() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString
    )
    defer { try? FileManager.default.removeItem(at: home) }
    let explicit = "/nonexistent/explicit.jsonc"
    // An explicit environment selection wins even when missing.
    #expect(
      try ConfigDiscovery.resolve(
        arguments: [],
        environment: [ConfigDiscovery.environmentKey: explicit],
        home: home
      )?
      .path == explicit
    )
    #expect(
      try ConfigDiscovery.resolve(
        arguments: ["swiftty", "--config", "/tmp/cli.jsonc"],
        environment: [ConfigDiscovery.environmentKey: explicit],
        home: home
      )?
      .path == "/tmp/cli.jsonc"
    )
    // Empty is unset.
    #expect(
      try ConfigDiscovery.resolve(
        arguments: [],
        environment: [ConfigDiscovery.environmentKey: ""],
        home: home
      ) == nil
    )
    #expect(throws: (any Error).self) {
      try ConfigDiscovery.load(
        arguments: [],
        environment: [ConfigDiscovery.environmentKey: explicit],
        home: home
      )
    }
  }

  /// schema.json lists exactly the keys the loader accepts.
  @Test
  func schemaPropertiesMatchTheLoader() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("schema.json")
    let schema = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: url))
        as? [String: Any]
    )
    let root = try #require(schema["properties"] as? [String: Any])
    #expect(Set(root.keys) == ConfigLoader.allowedKeys[""])
    for section in [
      "font", "window", "terminal", "colors", "roaming", "updates",
      "multiplexer", "connection",
    ] {
      let object = try #require(root[section] as? [String: Any], "\(section)")
      let properties = try #require(
        object["properties"] as? [String: Any],
        "\(section)"
      )
      #expect(
        Set(properties.keys) == ConfigLoader.allowedKeys[section],
        "\(section)"
      )
      #expect(object["additionalProperties"] as? Bool == false, "\(section)")
    }
  }
}

struct UnknownKeyToleranceTests {
  /// A worker or gateway from an older build keeps reading the shared file
  /// after the app adds a key it does not know (live upgrade).
  @Test
  func `background readers ignore unknown keys the app rejects`() throws {
    let source = #"""
      {"terminal": {"preferred_shell": "zsh", "future_key": 1}, "future": {}}
      """#
    #expect(throws: ConfigError.self) { try ConfigLoader.decode(source) }
    let config = try ConfigLoader.decode(source, unknownKeys: .ignore)
    #expect(config.terminal.preferredShell == .zsh)
  }
}
