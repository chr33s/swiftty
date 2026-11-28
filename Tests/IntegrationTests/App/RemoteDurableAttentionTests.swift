#if os(macOS)
import Dispatch
import Foundation
import MuxNavigation
import ScreenProtocol
import SwiftMuxProtocol
import Synchronization
@testable import TerminalHost
import Testing

@testable import RoamingApp

/// A durable host's attention backend: the grant epoch is the guardian
/// incarnation, each item names its own worker's epoch, and a reference
/// goes only to the worker of its epoch (`GatewayWorkerControls`).
/// `perReference: false` is a host built before `referenceEpochs`.
final class RemoteDurableBackend: RoamingWorkspaces {
  let instance = SwiftMuxProtocol.ServerInstanceID()
  let initialFloor = RoamingSession.Floor()
  let attentionEpochsPerReference: Bool
  let items: [AttentionItem]
  let acknowledged = Mutex<[MuxCommand]>([])

  init(perReference: Bool, items: [AttentionItem]) {
    attentionEpochsPerReference = perReference
    self.items = items
  }

  func control(_ command: MuxCommand) async -> MuxResult {
    switch command {
    case .listWorkspaces: return .success(.workspaces([]))
    case let .inbox(query):
      let listed = items.filter {
        query.section == .results
          ? $0.category == .result : $0.category != .result
      }
      return .success(
        .inbox(
          InboxPage(
            items: listed,
            counts: InboxCounts(
              needsYou: items.filter { $0.category != .result }.count,
              results: items.filter { $0.category == .result }.count
            ),
            revision: 1,
            nextCursor: nil
          )
        )
      )
    case let .locateAttention(reference):
      guard
        let item = items.first(where: {
          $0.source == reference.source && $0.occurrence == reference.occurrence
        })
      else {
        return .success(.attention(AttentionLocation(availability: .missing)))
      }
      return .success(
        .attention(
          AttentionLocation(
            availability: .available,
            item: item,
            workspace: item.workspace,
            pane: item.source.pane
          )
        )
      )
    case let .markSeen(reference), let .snooze(reference, _),
      let .markReviewed(reference):
      guard items.contains(where: { $0.source == reference.source }) else {
        return .failure(MuxError(.notFound, "attention"))
      }
      acknowledged.withLock { $0.append(command) }
      return .success(.ok)
    default: return .failure(MuxError(.invalidRequest, "unexpected"))
    }
  }

  func create(
    _ request: NewWorkspaceRequest
  ) async -> Result<WorkspaceID, MuxError> {
    .failure(MuxError(.invalidRequest, "unexpected"))
  }
  func endIfUnused(_ workspace: WorkspaceID, onlyIfExited: Bool) async -> Bool {
    false
  }
  var pendingControlRequestCount: Int { 0 }
  func close() {}
  func makeMux(workspace: WorkspaceID, queue: DispatchQueue) -> any RoamingMux {
    fatalError("no sessions")
  }
  func sessionChanged(_ id: String, workspace: WorkspaceID, state: String) {}
}

/// Every connection runs its requests through `registry` over SSH.
struct RemoteDurableConnector: AttentionServiceConnector {
  let server: TestSSHServer
  let model: RoamingAppModel
  let host: HostProfile

  @MainActor
  func connect(
    to navigationHost: NavigationHost
  ) async throws(AttentionServiceError) -> any AttentionService {
    do {
      return RoamingAttentionService(
        model: model,
        host: host,
        connection: try await server.connect(),
        helperPath: TestSSHServer.forwardHelperPath
      )
    } catch { throw .offline("\(error)") }
  }
}

extension MainActorIntegrationTests {
  /// spec.inbox.md §3.6: a remote durable host's items name their own
  /// workers' epochs, not the host's grant epoch.
  @MainActor
  @Suite(.serialized, .timeLimit(.minutes(1)))
  struct RemoteDurableAttentionTests {
    func item(_ category: AttentionCategory = .needsYou) -> AttentionItem {
      let source = AttentionSource(
        serviceEpoch: SwiftMuxProtocol.ServerInstanceID(),
        pane: PaneID(),
        terminalEpoch: TerminalEpochID(),
        recordPath: "",
        recordIncarnation: 1
      )
      let now = Date.now
      return AttentionItem(
        occurrence: OccurrenceID(),
        source: source,
        workspace: WorkspaceID(),
        tab: nil,
        category: category,
        resolution: .open,
        status: AttentionStatus(
          source: source,
          state: .blocked,
          updatedAt: now
        ),
        createdAt: now,
        updatedAt: now,
        revision: 1
      )
    }

    /// Runs `body` with a saved host whose SSH bootstrap is `registry`.
    func withHost(
      _ backend: RemoteDurableBackend,
      _ body: (
        SessionRegistry, RoamingAppModel, HostProfile, RemoteDurableConnector
      ) async throws -> Void
    ) async throws {
      let registry = SessionRegistry(
        workspaces: backend,
        identity: testIdentity()
      )
      let server = try await TestSSHServer.start()
      defer { Task { await server.shutdown() } }
      server.state.bootstrapForwarder.withLock {
        $0 = { bytes in
          let response: BootstrapResponse
          if let request = try? BootstrapEnvelope.decode(
            BootstrapRequest.self,
            from: bytes
          ) {
            response = await registry.handle(request)
          } else {
            response = .failure(.malformed)
          }
          return (try? BootstrapEnvelope.encode(response)) ?? []
        }
      }
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = RoamingAppModel(
        store: ConnectionStore(
          fileURL: directory.appendingPathComponent("hosts.json")
        )
      )
      let host = HostProfile(
        nickname: "Durable",
        host: "127.0.0.1",
        port: server.port,
        username: TestSSHServer.username
      )
      #expect(try model.save(host))
      try await body(
        registry,
        model,
        host,
        RemoteDurableConnector(server: server, model: model, host: host)
      )
    }

    func navigator(
      _ host: HostProfile,
      _ connector: RemoteDurableConnector
    ) -> AttentionNavigator {
      AttentionNavigator(
        configuration: AttentionLinkConfiguration(),
        hosts: StaticHostDirectory([
          NavigationHost(id: host.id, name: host.nickname)
        ]),
        connector: connector
      )
    }

    /// The bug: items from two workers were rejected as an invalid page,
    /// and every link to one as a restarted service.
    @Test
    func itemsFromTwoWorkersListAndResolve() async throws {
      let first = item()
      var second = item(.result)
      second.updatedAt = first.updatedAt.addingTimeInterval(-1)
      let backend = RemoteDurableBackend(
        perReference: true,
        items: [first, second]
      )
      try await withHost(backend) { _, model, host, connector in
        #expect(first.source.serviceEpoch != backend.instance)
        let inbox = RoamingInboxModel(
          model: model,
          connectorFactory: { _ in connector }
        )
        await inbox.refresh().value
        #expect(
          inbox.hostStates[host.id]
            == .loaded(InboxCounts(needsYou: 1, results: 1)),
          "\(inbox.hostStates)"
        )
        #expect(Set(inbox.entries.map(\.item)) == [first, second])

        // A link to either worker's item resolves through its own epoch.
        for item in [first, second] {
          let navigator = navigator(host, connector)
          await navigator.open(
            AttentionDestination(
              hostProfileID: host.id,
              item: item,
              intent: .reveal
            )
          )
          guard case let .ready(preview) = navigator.state else {
            Issue.record("not ready: \(navigator.state)")
            continue
          }
          #expect(preview.item == item)
        }
        // A reference no worker holds is missing, never another item.
        var stranger = AttentionDestination(
          hostProfileID: host.id,
          item: first,
          intent: .reveal
        )
        stranger.serviceEpoch = SwiftMuxProtocol.ServerInstanceID()
        let navigator = navigator(host, connector)
        await navigator.open(stranger)
        #expect(navigator.state == .missing(.notFound))

        // Acknowledgements reach the item's own worker.
        let entry = try #require(inbox.resultEntries.first)
        let reference = AttentionReference(
          source: second.source,
          occurrence: second.occurrence
        )
        inbox.perform(.markReviewed(reference), on: entry)
        let deadline = ContinuousClock.now + .seconds(5)
        while backend.acknowledged.withLock({ $0.isEmpty }),
          ContinuousClock.now < deadline
        { try await Task.sleep(for: .milliseconds(10)) }
        #expect(
          backend.acknowledged.withLock { $0 } == [.markReviewed(reference)]
        )
      }
    }

    /// An older client checks one host-wide epoch: a durable host refuses
    /// its inbox and locate requests as `unsupportedVersion` (which it
    /// shows as unsupported) instead of items it would reject, and still
    /// answers workspaces.
    @Test
    func anOlderClientIsRefusedInboxAndLocate() async throws {
      let first = item()
      let backend = RemoteDurableBackend(perReference: true, items: [first])
      try await withHost(backend) { registry, _, _, _ in
        let reference = AttentionReference(
          source: first.source,
          occurrence: first.occurrence
        )
        for request in [
          AttentionRequest.inbox(InboxQuery()), .locate(reference),
        ] {
          #expect(
            await registry.handle(
              BootstrapRequest(operation: .attention, attention: request)
            ) == .failure(.unsupportedVersion)
          )
        }
        guard
          case let .metadata(metadata) = await registry.handle(
            BootstrapRequest(operation: .attention, attention: .workspaces)
          )
        else {
          Issue.record("workspaces refused")
          return
        }
        #expect(metadata.serviceEpoch == backend.instance)
        #expect(metadata.referenceEpochs == true)
        // An older client's metadata ignores the new key.
        let legacy = try JSONDecoder()
          .decode(LegacyHostMetadata.self, from: JSONEncoder().encode(metadata))
        #expect(legacy.serviceEpoch == backend.instance)
      }
    }

    /// A newer client and a durable host built before `referenceEpochs`:
    /// its inbox shows "update required" and a link is never routed to
    /// another item (the old host-wide epoch check stands).
    @Test
    func anOlderDurableHostShowsUpdateRequired() async throws {
      let first = item()
      let backend = RemoteDurableBackend(perReference: false, items: [first])
      try await withHost(backend) { _, model, host, connector in
        let inbox = RoamingInboxModel(
          model: model,
          connectorFactory: { _ in connector }
        )
        await inbox.refresh().value
        #expect(
          inbox.hostStates[host.id]
            == .failed(RoamingInboxModel.hostUpdateRequired),
          "\(inbox.hostStates)"
        )
        #expect(inbox.entries.isEmpty)
        let navigator = navigator(host, connector)
        await navigator.open(
          AttentionDestination(hostProfileID: host.id, item: first)
        )
        #expect(navigator.state == .missing(.serviceRestarted))
      }
    }
  }
}

/// `HostMetadata` as clients before `referenceEpochs` decode it.
private struct LegacyHostMetadata: Decodable {
  var serviceEpoch: SwiftMuxProtocol.ServerInstanceID
  var workspaces: [WorkspaceSummary]?
  var inbox: InboxPage?
  var location: AttentionLocation?
}
#endif
