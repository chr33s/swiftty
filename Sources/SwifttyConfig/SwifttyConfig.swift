import Foundation

public struct SwifttyConfig: Codable, Equatable, Sendable {
  public static let schemaURL =
    "https://raw.githubusercontent.com/chr33s/swiftty/main/schema.json"
  public var schema: String?
  public var font: FontConfig
  public var window: WindowConfig
  public var terminal: TerminalConfig
  public var keybindings: [KeybindingConfig]
  public var theme: String?
  public var copyOnSelect: Bool
  public var mouseHideWhileTyping: Bool
  /// Lines per mouse-wheel notch; nil uses the default (3).
  public var mouseScrollMultiplier: Double?
  public var cursorStyle: String?
  public var cursorStyleBlink: Bool?
  /// Cursor opacity, 0...1; nil is opaque.
  public var cursorOpacity: Double?
  /// Option-click (macOS) or tap (iOS) moves the shell cursor; nil is on.
  public var cursorClickToMove: Bool?
  /// Colors over the theme's; nil keeps the theme's.
  public var colors: ColorsConfig?
  /// WCAG contrast ratio text keeps against its background, 1...21; nil
  /// (1) leaves colors as programs set them.
  public var minimumContrast: Double?
  /// Metal post-processing shader source file (absolute or `~/` path).
  public var customShader: String?
  /// Detect and open URLs in terminal text; nil is on.
  public var linkURL: Bool?
  /// GitHub Releases update checks (Developer ID macOS app only).
  /// nil (the default) is left out of the file, so builds that predate the
  /// key can still read a file Settings saved.
  public var updates: UpdatesConfig?
  /// The `swmux` terminal frontend: prefix key, escape delay and pane
  /// retention.
  public var multiplexer: MultiplexerConfig
  /// Ordinary SSH recovery and transport options of the direct (Remote
  /// Hosts) client, docs/specs/roaming.md §9.1.
  public var connection: ConnectionConfig
  /// The durable gateway's roaming listener; nil disables roaming.
  public var roaming: RoamingConfig?
  public static let `default` = Self()
  public init(
    schema: String? = Self.schemaURL,
    font: FontConfig = .default,
    window: WindowConfig = .default,
    terminal: TerminalConfig = .default,
    keybindings: [KeybindingConfig] = [],
    theme: String? = nil,
    copyOnSelect: Bool = false,
    mouseHideWhileTyping: Bool = false,
    mouseScrollMultiplier: Double? = nil,
    cursorStyle: String? = nil,
    cursorStyleBlink: Bool? = nil,
    cursorOpacity: Double? = nil,
    cursorClickToMove: Bool? = nil,
    colors: ColorsConfig? = nil,
    minimumContrast: Double? = nil,
    customShader: String? = nil,
    linkURL: Bool? = nil,
    updates: UpdatesConfig? = nil,
    multiplexer: MultiplexerConfig = .default,
    connection: ConnectionConfig = .default,
    roaming: RoamingConfig? = nil
  ) {
    self.schema = schema
    self.font = font
    self.window = window
    self.terminal = terminal
    self.keybindings = keybindings
    self.theme = theme
    self.copyOnSelect = copyOnSelect
    self.mouseHideWhileTyping = mouseHideWhileTyping
    self.mouseScrollMultiplier = mouseScrollMultiplier
    self.cursorStyle = cursorStyle
    self.cursorStyleBlink = cursorStyleBlink
    self.cursorOpacity = cursorOpacity
    self.cursorClickToMove = cursorClickToMove
    self.colors = colors
    self.minimumContrast = minimumContrast
    self.customShader = customShader
    self.linkURL = linkURL
    self.updates = updates
    self.multiplexer = multiplexer
    self.connection = connection
    self.roaming = roaming
  }
  enum CodingKeys: String, CodingKey, CaseIterable {
    case schema = "$schema"
    case font
    case window
    case terminal
    case keybindings
    case theme
    case copyOnSelect = "copy_on_select"
    case mouseHideWhileTyping = "mouse_hide_while_typing"
    case mouseScrollMultiplier = "mouse_scroll_multiplier"
    case cursorStyle = "cursor_style"
    case cursorStyleBlink = "cursor_style_blink"
    case cursorOpacity = "cursor_opacity"
    case cursorClickToMove = "cursor_click_to_move"
    case colors
    case minimumContrast = "minimum_contrast"
    case customShader = "custom_shader"
    case linkURL = "link_url"
    case updates
    case multiplexer
    case connection
    case roaming
  }
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    schema =
      values.contains(.schema)
      ? try values.decodeIfPresent(String.self, forKey: .schema)
      : Self.schemaURL
    font =
      values.contains(.font)
      ? try values.decode(FontConfig.self, forKey: .font) : .default
    window =
      values.contains(.window)
      ? try values.decode(WindowConfig.self, forKey: .window) : .default
    terminal =
      values.contains(.terminal)
      ? try values.decode(TerminalConfig.self, forKey: .terminal) : .default
    keybindings =
      values.contains(.keybindings)
      ? try values.decode([KeybindingConfig].self, forKey: .keybindings) : []
    theme = try values.decodeIfPresent(String.self, forKey: .theme)
    copyOnSelect =
      values.contains(.copyOnSelect)
      ? try values.decode(Bool.self, forKey: .copyOnSelect) : false
    mouseHideWhileTyping =
      values.contains(.mouseHideWhileTyping)
      ? try values.decode(Bool.self, forKey: .mouseHideWhileTyping) : false
    mouseScrollMultiplier = try values.decodeIfPresent(
      Double.self,
      forKey: .mouseScrollMultiplier
    )
    cursorStyle = try values.decodeIfPresent(String.self, forKey: .cursorStyle)
    cursorStyleBlink = try values.decodeIfPresent(
      Bool.self,
      forKey: .cursorStyleBlink
    )
    cursorOpacity = try values.decodeIfPresent(
      Double.self,
      forKey: .cursorOpacity
    )
    cursorClickToMove = try values.decodeIfPresent(
      Bool.self,
      forKey: .cursorClickToMove
    )
    colors = try values.decodeIfPresent(ColorsConfig.self, forKey: .colors)
    minimumContrast = try values.decodeIfPresent(
      Double.self,
      forKey: .minimumContrast
    )
    customShader = try values.decodeIfPresent(
      String.self,
      forKey: .customShader
    )
    linkURL = try values.decodeIfPresent(Bool.self, forKey: .linkURL)
    updates = try values.decodeIfPresent(UpdatesConfig.self, forKey: .updates)
    multiplexer =
      try values.decodeIfPresent(MultiplexerConfig.self, forKey: .multiplexer)
      ?? .default
    connection =
      try values.decodeIfPresent(ConnectionConfig.self, forKey: .connection)
      ?? .default
    roaming = try values.decodeIfPresent(RoamingConfig.self, forKey: .roaming)
  }
}

/// How the direct client's ordinary SSH connections survive network
/// trouble (docs/specs/roaming.md §9.1).
public struct ConnectionConfig: Codable, Equatable, Hashable, Sendable {
  public static let attemptRange = 1 ... 10
  public static let probeIntervalRange = 15 ... 300
  /// Interval choices offered in Settings (Pickers work on every platform,
  /// including tvOS, which has no Stepper).
  public static let probeIntervals = [15, 30, 60, 120, 300]

  /// Open a new shell automatically after an ordinary SSH connection drops.
  public var autoReconnect: Bool
  /// Attempts in each recovery burst before slowing to the cooldown.
  public var attemptsPerBurst: Int
  /// TCP keepalive on every SSH connection.
  public var keepAlive: Bool
  /// Periodic connection health checks while a shell is shown.
  public var healthChecks: Bool
  /// Seconds between health checks.
  public var probeInterval: Int
  /// Connect over IPv4 only.
  public var forceIPv4: Bool
  public static let `default` = Self()

  public init(
    autoReconnect: Bool = true,
    attemptsPerBurst: Int = 3,
    keepAlive: Bool = true,
    healthChecks: Bool = true,
    probeInterval: Int = 30,
    forceIPv4: Bool = false
  ) {
    self.autoReconnect = autoReconnect
    self.attemptsPerBurst = attemptsPerBurst
    self.keepAlive = keepAlive
    self.healthChecks = healthChecks
    self.probeInterval = probeInterval
    self.forceIPv4 = forceIPv4
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case autoReconnect = "auto_reconnect"
    case attemptsPerBurst = "attempts_per_burst"
    case keepAlive = "keep_alive"
    case healthChecks = "health_checks"
    case probeInterval = "probe_interval"
    case forceIPv4 = "force_ipv4"
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let d = Self.default
    autoReconnect =
      try values.decodeIfPresent(Bool.self, forKey: .autoReconnect)
      ?? d.autoReconnect
    attemptsPerBurst =
      try values.decodeIfPresent(Int.self, forKey: .attemptsPerBurst)
      ?? d.attemptsPerBurst
    keepAlive =
      try values.decodeIfPresent(Bool.self, forKey: .keepAlive) ?? d.keepAlive
    healthChecks =
      try values.decodeIfPresent(Bool.self, forKey: .healthChecks)
      ?? d.healthChecks
    probeInterval =
      try values.decodeIfPresent(Int.self, forKey: .probeInterval)
      ?? d.probeInterval
    forceIPv4 =
      try values.decodeIfPresent(Bool.self, forKey: .forceIPv4) ?? d.forceIPv4
  }
}

extension SwifttyConfig {
  /// `cursor_style` as the Settings pickers offer it.
  public enum Cursor: String, CaseIterable, Identifiable, Sendable {
    /// nil: the program's choice.
    case terminal, block, bar, underline, hollowBlock
    public var id: Self { self }

    public init(cursorStyle: String?) {
      switch cursorStyle {
      case "block": self = .block
      case "bar": self = .bar
      case "underline": self = .underline
      case "block_hollow": self = .hollowBlock
      default: self = .terminal
      }
    }

    public var cursorStyle: String? {
      switch self {
      case .terminal: nil
      case .block: "block"
      case .bar: "bar"
      case .underline: "underline"
      case .hollowBlock: "block_hollow"
      }
    }

    /// The Settings picker's English title; each app localizes it.
    public var title: String {
      switch self {
      case .terminal: "Set by Program"
      case .block: "Block"
      case .bar: "Bar"
      case .underline: "Underline"
      case .hollowBlock: "Hollow Block"
      }
    }
  }

  /// `cursor_style_blink` as the Settings pickers offer it.
  public enum Blink: String, CaseIterable, Identifiable, Sendable {
    /// nil: the program's choice.
    case terminal, on, off
    public var id: Self { self }

    public init(_ value: Bool?) {
      self =
        switch value {
        case nil: .terminal
        case true?: .on
        case false?: .off
        }
    }

    public var value: Bool? {
      switch self {
      case .terminal: nil
      case .on: true
      case .off: false
      }
    }

    /// The Settings picker's English title; each app localizes it.
    public var title: String {
      switch self {
      case .terminal: "Set by Program"
      case .on: "On"
      case .off: "Off"
      }
    }
  }

  public var cursor: Cursor {
    get { Cursor(cursorStyle: cursorStyle) }
    set { cursorStyle = newValue.cursorStyle }
  }

  public var blink: Blink {
    get { Blink(cursorStyleBlink) }
    set { cursorStyleBlink = newValue.value }
  }
}

/// The `swmux` terminal frontend. The keys after the prefix come from the
/// workspace action table (`WorkspaceAction.prefixKey`).
public struct MultiplexerConfig: Codable, Equatable, Sendable {
  /// The prefix key, `C-<letter>`.
  public var prefix: String
  /// How long a lone ESC waits for the rest of a sequence (0...1000 ms).
  public var escapeDelayMilliseconds: Int
  /// Keep a pane's final screen after its process exits.
  public var remainOnExit: Bool
  /// History rows a guest host (VS Code, Zed) gets per catch-up or
  /// reattach (docs/specs/swiftmux.md §14.4), 0...100,000.
  public var guestScrollbackRows: Int
  /// Hours before `swmux open` workspaces nothing is attached to end
  /// (§14.3), 1...8760; nil never ends them.
  public var guestDetachedTTLHours: Int?
  public static let guestDetachedTTLRange = 1 ... 8760
  public static let defaultEscapeDelayMilliseconds = 30
  public static let defaultGuestScrollbackRows = 1000
  public static let guestScrollbackRange = 0 ... 100_000
  public static let `default` = Self()
  public init(
    prefix: String = "C-b",
    escapeDelayMilliseconds: Int = Self.defaultEscapeDelayMilliseconds,
    remainOnExit: Bool = false,
    guestScrollbackRows: Int = Self.defaultGuestScrollbackRows,
    guestDetachedTTLHours: Int? = nil
  ) {
    self.guestDetachedTTLHours = guestDetachedTTLHours
    self.prefix = prefix
    self.escapeDelayMilliseconds = escapeDelayMilliseconds
    self.remainOnExit = remainOnExit
    self.guestScrollbackRows = guestScrollbackRows
  }
  enum CodingKeys: String, CodingKey, CaseIterable {
    case prefix
    case escapeDelayMilliseconds = "escape_delay_ms"
    case remainOnExit = "remain_on_exit"
    case guestScrollbackRows = "guest_scrollback_rows"
    case guestDetachedTTLHours = "guest_detached_ttl_hours"
  }
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    prefix = try values.decodeIfPresent(String.self, forKey: .prefix) ?? "C-b"
    escapeDelayMilliseconds =
      try values.decodeIfPresent(Int.self, forKey: .escapeDelayMilliseconds)
      ?? Self.defaultEscapeDelayMilliseconds
    remainOnExit =
      try values.decodeIfPresent(Bool.self, forKey: .remainOnExit) ?? false
    guestScrollbackRows =
      try values.decodeIfPresent(Int.self, forKey: .guestScrollbackRows)
      ?? Self.defaultGuestScrollbackRows
    guestDetachedTTLHours = try values.decodeIfPresent(
      Int.self,
      forKey: .guestDetachedTTLHours
    )
  }

  /// The control byte for `prefix` (`C-b` is 0x02); nil when it is not
  /// `C-<letter>`.
  public var prefixByte: UInt8? {
    let lower = prefix.lowercased()
    guard lower.hasPrefix("c-"), lower.count == 3,
      let ch = lower.last?.asciiValue,
      (UInt8(ascii: "a") ... UInt8(ascii: "z")).contains(ch)
    else { return nil }
    return ch - 0x60
  }
}

/// Opt-in automatic updates. Both switches default to off: with them off
/// the app makes no update requests except an explicit Check for Updates.
public struct UpdatesConfig: Codable, Equatable, Sendable {
  public enum Channel: String, Codable, CaseIterable, Sendable {
    /// Published releases only.
    case stable
    /// Prereleases too.
    case preview
  }
  /// Check GitHub Releases in the background, about once a day.
  public var check: Bool
  /// Download, verify and stage found updates without asking; installing
  /// still waits for a relaunch and never ends sessions.
  public var install: Bool
  public var channel: Channel
  public static let `default` = Self()
  public init(
    check: Bool = false,
    install: Bool = false,
    channel: Channel = .stable
  ) {
    self.check = check
    self.install = install
    self.channel = channel
  }
  enum CodingKeys: String, CodingKey, CaseIterable {
    case check, install, channel
  }
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    check = try values.decodeIfPresent(Bool.self, forKey: .check) ?? false
    install = try values.decodeIfPresent(Bool.self, forKey: .install) ?? false
    channel =
      try values.decodeIfPresent(Channel.self, forKey: .channel) ?? .stable
  }
}

public struct FontConfig: Codable, Equatable, Sendable {
  public var family: String
  public var size: Double
  public var lineHeight: Double
  /// Cell width as a multiple of the font's advance; nil is 1.
  public var cellWidth: Double? = nil
  /// Families for the bold, italic and bold-italic faces; nil derives them
  /// from `family`.
  public var familyBold: String? = nil
  public var familyItalic: String? = nil
  public var familyBoldItalic: String? = nil
  /// Faces by style name; nil is the family's default face.
  public var style: FontFaceConfig? = nil
  public var styleBold: FontFaceConfig? = nil
  public var styleItalic: FontFaceConfig? = nil
  public var styleBoldItalic: FontFaceConfig? = nil
  /// OpenType feature settings (`FontFeature`), e.g. `-calt`, `ss01`.
  public var features: [String]? = nil
  /// Variable-font axes by four-character tag, e.g. `{"wght": 500}`.
  public var variations: [String: Double]? = nil
  /// Synthesize a missing bold, italic or bold-italic face; nil is on.
  public var syntheticBold: Bool? = nil
  public var syntheticItalic: Bool? = nil
  public var syntheticBoldItalic: Bool? = nil
  public static let `default` = Self()
  public init(
    family: String = "Menlo",
    size: Double = 13,
    lineHeight: Double = 1.2
  ) {
    self.family = family
    self.size = size
    self.lineHeight = lineHeight
  }
  enum CodingKeys: String, CodingKey, CaseIterable {
    case family
    case size
    case lineHeight = "line_height"
    case cellWidth = "cell_width"
    case familyBold = "family_bold"
    case familyItalic = "family_italic"
    case familyBoldItalic = "family_bold_italic"
    case style
    case styleBold = "style_bold"
    case styleItalic = "style_italic"
    case styleBoldItalic = "style_bold_italic"
    case features
    case variations
    case syntheticBold = "synthetic_bold"
    case syntheticItalic = "synthetic_italic"
    case syntheticBoldItalic = "synthetic_bold_italic"
  }
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    family =
      values.contains(.family)
      ? try values.decode(String.self, forKey: .family) : "Menlo"
    size =
      values.contains(.size)
      ? try values.decode(Double.self, forKey: .size) : 13
    lineHeight =
      values.contains(.lineHeight)
      ? try values.decode(Double.self, forKey: .lineHeight) : 1.2
    cellWidth = try values.decodeIfPresent(Double.self, forKey: .cellWidth)
    familyBold = try values.decodeIfPresent(String.self, forKey: .familyBold)
    familyItalic = try values.decodeIfPresent(
      String.self,
      forKey: .familyItalic
    )
    familyBoldItalic = try values.decodeIfPresent(
      String.self,
      forKey: .familyBoldItalic
    )
    style = try values.decodeIfPresent(FontFaceConfig.self, forKey: .style)
    styleBold = try values.decodeIfPresent(
      FontFaceConfig.self,
      forKey: .styleBold
    )
    styleItalic = try values.decodeIfPresent(
      FontFaceConfig.self,
      forKey: .styleItalic
    )
    styleBoldItalic = try values.decodeIfPresent(
      FontFaceConfig.self,
      forKey: .styleBoldItalic
    )
    features = try values.decodeIfPresent([String].self, forKey: .features)
    variations = try values.decodeIfPresent(
      [String: Double].self,
      forKey: .variations
    )
    syntheticBold = try values.decodeIfPresent(
      Bool.self,
      forKey: .syntheticBold
    )
    syntheticItalic = try values.decodeIfPresent(
      Bool.self,
      forKey: .syntheticItalic
    )
    syntheticBoldItalic = try values.decodeIfPresent(
      Bool.self,
      forKey: .syntheticBoldItalic
    )
  }
}

public struct WindowConfig: Codable, Equatable, Sendable {
  public var opacity: Double
  public var blur: Bool
  public var padding: Double
  public var width: Double?
  public var height: Double?
  /// Where workspace tabs show: `top` (the toolbar, the default) or
  /// `left` (a sidebar). nil is `top`.
  public var tabs: String?
  public static let `default` = Self()
  public init(
    opacity: Double = 0.95,
    blur: Bool = true,
    padding: Double = 8,
    width: Double? = nil,
    height: Double? = nil,
    tabs: String? = nil
  ) {
    self.opacity = opacity
    self.blur = blur
    self.padding = padding
    self.width = width
    self.height = height
    self.tabs = tabs
  }
  enum CodingKeys: String, CodingKey, CaseIterable {
    case opacity
    case blur
    case padding
    case width
    case height
    case tabs
  }
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    opacity =
      values.contains(.opacity)
      ? try values.decode(Double.self, forKey: .opacity) : 0.95
    blur =
      values.contains(.blur)
      ? try values.decode(Bool.self, forKey: .blur) : true
    width = try values.decodeIfPresent(Double.self, forKey: .width)
    height = try values.decodeIfPresent(Double.self, forKey: .height)
    tabs = try values.decodeIfPresent(String.self, forKey: .tabs)
    padding =
      values.contains(.padding)
      ? try values.decode(Double.self, forKey: .padding) : 8
  }
}

public struct TerminalConfig: Codable, Equatable, Sendable {
  public var shell: String?
  public var preferredShell: ShellKind? = nil
  public var shellProfiles: [String: ShellLaunchProfile] = [:]
  public var scrollbackLimit: Int
  /// Kitty graphics bytes per screen; nil uses the platform default
  /// (320 MB on macOS, 128 MB on iOS and iPadOS); 0 disables images.
  public var imageStorageLimit: Int? = nil
  /// Roaming images on cellular and other expensive paths: `full`,
  /// `reduced` or `off`; nil uses `reduced`.
  public var imagesOnCellular: String? = nil
  /// History byte budget per screen; nil uses 10 MB; 0 disables history.
  public var scrollbackLimitBytes: Int? = nil
  /// Compress idle history where supported; nil is on.
  public var scrollbackCompression: Bool? = nil
  /// New sessions' directory: an absolute or `~/` path, `home` or
  /// `inherit` (the launching process's); nil is home for the app.
  public var workingDirectory: String? = nil
  /// Answer DECRQCRA rectangle checksum requests; nil is off (a program
  /// could otherwise read the screen back one cell at a time).
  public var rectangleChecksumReport: Bool? = nil
  public static let `default` = Self()
  public init(shell: String? = nil, scrollbackLimit: Int = 10_000) {
    self.shell = shell
    self.scrollbackLimit = scrollbackLimit
  }
  enum CodingKeys: String, CodingKey, CaseIterable {
    case shell
    case scrollbackLimit = "scrollback_limit"
    case preferredShell = "preferred_shell"
    case shellProfiles = "shell_profiles"
    case imageStorageLimit = "image_storage_limit"
    case imagesOnCellular = "images_on_cellular"
    case scrollbackLimitBytes = "scrollback_limit_bytes"
    case scrollbackCompression = "scrollback_compression"
    case workingDirectory = "working_directory"
    case rectangleChecksumReport = "rectangle_checksum_report"
  }
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    shell = try values.decodeIfPresent(String.self, forKey: .shell)
    preferredShell = try values.decodeIfPresent(
      ShellKind.self,
      forKey: .preferredShell
    )
    shellProfiles =
      try values.decodeIfPresent(
        [String: ShellLaunchProfile].self,
        forKey: .shellProfiles
      ) ?? [:]
    scrollbackLimit =
      values.contains(.scrollbackLimit)
      ? try values.decode(Int.self, forKey: .scrollbackLimit) : 10_000
    imageStorageLimit = try values.decodeIfPresent(
      Int.self,
      forKey: .imageStorageLimit
    )
    imagesOnCellular = try values.decodeIfPresent(
      String.self,
      forKey: .imagesOnCellular
    )
    scrollbackLimitBytes = try values.decodeIfPresent(
      Int.self,
      forKey: .scrollbackLimitBytes
    )
    scrollbackCompression = try values.decodeIfPresent(
      Bool.self,
      forKey: .scrollbackCompression
    )
    workingDirectory = try values.decodeIfPresent(
      String.self,
      forKey: .workingDirectory
    )
    rectangleChecksumReport = try values.decodeIfPresent(
      Bool.self,
      forKey: .rectangleChecksumReport
    )
  }
}

public struct KeybindingConfig: Codable, Equatable, Sendable {
  public var trigger: String
  public var action: String
  public init(trigger: String, action: String) {
    self.trigger = trigger
    self.action = action
  }
  enum CodingKeys: String, CodingKey, CaseIterable { case trigger, action }
}
