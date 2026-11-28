import Foundation
@testable import RoamingApp
import SessionCore
import Testing

struct SessionResumeStoreTests {
  private func owner(_ id: UUID, account: String) -> HostDataOwner {
    let host = HostProfile(
      id: id,
      nickname: "A",
      host: "a.local",
      username: "me"
    )
    return HostDataOwner(
      HostConnectionSelection(
        host: host,
        context: HostMutationContext(
          id: id,
          original: host,
          revision: nil,
          conflict: nil,
          scope: account,
          accountGeneration: 0
        ),
        identity: nil
      )
    )
  }

  @Test
  func concurrentOwnersOfTheSameHostKeepTheirChoices() throws {
    let suite = "resume-owned-concurrency-\(UUID().uuidString)"
    let first = try #require(UserDefaults(suiteName: suite))
    let second = try #require(UserDefaults(suiteName: suite))
    defer { first.removePersistentDomain(forName: suite) }
    let stores = [
      SessionResumeStore(defaults: first), SessionResumeStore(defaults: second),
    ]
    let host = UUID()
    let owners = (0 ..< 64).map { owner(host, account: "account-\($0)") }
    let sessions = owners.map { _ in SessionID.random() }
    DispatchQueue.concurrentPerform(iterations: owners.count) { index in
      stores[index % 2].set(sessions[index], for: owners[index])
    }
    for index in owners.indices {
      #expect(stores[0].sessionID(for: owners[index]) == sessions[index])
      #expect(stores[1].sessionID(for: owners[index]) == sessions[index])
    }
    let replacement = SessionID.random()
    DispatchQueue.concurrentPerform(iterations: owners.count) { index in
      stores[index % 2]
        .set(index.isMultiple(of: 2) ? nil : replacement, for: owners[index])
    }
    for index in owners.indices {
      #expect(
        stores[0].sessionID(for: owners[index])
          == (index.isMultiple(of: 2) ? nil : replacement)
      )
      #expect(
        stores[1].sessionID(for: owners[index])
          == (index.isMultiple(of: 2) ? nil : replacement)
      )
    }
  }

  @Test(arguments: ["not-a-session", 42] as [any Sendable])
  func malformedOwnedValuesAreIgnored(value: any Sendable) throws {
    let suite = "resume-owned-malformed-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SessionResumeStore(defaults: defaults)
    let host = UUID()
    let owned = owner(host, account: "account-a")
    store.set(.random(), for: owned)
    let key = SessionResumeStore.key + ".owners.v1"
    let raw = try #require(defaults.dictionary(forKey: key))
    let name = try #require(raw.keys.first)
    defaults.set([name: value], forKey: key)
    #expect(store.sessionID(for: owned) == nil)
    let other = owner(host, account: "account-b")
    let choice = SessionID.random()
    store.set(choice, for: other)
    #expect(store.sessionID(for: other) == choice)
    #expect(store.sessionID(for: owned) == nil)
    #expect(defaults.dictionary(forKey: key)?[name] != nil)
  }
}
