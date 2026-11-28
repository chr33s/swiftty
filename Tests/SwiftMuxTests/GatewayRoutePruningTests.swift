import Foundation
@testable import SwiftMuxGateway
@testable import SwiftMuxGuardian
import SwiftMuxProtocol
import Testing

/// Which native routes pruning keeps (GatewayNativeRoutes.keeps).
struct GatewayRoutePruningTests {
  let workspace = WorkspaceID()
  let incarnation = UUID()

  func authority(_ generation: UInt64) -> GuardianAuthority {
    GuardianAuthority(
      incarnation: incarnation,
      workspace: workspace,
      generation: generation
    )
  }

  func record(
    _ generation: UInt64,
    _ state: GatewayWorkspaceDirectory.State
  ) -> GatewayWorkspaceDirectory.Record {
    GatewayWorkspaceDirectory.Record(
      inventory: GuardianWorkspaceInventory(
        authority: authority(generation),
        available: true,
        worker: nil,
        panes: []
      ),
      state: state,
      graph: nil,
      lastKnownSummary: nil
    )
  }

  func keeps(
    _ generation: UInt64,
    migrating: Bool = false,
    migratedAt: ContinuousClock.Instant? = nil,
    now: ContinuousClock.Instant = .now,
    _ records: [GatewayWorkspaceDirectory.Record]
  ) -> Bool {
    GatewayNativeRoutes.keeps(
      authority: authority(generation),
      migrating: migrating,
      migratedAt: migratedAt,
      now: now,
      records: records
    )
  }

  /// Regression: an aborted replacement re-pins the route to a fresh
  /// authority, and the next poll rebuilds that record as discovering.
  /// Pruning then closed the route and every frontend relay on it
  /// (MigrationTests.aFrontendStaysConnectedThroughAnAbort, ~1 in 10).
  @Test
  func `a route survives rediscovery under its own authority`() {
    #expect(keeps(3, [record(3, .discovering)]))
  }

  @Test
  func `an available record under the route's authority keeps it`() {
    #expect(keeps(3, [record(3, .empty), record(3, .available(.fixture))]))
  }

  @Test
  func `replaced, unavailable, empty or missing records prune it`() {
    #expect(!keeps(3, [record(4, .available(.fixture))]))
    #expect(!keeps(3, [record(4, .discovering)]))
    #expect(!keeps(3, [record(3, .unavailable(MuxError(.notFound, "gone")))]))
    #expect(!keeps(3, [record(3, .empty)]))
    #expect(!keeps(3, []))
  }

  @Test
  func `a running transaction keeps it`() {
    #expect(keeps(3, migrating: true, [record(4, .available(.fixture))]))
  }

  @Test
  func `a released route is kept only while its candidate publishes`() {
    let released = ContinuousClock.now
    #expect(
      keeps(
        3,
        migratedAt: released,
        now: released + .seconds(9),
        [record(4, .starting)]
      )
    )
    #expect(
      !keeps(
        3,
        migratedAt: released,
        now: released + .seconds(11),
        [record(4, .starting)]
      )
    )
    #expect(!keeps(3, migratedAt: released, now: released + .seconds(1), []))
  }
}

extension WorkspaceSummary {
  fileprivate static let fixture = WorkspaceSummary(
    id: WorkspaceID(),
    name: "w",
    tabCount: 1,
    paneCount: 1,
    createdAt: Date(timeIntervalSince1970: 0),
    isAttached: false
  )
}
