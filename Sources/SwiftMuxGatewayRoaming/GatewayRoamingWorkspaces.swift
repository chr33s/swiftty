#if os(macOS)
import Dispatch
import Foundation
import ScreenProtocol
import SessionCore
import SwiftMuxClient
import SwiftMuxGateway
import SwiftMuxProtocol
import Synchronization
import TerminalHost

/// The roaming host's view of a durable gateway: each roaming workspace is
/// a guardian-supervised worker. Sessions drive their worker directly
/// (`SMXRoamingMux`) with remote trust; workspace-wide requests go to each
/// gateway's lease-free worker control clients (`GatewayRuntime`).
package final class GatewayRoamingWorkspaces: RoamingWorkspaces {
  private let runtime: GatewayRuntime
  /// Session connections per workspace, dropped when its worker is replaced.
  private let sessions = Mutex<[WorkspaceID: [WeakMux]]>([:])
  package let instance: SwiftMuxProtocol.ServerInstanceID
  package let initialFloor: RoamingSession.Floor

  /// Grants are bound to the guardian incarnation: a gateway restart keeps
  /// them, a guardian restart (which ends every session) does not.
  package static func make(
    runtime: GatewayRuntime,
    now: Date = Date()
  ) async throws -> GatewayRoamingWorkspaces {
    guard let incarnation = await runtime.guardianIncarnation else {
      throw MuxError(.connectionLost, "no guardian incarnation")
    }
    let workspaces = GatewayRoamingWorkspaces(
      runtime: runtime,
      instance: SwiftMuxProtocol.ServerInstanceID(rawValue: incarnation),
      initialFloor: Self.floor(at: now)
    )
    await runtime.setMigrationHandler { [weak workspaces] workspace in
      await workspaces?.workerReplaced(workspace)
    }
    return workspaces
  }

  /// Sessions outlive this gateway, but their epoch and revision counters
  /// do not: start each new session above anything a client of an earlier
  /// gateway run could have seen. Counters advance far slower than once
  /// per microsecond, so microseconds since 2001 always lie above them.
  static func floor(at now: Date) -> RoamingSession.Floor {
    let base = UInt64(max(0, now.timeIntervalSinceReferenceDate) * 1_000_000)
    var floor = RoamingSession.Floor()
    floor.epoch = base
    floor.screenRevision = base
    floor.resizeRevision = base
    return floor
  }

  private init(
    runtime: GatewayRuntime,
    instance: SwiftMuxProtocol.ServerInstanceID,
    initialFloor: RoamingSession.Floor
  ) {
    self.runtime = runtime
    self.instance = instance
    self.initialFloor = initialFloor
  }

  package var pendingControlRequestCount: Int { 0 }

  /// Items name their workers' epochs, not the guardian incarnation, and
  /// `GatewayWorkerControls` routes a reference by its epoch.
  package var attentionEpochsPerReference: Bool { true }

  /// The runtime owns the worker control clients and closes them.
  package func close() {}

  // MARK: Workspaces

  /// Returns once frontends can find the workspace: a session's attach and
  /// the registry's sweep both look it up straight away.
  package func create(
    _ request: NewWorkspaceRequest
  ) async -> Result<WorkspaceID, MuxError> {
    let id = WorkspaceID()
    do {
      _ = try await runtime.createWorkspace(id, request: request)
      try await runtime.waitUntilAvailable(id)
      return .success(id)
    } catch { return .failure(Self.muxError(error)) }
  }

  package func control(_ command: MuxCommand) async -> MuxResult {
    switch command {
    case .listWorkspaces: return .success(.workspaces(await runtime.summaries))
    case let .endWorkspace(.id(workspace), _):
      do {
        try await runtime.endWorkspace(.id(workspace))
        return .success(.ok)
      } catch { return .failure(Self.muxError(error)) }
    case .inbox, .locateAttention, .markSeen, .snooze, .markReviewed:
      // Attention lives with the worker that recorded it.
      return await runtime.attentionControl(command)
    default:
      return .failure(
        MuxError(.invalidRequest, "not a roaming gateway request")
      )
    }
  }

  package func endIfUnused(
    _ workspace: WorkspaceID,
    onlyIfExited: Bool
  ) async -> Bool {
    let checked = await execute(
      .endWorkspaceIfUnused(workspace, onlyIfExited: onlyIfExited),
      in: workspace
    )
    guard case .success = checked else { return false }
    // The worker ended its workspace; retire the worker process too.
    try? await runtime.endWorkspace(.id(workspace))
    return true
  }

  // MARK: Sessions

  package func makeMux(
    workspace: WorkspaceID,
    queue: DispatchQueue
  ) -> any RoamingMux {
    let runtime = runtime
    let mux = SMXRoamingMux(queue: queue) {
      try await runtime.connectWorker(
        for: workspace,
        role: .controller,
        frontend: .native,
        transport: .remote,
        // Roaming clients may draw kitty graphics
        // (docs/specs/graphics.md §16).
        capabilities: ClientCapabilities.supported.union(.images)
      )
    }
    sessions.withLock { all in
      all[workspace, default: []].removeAll { $0.value == nil }
      all[workspace, default: []].append(WeakMux(mux))
    }
    return mux
  }

  package func sessionChanged(
    _ id: String,
    workspace: WorkspaceID,
    state: String
  ) {
    let command = MuxCommand.roamingSessionChanged(
      id: id,
      workspace: workspace,
      state: state
    )
    Task { _ = await self.execute(command, in: workspace) }
  }

  /// The workspace's processes moved to another worker: sessions of the
  /// retired one reattach (the runtime reopens its control clients).
  func workerReplaced(_ workspace: WorkspaceID) async {
    let replaced = sessions.withLock { $0.removeValue(forKey: workspace) }
    for mux in replaced ?? [] {
      mux.value?.invalidate("workspace moved to another worker")
    }
  }

  private func execute(
    _ command: MuxCommand,
    in workspace: WorkspaceID
  ) async -> MuxResult { await runtime.workerControl(command, in: workspace) }

  private static func muxError(_ error: any Error) -> MuxError {
    (error as? MuxError) ?? MuxError(.connectionLost, "\(error)")
  }
}

private struct WeakMux: Sendable {
  private let box: Box
  init(_ value: SMXRoamingMux) { box = Box(value) }
  var value: SMXRoamingMux? { box.value }

  /// Sendable: `value` is a weak reference, which the runtime reads and
  /// clears atomically; it is assigned only in `init` and never retains
  /// the mux, whose own queue confines its state.
  private final class Box: @unchecked Sendable {
    weak var value: SMXRoamingMux?
    init(_ value: SMXRoamingMux) { self.value = value }
  }
}

#endif
