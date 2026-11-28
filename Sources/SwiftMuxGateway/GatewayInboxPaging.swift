import Foundation
import SwiftMuxGuardian
import SwiftMuxProtocol

/// Merged inbox paging across workers (docs/specs/attention.md §3.7).
///
/// Each worker pages its own inbox with its own exact cursor. A merged
/// page takes the newest head across workers until it is full; what a
/// worker's page had left over stays buffered in a gateway-held position
/// named by the page's opaque cursor. A cursor is not consumed by use, so
/// re-reading it (the roaming host halves the row limit to fit its
/// envelope) gives the same continuation. Positions are bounded in number
/// and expire; an unknown cursor is refused as `invalidRequest`.
///
/// `revision` is the gateway's own counter: it advances whenever the
/// vector of (worker authority, worker inbox revision) read for a first
/// page differs from the previous one, so it changes exactly when some
/// worker's inbox did. Every page of one listing carries its first page's
/// revision and counts. Per-worker counts add up: each worker's sources
/// are its own.
struct GatewayInboxPaging {
  struct Lane: Sendable {
    let authority: GuardianAuthority
    var buffered: ArraySlice<AttentionItem>
    /// The worker's cursor for its next page; nil once it has no more.
    var next: String?

    var isDone: Bool { buffered.isEmpty && next == nil }
    var needsRefill: Bool { buffered.isEmpty && next != nil }

    /// A worker that cannot answer, or answers an empty page that claims
    /// more, ends its lane.
    mutating func refill(_ page: InboxPage?) {
      guard let page, !page.items.isEmpty else {
        next = nil
        return
      }
      buffered = page.items[...]
      next = page.nextCursor
    }
  }

  struct Position: Sendable {
    let section: InboxQuery.Section
    let counts: InboxCounts
    let revision: UInt64
    var lanes: [Lane]

    func filtered(_ keep: (GuardianAuthority) -> Bool) -> Position {
      var copy = self
      copy.lanes = lanes.filter { keep($0.authority) }
      return copy
    }

    /// The newest head across lanes; each lane keeps its worker's order.
    mutating func takeNewest() -> AttentionItem? {
      let candidates = lanes.indices.filter { !lanes[$0].buffered.isEmpty }
      guard
        let i = candidates.min(by: {
          Self.isNewer(lanes[$0].buffered.first!, lanes[$1].buffered.first!)
        })
      else { return nil }
      return lanes[i].buffered.popFirst()
    }

    static func isNewer(_ a: AttentionItem, _ b: AttentionItem) -> Bool {
      if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
      return a.workspace.description < b.workspace.description
    }
  }

  private struct Stored {
    var position: Position
    var used: ContinuousClock.Instant
  }

  private struct Version: Equatable {
    let authority: GuardianAuthority
    let revision: UInt64
  }

  let capacity: Int
  let lifetime: Duration
  private var stored: [String: Stored] = [:]
  private var versions: [WorkspaceID: Version] = [:]
  private(set) var revision: UInt64 = 0

  init(capacity: Int, lifetime: Duration) {
    self.capacity = max(capacity, 1)
    self.lifetime = lifetime
  }

  var storedCount: Int { stored.count }

  /// A first page's lanes, counts and revision from each worker's page.
  mutating func begin(
    section: InboxQuery.Section,
    pages: [(GuardianAuthority, InboxPage)]
  ) -> Position {
    var counts = InboxCounts()
    var vector: [WorkspaceID: Version] = [:]
    for (authority, page) in pages {
      counts.needsYou += page.counts.needsYou
      counts.results += page.counts.results
      vector[authority.workspace] = Version(
        authority: authority,
        revision: page.revision
      )
    }
    if vector != versions {
      versions = vector
      revision &+= 1
    }
    return Position(
      section: section,
      counts: counts,
      revision: revision,
      lanes: pages.map {
        Lane(authority: $0.0, buffered: $0.1.items[...], next: $0.1.nextCursor)
      }
    )
  }

  /// The position `cursor` names, if still held and for `section`.
  mutating func resume(
    _ cursor: String,
    section: InboxQuery.Section,
    at now: ContinuousClock.Instant
  ) -> Position? {
    expire(at: now)
    guard let entry = stored[cursor], entry.position.section == section else {
      return nil
    }
    stored[cursor]?.used = now
    return entry.position
  }

  /// Holds what is left of `position` and returns its cursor, or nil when
  /// every worker is exhausted.
  mutating func store(
    _ position: Position,
    at now: ContinuousClock.Instant
  ) -> String? {
    var rest = position
    rest.lanes.removeAll(where: \.isDone)
    guard !rest.lanes.isEmpty else { return nil }
    expire(at: now)
    while stored.count >= capacity,
      let oldest = stored.min(by: { $0.value.used < $1.value.used })?.key
    { stored[oldest] = nil }
    let cursor = UUID().uuidString
    stored[cursor] = Stored(position: rest, used: now)
    return cursor
  }

  private mutating func expire(at now: ContinuousClock.Instant) {
    stored = stored.filter { now - $0.value.used < lifetime }
  }
}
