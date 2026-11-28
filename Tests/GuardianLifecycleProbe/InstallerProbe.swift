import Darwin
import Foundation
import SwiftMuxClient
import SwiftMuxProtocol
import SwiftMuxService

/// Qualification of the durable installer (spec.durability.md §9, UA8) with
/// isolated fixture agents. Each helper bundle registers its own agent, as
/// the production helpers do.
extension GuardianLifecycleProbe {
  /// `durable-install ACTION GUARDIAN-APP GATEWAY-APP CONTROL-SERVICE RECORD
  /// confirm|decline [CANDIDATE]`
  static func durableInstall(_ args: [String]) async throws {
    guard args.count >= 2, args.count == (args[1] == "update-gateway" ? 8 : 7),
      ["install", "maintain", "uninstall", "startup", "update-gateway"]
        .contains(args[1]),
      args[4].hasPrefix("com.chr33s.swiftty.durability-probe."),
      ["confirm", "decline"].contains(args[6])
    else { throw MuxError(.invalidRequest, "invalid installer arguments") }
    // The production adapters: each helper registers its own agent; status
    // comes from the gateway's native control.
    func helper(_ path: String) -> HelperProcessAgent {
      HelperProcessAgent(
        executable: URL(fileURLWithPath: path)
          .appendingPathComponent("Contents/MacOS/probe")
      )
    }
    let installer = DurableInstallation(
      guardian: helper(args[2]),
      gateway: helper(args[3]),
      status: GatewayControlStatus(
        controlService: args[4],
        peerRequirement: try PeerSigningPolicy.requirementForCurrentProcess()
      ),
      record: URL(fileURLWithPath: args[5])
    )
    let answer = args[6] == "confirm"
    let confirm: DurableInstallation.Confirm = { _ in answer }
    let summary: String
    switch args[1] {
    case "install": summary = describe(try await installer.install())
    case "maintain":
      summary = describe(
        try await installer.maintainGuardian(confirm: confirm, replace: {})
      )
    case "uninstall":
      summary = describe(try await installer.uninstall(confirm: confirm))
    case "update-gateway":
      // Swap the staged candidate into the registered path; keep the
      // previous bundle for rollback.
      let current = URL(fileURLWithPath: args[3])
      let candidate = URL(fileURLWithPath: args[7])
      let previous = current.deletingLastPathComponent()
        .appendingPathComponent("Gateway-previous.app")
      let status = GatewayControlStatus(
        controlService: args[4],
        peerRequirement: try PeerSigningPolicy.requirementForCurrentProcess()
      )
      let result = try await installer.updateGateway(
        GatewayUpdateRequest(
          candidate: candidate.path,
          workerBuild: nil,
          workerProtocol: nil
        ),
        through: status,
        agent: helper(args[3]),
        install: {
          let manager = FileManager.default
          try manager.moveItem(at: current, to: previous)
          do { try manager.moveItem(at: candidate, to: current) } catch {
            try? manager.moveItem(at: previous, to: current)
            throw error
          }
          return {
            let failed = current.deletingLastPathComponent()
              .appendingPathComponent("Gateway-failed.app")
            try FileManager.default.moveItem(at: current, to: failed)
            try FileManager.default.moveItem(at: previous, to: current)
          }
        }
      )
      switch result {
      case let .updated(build): summary = "updated:\(build)"
      case let .rolledBack(build): summary = "rolled-back:\(build)"
      case let .deferred(error): summary = "deferred:\(error.code)"
      }
    default:
      switch try await installer.startup() {
      case .notInstalled: summary = "not-installed"
      case let .running(guardian): summary = "running:\(guardian)"
      case let .sessionsEnded(previous, guardian):
        summary =
          "sessions-ended:\(previous.map(\.uuidString) ?? "-"):\(guardian)"
      case .unavailable: summary = "unavailable"
      case let .interrupted(phase): summary = "interrupted:\(phase.rawValue)"
      }
    }
    print(summary)
  }

  private static func describe(_ outcome: DurableInstallation.Outcome) -> String
  {
    switch outcome {
    case let .installed(guardian): "installed:\(guardian)"
    case let .maintained(guardian): "maintained:\(guardian)"
    case .uninstalled: "uninstalled"
    case let .declined(count): "declined:\(count)"
    }
  }
}
