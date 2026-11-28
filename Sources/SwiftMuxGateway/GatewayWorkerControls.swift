import Foundation
import SwiftMuxClient
import SwiftMuxProtocol

/// One lease-free control client per worker, opened on first use, for
/// workspace-wide requests the gateway answers itself: attention metadata
/// for native control (`GatewayControlCommand.attention`) and the roaming
/// host. A client never holds a lease. It is dropped when its worker is
/// replaced or its workspace ends, and reopened on next use.
package actor GatewayWorkerControls {
  package typealias Open = @Sendable (WorkspaceID) async throws -> MuxConnection
  private var clients: [WorkspaceID: MuxConnection] = [:]
  private var closed = false

  package init() {}

  /// Runs `command` on `workspace`'s worker. A lost connection is dropped
  /// so the next request reconnects (to a replacement worker, if any).
  package func execute(
    _ command: MuxCommand,
    in workspace: WorkspaceID,
    open: @escaping Open
  ) async -> MuxResult {
    do {
      let connection = try await connection(for: workspace, open: open)
      do { return .success(try await connection.execute(command)) } catch {
        if (error as? MuxError)?.code == .connectionLost { drop(workspace) }
        return .failure(Self.muxError(error))
      }
    } catch { return .failure(Self.muxError(error)) }
  }

  /// Attention requests: a reference goes to the worker that recorded it
  /// (named by its service epoch); an inbox page is merged across workers.
  /// Anything else is refused.
  package func attention(
    _ command: MuxCommand,
    workspaces: [WorkspaceID],
    open: @escaping Open
  ) async -> MuxResult {
    switch command {
    case let .inbox(query):
      return await inbox(query, workspaces: workspaces, open: open)
    case let .locateAttention(reference), let .markSeen(reference),
      let .snooze(reference, _), let .markReviewed(reference):
      return await owner(reference, command, workspaces: workspaces, open: open)
    default:
      return .failure(MuxError(.invalidRequest, "not an attention request"))
    }
  }

  /// Attention lives with the worker that recorded it. Every other worker
  /// would answer for an item it does not hold (`missing`, or a no-op
  /// acknowledgement), so none of them is asked.
  private func owner(
    _ reference: AttentionReference,
    _ command: MuxCommand,
    workspaces: [WorkspaceID],
    open: @escaping Open
  ) async -> MuxResult {
    let epoch = reference.source.serviceEpoch
    let servers = await withTaskGroup(of: (WorkspaceID, ServerInstanceID?).self)
    { group in
      for workspace in workspaces {
        group.addTask {
          (workspace, await self.server(of: workspace, open: open))
        }
      }
      var found: [WorkspaceID: ServerInstanceID] = [:]
      for await (workspace, server) in group { found[workspace] = server }
      return found
    }
    guard let workspace = servers.first(where: { $0.value == epoch })?.key
    else {
      if case .locateAttention = command {
        return .success(.attention(AttentionLocation(availability: .missing)))
      }
      return .failure(MuxError(.notFound, "attention"))
    }
    return await execute(command, in: workspace, open: open)
  }

  /// One page across every worker's inbox, newest first, asked of all
  /// workers at once. Paging across workers is not supported: the merged
  /// page has no next cursor. A worker that cannot answer is left out.
  private func inbox(
    _ query: InboxQuery,
    workspaces: [WorkspaceID],
    open: @escaping Open
  ) async -> MuxResult {
    var single = query
    single.cursor = nil
    let request = single
    let pages = await withTaskGroup(of: InboxPage?.self) { group in
      for workspace in workspaces {
        group.addTask {
          guard
            case let .success(.inbox(page)) = await self.execute(
              .inbox(request),
              in: workspace,
              open: open
            )
          else { return nil }
          return page
        }
      }
      var pages: [InboxPage] = []
      for await page in group { if let page { pages.append(page) } }
      return pages
    }
    var items: [AttentionItem] = []
    var counts = InboxCounts()
    var revision: UInt64 = 0
    for page in pages {
      items += page.items
      counts.needsYou += page.counts.needsYou
      counts.results += page.counts.results
      revision = max(revision, page.revision)
    }
    items.sort { $0.updatedAt > $1.updatedAt }
    return .success(
      .inbox(
        InboxPage(
          items: Array(items.prefix(max(query.limit, 1))),
          counts: counts,
          revision: revision,
          nextCursor: nil
        )
      )
    )
  }

  private func server(
    of workspace: WorkspaceID,
    open: @escaping Open
  ) async -> ServerInstanceID? {
    guard let connection = try? await connection(for: workspace, open: open)
    else { return nil }
    return await connection.welcome?.server
  }

  private func connection(
    for workspace: WorkspaceID,
    open: @escaping Open
  ) async throws -> MuxConnection {
    guard !closed else {
      throw MuxError(.connectionLost, "gateway worker controls closed")
    }
    if let client = clients[workspace] { return client }
    let client = try await open(workspace)
    if closed || clients[workspace] != nil {
      await client.close()
      if let raced = clients[workspace] { return raced }
      throw MuxError(.connectionLost, "gateway worker controls closed")
    }
    clients[workspace] = client
    return client
  }

  /// Forgets `workspace`'s client (its worker was replaced or ended).
  package func drop(_ workspace: WorkspaceID) {
    guard let client = clients.removeValue(forKey: workspace) else { return }
    Task { await client.close() }
  }

  package func closeAll() async {
    closed = true
    let all = clients.values
    clients = [:]
    for client in all { await client.close() }
  }

  private static func muxError(_ error: any Error) -> MuxError {
    (error as? MuxError) ?? MuxError(.connectionLost, "\(error)")
  }
}
