import Foundation
import SwiftMuxClient
import SwiftMuxGuardian
import SwiftMuxProtocol
import Synchronization

/// One lease-free control client per worker, opened on first use, for
/// workspace-wide requests the gateway answers itself: attention metadata
/// for native control (`GatewayControlCommand.attention`) and the roaming
/// host. A client never holds a lease.
///
/// A client is pinned to the worker authority it was opened for. It is
/// reused only while that authority is still the workspace's current one
/// and the connection is open; otherwise it is replaced. An open that
/// began before its workspace was dropped (worker replaced, workspace
/// ended or gone from the directory) never installs its client.
///
/// A workspace-wide request waits for each worker at most `replyLimit`:
/// opening a client and running a command do not observe cancellation, so
/// one slow or wedged worker would otherwise hold every routed reference
/// and every merged inbox page. A worker that has not answered by then is
/// treated as unable to answer for that request.
package actor GatewayWorkerControls {
  package typealias Open =
    @Sendable (GuardianAuthority) async throws -> MuxConnection
  /// One worker's inbox page, or nil when the worker cannot answer.
  package typealias FetchInbox =
    @Sendable (GuardianAuthority, InboxQuery) async -> InboxPage?

  private struct Client {
    let authority: GuardianAuthority
    let connection: MuxConnection
  }

  private var clients: [WorkspaceID: Client] = [:]
  /// Opens in flight per workspace, with the authority each is for.
  /// Dropping a workspace (or retiring that authority) forgets the token,
  /// so an open that completes afterwards is discarded.
  private var opening: [WorkspaceID: [UUID: GuardianAuthority]] = [:]
  private var closed = false
  private var paging: GatewayInboxPaging
  private let replyLimit: Duration

  package init(
    pagingCapacity: Int = 64,
    pagingLifetime: Duration = .seconds(300),
    replyLimit: Duration = .seconds(5)
  ) {
    self.replyLimit = replyLimit
    paging = GatewayInboxPaging(
      capacity: pagingCapacity,
      lifetime: pagingLifetime
    )
  }

  /// Runs `command` on the worker `authority` names. A lost connection is
  /// dropped so the next request reconnects (to a replacement worker, if
  /// any).
  package func execute(
    _ command: MuxCommand,
    on authority: GuardianAuthority,
    open: @escaping Open
  ) async -> MuxResult {
    do {
      let connection = try await connection(for: authority, open: open)
      do { return .success(try await connection.execute(command)) } catch {
        if (error as? MuxError)?.code == .connectionLost {
          drop(authority.workspace, ifCurrent: connection)
        }
        return .failure(Self.muxError(error))
      }
    } catch { return .failure(Self.muxError(error)) }
  }

  /// Attention requests across `workers`, the directory's current worker
  /// authorities: a reference goes to the worker that recorded it (named
  /// by its service epoch); an inbox page is merged across workers.
  /// Anything else is refused. Clients of workers not listed are dropped.
  package func attention(
    _ command: MuxCommand,
    workers: [GuardianAuthority],
    open: @escaping Open
  ) async -> MuxResult {
    retain(workers)
    switch command {
    case let .inbox(query):
      return await inbox(query, workers: workers) { authority, query in
        guard
          case let .success(.inbox(page)) = await self.execute(
            .inbox(query),
            on: authority,
            open: open
          )
        else { return nil }
        return page
      }
    case let .locateAttention(reference), let .markSeen(reference),
      let .snooze(reference, _), let .markReviewed(reference):
      return await owner(reference, command, workers: workers, open: open)
    default:
      return .failure(MuxError(.invalidRequest, "not an attention request"))
    }
  }

  /// Attention lives with the worker that recorded it. Every other worker
  /// would answer for an item it does not hold (`missing`, or a no-op
  /// acknowledgement), so none of them is asked. The owner is the first
  /// worker to report the reference's epoch; the others are not awaited.
  private func owner(
    _ reference: AttentionReference,
    _ command: MuxCommand,
    workers: [GuardianAuthority],
    open: @escaping Open
  ) async -> MuxResult {
    let epoch = reference.source.serviceEpoch
    let limit = replyLimit
    let owner = await withTaskGroup(
      of: (GuardianAuthority, ServerInstanceID?).self
    ) { group in
      for authority in workers {
        group.addTask {
          // Bounded and cancellation-aware, so `cancelAll` (or a wedged
          // worker) does not hold the group.
          let server = await Self.bounded(limit) {
            await self.server(of: authority, open: open)
          }
          return (authority, server)
        }
      }
      for await (authority, server) in group where server == epoch {
        group.cancelAll()
        return authority as GuardianAuthority?
      }
      return nil
    }
    guard let owner else {
      if case .locateAttention = command {
        return .success(.attention(AttentionLocation(availability: .missing)))
      }
      return .failure(MuxError(.notFound, "attention"))
    }
    return await execute(command, on: owner, open: open)
  }

  /// One page across every worker's inbox, newest first, with a cursor
  /// for the rest (`GatewayInboxPaging`). A worker that cannot answer, or
  /// does not within `replyLimit`, is left out.
  package func inbox(
    _ query: InboxQuery,
    workers: [GuardianAuthority],
    fetch: @escaping FetchInbox
  ) async -> MuxResult {
    guard query.limit > 0 else {
      return .failure(MuxError(.invalidRequest, "page limit"))
    }
    let limit = min(query.limit, MuxLimits.standard.inboxPageSize)
    let now = ContinuousClock.now
    let start: GatewayInboxPaging.Position
    if let cursor = query.cursor {
      guard
        let position = paging.resume(cursor, section: query.section, at: now)
      else { return .failure(MuxError(.invalidRequest, "inbox cursor")) }
      // A replaced or ended worker's remaining items are left out: its
      // cursor would page another instance's inbox.
      start = position.filtered { workers.contains($0) }
    } else {
      let first = InboxQuery(section: query.section, limit: limit)
      let pages = await Self.fetchAll(
        workers.map { ($0, first) },
        limit: replyLimit,
        fetch: fetch
      )
      start = paging.begin(
        section: query.section,
        pages: workers.indices.compactMap { i in
          pages[i].map { (workers[i], $0) }
        }
      )
    }
    var position = start
    var items: [AttentionItem] = []
    while items.count < limit {
      let refill = position.lanes.indices.filter {
        position.lanes[$0].needsRefill
      }
      if !refill.isEmpty {
        let pages = await Self.fetchAll(
          refill.map { i in
            let lane = position.lanes[i]
            return (
              lane.authority,
              InboxQuery(
                section: query.section,
                cursor: lane.next,
                limit: limit
              )
            )
          },
          limit: replyLimit,
          fetch: fetch
        )
        for (k, i) in refill.enumerated() { position.lanes[i].refill(pages[k]) }
      }
      guard let item = position.takeNewest() else { break }
      items.append(item)
    }
    let next = paging.store(position, at: now)
    return .success(
      .inbox(
        InboxPage(
          items: items,
          counts: position.counts,
          revision: position.revision,
          nextCursor: next
        )
      )
    )
  }

  private static func fetchAll(
    _ requests: [(GuardianAuthority, InboxQuery)],
    limit: Duration,
    fetch: @escaping FetchInbox
  ) async -> [InboxPage?] {
    await withTaskGroup(of: (Int, InboxPage?).self) { group in
      for (i, request) in requests.enumerated() {
        group.addTask {
          (i, await bounded(limit) { await fetch(request.0, request.1) })
        }
      }
      var pages = [InboxPage?](repeating: nil, count: requests.count)
      for await (i, page) in group { pages[i] = page }
      return pages
    }
  }

  package func server(
    of authority: GuardianAuthority,
    open: @escaping Open
  ) async -> ServerInstanceID? {
    guard let connection = try? await connection(for: authority, open: open)
    else { return nil }
    return await connection.welcome?.server
  }

  private func connection(
    for authority: GuardianAuthority,
    open: @escaping Open
  ) async throws -> MuxConnection {
    guard !closed else {
      throw MuxError(.connectionLost, "gateway worker controls closed")
    }
    let workspace = authority.workspace
    if let client = clients[workspace] {
      if client.authority == authority, await client.connection.isOpen {
        return client.connection
      }
      // Another worker now owns the workspace, or the connection closed.
      drop(workspace, ifCurrent: client.connection)
    }
    let token = UUID()
    opening[workspace, default: [:]][token] = authority
    let opened: MuxConnection
    do { opened = try await open(authority) } catch {
      finishOpening(workspace, token)
      throw error
    }
    guard !closed, finishOpening(workspace, token) else {
      await opened.close()
      throw MuxError(.connectionLost, "worker control client was retired")
    }
    if let raced = clients[workspace], raced.authority == authority,
      await raced.connection.isOpen
    {
      await opened.close()
      return raced.connection
    }
    if let stale = clients[workspace]?.connection {
      Task { await stale.close() }
    }
    clients[workspace] = Client(authority: authority, connection: opened)
    return opened
  }

  /// Whether `token`'s open is still wanted; forgets it either way.
  @discardableResult
  private func finishOpening(_ workspace: WorkspaceID, _ token: UUID) -> Bool {
    guard opening[workspace]?.removeValue(forKey: token) != nil else {
      return false
    }
    if opening[workspace]?.isEmpty == true { opening[workspace] = nil }
    return true
  }

  /// Forgets `workspace`'s client and any open in flight for it (its
  /// worker was replaced or ended).
  package func drop(_ workspace: WorkspaceID) {
    opening[workspace] = nil
    guard let client = clients.removeValue(forKey: workspace) else { return }
    Task { await client.connection.close() }
  }

  private func drop(
    _ workspace: WorkspaceID,
    ifCurrent connection: MuxConnection
  ) {
    guard clients[workspace]?.connection === connection else { return }
    clients[workspace] = nil
    Task { await connection.close() }
  }

  /// Drops every client (and open in flight) whose workspace is not among
  /// `workers` or whose worker is not the one named there.
  package func retain(_ workers: [GuardianAuthority]) {
    let current = Dictionary(
      workers.map { ($0.workspace, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    for (workspace, client) in clients
    where current[workspace] != client.authority { drop(workspace) }
    for (workspace, tokens) in opening {
      let wanted = tokens.filter { current[workspace] == $0.value }
      opening[workspace] = wanted.isEmpty ? nil : wanted
    }
  }

  /// Cached clients by workspace (tests).
  package var cachedAuthorities: [WorkspaceID: GuardianAuthority] {
    clients.mapValues(\.authority)
  }

  package func closeAll() async {
    closed = true
    opening = [:]
    let all = clients.values
    clients = [:]
    for client in all { await client.connection.close() }
  }

  /// `operation`'s answer, or nil once `limit` passes or the caller is
  /// cancelled. The operation is then cancelled but not awaited: it
  /// finishes (or not) on its own, and its answer is discarded.
  private static func bounded<Value: Sendable>(
    _ limit: Duration,
    _ operation: @escaping @Sendable () async -> Value?
  ) async -> Value? {
    let race = BoundedReply<Value>()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        race.start(continuation, limit: limit, operation: operation)
      }
    } onCancel: {
      race.finish(nil)
    }
  }

  private static func muxError(_ error: any Error) -> MuxError {
    (error as? MuxError) ?? MuxError(.connectionLost, "\(error)")
  }
}

/// The first of an operation's answer, its time limit, or cancellation.
private final class BoundedReply<Value: Sendable>: Sendable {
  private struct State {
    var continuation: CheckedContinuation<Value?, Never>?
    var finished = false
    var tasks: [Task<Void, Never>] = []
  }

  private let state = Mutex(State())

  func start(
    _ continuation: CheckedContinuation<Value?, Never>,
    limit: Duration,
    operation: @escaping @Sendable () async -> Value?
  ) {
    let cancelled = state.withLock { state in
      if !state.finished { state.continuation = continuation }
      return state.finished
    }
    guard !cancelled else {
      continuation.resume(returning: nil)
      return
    }
    let tasks = [
      Task { self.finish(await operation()) },
      Task {
        try? await Task.sleep(for: limit)
        self.finish(nil)
      },
    ]
    let finished = state.withLock { state in
      if !state.finished { state.tasks = tasks }
      return state.finished
    }
    if finished { for task in tasks { task.cancel() } }
  }

  func finish(_ value: Value?) {
    let (continuation, tasks) = state.withLock { state in
      guard !state.finished else {
        return (CheckedContinuation<Value?, Never>?.none, [Task<Void, Never>]())
      }
      state.finished = true
      defer {
        state.continuation = nil
        state.tasks = []
      }
      return (state.continuation, state.tasks)
    }
    continuation?.resume(returning: value)
    for task in tasks { task.cancel() }
  }
}
