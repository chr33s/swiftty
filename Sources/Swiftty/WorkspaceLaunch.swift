import Foundation
import SwiftMuxProtocol
import SwifttyCore

/// Configuration to `LaunchSpec` for a new workspace's first shell, with
/// the direct-window rules (`Configuration.sessionConfiguration`):
///
/// - `command`: Ghostty syntax (`shell:` expansion or `direct:` arguments);
///   unset runs the login shell.
/// - `working-directory`: an explicit path, `home`, or `inherit`. `inherit`
///   (and the unset default for a command-line launch) resolves here, to
///   this frontend's current directory: the agent runs elsewhere.
/// - Environment: this frontend's, snapshotted; the service still sets the
///   terminal variables it requires (`TERM`, `COLORTERM`, …) over it.
///
/// Only a new workspace carries a spec. New tabs and splits send none: the
/// service applies the preferred shell and the inherited directory for
/// every entry point (`WorkspaceAction`, `Workspace.defaultLaunch`). The
/// request also carries the spec without the preferred shell (`baseLaunch`,
/// what the workspace keeps for new tabs; nil when it equals `launch`, so
/// the environment is not sent twice) and this app's settings file
/// (`configPath`, where the service reads the preference), so a changed or
/// cleared preference reaches every later tab and split.
/// `scrollback-limit` is not carried: the service applies its own history
/// limits to every pane, whichever frontend created it.
enum WorkspaceLaunch {
  static let columns = 100
  static let rows = 30

  static func spec(
    _ configuration: Configuration,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    currentDirectory: String = FileManager.default.currentDirectoryPath
  ) -> LaunchSpec {
    let session = configuration.sessionConfiguration()
    var launchEnvironment = environment.merging(session.environment) {
      _,
      profile in profile
    }
    for key in session.removedEnvironment {
      launchEnvironment.removeValue(forKey: key)
    }
    return LaunchSpec(
      command: session.command,
      workingDirectory: session.workingDirectory ?? currentDirectory,
      environment: launchEnvironment
    )
  }

  /// `spec` without `terminal.preferred_shell`: the configured command
  /// and this frontend's environment, no profile.
  static func baseSpec(
    _ configuration: Configuration,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    currentDirectory: String = FileManager.default.currentDirectoryPath
  ) -> LaunchSpec {
    var base = configuration
    base.preferredShell = nil
    return spec(
      base,
      environment: environment,
      currentDirectory: currentDirectory
    )
  }

  static func request(
    _ configuration: Configuration,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    currentDirectory: String = FileManager.default.currentDirectoryPath,
    configPath: String = Configuration.activeURL.path
  ) -> NewWorkspaceRequest {
    let launch = spec(
      configuration,
      environment: environment,
      currentDirectory: currentDirectory
    )
    let base = baseSpec(
      configuration,
      environment: environment,
      currentDirectory: currentDirectory
    )
    // Every reader takes a nil base as `launch` (older services ignore it).
    return NewWorkspaceRequest(
      columns: columns,
      rows: rows,
      launch: launch,
      baseLaunch: base == launch ? nil : base,
      configPath: configPath
    )
  }
}
