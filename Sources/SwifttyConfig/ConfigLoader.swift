import Foundation

public struct ConfigError: LocalizedError, Equatable, Sendable {
  public let url: URL
  public let line: Int
  /// One-based UTF-8 byte column in the original source (tabs count as one).
  public let column: Int
  public let codingPath: [String]
  public let detail: String
  public var message: String {
    let path =
      codingPath.isEmpty ? "" : " [\(codingPath.joined(separator: "."))]"
    return "\(url.path):\(line):\(column):\(path) \(detail)"
  }
  public var errorDescription: String? { message }

  init(
    url: URL,
    source: String,
    offset: Int,
    path: [String] = [],
    detail: String
  ) {
    self.url = url
    codingPath = path
    self.detail = detail
    let bytes = Array(source.utf8)
    var line = 1
    var column = 1
    for index in 0 ..< min(offset, bytes.count) {
      if bytes[index] == 13 {
        line += 1
        column = 1
      } else if bytes[index] == 10 {
        if index == 0 || bytes[index - 1] != 13 { line += 1 }
        column = 1
      } else {
        column += 1
      }
    }
    self.line = line
    self.column = column
  }
}

public enum ConfigLoader {
  public static let maxFileBytes = JSONCParser.maxFileBytes

  public static func load(from url: URL) throws -> SwifttyConfig {
    let source = try JSONCParser.readSource(from: url)
    return try decode(source, from: url)
  }

  public static func decode(
    _ source: String,
    from url: URL = URL(fileURLWithPath: "config.jsonc")
  ) throws -> SwifttyConfig {
    let document = try JSONCDocument(source, from: url)
    let data = document.data
    let index = document.index
    func diagnostic(_ path: [String], _ message: String) -> ConfigError {
      ConfigError(
        url: url,
        source: source,
        offset: index.offset(for: path),
        path: path,
        detail: message
      )
    }
    let config: SwifttyConfig
    do {
      config = try JSONDecoder().decode(SwifttyConfig.self, from: data)
    } catch let error as DecodingError {
      let context: DecodingError.Context
      var missing: String?
      switch error {
      case .dataCorrupted(let c), .typeMismatch(_, let c),
        .valueNotFound(_, let c):
        context = c
      case .keyNotFound(let key, let c):
        context = c
        missing = key.stringValue
      @unknown default: throw error
      }
      var path = context.codingPath.map {
        $0.intValue.map(String.init) ?? $0.stringValue
      }
      if let missing { path.append(missing) }
      throw diagnostic(path, context.debugDescription)
    }
    // Reject unknown keys, including spelling mistakes, consistently with schema.json.
    let allowed: [String: Set<String>] = [
      "": [
        "$schema", "font", "window", "terminal", "keybindings", "theme",
        "copy_on_select", "mouse_hide_while_typing", "mouse_scroll_multiplier",
        "cursor_style", "cursor_style_blink", "updates", "multiplexer",
        "connection",
      ], "font": ["family", "size", "line_height"],
      "updates": ["check", "install", "channel"],
      "multiplexer": ["prefix", "escape_delay_ms", "remain_on_exit"],
      "connection": [
        "auto_reconnect", "attempts_per_burst", "keep_alive", "health_checks",
        "probe_interval", "force_ipv4",
      ], "window": ["opacity", "blur", "padding", "width", "height", "tabs"],
      "terminal": [
        "shell", "scrollback_limit", "preferred_shell", "shell_profiles",
        "image_storage_limit", "images_on_cellular",
      ], "shell_profiles": Set(ShellKind.allCases.map(\.rawValue)),
      "shell_profile": [
        "executable", "arguments", "environment", "working_directory",
      ], "keybinding": ["trigger", "action"],
    ]
    // In source order by each path's own stored offset (one lookup per
    // path, not two per comparison).
    for path in index.positions.sorted(by: { $0.value < $1.value }).map(\.key)
    where !path.isEmpty {
      let parent = path.dropLast()
      let group =
        parent.isEmpty
        ? ""
        : parent.count == 1
          ? parent.first!
          : parent.elementsEqual(["terminal", "shell_profiles"])
            ? "shell_profiles"
            : parent.count == 3
              && parent.prefix(2).elementsEqual(["terminal", "shell_profiles"])
              ? "shell_profile"
              : parent.count == 2 && parent.first == "keybindings"
                ? "keybinding" : nil
      if let group, let keys = allowed[group], !keys.contains(path.last!) {
        throw diagnostic(path, "Unknown configuration key '\(path.last!)'")
      }
    }
    for (name, profile) in config.terminal.shellProfiles {
      let path = ["terminal", "shell_profiles", name]
      if let executable = profile.executable,
        executable.isEmpty || executable.utf8.contains(0)
      {
        throw diagnostic(
          path + ["executable"],
          "Executable must be nonempty and contain no NUL"
        )
      }
      if profile.arguments.contains(where: { $0.utf8.contains(0) }) {
        throw diagnostic(path + ["arguments"], "Arguments must contain no NUL")
      }
      if profile.workingDirectory?.utf8.contains(0) == true {
        throw diagnostic(
          path + ["working_directory"],
          "Directory must contain no NUL"
        )
      }
      for (key, value) in profile.environment {
        if key.isEmpty || key.contains("=") || key.utf8.contains(0)
          || value.utf8.contains(0)
        {
          throw diagnostic(path + ["environment"], "Invalid environment entry")
        }
      }
      if name == "system",
        profile.executable != nil || !profile.arguments.isEmpty
      {
        throw diagnostic(
          path,
          "The system profile preserves the default login-shell policy"
        )
      }
      if name == "custom", profile.executable == nil {
        throw diagnostic(
          path + ["executable"],
          "A custom profile requires an executable"
        )
      }
    }
    if config.terminal.preferredShell == .custom
      && config.terminal.shellProfiles["custom"] == nil
      && config.terminal.shell == nil
    {
      throw diagnostic(
        ["terminal", "preferred_shell"],
        "Configure a custom executable before selecting custom"
      )
    }
    let checks: [([String], Bool, String)] = [
      (
        ["font", "family"], !config.font.family.isEmpty,
        "Font family must not be empty"
      ),
      (
        ["font", "size"], (1 ... 200).contains(config.font.size),
        "Font size must be between 1 and 200"
      ),
      (
        ["font", "line_height"],
        config.font.lineHeight.isFinite && config.font.lineHeight > 0,
        "Line height must be positive"
      ),
      (
        ["window", "opacity"], (0 ... 1).contains(config.window.opacity),
        "Opacity must be between 0 and 1"
      ),
      (
        ["window", "padding"],
        config.window.padding.isFinite && config.window.padding >= 0,
        "Padding must be nonnegative"
      ),
      (
        ["terminal", "scrollback_limit"], config.terminal.scrollbackLimit >= 0,
        "Scrollback limit must be nonnegative"
      ),
      (
        ["terminal", "image_storage_limit"],
        config.terminal.imageStorageLimit.map {
          (0 ... Int(UInt32.max)).contains($0)
        } ?? true, "Image storage limit must be between 0 and 4294967295 bytes"
      ),
      (
        ["terminal", "images_on_cellular"],
        config.terminal.imagesOnCellular.map {
          ["full", "reduced", "off"].contains($0)
        } ?? true, "Images on cellular must be full, reduced or off"
      ),
      (
        ["terminal", "shell"],
        config.terminal.shell.map { !$0.isEmpty && !$0.contains("\0") } ?? true,
        "Shell must be a nonempty executable path"
      ),
      (
        ["mouse_scroll_multiplier"],
        config.mouseScrollMultiplier.map { (0.01 ... 10_000).contains($0) }
          ?? true, "Mouse scroll multiplier must be between 0.01 and 10000"
      ),
      (
        ["cursor_style"],
        config.cursorStyle.map {
          ["block", "bar", "underline", "block_hollow"].contains($0)
        } ?? true, "Invalid cursor style"
      ),
      (
        ["multiplexer", "prefix"], config.multiplexer.prefixByte != nil,
        "Prefix must look like \"C-b\""
      ),
      (
        ["multiplexer", "escape_delay_ms"],
        (0 ... 1000).contains(config.multiplexer.escapeDelayMilliseconds),
        "Escape delay must be between 0 and 1000 milliseconds"
      ),
      (
        ["connection", "attempts_per_burst"],
        ConnectionConfig.attemptRange.contains(
          config.connection.attemptsPerBurst
        ), "Attempts per burst must be between 1 and 10"
      ),
      (
        ["connection", "probe_interval"],
        ConnectionConfig.probeIntervalRange.contains(
          config.connection.probeInterval
        ), "Probe interval must be between 15 and 300 seconds"
      ),
      (
        ["window", "tabs"],
        config.window.tabs.map { ["top", "left"].contains($0) } ?? true,
        "Tabs must be \"top\" or \"left\""
      ),
    ]
    for (key, value) in [
      ("width", config.window.width), ("height", config.window.height),
    ] {
      if let value, !value.isFinite || value <= 0 {
        throw diagnostic(["window", key], "Window dimension must be positive")
      }
    }
    for (path, valid, message) in checks where !valid {
      throw diagnostic(path, message)
    }
    for (i, binding) in config.keybindings.enumerated() {
      for (key, value) in [
        ("trigger", binding.trigger), ("action", binding.action),
      ] where value.isEmpty {
        throw diagnostic(
          ["keybindings", String(i), key],
          "Keybinding \(key) must not be empty"
        )
      }
    }
    return config
  }

  /// Emits canonical JSON (also valid JSONC), dropping comments.
  public static func encode(_ config: SwifttyConfig) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [
      .prettyPrinted, .sortedKeys, .withoutEscapingSlashes,
    ]
    var data = try encoder.encode(config)
    _ = try decode(String(decoding: data, as: UTF8.self))
    data.append(10)
    guard data.count <= maxFileBytes else {
      throw ConfigError(
        url: URL(fileURLWithPath: "config.jsonc"),
        source: "",
        offset: 0,
        detail: "Encoded configuration exceeds \(maxFileBytes) bytes"
      )
    }
    return data
  }

  public static func save(_ config: SwifttyConfig, to url: URL) throws {
    let data = try encode(config)
    let target = url.resolvingSymlinksInPath()
    try FileManager.default.createDirectory(
      at: target.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try data.write(to: target, options: .atomic)
  }

  public static let template = """
    {
      "$schema": "https://raw.githubusercontent.com/chr33s/swiftty/main/schema.json",
      // Omitted settings use internal defaults.
      "font": { "family": "Menlo", "size": 13, "line_height": 1.2, },
      /* Window styling and compositor blur */
      "window": { "opacity": 0.95, "blur": true, "padding": 8, },
      "terminal": { "shell": null, "scrollback_limit": 10000, },
      "keybindings": [],
    }
    """ + "\n"

  /// Explicit, opt-in creation; never replaces an existing file.
  public static func generateTemplate(at url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data(template.utf8).write(to: url, options: .withoutOverwriting)
  }
}
