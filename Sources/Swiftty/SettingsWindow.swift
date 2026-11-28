import AppKit
import Observation
import SwiftUI
import SwifttyConfig
import SwifttyCore

/// swiftty › Settings… (Command-Comma): the common preferences and the
/// configuration's problems (spec.apple.md A01). The configuration file
/// stays authoritative: each change updates its own setting through
/// `ConfigurationEditor` (the JSONC model, `SwifttyConfig`), then the app
/// reloads the file, so the window and
/// the file share one typed model and one precedence. Everything else is
/// edited in the file (Edit Configuration File…). JSONC saves canonical JSON;
/// comments and formatting are replaced.
@MainActor
@Observable
final class SettingsModel {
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
  /// Window › Remote Hosts' ordinary SSH recovery (spec.roaming.md §9.1).
  var connection: ConnectionConfig { configuration.source.connection }
  /// The `theme` value, or nil for the built-in default.
  var theme: String? { configuration.theme?.configurationValue }

  var cursor: SwifttyConfig.Cursor {
    switch (configuration.cursorStyle, configuration.cursorHollow) {
    case (nil, _): .terminal
    case (.block, true): .hollowBlock
    case (.block, false): .block
    case (.bar, _): .bar
    case (.underline, _): .underline
    }
  }

  var blink: SwifttyConfig.Blink {
    SwifttyConfig.Blink(configuration.cursorStyleBlink)
  }

  var problems: [String] { configuration.problems }
  /// The `config.js` that supplies the settings; the controls are then
  /// read-only, since edits to the JSONC file would have no effect.
  var script: URL? { configuration.settingsScript }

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

  /// Changes the file's model and reloads.
  func edit(_ change: (inout SwifttyConfig) -> Void) {
    do {
      try SettingsFile.edit(url, change)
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
      if let script = model.script {
        Section {
          Label(
            "These settings come from \(script.lastPathComponent) (swiftty.configure). Change them there, then choose Reload Configuration.",
            systemImage: "curlybraces"
          )
        }
      }
      Group {
        Section("Shell") {
          Picker(
            "New Sessions",
            selection: Binding(
              get: { model.configuration.preferredShell?.rawValue ?? "" },
              set: { value in
                model.edit {
                  $0.terminal.preferredShell = ShellKind(rawValue: value)
                }
              }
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
              set: { value in model.edit { $0.font.family = value } }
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
              set: { value in model.edit { $0.font.size = Self.rounded(value) }
              }
            ),
            in: Configuration.fontSizeRange,
            step: 1
          ) {
            LabeledContent("Size", value: "\(Self.number(model.fontSize)) pt")
          }
        }
        Section("Appearance") {
          Picker(
            "Theme",
            selection: Binding(
              get: { model.theme ?? "" },
              set: { value in model.edit { $0.theme = nonEmpty(value) } }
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
              set: { value in model.edit { $0.window.tabs = value.rawValue } }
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
              set: { value in model.edit { $0.cursor = value } }
            )
          ) {
            ForEach(SwifttyConfig.Cursor.allCases) { Text($0.title).tag($0) }
          }
          Picker(
            "Blink",
            selection: Binding(
              get: { model.blink },
              set: { value in model.edit { $0.blink = value } }
            )
          ) { ForEach(SwifttyConfig.Blink.allCases) { Text($0.title).tag($0) } }
        }
        Section("Mouse and Selection") {
          Toggle(
            "Copy on Select",
            isOn: Binding(
              get: { model.copyOnSelect },
              set: { value in model.edit { $0.copyOnSelect = value } }
            )
          )
          Toggle(
            "Hide Pointer While Typing",
            isOn: Binding(
              get: { model.mouseHideWhileTyping },
              set: { value in model.edit { $0.mouseHideWhileTyping = value } }
            )
          )
        }
        Section {
          Toggle(
            "Reconnect Automatically",
            isOn: Binding(
              get: { model.connection.autoReconnect },
              set: { value in model.edit { $0.connection.autoReconnect = value }
              }
            )
          )
          Picker(
            "Attempts per Recovery Burst",
            selection: Binding(
              get: { model.connection.attemptsPerBurst },
              set: { value in
                model.edit { $0.connection.attemptsPerBurst = value }
              }
            )
          ) {
            ForEach(Array(ConnectionConfig.attemptRange), id: \.self) {
              Text("\($0)").tag($0)
            }
          }
          .disabled(!model.connection.autoReconnect)
          Toggle(
            "Periodic Connection Health Checks",
            isOn: Binding(
              get: { model.connection.healthChecks },
              set: { value in model.edit { $0.connection.healthChecks = value }
              }
            )
          )
          Picker(
            "Probe Interval",
            selection: Binding(
              get: { model.connection.probeInterval },
              set: { value in model.edit { $0.connection.probeInterval = value }
              }
            )
          ) {
            ForEach(ConnectionConfig.probeIntervals, id: \.self) {
              Text("\($0) seconds").tag($0)
            }
          }
          .disabled(!model.connection.healthChecks)
          Toggle(
            "Keep Connections Alive",
            isOn: Binding(
              get: { model.connection.keepAlive },
              set: { value in model.edit { $0.connection.keepAlive = value } }
            )
          )
          Toggle(
            "Force IPv4",
            isOn: Binding(
              get: { model.connection.forceIPv4 },
              set: { value in model.edit { $0.connection.forceIPv4 = value } }
            )
          )
        } header: {
          Text("Remote Hosts")
        } footer: {
          Text(
            "Ordinary SSH connections in Window › Remote Hosts. A dropped connection opens a new shell; the previous one is not resumed. Changes apply to new connections."
          )
        }
        Section {
          Toggle(
            "Check for Updates Automatically",
            isOn: Binding(
              get: { model.updates.check },
              set: { value in
                model.edit { $0.updates.edit { $0.check = value } }
              }
            )
          )
          Toggle(
            "Download and Prepare Updates Automatically",
            isOn: Binding(
              get: { model.updates.install },
              set: { value in
                model.edit { $0.updates.edit { $0.install = value } }
              }
            )
          )
          .disabled(!model.updates.check)
          Picker(
            "Channel",
            selection: Binding(
              get: { model.updates.channel },
              set: { value in
                model.edit { $0.updates.edit { $0.channel = value } }
              }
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
      }
      .disabled(model.script != nil)
      Section {
        LabeledContent(
          "File",
          value: (model.script ?? model.url).path(percentEncoded: false)
        )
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
    let value = Self.rounded(opacity)
    guard value != Self.rounded(model.backgroundOpacity) else { return }
    model.edit { $0.window.opacity = value }
  }

  /// Slider draft follows the file between edits.
  private func sync() { opacity = model.backgroundOpacity }

  private func nonEmpty(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? nil : trimmed
  }

  /// At most two decimals.
  static func rounded(_ value: Double) -> Double {
    (value * 100).rounded() / 100
  }

  /// `13` rather than `13.0`; at most two decimals.
  static func number(_ value: Double) -> String {
    let rounded = rounded(value)
    return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
  }
}

extension SwifttyConfig.Cursor {
  var title: String {
    switch self {
    case .terminal: "Set by Program"
    case .block: "Block"
    case .bar: "Bar"
    case .underline: "Underline"
    case .hollowBlock: "Hollow Block"
    }
  }
}

extension SwifttyConfig.Blink {
  var title: String {
    switch self {
    case .terminal: "Set by Program"
    case .on: "On"
    case .off: "Off"
    }
  }
}

extension Optional where Wrapped == UpdatesConfig {
  /// Edits the updates section, starting from its defaults when absent.
  fileprivate mutating func edit(_ change: (inout UpdatesConfig) -> Void) {
    var updates = self ?? .default
    change(&updates)
    self = updates
  }
}
