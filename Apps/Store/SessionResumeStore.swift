import Foundation
import SessionCore

/// Non-secret workspace choices, keyed by the full host owner (account and
/// endpoint). The chooser lets users select an existing workspace again after
/// fresh SSH authorization (§9).
///
/// Sendable: the stored `defaults` and `key` are immutable; every read/modify/
/// write of the persisted dictionaries holds the process-wide `access` lock.
/// The retained `UserDefaults` is itself thread-safe.
public struct SessionResumeStore: @unchecked Sendable {
  public static let key = "roaming.resume.v1"
  // UserDefaults synchronizes individual operations, not read/modify/write.
  // Share ownership across instances, including separate handles for one suite.
  // Recursive locking permits synchronous defaults observers to read the store.
  private static let access = NSRecursiveLock()
  package let defaults: UserDefaults
  package let key: String

  public init(
    defaults: UserDefaults = .standard,
    key: String = SessionResumeStore.key,
  ) {
    self.defaults = defaults
    self.key = key
  }

  private var ownedKey: String { key + ".owners.v1" }

  private func entryKey(_ owner: HostDataOwner) -> String? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return (try? encoder.encode(owner))?.base64EncodedString()
  }

  package func sessionID(for owner: HostDataOwner) -> SessionID? {
    Self.access.lock()
    defer { Self.access.unlock() }
    guard let name = entryKey(owner),
      let hex = defaults.dictionary(forKey: ownedKey)?[name] as? String
    else { return nil }
    return SessionID(hex: hex)
  }

  package func set(_ session: SessionID?, for owner: HostDataOwner) {
    Self.access.lock()
    defer { Self.access.unlock() }
    guard let name = entryKey(owner) else { return }
    var raw = defaults.dictionary(forKey: ownedKey) ?? [:]
    raw[name] = session?.hex
    defaults.set(raw, forKey: ownedKey)
  }
}
