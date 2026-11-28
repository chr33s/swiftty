import Foundation
import SwiftMuxClient
import SwiftMuxProtocol
import Synchronization
import Testing

/// Installer ordering (docs/specs/durability.md §9, UA8) against recorded
/// fakes: empty-state barrier, End confirmation, rollback of a failed first
/// install, guardian maintenance, uninstall and startup reporting.
@Suite(.serialized)
struct DurableInstallationTests {
  final class World: @unchecked Sendable {
    let log = Mutex<[String]>([])
    let state = Mutex(
      (
        guardianUp: false, gatewayUp: false, incarnation: UUID(),
        durableWorkspaces: 0, failGateway: false, updatePending: false,
        maintenance: false, failGuardian: false
      )
    )
    func note(_ entry: String) { log.withLock { $0.append(entry) } }
    var entries: [String] { log.withLock { $0 } }
  }

  struct Agent: DurableAgent {
    let world: World
    let name: String
    func register() async throws {
      world.note("\(name).register")
      try world.state.withLock { state in
        if name == "guardian" {
          if state.failGuardian {
            state.failGuardian = false
            throw MuxError(.launchFailed, "guardian registration failed")
          }
          state.guardianUp = true
          state.incarnation = UUID()  // A fresh guardian process.
        } else {
          if state.failGateway {
            throw MuxError(.launchFailed, "gateway registration failed")
          }
          state.gatewayUp = true
        }
      }
    }
    func unregister() async throws {
      world.note("\(name).unregister")
      world.state.withLock { state in
        if name == "guardian" {
          state.guardianUp = false
          state.durableWorkspaces = 0  // Its PTYs end with it.
        } else {
          state.gatewayUp = false
        }
      }
    }
  }

  struct Status: DurableStatus {
    let world: World
    func installation() async throws -> GatewayInstallationStatus? {
      world.state.withLock { state in
        guard state.guardianUp, state.gatewayUp else { return nil }
        return GatewayInstallationStatus(
          guardianIncarnation: state.incarnation,
          workspaces: state.durableWorkspaces,
          updatePending: state.updatePending
        )
      }
    }
    func endAll() async throws {
      world.note("durable.endAll")
      world.state.withLock { $0.durableWorkspaces = 0 }
    }
    func setMaintenance(_ on: Bool) async throws {
      // Like the real gateway: maintenance needs a reachable gateway.
      guard world.state.withLock({ $0.gatewayUp }) else {
        throw MuxError(.notAttached, "the gateway is unreachable")
      }
      world.note("maintenance(\(on))")
      world.state.withLock { $0.maintenance = on }
    }
  }

  /// The running gateway's side: hands over unless told to defer; the
  /// candidate finishes only when `candidateFinishes`.
  struct Updating: GatewayUpdating {
    let world: World
    let defers: Bool
    func prepareUpdate(
      _ request: GatewayUpdateRequest
    ) async throws -> GatewayUpdateResult {
      world.note("prepare")
      if defers { return .deferred(MuxError(.incompatibleVersion, "no")) }
      world.state.withLock { $0.updatePending = true }
      return .handedOver(build: "2")
    }
  }

  private func update(
    _ world: World,
    _ install: DurableInstallation,
    defers: Bool = false,
    candidateFinishes: Bool
  ) async throws -> DurableInstallation.GatewayUpdate {
    try await install.updateGateway(
      GatewayUpdateRequest(
        candidate: "/c",
        workerBuild: nil,
        workerProtocol: nil
      ),
      through: Updating(world: world, defers: defers),
      agent: Agent(world: world, name: "gateway"),
      install: {
        world.note("swap")
        if candidateFinishes {
          world.state.withLock { $0.updatePending = false }
        }
        return {
          world.note("restore")
          world.state.withLock { $0.updatePending = false }
        }
      },
      settle: .milliseconds(300)
    )
  }

  @Test
  func aGatewayUpdateSwapsAfterHandoverAndRollsBackIfUnfinished() async throws {
    let world = World()
    let dir = root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let install = installer(world, dir)
    _ = try await install.install()
    world.log.withLock { $0.removeAll() }
    #expect(
      try await update(world, install, candidateFinishes: true)
        == .updated(build: "2")
    )
    #expect(
      world.entries == [
        "prepare", "gateway.unregister", "swap", "gateway.register",
      ]
    )
    world.log.withLock { $0.removeAll() }
    #expect(
      try await update(world, install, candidateFinishes: false)
        == .rolledBack(build: "2")
    )
    #expect(
      world.entries == [
        "prepare", "gateway.unregister", "swap", "gateway.register",
        "gateway.unregister", "restore", "gateway.register",
      ]
    )
    world.log.withLock { $0.removeAll() }
    guard
      case .deferred = try await update(
        world,
        install,
        defers: true,
        candidateFinishes: true
      )
    else {
      Issue.record("incompatible update was not deferred")
      return
    }
    #expect(world.entries == ["prepare"])
  }

  private func installer(_ world: World, _ root: URL) -> DurableInstallation {
    DurableInstallation(
      guardian: Agent(world: world, name: "guardian"),
      gateway: Agent(world: world, name: "gateway"),
      status: Status(world: world),
      record: root.appendingPathComponent("install.json"),
      settle: .seconds(2),
      poll: .milliseconds(5)
    )
  }

  private func root() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "durable-install-\(UUID().uuidString)"
    )
  }

  private func confirming(
    _ world: World,
    _ answer: Bool
  ) -> DurableInstallation.Confirm {
    { count in
      world.note("confirm(\(count))")
      return answer
    }
  }

  @Test
  func firstInstallRegistersTheGuardianThenTheGateway() async throws {
    let world = World()
    let dir = root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let outcome = try await installer(world, dir).install()
    guard case .installed = outcome else {
      Issue.record("\(outcome)")
      return
    }
    #expect(world.entries == ["guardian.register", "gateway.register"])
    #expect(try await installer(world, dir).startup() != .notInstalled)
    // Never twice: an installed topology changes only by update or
    // maintenance.
    await #expect(throws: MuxError.self) {
      _ = try await installer(world, dir).install()
    }
  }

  @Test
  func aFailedFirstInstallLeavesNothingRegistered() async throws {
    let world = World()
    world.state.withLock { $0.failGateway = true }
    let dir = root()
    defer { try? FileManager.default.removeItem(at: dir) }
    await #expect(throws: MuxError.self) {
      _ = try await installer(world, dir).install()
    }
    #expect(
      world.entries == [
        "guardian.register", "gateway.register", "gateway.unregister",
        "guardian.unregister",
      ]
    )
    #expect(try await installer(world, dir).startup() == .notInstalled)
  }

  @Test
  func guardianMaintenanceIsBehindTheEmptyStateBarrier() async throws {
    let world = World()
    let dir = root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let install = installer(world, dir)
    guard case let .installed(first) = try await install.install() else {
      return
    }
    world.state.withLock { $0.durableWorkspaces = 2 }
    world.log.withLock { $0.removeAll() }
    // Declined: every session and agent stays.
    #expect(
      try await install.maintainGuardian(
        confirm: confirming(world, false),
        replace: { world.note("replace") }
      ) == .declined(workspaces: 2)
    )
    // Creation closed first; reopened when declined.
    #expect(
      world.entries == [
        "maintenance(true)", "confirm(2)", "maintenance(false)",
      ]
    )
    #expect(world.state.withLock { !$0.maintenance })
    world.log.withLock { $0.removeAll() }
    let outcome = try await install.maintainGuardian(
      confirm: confirming(world, true),
      replace: { world.note("replace") }
    )
    guard case let .maintained(second) = outcome else {
      Issue.record("\(outcome)")
      return
    }
    #expect(second != first)
    #expect(
      world.entries == [
        "maintenance(true)", "confirm(2)", "durable.endAll",
        "gateway.unregister", "guardian.unregister", "replace",
        "guardian.register", "gateway.register",
      ]
    )
    #expect(try await install.startup() == .running(guardian: second))
  }

  @Test
  func uninstallEndsConfirmedSessionsAndRemovesBothAgents() async throws {
    let world = World()
    let dir = root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let install = installer(world, dir)
    _ = try await install.install()
    world.state.withLock { $0.durableWorkspaces = 1 }
    world.log.withLock { $0.removeAll() }
    #expect(
      try await install.uninstall(confirm: confirming(world, true))
        == .uninstalled
    )
    #expect(
      world.entries == [
        "maintenance(true)", "confirm(1)", "durable.endAll",
        "gateway.unregister", "guardian.unregister",
      ]
    )
    #expect(try await install.startup() == .notInstalled)
  }

  /// An unreachable gateway blocks the ordinary uninstall (there is no
  /// barrier to take); `force` unregisters both agents directly.
  @Test
  func forcedUninstallRemovesBothAgentsWhenTheGatewayIsUnreachable()
    async throws
  {
    let world = World()
    let dir = root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let install = installer(world, dir)
    _ = try await install.install()
    world.state.withLock { $0.gatewayUp = false }
    #expect(try await install.startup() == .unavailable)
    world.log.withLock { $0.removeAll() }
    await #expect(throws: MuxError.self) {
      _ = try await install.uninstall(confirm: confirming(world, true))
    }
    #expect(!world.entries.contains { $0.hasSuffix(".unregister") })
    world.log.withLock { $0.removeAll() }
    #expect(
      try await install.uninstall(confirm: confirming(world, true), force: true)
        == .uninstalled
    )
    // No barrier, no confirmation count: nothing can be asked of the gateway.
    #expect(world.entries == ["gateway.unregister", "guardian.unregister"])
    #expect(world.state.withLock { !$0.guardianUp && !$0.gatewayUp })
    #expect(try await install.startup() == .notInstalled)
  }

  /// `force` never bypasses a reachable gateway's barrier.
  @Test
  func forcedUninstallStillUsesTheBarrierWhenTheGatewayIsReachable()
    async throws
  {
    let world = World()
    let dir = root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let install = installer(world, dir)
    _ = try await install.install()
    world.state.withLock { $0.durableWorkspaces = 1 }
    world.log.withLock { $0.removeAll() }
    #expect(
      try await install.uninstall(
        confirm: confirming(world, false),
        force: true
      ) == .declined(workspaces: 1)
    )
    #expect(
      world.entries == [
        "maintenance(true)", "confirm(1)", "maintenance(false)",
      ]
    )
    #expect(world.state.withLock { $0.guardianUp && $0.gatewayUp })
  }

  /// A failed forced unregistration still attempts the other agent and
  /// keeps the record, so the uninstaller can report and retry.
  @Test
  func aFailedForcedUninstallKeepsTheRecord() async throws {
    let world = World()
    let dir = root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let failing = DurableInstallation(
      guardian: Agent(world: world, name: "guardian"),
      gateway: FailingAgent(world: world),
      status: Status(world: world),
      record: dir.appendingPathComponent("install.json"),
      settle: .seconds(2),
      poll: .milliseconds(5)
    )
    _ = try await installer(world, dir).install()
    world.state.withLock { $0.gatewayUp = false }
    world.log.withLock { $0.removeAll() }
    await #expect(throws: MuxError.self) {
      _ = try await failing.uninstall(
        confirm: confirming(world, true),
        force: true
      )
    }
    #expect(world.entries == ["gateway.unregister", "guardian.unregister"])
    #expect(try await failing.startup() == .interrupted(.maintaining))
  }

  struct FailingAgent: DurableAgent {
    let world: World
    func register() async throws {}
    func unregister() async throws {
      world.note("gateway.unregister")
      throw MuxError(.launchFailed, "unregister failed")
    }
  }

  /// Maintenance that fails after the agents came down restores them.
  @Test
  func aFailedMaintenanceBringsTheAgentsBack() async throws {
    let world = World()
    let dir = root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let install = installer(world, dir)
    _ = try await install.install()
    world.log.withLock { $0.removeAll() }
    world.state.withLock { $0.failGuardian = true }
    await #expect(throws: MuxError.self) {
      _ = try await install.maintainGuardian(
        confirm: confirming(world, true),
        replace: { world.note("replace") }
      )
    }
    #expect(
      world.entries == [
        "maintenance(true)", "gateway.unregister", "guardian.unregister",
        "replace", "guardian.register", "guardian.register", "gateway.register",
      ]
    )
    #expect(world.state.withLock { $0.guardianUp && $0.gatewayUp })
    guard case .running = try await install.startup() else {
      Issue.record("agents were not restored")
      return
    }
  }

  /// A swap that fails leaves the retained gateway registered; it finishes
  /// the plan as a rollback.
  @Test
  func aFailedGatewaySwapReregistersTheRetainedGateway() async throws {
    let world = World()
    let dir = root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let install = installer(world, dir)
    _ = try await install.install()
    world.log.withLock { $0.removeAll() }
    await #expect(throws: MuxError.self) {
      _ = try await install.updateGateway(
        GatewayUpdateRequest(
          candidate: "/c",
          workerBuild: nil,
          workerProtocol: nil
        ),
        through: Updating(world: world, defers: false),
        agent: Agent(world: world, name: "gateway"),
        install: {
          world.note("swap failed")
          // The retained gateway finishes the plan once registered again.
          world.state.withLock { $0.updatePending = false }
          throw MuxError(.invalidRequest, "rename failed")
        },
        settle: .milliseconds(300)
      )
    }
    #expect(
      world.entries == [
        "prepare", "gateway.unregister", "swap failed", "gateway.register",
      ]
    )
    #expect(world.state.withLock { $0.gatewayUp })
  }

  @Test
  func aGuardianRestartIsReportedAsEndedSessionsNeverRestored() async throws {
    let world = World()
    let dir = root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let install = installer(world, dir)
    guard case let .installed(first) = try await install.install() else {
      return
    }
    // Reboot: launchd starts a fresh guardian with no sessions.
    let rebooted = UUID()
    world.state.withLock {
      $0.incarnation = rebooted
      $0.durableWorkspaces = 0
    }
    #expect(
      try await install.startup()
        == .sessionsEnded(previous: first, guardian: rebooted)
    )
    #expect(try await install.startup() == .running(guardian: rebooted))
    // An unreachable gateway is reported, not replaced by a local shell.
    world.state.withLock { $0.gatewayUp = false }
    #expect(try await install.startup() == .unavailable)
  }
}
