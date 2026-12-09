#if os(macOS)
import Foundation
import ScreenProtocol
import SessionCore
import SwiftMuxClient
import SwiftMuxProtocol
import SwiftMuxService
@testable import TerminalHost
import Testing

/// RST/1 observers (docs/specs/roaming.md §7.7): a roaming client shows a
/// workspace the Mac controls without taking its lease, takes control on
/// request, and is demoted, not dropped, when the Mac takes it back.
@Suite(.timeLimit(.minutes(1)))
struct RoamingObserverTests {
  private func input(
    _ epoch: UInt64,
    _ sequence: UInt64,
    _ operation: InputOperation
  ) -> ControlMessage {
    .input(
      .init(attachmentEpoch: epoch, sequence: sequence, operation: operation)
    )
  }

  private func attachedMessages(_ client: TestClient) -> [ControlMessage.Attached] {
    client.messages.compactMap {
      if case let .attached(a) = $0 { return a }
      return nil
    }
  }

  private func leaseStates(_ client: TestClient) -> [ControlMessage.LeaseState] {
    client.messages.compactMap {
      if case let .leaseState(_, state) = $0 { return state }
      return nil
    }
  }

  @Test
  func observerViewsTakesControlAndIsDemoted() async throws {
    try await withRegistry { registry in
      let endpoint = registry.service.listenAnonymously()
      let local = try await MuxConnection.connect(
        endpoint: endpoint,
        frontend: .native
      )
      guard
        case let .created(ws) = try await local.execute(
          .newWorkspace(NewWorkspaceRequest(name: "mac", launch: shellLaunch()))
        )
      else { throw HostTestTimeout(what: "workspace") }
      let pane = ws.tabs[0].activePane
      _ = try await local.execute(.attach(AttachRequest(.id(ws.id))))
      try await local.send(.text("echo before-observer\r"), to: pane)

      // Opened as an observer: no takeover, the Mac keeps the lease.
      let id = SessionID(ws.id)
      let grant = try await registry.resume(id)
      let phone = TestClient(registry)
      let features = RSTFeatures.required.union(.observe)
      let attached = try await phone.attached(
        grant,
        features: features,
        role: .observer
      )
      #expect(attached.role == .observer)
      #expect(await local.attachment != nil)
      _ = try await phone.snapshot("the Mac's screen") {
        $0.textLines.contains("before-observer")
      }
      let lease = try await hostEventually("lease state") {
        leaseStates(phone).last
      }
      #expect(lease.holderTransport == "local")
      #expect(lease.holderFrontend == "native")

      // Its input is refused and never reaches the pane.
      try await phone.send(
        input(attached.attachmentEpoch, 1, .committedText("echo leaked"))
      )
      #expect(try await phone.errorCode() == .writerBusy)

      // The Mac's output still reaches it.
      try await local.send(.text("echo from-mac\r"), to: pane)
      _ = try await phone.snapshot("observed output") {
        $0.textLines.contains("from-mac")
      }

      // A stale lease generation changes nothing; the phone stays an
      // observer under a new epoch.
      try await phone.send(
        .takeControl(
          epoch: attached.attachmentEpoch,
          expectedLease: lease.leaseGeneration &+ 99
        )
      )
      let stillObserving = try await hostEventually("refused takeover") {
        attachedMessages(phone).count >= 2 ? attachedMessages(phone).last : nil
      }
      #expect(stillObserving.role == .observer)
      #expect(stillObserving.attachmentEpoch > attached.attachmentEpoch)
      #expect(await local.attachment != nil)

      // The generation it saw takes control; the Mac is told.
      let current = try await hostEventually("current lease") {
        leaseStates(phone).last
      }
      try await phone.send(
        .takeControl(
          epoch: stillObserving.attachmentEpoch,
          expectedLease: current.leaseGeneration
        )
      )
      let controller = try await hostEventually("granted takeover") {
        attachedMessages(phone).last.flatMap { $0.role == .controller ? $0 : nil }
      }
      var told = false
      while let event = try await withHostTimeout(
        .seconds(5),
        { try await local.nextEvent() }
      ) {
        if case .detached = event {
          told = true
          break
        }
      }
      #expect(told)
      try await phone.send(
        input(controller.attachmentEpoch, 1, .committedText("echo from-phone"))
      )
      try await phone.send(
        input(controller.attachmentEpoch, 2, .key(SemanticKey(.enter)))
      )
      do {
        _ = try await phone.snapshot("controller input") {
          $0.textLines.contains("from-phone")
        }
      } catch {
        Issue.record("epoch: \(phone.latestSnapshot.map { "\($0.header.attachmentEpoch)/\($0.header.screenRevision)" } ?? "-") live: \(await liveLines(registry, try #require(registry.session(id))) ?? [])")
        throw error
      }

      // The Mac takes it back: the phone becomes an observer again.
      guard case let .workspaces(list) = try await local.execute(.listWorkspaces),
        let summary = list.first(where: { $0.id == ws.id })
      else { throw HostTestTimeout(what: "summary") }
      _ = try await local.execute(
        .takeover(.id(ws.id), expectedLease: summary.leaseGeneration)
      )
      let demoted = try await hostEventually("demotion") {
        attachedMessages(phone).last.flatMap {
          $0.role == .observer && $0.attachmentEpoch > controller.attachmentEpoch
            ? $0 : nil
        }
      }
      #expect(!phone.isClosed)
      try await local.send(.text("echo mac-again\r"), to: pane)
      _ = try await phone.snapshot("observed after demotion") {
        $0.textLines.contains("mac-again")
      }
      _ = demoted
      await local.close()
    }
  }

  @Test
  func roamingClientObservesThenTakesControl() async throws {
    try await withRegistry { registry in
      let endpoint = registry.service.listenAnonymously()
      let local = try await MuxConnection.connect(
        endpoint: endpoint,
        frontend: .native
      )
      guard
        case let .created(ws) = try await local.execute(
          .newWorkspace(NewWorkspaceRequest(launch: shellLaunch()))
        )
      else { throw HostTestTimeout(what: "workspace") }
      let pane = ws.tabs[0].activePane
      _ = try await local.execute(.attach(AttachRequest(.id(ws.id))))
      try await local.send(.text("echo shown-on-phone\r"), to: pane)
      let rig = ImpairedRoamingRig(
        registry: registry,
        seed: 0x0B5E_0001,
        profile: ImpairmentProfile(),
        grid: GridSize(columns: 40, rows: 10)
      )
      await rig.client.setObserver(true)
      try await rig.client.start(.resume(SessionID(ws.id)))
      try await rig.active()
      #expect(await rig.client.status.observing)
      try await hostEventually("observed screen") {
        rig.installs.lines.contains("shown-on-phone") ? true : nil
      }
      // Typing while observing is refused, not queued.
      #expect(await rig.client.submit(.text("x")) == .refused(.observing))
      #expect(await rig.client.status.pendingInputCount == 0)
      try await hostEventuallyAsync("lease state") {
        await rig.client.status.lease?.holderTransport == "local" ? true : nil
      }
      // Taking control: input then reaches the same shell.
      #expect(await rig.client.takeControl())
      try await hostEventuallyAsync("control") {
        await rig.client.status.observing ? nil : true
      }
      try await rig.submit(.text("echo $((6*7))"))
      try await rig.submit(.key(SemanticKey(.enter)))
      do {
        try await hostEventually("phone input") {
          rig.installs.lines.contains { $0.hasSuffix("42") } ? true : nil
        }
      } catch {
        let session = try #require(registry.session(SessionID(ws.id)))
        Issue.record("installed \(rig.installs.all.count) \(rig.installs.lines) live \(await liveLines(registry, session) ?? []) status \(await rig.client.status)")
        throw error
      }
      await rig.client.close()
      await local.close()
    }
  }

  @Test
  func clientsWithoutObserveStillGetWriterBusy() async throws {
    try await withRegistry { registry in
      let endpoint = registry.service.listenAnonymously()
      let local = try await MuxConnection.connect(
        endpoint: endpoint,
        frontend: .native
      )
      guard
        case let .created(ws) = try await local.execute(
          .newWorkspace(NewWorkspaceRequest(launch: shellLaunch()))
        )
      else { throw HostTestTimeout(what: "workspace") }
      _ = try await local.execute(.attach(AttachRequest(.id(ws.id))))
      let grant = try await registry.resume(SessionID(ws.id))
      let old = TestClient(registry)
      // Asking for the observer role without listing `observe` is ignored.
      try await old.attach(grant, role: .observer)
      #expect(try await old.errorCode() == .writerBusy)
      await local.close()
    }
  }
}
#endif
