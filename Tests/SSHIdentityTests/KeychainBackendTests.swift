#if os(macOS)
import Crypto
import Foundation
import Testing

@testable import SSHIdentity

/// The login-Keychain backend of a Mac app without a provisioning profile
/// (docs/specs/ssh-identity.md §10): device-only and Secure Enclave items
/// only. Unsupported policies fail before any Keychain call, so nothing
/// here touches the user's Keychain.
@Suite
struct KeychainBackendTests {
  @Test
  func fileKeychainHoldsDeviceOnlyItemsOnly() {
    #expect(KeychainBackend.file.supports(.deviceOnly))
    #expect(KeychainBackend.file.supports(.secureEnclave))
    #expect(!KeychainBackend.file.supports(.iCloudKeychain))
    for policy in IdentityStoragePolicy.allCases {
      #expect(KeychainBackend.dataProtection.supports(policy))
    }
  }

  @Test
  func iCloudKeychainIsRefusedWithoutAKeychainCall() async throws {
    let store = KeychainIdentitySecretStore(
      service: "dev.swiftty.tests.never-written",
      accessGroup: nil,
      backend: .file
    )
    let secret = IdentitySecret(Curve25519.Signing.PrivateKey())
    let id = UUID()
    await #expect(throws: IdentitySecretError.missingEntitlement) {
      try await store.add(secret, id: id, policy: .iCloudKeychain)
    }
    await #expect(throws: IdentitySecretError.missingEntitlement) {
      _ = try await store.read(id: id, policy: .iCloudKeychain)
    }
    await #expect(throws: IdentitySecretError.missingEntitlement) {
      try await store.delete(id: id, policy: .iCloudKeychain)
    }
    #expect(try await store.storedIdentities(policy: .iCloudKeychain).isEmpty)
  }
}
#endif
