import Foundation
import SSHIdentity

/// The account and saved revision reviewed before a host action.
/// A new host also reserves its UUID, so an arriving record cannot be
/// overwritten.
struct HostMutationContext: Hashable, Identifiable, Sendable {
  let id: UUID
  let original: HostProfile?
  let revision: LogicalRevision?
  let conflict: HostConflict?
  let scope: String?
  let accountGeneration: Int
}

extension RoamingAppModel {
  static var hostChangedMessage: String {
    String(
      localized:
        "The host or account changed. Reopen the host and review it before making changes.",
      bundle: #bundle
    )
  }

  func hostMutationContext(
    for original: HostProfile?,
    id: UUID? = nil
  ) -> HostMutationContext {
    let id = original?.id ?? id ?? UUID()
    return HostMutationContext(
      id: id,
      original: original,
      revision: connections.hostRevisions[id],
      conflict: connections.hostConflicts[id],
      scope: connections.scopes[ConnectionSnapshot.hostRecord(id)],
      accountGeneration: accountGeneration
    )
  }

  func canMutateHost(_ id: UUID) -> Bool {
    connections.isVisible(ConnectionSnapshot.hostRecord(id))
      && connections.hostTombstones[id] == nil
      && (connections.hosts.contains { $0.id == id }
        || !connections.cachedHosts.contains { $0.id == id })
  }

  func hostMutationIsCurrent(_ context: HostMutationContext) -> Bool {
    context.accountGeneration == accountGeneration && canMutateHost(context.id)
      && connections.hosts.first { $0.id == context.id } == context.original
      && connections.hostRevisions[context.id] == context.revision
      && connections.hostConflicts[context.id] == context.conflict
      && connections.scopes[ConnectionSnapshot.hostRecord(context.id)]
        == context.scope
  }
}
