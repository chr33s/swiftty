import Foundation
import SwifttyConfig
import Testing
@testable import SwifttyCore

/// config.jsonc's renderer options reach the font descriptor, palette,
/// render options and session configuration (`Configuration(jsonc:)`).
struct RendererOptionsConfigurationTests {
  @Test
  func everyRendererOptionMapsToItsRuntimeValue() throws {
    let config = Configuration.parse(
      """
      {
        "font": {
          "family": "Menlo", "size": 12, "line_height": 1.25, "cell_width": 1.1,
          "family_bold": "Menlo Bold Family", "family_italic": "Courier",
          "style": "Regular", "style_bold": "default", "style_italic": false,
          "style_bold_italic": "Bold Italic",
          "features": ["-calt", "ss01"], "variations": { "wght": 450 },
          "synthetic_bold": false, "synthetic_bold_italic": false,
        },
        "theme": "Swiftty Dark",
        "colors": {
          "foreground": "#c0c0c0", "cursor": "red", "selection_background": "#345",
          "palette": { "1": "#101010", "255": "white" },
        },
        "minimum_contrast": 4.5,
        "custom_shader": "~/shaders/crt.metal",
        "cursor_opacity": 0.25,
        "cursor_click_to_move": false,
        "link_url": false,
        "terminal": {
          "scrollback_limit_bytes": 2000000, "scrollback_compression": false,
          "working_directory": "~/src", "rectangle_checksum_report": true,
        },
      }
      """
    )
    #expect(config.diagnostics.isEmpty, "\(config.diagnostics)")

    let font = config.fontDescriptor(scale: 2)
    #expect(font.features == ["-calt", "ss01"])
    #expect(font.variations == ["wght": 450])
    #expect(font.boldFamily == "Menlo Bold Family")
    #expect(font.italicFamily == "Courier")
    #expect(font.boldItalicFamily == nil)
    #expect(font.regularStyle == .named("Regular"))
    #expect(font.boldStyle == .default)
    #expect(font.italicStyle == .disabled)
    #expect(font.boldItalicStyle == .named("Bold Italic"))
    #expect(!font.synthesizeBold && font.synthesizeItalic)
    #expect(!font.synthesizeBoldItalic)
    #expect(abs(font.cellWidthAdjust - 0.1) < 1e-9)
    #expect(abs(font.cellHeightAdjust - 0.25) < 1e-9)

    // Direct colors apply over the theme; unset ones keep the theme's.
    let theme = Configuration.parse(#"{ "theme": "Swiftty Dark" }"#)
      .palette(for: .dark)
    let palette = config.palette(for: .dark)
    #expect(palette.foreground == 0xC0C0C0)
    #expect(palette.cursor == 0xFF0000)
    #expect(palette.selectionBackground == 0x334455)
    #expect(palette.background == theme.background)
    #expect(palette.colors[1] == 0x101010)
    #expect(palette.colors[255] == 0xFFFFFF)
    #expect(palette.colors[2] == theme.colors[2])

    let options = config.renderOptions(scale: 1)
    #expect(options.minimumContrast == 4.5)
    #expect(options.cursorOpacity == 0.25)
    #expect(config.customShader == NSHomeDirectory() + "/shaders/crt.metal")
    #expect(!config.cursorClickToMove)
    #expect(!config.linkURL)

    let session = config.sessionConfiguration()
    #expect(session.scrollbackLimitBytes == 2_000_000)
    #expect(!session.scrollbackCompression)
    #expect(session.rectangleChecksumsEnabled)
    #expect(session.workingDirectory == NSHomeDirectory() + "/src")
  }

  @Test
  func omittedOptionsKeepTheRuntimeDefaults() {
    let config = Configuration.parse("{}")
    let defaults = Configuration()
    #expect(config.fontFeatures == defaults.fontFeatures)
    #expect(config.fontVariations == defaults.fontVariations)
    #expect(config.fontStyleItalic == .default)
    #expect(config.fontSyntheticBold && config.fontSyntheticBoldItalic)
    #expect(config.adjustCellWidth == defaults.adjustCellWidth)
    #expect(config.colors == ColorSet())
    #expect(config.minimumContrast == defaults.minimumContrast)
    #expect(config.customShader == nil)
    #expect(config.cursorOpacity == defaults.cursorOpacity)
    #expect(config.cursorClickToMove == defaults.cursorClickToMove)
    #expect(config.linkURL == defaults.linkURL)
    #expect(config.scrollbackLimit == defaults.scrollbackLimit)
    #expect(config.scrollbackCompression == defaults.scrollbackCompression)
    #expect(config.rectangleChecksumReport == defaults.rectangleChecksumReport)
    #expect(config.workingDirectory == nil)
  }

  @Test(arguments: ["home", "inherit"])
  func workingDirectoryKeywordsAreKept(_ keyword: String) {
    let config = Configuration.parse(
      #"{ "terminal": { "working_directory": "\#(keyword)" } }"#
    )
    #expect(config.workingDirectory == keyword)
  }

  @Test
  func invalidRendererOptionsFallBackToDefaultsWithADiagnostic() {
    let config = Configuration.parse(
      #"{ "font": { "features": ["calt"] }, "minimum_contrast": 30 }"#
    )
    #expect(config.diagnostics.count == 1)
    #expect(config.diagnostics[0].contains("[minimum_contrast]"))
    #expect(config.minimumContrast == Configuration().minimumContrast)
    #expect(config.fontFeatures.isEmpty)
  }

  @Test
  func settingsEditsKeepFileOnlyOptions() throws {
    let text = try ConfigurationEditor.editing(
      ##"{ "colors": { "foreground": "#c0c0c0" }, "link_url": false }"##
    ) { $0.font.size = 16 }
    let config = Configuration.parse(text)
    #expect(config.fontSize == 16)
    #expect(config.colors.foreground == 0xC0C0C0)
    #expect(!config.linkURL)
  }
}
