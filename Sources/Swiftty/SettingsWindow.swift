import AppKit
import Observation
import SwiftUI
import SwifttyConfig
import SwifttyCore

/// swiftty › Settings… (Command-Comma): the common preferences and the
/// configuration's problems (spec.apple.md A01). The configuration file
/// stays authoritative: each change updates its own setting through
/// `ConfigurationEditor`, then the app reloads the file, so the window and
/// the file share one typed model and one precedence. Everything else is
/// edited in the file (Edit Configuration File…). JSONC saves canonical JSON;
/// comments and formatting are replaced.
@MainActor
@Observable
final class SettingsModel {
  enum Cursor: String, CaseIterable, Identifiable {
    case terminal, block, bar, underline, hollowBlock
    var id: Self { self }

    var title: String {
      switch self {
      case .terminal: "Set by Program"
      case .block: "Block"
      case .bar: "Bar"
      case .underline: "Underline"
      case .hollowBlock: "Hollow Block"
      }
    }

    var value: String? {
      switch self {
      case .terminal: nil
      case .block: "block"
      case .bar: "bar"
      case .underline: "underline"
      case .hollowBlock: "block_hollow"
      }
    }
  }

  enum Blink: String, CaseIterable, Identifiable {
    case terminal, on, off
    var id: Self { self }

    var title: String {
      switch self {
      case .terminal: "Set by Program"
      case .on: "On"
      case .off: "Off"
      }
    }

    var value: String? {
      switch self {
      case .terminal: nil
      case .on: "true"
      case .off: "false"
      }
    }
  }

  let url: URL
  /// As loaded from the file, without display accommodations.
  private(set) var configuration: Configuration
  private(set) var themes: [String]
  private(set) var fontFamilies: [String]
  /// Why the last change was not saved.
  private(set) var error: String?
  @ObservationIgnored
  private let reload: @MainActor () -> Configuration

  /// `reload` re-reads the file, applies it to the app and returns it.
  init(
    url: URL,
    configuration: Configuration,
    reload: @escaping @MainActor () -> Configuration
  ) {
    self.url = url
    self.configuration = configuration
    self.reload = reload
    themes = Themes.available(in: configuration.themeDirectories)
    fontFamilies = Self.availableMonospaceFontFamilies()
  }

  var fontFamily: String { configuration.fontFamily }
  var fontSize: Double { configuration.fontSize }
  var backgroundOpacity: Double { configuration.backgroundOpacity }
  var copyOnSelect: Bool { configuration.copyOnSelect }
  var mouseHideWhileTyping: Bool { configuration.mouseHideWhileTyping }
  var updates: UpdatesConfig { configuration.updates }
  /// The `theme` value, or nil for the built-in default.
  var theme: String? { configuration.theme?.configurationValue }

  var cursor: Cursor {
    switch (configuration.cursorStyle, configuration.cursorHollow) {
    case (nil, _): .terminal
    case (.block, true): .hollowBlock
    case (.block, false): .block
    case (.bar, _): .bar
    case (.underline, _): .underline
    }
  }

  var blink: Blink {
    switch configuration.cursorStyleBlink {
    case nil: .terminal
    case true?: .on
    case false?: .off
    }
  }

  var problems: [String] { configuration.problems }

  /// The file was reloaded elsewhere (Reload Configuration, another edit).
  func refresh(_ configuration: Configuration) {
    self.configuration = configuration
    themes = Themes.available(in: configuration.themeDirectories)
    fontFamilies = Self.availableMonospaceFontFamilies()
  }

  /// Installed fixed-pitch font families suitable for terminal rendering.
  static func availableMonospaceFontFamilies() -> [String] {
    let manager = NSFontManager.shared
    return manager.availableFontFamilies
      .filter { family in
        guard !family.hasPrefix("."),
          let members = manager.availableMembers(ofFontFamily: family)
        else { return false }
        return members.contains { member in
          guard member.count > 3,
            let traits = (member[3] as? NSNumber)?.uintValue
          else { return false }
          return NSFontTraitMask(rawValue: traits).contains(.fixedPitchFontMask)
        }
      }
      .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  /// Writes `key` (nil restores its default) and reloads.
  func set(_ key: String, _ value: String?) {
    do {
      try ConfigurationEditor.apply([(key, value)], to: url)
      error = nil
    } catch {
      self.error = "\(error)"
      return
    }
    configuration = reload()
  }

}

// MARK: - Window

@MainActor
final class SettingsWindowController: NSWindowController {
  let model: SettingsModel

  init(model: SettingsModel, editFile: @escaping @MainActor () -> Void) {
    self.model = model
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 560),
      styleMask: [.titled, .closable, .resizable],
      backing: .buffered,
      defer: true
    )
    window.title = "Settings"
    window.isReleasedWhenClosed = false
    window.contentViewController = NSHostingController(
      rootView: SettingsView(model: model, editFile: editFile)
    )
    let minimumSize = NSSize(width: 480, height: 560)
    window.contentMinSize = minimumSize
    window.setFrameAutosaveName("Settings")
    super.init(window: window)
    if !window.setFrameUsingName("Settings") {
      window.setContentSize(minimumSize)
      window.center()
    } else {
      let current = window.contentRect(forFrameRect: window.frame).size
      if current.width < minimumSize.width
        || current.height < minimumSize.height
      {
        window.setContentSize(
          NSSize(
            width: max(current.width, minimumSize.width),
            height: max(current.height, minimumSize.height)
          )
        )
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func present() {
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
  }
}

struct SettingsView: View {
  @Bindable
  var model: SettingsModel
  let editFile: @MainActor () -> Void
  @State
  private var opacity = 1.0
  @State
  private var draggingOpacity = false

  var body: some View {
    Form {
      Section("Shell") {
        Picker(
          "New Sessions",
          selection: Binding(
            get: { model.configuration.preferredShell?.rawValue ?? "" },
            set: { model.set("shell-profile", $0.isEmpty ? nil : $0) }
          )
        ) {
          Text("Configuration Default").tag("")
          Text("System Login Shell").tag("system")
          Text("Bash").tag("bash")
          Text("Zsh").tag("zsh")
          Text("swsh").tag("swsh")
          if model.configuration.shellProfiles["custom"] != nil
            || model.configuration.command != nil
          {
            Text("Custom").tag("custom")
          }
        }
        Text(
          "Applies to new sessions. Edit the configuration file to set each shell’s arguments, environment, and directory."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      Section("Font") {
        Picker(
          "Family",
          selection: Binding(
            get: { model.fontFamily },
            set: { model.set("font-family", $0) }
          )
        ) {
          if !model.fontFamilies.contains(model.fontFamily) {
            Text(model.fontFamily).tag(model.fontFamily)
          }
          ForEach(model.fontFamilies, id: \.self) { Text($0).tag($0) }
        }
        Stepper(
          value: Binding(
            get: { model.fontSize },
            set: { model.set("font-size", Self.number($0)) }
          ),
          in: Configuration.fontSizeRange,
          step: 1
        ) { LabeledContent("Size", value: "\(Self.number(model.fontSize)) pt") }
      }
      Section("Appearance") {
        Picker(
          "Theme",
          selection: Binding(
            get: { model.theme ?? "" },
            set: { model.set("theme", nonEmpty($0)) }
          )
        ) {
          Text("Default").tag("")
          if let theme = model.theme, !model.themes.contains(theme) {
            Text(theme).tag(theme)
          }
          ForEach(model.themes, id: \.self) { Text($0).tag($0) }
        }
        Picker(
          "Tabs",
          selection: Binding(
            get: { model.configuration.tabPosition },
            set: { model.set("tab-position", $0.rawValue) }
          )
        ) {
          Text("Top").tag(TabPosition.top)
          Text("Left").tag(TabPosition.left)
        }
        LabeledContent("Background Opacity") {
          Slider(value: $opacity, in: 0.1 ... 1) { editing in
            draggingOpacity = editing
            if !editing { commitOpacity() }
          }
          // Arrow keys and VoiceOver adjust without an editing phase.
          .onChange(of: opacity) { if !draggingOpacity { commitOpacity() } }
          .accessibilityValue("\(Int((opacity * 100).rounded())) percent")
        }
      }
      Section("Cursor") {
        Picker(
          "Style",
          selection: Binding(
            get: { model.cursor },
            set: { model.set("cursor-style", $0.value) }
          )
        ) { ForEach(SettingsModel.Cursor.allCases) { Text($0.title).tag($0) } }
        Picker(
          "Blink",
          selection: Binding(
            get: { model.blink },
            set: { model.set("cursor-style-blink", $0.value) }
          )
        ) { ForEach(SettingsModel.Blink.allCases) { Text($0.title).tag($0) } }
      }
      Section("Mouse and Selection") {
        Toggle(
          "Copy on Select",
          isOn: Binding(
            get: { model.copyOnSelect },
            set: { model.set("copy-on-select", $0 ? "true" : "false") }
          )
        )
        Toggle(
          "Hide Pointer While Typing",
          isOn: Binding(
            get: { model.mouseHideWhileTyping },
            set: { model.set("mouse-hide-while-typing", $0 ? "true" : "false") }
          )
        )
      }
      Section {
        Toggle(
          "Check for Updates Automatically",
          isOn: Binding(
            get: { model.updates.check },
            set: { model.set("update-check", $0 ? "true" : "false") }
          )
        )
        Toggle(
          "Download and Prepare Updates Automatically",
          isOn: Binding(
            get: { model.updates.install },
            set: { model.set("update-install", $0 ? "true" : "false") }
          )
        )
        .disabled(!model.updates.check)
        Picker(
          "Channel",
          selection: Binding(
            get: { model.updates.channel },
            set: { model.set("update-channel", $0.rawValue) }
          )
        ) {
          Text("Releases").tag(UpdatesConfig.Channel.stable)
          Text("Releases and Previews").tag(UpdatesConfig.Channel.preview)
        }
      } header: {
        Text("Updates")
      } footer: {
        Text(
          "Updates come from GitHub Releases and must be signed by the same developer. Nothing is checked unless you turn this on or choose Check for Updates… in the swiftty menu. Updates install only when you relaunch."
        )
      }
      Section {
        LabeledContent("File", value: model.url.path(percentEncoded: false))
          .textSelection(.enabled)
        if let error = model.error {
          Label(error, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.red)
        }
        if model.problems.isEmpty {
          Text("No configuration problems.").foregroundStyle(.secondary)
        } else {
          ForEach(Array(model.problems.prefix(20).enumerated()), id: \.offset) {
            Label($0.element, systemImage: "exclamationmark.circle")
          }
        }
        Button("Edit Configuration File…") { editFile() }
      } header: {
        Text("Configuration")
      } footer: {
        Text(
          "Key bindings and other options are set in the JSONC configuration file. Settings saves replace comments and formatting with canonical JSON."
        )
      }
    }
    .formStyle(.grouped)
    .frame(minWidth: 480, idealWidth: 480, minHeight: 560, idealHeight: 560)
    .onAppear(perform: sync).onChange(of: model.configuration) { sync() }
  }

  private func commitOpacity() {
    let value = Self.number(opacity)
    guard value != Self.number(model.backgroundOpacity) else { return }
    model.set("background-opacity", value)
  }

  /// Slider draft follows the file between edits.
  private func sync() { opacity = model.backgroundOpacity }

  private func nonEmpty(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? nil : trimmed
  }

  /// `13` rather than `13.0`; at most two decimals.
  static func number(_ value: Double) -> String {
    let rounded = (value * 100).rounded() / 100
    return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
  }
}
