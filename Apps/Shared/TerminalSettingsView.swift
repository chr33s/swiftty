import Foundation
import SwifttyConfig
import SwifttyCore

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Choices the Terminal settings offer.
enum TerminalSettingsOptions {
  static let opacityRange: ClosedRange<Double> = 0.1 ... 1.0
  /// Size choices for platforms without `Stepper` (tvOS).
  static let pickerFontSizes: [Double] = [
    10, 11, 12, 13, 14, 15, 16, 18, 20, 24, 28, 32,
  ]
  /// Opacity choices for platforms without `Slider` (tvOS).
  static let pickerOpacities: [Double] = [
    0.5, 0.7, 0.8, 0.9, 0.95, 1.0,
  ]

  /// Installed fixed-pitch font families suitable for terminal rendering.
  static func availableMonospaceFontFamilies() -> [String] {
    #if canImport(AppKit)
    let manager = NSFontManager.shared
    return manager.availableFontFamilies
      .filter { family in
        guard !family.hasPrefix("."),
          let members = manager.availableMembers(ofFontFamily: family)
        else { return false }
        return members.contains { member in
          guard member.count > 3, let traits = (member[3] as? NSNumber)?.uintValue
          else { return false }
          return NSFontTraitMask(rawValue: traits).contains(.fixedPitchFontMask)
        }
      }
      .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    #elseif canImport(UIKit)
    return UIFont.familyNames
      .filter { family in
        guard !family.hasPrefix(".") else { return false }
        return UIFont.fontNames(forFamilyName: family).contains { name in
          UIFont(name: name, size: 12)?
            .fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true
        }
      }
      .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    #else
    return [FontConfig.default.family]
    #endif
  }

  /// Built-in and any discovered theme names.
  static func availableThemes() -> [String] {
    Themes.available(in: Configuration().themeDirectories)
  }
}

extension SwifttyConfig {
  /// The settings Settings › Terminal shows. Reset to Defaults restores
  /// only these; the Connection section and everything the screen does not
  /// show keep their values.
  struct TerminalDisplay: Equatable {
    var fontFamily: String
    var fontSize: Double
    var theme: String?
    var opacity: Double
    var cursor: Cursor
    var blink: Blink
    var copyOnSelect: Bool
  }

  var terminalDisplay: TerminalDisplay {
    get {
      TerminalDisplay(
        fontFamily: font.family,
        fontSize: font.size,
        theme: theme,
        opacity: window.opacity,
        cursor: cursor,
        blink: blink,
        copyOnSelect: copyOnSelect
      )
    }
    set {
      font.family = newValue.fontFamily
      font.size = newValue.fontSize
      theme = newValue.theme
      window.opacity = newValue.opacity
      cursor = newValue.cursor
      blink = newValue.blink
      copyOnSelect = newValue.copyOnSelect
    }
  }
}

#if canImport(SwiftUI)
import SwiftUI

/// Settings → Terminal: font, theme, opacity, cursor, and selection options.
struct TerminalSettingsView: View {
  @Bindable
  var model: RoamingAppModel
  @State
  private var fontFamilies: [String] = []
  @State
  private var themes: [String] = []

  var body: some View {
    Form {
      Section(.localized("Font")) {
        Picker(
          .localized("Family"),
          selection: $model.config.font.family
        ) {
          if !fontFamilies.contains(model.config.font.family) {
            Text(verbatim: model.config.font.family)
              .tag(model.config.font.family)
          }
          ForEach(fontFamilies, id: \.self) { family in
            Text(verbatim: family).tag(family)
          }
        }
        .accessibilityIdentifier("terminal.fontFamily")
        #if !os(tvOS)
        Stepper(
          value: $model.config.font.size,
          in: Configuration.fontSizeRange,
          step: 1
        ) {
          LabeledContent(
            .localized("Size"),
            value: "\(Self.number(model.config.font.size)) pt"
          )
        }
        .accessibilityIdentifier("terminal.fontSize")
        #else
        Picker(
          .localized("Size"),
          selection: $model.config.font.size
        ) {
          if !TerminalSettingsOptions.pickerFontSizes.contains(
            model.config.font.size
          ) {
            Text(
              verbatim: "\(Self.number(model.config.font.size)) pt"
            )
            .tag(model.config.font.size)
          }
          ForEach(TerminalSettingsOptions.pickerFontSizes, id: \.self) { size in
            Text(verbatim: "\(Self.number(size)) pt").tag(size)
          }
        }
        .accessibilityIdentifier("terminal.fontSize")
        #endif
      }
      .listRowBackground(Color.clear)

      Section(.localized("Appearance")) {
        Picker(
          .localized("Theme"),
          selection: Binding(
            get: { model.config.theme ?? "" },
            set: { model.config.theme = $0.isEmpty ? nil : $0 }
          )
        ) {
          Text("Default", bundle: #bundle).tag("")
          if let theme = model.config.theme, !themes.contains(theme) {
            Text(verbatim: theme).tag(theme)
          }
          ForEach(themes, id: \.self) { theme in
            Text(verbatim: theme).tag(theme)
          }
        }
        .accessibilityIdentifier("terminal.theme")
        #if !os(tvOS)
        LabeledContent(.localized("Background Opacity")) {
          Slider(
            value: $model.config.window.opacity,
            in: TerminalSettingsOptions.opacityRange
          )
          .accessibilityValue(
            "\(Int((model.config.window.opacity * 100).rounded())) percent"
          )
        }
        .accessibilityIdentifier("terminal.opacity")
        #else
        Picker(
          .localized("Background Opacity"),
          selection: $model.config.window.opacity
        ) {
          if !TerminalSettingsOptions.pickerOpacities.contains(
            model.config.window.opacity
          ) {
            Text(
              verbatim:
                "\(Int((model.config.window.opacity * 100).rounded()))%"
            )
            .tag(model.config.window.opacity)
          }
          ForEach(TerminalSettingsOptions.pickerOpacities, id: \.self) { value in
            Text(verbatim: "\(Int((value * 100).rounded()))%").tag(value)
          }
        }
        .accessibilityIdentifier("terminal.opacity")
        #endif
      }
      .listRowBackground(Color.clear)

      Section(.localized("Cursor")) {
        Picker(
          .localized("Style"),
          selection: $model.config.cursor
        ) {
          ForEach(SwifttyConfig.Cursor.allCases) { cursor in
            Text(.localized(String.LocalizationValue(cursor.title))).tag(cursor)
          }
        }
        .accessibilityIdentifier("terminal.cursorStyle")
        Picker(
          .localized("Blink"),
          selection: $model.config.blink
        ) {
          ForEach(SwifttyConfig.Blink.allCases) { blink in
            Text(.localized(String.LocalizationValue(blink.title))).tag(blink)
          }
        }
        .accessibilityIdentifier("terminal.cursorBlink")
      }
      .listRowBackground(Color.clear)

      Section(.localized("Selection")) {
        Toggle(
          .localized("Copy on Select"),
          isOn: $model.config.copyOnSelect
        )
        .accessibilityIdentifier("terminal.copyOnSelect")
      }
      .listRowBackground(Color.clear)

      Section {
        Button(.localized("Reset to Defaults"), role: .destructive) {
          model.config.terminalDisplay = SwifttyConfig.default.terminalDisplay
        }
        .disabled(
          model.config.terminalDisplay == SwifttyConfig.default.terminalDisplay
        )
        .accessibilityIdentifier("terminal.reset")
      }
      .listRowBackground(Color.clear)
    }
    .glassListBackground()
    .navigationTitle(.localized("Terminal"))
    .onAppear {
      if fontFamilies.isEmpty {
        fontFamilies = TerminalSettingsOptions.availableMonospaceFontFamilies()
      }
      if themes.isEmpty {
        themes = TerminalSettingsOptions.availableThemes()
      }
    }
  }

  private static func number(_ value: Double) -> String {
    let rounded = (value * 100).rounded() / 100
    return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
  }
}
#endif
