import Foundation
import SwiftMuxProtocol

/// `swmux open` (docs/specs/swiftmux.md §14.2): resume the oldest free
/// workspace of an origin, else create one. The worker's lease decides
/// races: a workspace another `open` attached first refuses this one, which
/// tries the next, and creates only when none is left. The gateway admits a
/// few creations at a time and refuses the rest before creating anything
/// (`resourceLimit`); those wait and try again.
public enum GuestOpen {
  public enum Outcome<Attached: Sendable>: Sendable {
    case resumed(WorkspaceID, Attached)
    case created(WorkspaceID, Attached)
  }

  /// Free workspaces of `origin`, oldest first: available, no controller,
  /// at least one live pane.
  public static func free(
    _ records: [GatewayWorkspaceRecord],
    origin: WorkspaceOrigin
  ) -> [WorkspaceID] {
    records.compactMap { record -> (WorkspaceID, Date)? in
      guard case .available = record.state, let summary = record.summary,
        summary.origin == origin, !summary.isAttached,
        (summary.livePaneCount ?? 1) > 0
      else { return nil }
      return (record.workspace, summary.createdAt)
    }
    .sorted { $0.1 < $1.1 }.map(\.0)
  }

  /// Tries `candidates` in order with `attach` (nil when refused), then
  /// creates with `create`, retrying capacity refusals until `deadline`.
  public static func open<Attached: Sendable>(
    candidates: [WorkspaceID],
    attach: (WorkspaceID) async -> Attached?,
    create: () async throws -> WorkspaceID,
    deadline: ContinuousClock.Instant = .now + .seconds(60),
    backoff: @Sendable () -> Duration = {
      .milliseconds(Int.random(in: 150 ... 450))
    },
    isolation: isolated (any Actor)? = #isolation
  ) async throws -> Outcome<Attached> {
    for id in candidates {
      if let attached = await attach(id) { return .resumed(id, attached) }
    }
    while true {
      do {
        let id = try await create()
        guard let attached = await attach(id) else {
          throw MuxError(.leaseHeld, "workspace \(id) was taken")
        }
        return .created(id, attached)
      } catch let error as MuxError
        where error.code == .resourceLimit && ContinuousClock.now < deadline
      { try await Task.sleep(for: backoff()) }
    }
  }
}
