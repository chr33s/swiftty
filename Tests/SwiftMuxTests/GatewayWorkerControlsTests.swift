import Foundation
import SwiftMuxClient
import SwiftMuxGateway
import SwiftMuxGuardian
import SwiftMuxProtocol
import Synchronization
import Testing

/// `GatewayWorkerControls`: cached clients follow the workspace's current
/// worker, and the merged inbox pages every worker's items exactly once
/// (docs/specs/attention.md §3.7).
@Suite(.timeLimit(.minutes(1)))
struct GatewayWorkerControlsTests {
  // MARK: Merged paging

  /// A worker inbox of `count` items, newest first, paged by index.
  private struct FakeWorker: Sendable {
    let authority: GuardianAuthority
    let items: [AttentionItem]
    var revision: UInt64 = 1
    var counts = InboxCounts()

    init(count: Int, base: Date, step: TimeInterval) {
      authority = GuardianAuthority(
        incarnation: UUID(),
        workspace: WorkspaceID(),
        generation: 1
      )
      let epoch = ServerInstanceID()
      let workspace = authority.workspace
      items = (0 ..< count)
        .map { i in
          let created = base.addingTimeInterval(-Double(i) * step)
          let source = AttentionSource(
            serviceEpoch: epoch,
            pane: PaneID(),
            terminalEpoch: TerminalEpochID(),
            recordPath: "",
            recordIncarnation: 1
          )
          return AttentionItem(
            occurrence: OccurrenceID(),
            source: source,
            workspace: workspace,
            tab: nil,
            category: .needsYou,
            resolution: .open,
            status: AttentionStatus(
              source: source,
              state: .blocked,
              updatedAt: created
            ),
            createdAt: created,
            updatedAt: created,
            revision: 1
          )
        }
      counts = InboxCounts(needsYou: count, results: 0)
    }

    func page(_ query: InboxQuery) -> InboxPage {
      let start = query.cursor.flatMap { Int($0.dropFirst(2)) } ?? 0
      let end = min(start + query.limit, items.count)
      return InboxPage(
        items: Array(items[start ..< end]),
        counts: counts,
        revision: revision,
        nextCursor: end < items.count ? "c:\(end)" : nil
      )
    }
  }

  /// The fake workers, shared with the fetch closure.
  private final class Workers: Sendable {
    private let state: Mutex<[FakeWorker]>
    init(_ workers: [FakeWorker]) { state = Mutex(workers) }
    func update(_ body: (inout [FakeWorker]) -> Void) {
      state.withLock { body(&$0) }
    }
    func page(_ authority: GuardianAuthority, _ query: InboxQuery) -> InboxPage?
    {
      state.withLock { all in
        all.first { $0.authority == authority }?.page(query)
      }
    }
  }

  private static func fetch(
    _ workers: Workers
  ) -> GatewayWorkerControls.FetchInbox {
    { authority, query in workers.page(authority, query) }
  }

  private static func page(_ result: MuxResult) throws -> InboxPage {
    guard case let .success(.inbox(page)) = result else {
      throw MuxError(.invalidRequest, "expected an inbox page: \(result)")
    }
    return page
  }

  @Test
  func mergedInboxPagesEveryWorkerItemOnceNewestFirst() async throws {
    let now = Date()
    let fakes = [
      FakeWorker(count: 7, base: now, step: 3),
      FakeWorker(count: 4, base: now.addingTimeInterval(-1), step: 5),
      FakeWorker(count: 0, base: now, step: 1),
    ]
    let workers = Workers(fakes)
    let authorities = fakes.map(\.authority)
    let controls = GatewayWorkerControls()
    let fetch = Self.fetch(workers)
    var cursor: String?
    var listed: [AttentionItem] = []
    var revisions: Set<UInt64> = []
    var pages = 0
    repeat {
      let page = try Self.page(
        await controls.inbox(
          InboxQuery(section: .needsYou, cursor: cursor, limit: 3),
          workers: authorities,
          fetch: fetch
        )
      )
      #expect(page.items.count <= 3)
      #expect(page.counts == InboxCounts(needsYou: 11, results: 0))
      revisions.insert(page.revision)
      listed += page.items
      cursor = page.nextCursor
      pages += 1
    } while cursor != nil && pages < 20
    #expect(cursor == nil)
    #expect(pages == 4)
    #expect(revisions.count == 1)
    let all = fakes.flatMap(\.items)
    #expect(Set(listed.map(\.occurrence)) == Set(all.map(\.occurrence)))
    #expect(listed.count == all.count)
    #expect(listed.map(\.createdAt) == listed.map(\.createdAt).sorted(by: >))
  }

  /// The roaming host re-reads a cursor with half the row limit until its
  /// reply fits; the continuation must not move.
  @Test
  func rereadingACursorGivesTheSameContinuation() async throws {
    let now = Date()
    let fakes = [
      FakeWorker(count: 6, base: now, step: 2),
      FakeWorker(count: 6, base: now.addingTimeInterval(-1), step: 2),
    ]
    let workers = Workers(fakes)
    let authorities = fakes.map(\.authority)
    let controls = GatewayWorkerControls()
    let fetch = Self.fetch(workers)
    let first = try Self.page(
      await controls.inbox(
        InboxQuery(section: .needsYou, limit: 3),
        workers: authorities,
        fetch: fetch
      )
    )
    let cursor = try #require(first.nextCursor)
    let wide = try Self.page(
      await controls.inbox(
        InboxQuery(section: .needsYou, cursor: cursor, limit: 4),
        workers: authorities,
        fetch: fetch
      )
    )
    let narrow = try Self.page(
      await controls.inbox(
        InboxQuery(section: .needsYou, cursor: cursor, limit: 2),
        workers: authorities,
        fetch: fetch
      )
    )
    #expect(narrow.items == Array(wide.items.prefix(2)))
    #expect(
      Set(first.items.map(\.occurrence))
        .isDisjoint(with: wide.items.map(\.occurrence))
    )
    // Another section's cursor, or one never issued, is refused.
    for query in [
      InboxQuery(section: .results, cursor: cursor, limit: 3),
      InboxQuery(section: .needsYou, cursor: "nope", limit: 3),
    ] {
      let result = await controls.inbox(
        query,
        workers: authorities,
        fetch: fetch
      )
      guard case let .failure(error) = result else {
        Issue.record("expected a refused cursor")
        continue
      }
      #expect(error.code == .invalidRequest)
    }
  }

  /// The merged revision advances exactly when some worker's inbox
  /// (revision or worker instance) changed.
  @Test
  func mergedRevisionFollowsWorkerRevisions() async throws {
    let now = Date()
    let fakes = [
      FakeWorker(count: 1, base: now, step: 1),
      FakeWorker(count: 1, base: now, step: 1),
    ]
    let workers = Workers(fakes)
    let authorities = fakes.map(\.authority)
    let controls = GatewayWorkerControls()
    let fetch = Self.fetch(workers)
    func revision() async throws -> UInt64 {
      try Self.page(
        await controls.inbox(
          InboxQuery(section: .needsYou, limit: 10),
          workers: authorities,
          fetch: fetch
        )
      )
      .revision
    }
    let a = try await revision()
    #expect(try await revision() == a)
    // A lower revision on one worker (a reset counter) is still a change.
    workers.update { $0[1].revision = 0 }
    let b = try await revision()
    #expect(b > a)
    #expect(try await revision() == b)
    workers.update { $0[0].revision = 9 }
    #expect(try await revision() > b)
  }

  /// A worker replaced mid-listing contributes nothing more: its cursor
  /// would page another instance.
  @Test
  func replacedWorkerLeavesAListing() async throws {
    let now = Date()
    let fakes = [
      FakeWorker(count: 4, base: now, step: 2),
      FakeWorker(count: 4, base: now.addingTimeInterval(-1), step: 2),
    ]
    let workers = Workers(fakes)
    let controls = GatewayWorkerControls()
    let fetch = Self.fetch(workers)
    let first = try Self.page(
      await controls.inbox(
        InboxQuery(section: .needsYou, limit: 2),
        workers: fakes.map(\.authority),
        fetch: fetch
      )
    )
    var replaced = fakes[1].authority
    replaced.generation += 1
    let rest = try Self.page(
      await controls.inbox(
        InboxQuery(section: .needsYou, cursor: first.nextCursor, limit: 100),
        workers: [fakes[0].authority, replaced],
        fetch: fetch
      )
    )
    #expect(
      rest.items.allSatisfy { $0.workspace == fakes[0].authority.workspace }
    )
    #expect(rest.nextCursor == nil)
  }

  /// Holds waiters until opened, ignoring cancellation, like an open or a
  /// command in flight to a wedged worker.
  private final class Gate: Sendable {
    private let state = Mutex<
      (open: Bool, waiters: [CheckedContinuation<Void, Never>])
    >((false, []))
    func wait() async {
      await withCheckedContinuation { continuation in
        let resume = state.withLock { state in
          if !state.open { state.waiters.append(continuation) }
          return state.open
        }
        if resume { continuation.resume() }
      }
    }
    func open() {
      let waiters = state.withLock { state in
        state.open = true
        defer { state.waiters = [] }
        return state.waiters
      }
      for waiter in waiters { waiter.resume() }
    }
  }

  /// A worker that does not answer within the reply limit is left out of
  /// the page rather than holding it.
  @Test
  func wedgedWorkerDoesNotHoldAMergedPage() async throws {
    let now = Date()
    let fakes = [
      FakeWorker(count: 3, base: now, step: 1),
      FakeWorker(count: 3, base: now, step: 1),
    ]
    let workers = Workers(fakes)
    let wedged = fakes[1].authority
    let gate = Gate()
    defer { gate.open() }
    let fetch: GatewayWorkerControls.FetchInbox = { authority, query in
      if authority == wedged { await gate.wait() }
      return workers.page(authority, query)
    }
    let controls = GatewayWorkerControls(replyLimit: .milliseconds(200))
    let started = ContinuousClock.now
    let page = try Self.page(
      await controls.inbox(
        InboxQuery(section: .needsYou, limit: 10),
        workers: fakes.map(\.authority),
        fetch: fetch
      )
    )
    #expect(ContinuousClock.now - started < .seconds(10))
    #expect(page.items.map(\.occurrence) == fakes[0].items.map(\.occurrence))
    #expect(page.nextCursor == nil)
  }

  // MARK: Cached clients

  private static func authority(
    _ workspace: WorkspaceID,
    generation: UInt64
  ) -> GuardianAuthority {
    GuardianAuthority(
      incarnation: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
      workspace: workspace,
      generation: generation
    )
  }

  /// A cached client answers only while its connection is open and its
  /// worker is still the workspace's current one; otherwise it is
  /// replaced, and clients of workspaces no longer listed are dropped.
  @Test
  func cachedClientsFollowTheCurrentWorker() async throws {
    let first = try Harness()
    let second = try Harness()
    let workspace = WorkspaceID()
    let old = Self.authority(workspace, generation: 1)
    let new = Self.authority(workspace, generation: 2)
    let opened = Mutex<[GuardianAuthority]>([])
    let open: GatewayWorkerControls.Open = { authority in
      opened.withLock { $0.append(authority) }
      let harness = authority.generation == 1 ? first : second
      return try await harness.connect(.control)
    }
    let controls = GatewayWorkerControls()
    let firstServer = try #require(await controls.server(of: old, open: open))
    #expect(
      try #require(await controls.server(of: old, open: open)) == firstServer
    )
    #expect(opened.withLock { $0 } == [old])

    // The workspace now has another worker.
    let servers = await controls.attention(
      .locateAttention(
        AttentionReference(
          source: AttentionSource(
            serviceEpoch: firstServer,
            pane: PaneID(),
            terminalEpoch: TerminalEpochID(),
            recordPath: "",
            recordIncarnation: 1
          ),
          occurrence: OccurrenceID()
        )
      ),
      workers: [new],
      open: open
    )
    // The replacement worker answers; the retired one is never asked.
    guard case .success(.attention(let location)) = servers else {
      Issue.record("expected a location: \(servers)")
      return
    }
    #expect(location.availability == .missing)
    #expect(opened.withLock { $0 } == [old, new])
    #expect(await controls.cachedAuthorities == [workspace: new])
    let secondServer = try #require(await controls.server(of: new, open: open))
    #expect(secondServer != firstServer)

    // Listing no worker for the workspace drops its client.
    await controls.retain([])
    #expect(await controls.cachedAuthorities.isEmpty)
    await controls.closeAll()
  }

  /// A reference is routed as soon as its owner reports its epoch; a
  /// worker whose open never completes is not awaited.
  @Test
  func routedReferenceDoesNotWaitForAWedgedWorker() async throws {
    let harness = try Harness()
    let fast = Self.authority(WorkspaceID(), generation: 1)
    let wedged = Self.authority(WorkspaceID(), generation: 1)
    let gate = Gate()
    defer { gate.open() }
    let open: GatewayWorkerControls.Open = { authority in
      if authority == wedged {
        await gate.wait()
        throw MuxError(.connectionLost, "wedged worker")
      }
      return try await harness.connect(.control)
    }
    // Far longer than the test may take: only an early answer passes.
    let controls = GatewayWorkerControls(replyLimit: .seconds(120))
    let epoch = try #require(await controls.server(of: fast, open: open))
    let started = ContinuousClock.now
    let result = await controls.attention(
      .locateAttention(
        AttentionReference(
          source: AttentionSource(
            serviceEpoch: epoch,
            pane: PaneID(),
            terminalEpoch: TerminalEpochID(),
            recordPath: "",
            recordIncarnation: 1
          ),
          occurrence: OccurrenceID()
        )
      ),
      workers: [wedged, fast],
      open: open
    )
    #expect(ContinuousClock.now - started < .seconds(10))
    guard case .success(.attention) = result else {
      Issue.record("expected a location: \(result)")
      return
    }
    await controls.closeAll()
  }

  @Test
  func closedConnectionIsReopened() async throws {
    let harness = try Harness()
    let authority = Self.authority(WorkspaceID(), generation: 1)
    let connections = Mutex<[MuxConnection]>([])
    let open: GatewayWorkerControls.Open = { _ in
      let connection = try await harness.connect(.control)
      connections.withLock { $0.append(connection) }
      return connection
    }
    let controls = GatewayWorkerControls()
    _ = try #require(await controls.server(of: authority, open: open))
    let stale = try #require(connections.withLock { $0.first })
    await stale.close()
    _ = try #require(await controls.server(of: authority, open: open))
    #expect(connections.withLock { $0.count } == 2)
    await controls.closeAll()
  }

  /// An open that began before its workspace was dropped (the worker was
  /// replaced) never installs its client.
  @Test
  func openRacingADropIsDiscarded() async throws {
    let harness = try Harness()
    let workspace = WorkspaceID()
    let authority = Self.authority(workspace, generation: 1)
    let started = AsyncStream.makeStream(of: Void.self)
    let release = AsyncStream.makeStream(of: Void.self)
    let connections = Mutex<[MuxConnection]>([])
    let open: GatewayWorkerControls.Open = { _ in
      started.continuation.yield()
      for await _ in release.stream { break }
      let connection = try await harness.connect(.control)
      connections.withLock { $0.append(connection) }
      return connection
    }
    let controls = GatewayWorkerControls()
    let request = Task {
      await controls.execute(.listWorkspaces, on: authority, open: open)
    }
    for await _ in started.stream { break }
    await controls.drop(workspace)
    release.continuation.yield()
    let result = await request.value
    guard case let .failure(error) = result else {
      Issue.record("a retired open must not answer: \(result)")
      return
    }
    #expect(error.code == .connectionLost)
    #expect(await controls.cachedAuthorities.isEmpty)
    let opened = try #require(connections.withLock { $0.first })
    #expect(!(await opened.isOpen))
    await controls.closeAll()
  }
}
