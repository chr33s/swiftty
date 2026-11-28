#if os(macOS)
import Foundation
import SSHIdentity
import SwifttyCore

extension RoamingAppModel {
  /// The model behind the native Mac app's Remote Hosts window.
  ///
  /// Swiftty.app is a Developer ID app. A build signed with a provisioning
  /// profile carries the shared `keychain-access-groups` entitlement (and
  /// `SwifttyKeychainAccessGroup`) and uses the data-protection Keychain
  /// like the iOS app; one without keeps device-only keys and saved
  /// passwords in the login Keychain, where iCloud Keychain storage is
  /// unavailable. CloudKit sync follows `SwifttyCloudKitContainer` as on
  /// every other platform: absent, there is no sync.
  ///
  /// Its terminals use the app's config.jsonc, as local ones do; the app
  /// passes each reload on with `followConfiguration`.
  public static func macApp(configuration: Configuration) -> RoamingAppModel {
    let backend = IdentityKeychainConfiguration.appBackend
    let model = RoamingAppModel(
      profile: .profile(for: .mac),
      secrets: IdentityKeychainConfiguration.secretStore(backend: backend),
      savedPasswords: IdentityKeychainConfiguration.savedPasswordStore(
        backend: backend
      )
    )
    model.followConfiguration(configuration)
    return model
  }
}
#endif
