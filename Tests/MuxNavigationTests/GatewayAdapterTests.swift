import Dispatch
import Foundation
import MuxNavigation
import MuxNavigationSMX
import SwiftMuxClient
import SwiftMuxProtocol
import SwiftMuxXPC
import Synchronization
import Testing

/// The navigator over the durable gateway (`GatewayAttentionService`,
/// docs/specs/attention.md §3.7): a local link resolves through the gateway's
/// attention requests and opens through the frontend's opener; a running
/// gateway that predates them reports "update required" and is sent
/// nothing.
@Suite(.serialized, .timeLimit(.minutes(1)))
@MainActor
struct GatewayAdapterTests {
  /// A native control endpoint answering attention requests for one item.
  final class FakeGateway: Sendable {
    let listener: SMXListener
    let commands = Mutex<[GatewayControlCommand]>([])
    private let channels = Mutex<[SMXChannel]>([])

    init(advertises: Bool, item: AttentionItem) {
      let queue = DispatchQueue(label: "fake-gateway-attention")
      listener = SMXListener(anonymousOn: queue)
      let identity = ServerInstanceID()
      listener.activate(connectionQueue: queue) { channel in
        self.channels.withLock { $0.append(channel) }
        channel.activate { event in
          guard case let .message(data) = event,
            let request = try? JSONDecoder()
              .decode(GatewayControlRequest.self, from: data)
          else { return }
          let event: GatewayControlEvent
          switch request {
          case .hello:
            // An older gateway's welcome carries no features at all.
            event =
              advertises
              ? .welcome(
                version: GatewayControl.version,
                gateway: identity,
                features: .supported
              ) : .welcome(version: GatewayControl.version, gateway: identity)
          case let .command(_, sequence, body):
            self.commands.withLock { $0.append(body) }
            let reply: GatewayControlReply =
              switch body {
              case let .attention(.locate(reference))
              where reference.source == item.source:
                .attention(
                  .location(
                    AttentionLocation(
                      availability: .available,
                      item: item,
                      workspace: item.workspace,
                      pane: item.source.pane,
                      leaseHeldElsewhere: false
                    )
                  )
                )
              case .attention(.locate):
                .attention(.location(AttentionLocation(availability: .missing)))
              case .attention: .attention(.acknowledged)
              default: .workspaces([])
              }
            event = .result(sequence: sequence, value: .success(reply))
          case .acknowledge: return
          }
          channel.send(try! JSONEncoder().encode(event))
        }
      }
    }

    func close() {
      channels.withLock { for channel in $0 { channel.cancel() } }
      listener.cancel()
    }
  }

  final class Opener: AttentionPaneOpener {
    let opened = Mutex<[PaneTarget]>([])
    func open(
      _ target: PaneTarget,
      takeover expectedLease: UInt64?
    ) async throws(AttentionServiceError) {
      opened.withLock { $0.append(target) }
    }
  }

  func item() -> AttentionItem {
    let source = AttentionSource(
      serviceEpoch: ServerInstanceID(),
      pane: PaneID(),
      terminalEpoch: TerminalEpochID(),
      recordPath: "",
      recordIncarnation: 1
    )
    let now = Date()
    return AttentionItem(
      occurrence: OccurrenceID(),
      source: source,
      workspace: WorkspaceID(),
      tab: nil,
      category: .needsYou,
      resolution: .open,
      status: AttentionStatus(source: source, state: .blocked, updatedAt: now),
      createdAt: now,
      updatedAt: now,
      revision: 1
    )
  }

  func navigator(
    _ gateway: FakeGateway,
    host: NavigationHost,
    opener: Opener
  ) -> AttentionNavigator {
    let endpoint = gateway.listener.endpoint
    return AttentionNavigator(
      configuration: AttentionLinkConfiguration(),
      hosts: StaticHostDirectory([host]),
      connector: GatewayAttentionConnector(opener: opener) {
        try await MuxGatewayConnection.connect(
          peerRequirement: nil,
          channel: { .connect(endpoint: endpoint, queue: $0) }
        )
      }
    )
  }

  @Test
  func aLocalLinkResolvesAndOpensThroughTheGateway() async throws {
    let item = item()
    let gateway = FakeGateway(advertises: true, item: item)
    defer { gateway.close() }
    let host = NavigationHost(id: UUID(), name: "This Mac")
    let opener = Opener()
    let navigator = navigator(gateway, host: host, opener: opener)
    let destination = AttentionDestination(
      hostProfileID: host.id,
      item: item,
      intent: .reveal
    )
    await navigator.open(destination)
    guard case let .ready(preview) = navigator.state else {
      Issue.record("not ready: \(navigator.state)")
      return
    }
    #expect(preview.item == item)
    await navigator.openInPane()
    let target = PaneTarget(
      workspace: item.workspace,
      tab: nil,
      pane: item.source.pane
    )
    #expect(navigator.state == .opened(target))
    #expect(opener.opened.withLock { $0 } == [target])
    let reference = destination.reference
    #expect(
      gateway.commands.withLock { $0 } == [
        .attention(.locate(reference)), .attention(.markSeen(reference)),
      ]
    )

    // A reference no worker holds is missing, never another item.
    var stranger = destination
    stranger.serviceEpoch = ServerInstanceID()
    await navigator.open(stranger)
    #expect(navigator.state == .missing(.notFound))
  }

  @Test
  func anOlderGatewayReportsUpdateRequiredAndIsSentNothing() async throws {
    let item = item()
    let gateway = FakeGateway(advertises: false, item: item)
    defer { gateway.close() }
    let host = NavigationHost(id: UUID(), name: "This Mac")
    let opener = Opener()
    let navigator = navigator(gateway, host: host, opener: opener)
    await navigator.open(
      AttentionDestination(hostProfileID: host.id, item: item, intent: .reveal)
    )
    #expect(
      navigator.state
        == .unavailable(reason: GatewayControlFeatures.attentionUpdateRequired)
    )
    #expect(gateway.commands.withLock { $0.isEmpty })
    #expect(opener.opened.withLock { $0.isEmpty })
  }
}
