import Foundation
import SwifttyConfig

extension Configuration {
  func applyShellProfile(
    to session: inout SessionConfiguration,
    nativeShellPath: String?
  ) {
    guard let preferredShell else { return }
    let launch = PreferredShellLaunch(
      preferredShell,
      profiles: shellProfiles,
      nativeShellPath: nativeShellPath
    )
    if !launch.keepsCommand { session.command = launch.command }
    session.environment = launch.environment
    if let directory = launch.workingDirectory {
      session.workingDirectory = directory
    }
  }
}
