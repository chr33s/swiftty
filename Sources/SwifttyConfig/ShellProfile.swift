import Foundation

/// A fixed set of shell choices, not an interpreter plugin registry.
public enum ShellKind: String, Codable, CaseIterable, Sendable {
  case system, bash, zsh, swsh, custom
}

/// Exact argv tail and launch context. Login/interactive flags belong in
/// arguments; selecting a profile never inserts startup flags or interprets
/// its argument strings.
public struct ShellLaunchProfile: Codable, Equatable, Sendable {
  public var executable: String?
  public var arguments: [String]
  public var environment: [String: String]
  public var workingDirectory: String?

  public init(
    executable: String? = nil,
    arguments: [String] = [],
    environment: [String: String] = [:],
    workingDirectory: String? = nil
  ) {
    self.executable = executable
    self.arguments = arguments
    self.environment = environment
    self.workingDirectory = workingDirectory
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case executable, arguments, environment
    case workingDirectory = "working_directory"
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    executable = try values.decodeIfPresent(String.self, forKey: .executable)
    arguments =
      try values.decodeIfPresent([String].self, forKey: .arguments) ?? []
    environment =
      try values.decodeIfPresent([String: String].self, forKey: .environment)
      ?? [:]
    workingDirectory = try values.decodeIfPresent(
      String.self,
      forKey: .workingDirectory
    )
  }
}

/// What `terminal.preferred_shell` launches: the one resolution the direct
/// window and the SwiftMux service (new tabs and splits) share.
public struct PreferredShellLaunch: Equatable, Sendable {
  /// Program and arguments; nil runs the login shell.
  public var command: [String]?
  /// `custom` with no executable: the configured command (`terminal.shell`)
  /// stays, and `command` is not used.
  public var keepsCommand: Bool
  public var environment: [String: String]
  public var workingDirectory: String?

  public init(
    command: [String]? = nil,
    keepsCommand: Bool = false,
    environment: [String: String] = [:],
    workingDirectory: String? = nil
  ) {
    self.command = command
    self.keepsCommand = keepsCommand
    self.environment = environment
    self.workingDirectory = workingDirectory
  }

  /// `kind`'s launch from its saved profile (or the built-in default).
  public init(
    _ kind: ShellKind,
    profiles: [String: ShellLaunchProfile],
    nativeShellPath: String? = nil
  ) {
    let profile = profiles[kind.rawValue] ?? ShellLaunchProfile()
    var command: [String]?
    var keepsCommand = false
    switch kind {
    case .system: command = nil
    case .bash:
      command = [profile.executable ?? "/bin/bash"] + profile.arguments
    case .zsh: command = [profile.executable ?? "/bin/zsh"] + profile.arguments
    case .swsh:
      command =
        [profile.executable ?? nativeShellPath ?? Self.nativeShellExecutable]
        + profile.arguments
    case .custom:
      // With no typed custom profile, retain the existing terminal.shell route.
      if let executable = profile.executable {
        command = [executable] + profile.arguments
      } else {
        keepsCommand = true
      }
    }
    self.init(
      command: command,
      keepsCommand: keepsCommand,
      environment: profile.environment,
      workingDirectory: profile.workingDirectory
    )
  }

  /// The configuration's preferred shell; nil when none is chosen.
  public init?(_ terminal: TerminalConfig, nativeShellPath: String? = nil) {
    guard let kind = terminal.preferredShell else { return nil }
    self.init(
      kind,
      profiles: terminal.shellProfiles,
      nativeShellPath: nativeShellPath
    )
  }

  /// The bundled `swsh`: inside an app bundle, else beside this executable.
  public static var nativeShellExecutable: String {
    if Bundle.main.bundleURL.pathExtension == "app" {
      return Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/swsh")
        .path
    }
    if let adjacent = Bundle.main.executableURL?.deletingLastPathComponent()
      .appendingPathComponent("swsh"),
      FileManager.default.isExecutableFile(atPath: adjacent.path)
    {
      return adjacent.path
    }
    return "swsh"
  }
}
