import AppKit
import MuxNavigation
import MuxNavigationSMX
import RoamingApp
import RoamingStore
import SwiftMuxClient
import SwiftMuxProtocol
import SwiftMuxXPC
@testable import Swiftty
import SwifttyCore
import Testing
import TestSupport

/// The workspace window's attention inbox: the app's one inbox
/// (`AppInbox`) in its toolbar, and opening a pane through the link
/// navigator, including in a window detached by a takeover
/// (spec.inbox.md §3.5, §4).
extension MuxNativeTests {
  static func osc(_ body: String) -> String {
    "printf '\\033]7501;\(body)\\007'\r"
  }

  /// A stub of this Mac's gateway inbox: one waiting request.
  struct StubLocalInbox: AttentionInboxService, AttentionServiceConnector {
    let item: AttentionItem?
    func connect(
      to host: NavigationHost
    ) async throws(AttentionServiceError) -> any AttentionService { self }
    func serviceEpoch() async throws(AttentionServiceError) -> ServerInstanceID
    { item?.source.serviceEpoch ?? ServerInstanceID() }
    func locate(
      _ reference: AttentionReference
    ) async throws(AttentionServiceError) -> AttentionLocation {
      AttentionLocation(availability: .missing)
    }
    func leaseState(
      of workspace: WorkspaceID
    ) async throws(AttentionServiceError) -> LeaseState { throw .notFound }
    func open(
      _ target: PaneTarget,
      takeover expectedLease: UInt64?
    ) async throws(AttentionServiceError) {}
    func markSeen(
      _ reference: AttentionReference
    ) async throws(AttentionServiceError) {}
    func inbox(
      _ query: InboxQuery
    ) async throws(AttentionServiceError) -> InboxPage {
      let listed = query.section == .needsYou ? [item].compactMap { $0 } : []
      return InboxPage(
        items: listed,
        counts: InboxCounts(needsYou: item == nil ? 0 : 1),
        revision: 1,
        nextCursor: nil
      )
    }
    func snooze(
      _ reference: AttentionReference,
      until: Date?
    ) async throws(AttentionServiceError) {}
    func markReviewed(
      _ reference: AttentionReference
    ) async throws(AttentionServiceError) {}
    func close() async {}
  }

  @Test(.enabled(if: hasMetal))
  func `the workspace inbox shows the app's one inbox`() async throws {
    try await withFixture { f in
      let c = f.controller
      let pane = try #require(c.activePane)
      c.send(
        .text(Self.osc("state=blocked:kind=question:app=tool:msg=T2s/")),
        to: pane
      )
      let item = try await waitForRequest(at: f.endpoint, from: pane)
      let host = NavigationHost(id: UUID(), name: "This Mac")
      let app = makeStubAppInbox(item, host: host)
      app.adopt(c)
      #expect(c.appInbox === app)
      #expect(c.workspaceToolbar.item.badge == nil)
      app.start()
      #expect(await until { c.workspaceToolbar.item.badge == .count(1) })
      #expect(app.inbox.entries.map(\.item) == [item])
      #expect(app.inbox.entries.first?.host == host)
      // A worker's update rereads this Mac's inbox.
      app.localChanged()
      #expect(await until { app.inbox.refreshedAt != nil })
    }
  }

  @Test(.enabled(if: hasMetal))
  func `a late layout event for the previous workspace is ignored`()
    async throws
  {
    try await withFixture { f in
      let c = f.controller
      let previous = try #require(c.workspace)
      let other = try await MuxConnection.connect(
        endpoint: f.endpoint,
        frontend: .native
      )
      try await RuntimeFixture.withCleanup {
        let launch = LaunchSpec(
          command: ["/bin/sh"],
          workingDirectory: "/tmp",
          environment: [
            "PATH": "/usr/bin:/bin", "PS1": "$ ",
            "HOME": NSTemporaryDirectory(),
          ]
        )
        guard
          case let .created(created) = try await other.execute(
            .newWorkspace(NewWorkspaceRequest(launch: launch))
          ),
          case let .attached(_, ws) = try await other.execute(
            .attach(AttachRequest(.id(created.id)))
          ), let pane = ws.activeTabSnapshot?.activePane
        else {
          Issue.record("no second workspace")
          return
        }
        _ = pane
        _ = try await other.execute(.detach)
        c.command(.switchWorkspace(.id(ws.id)))
        #expect(await until { c.workspace?.id == ws.id })
        #expect(c.attachedWorkspace == ws.id)

        // The previous workspace's layout event lands after the switch.
        var late = previous
        late.layoutRevision += 100
        c.handle(.layout(late))
        #expect(c.workspace?.id == ws.id)
        #expect(c.attachedWorkspace == ws.id)
        // An older layout of the current workspace is not shown either.
        var older = try #require(c.workspace)
        older.layoutRevision -= 1
        older.name = "stale"
        c.handle(.layout(older))
        #expect(c.workspace?.name != "stale")
      } cleanup: {
        await other.close()
      }
    }
  }

  @Test(.enabled(if: hasMetal))
  func `a refused attach keeps the current window and closes its connection`()
    async throws
  {
    try await withFixture { f in
      let c = f.controller
      let other = try await MuxConnection.connect(
        endpoint: f.endpoint,
        frontend: .native
      )
      var ownedReplacement: MuxConnection?
      try await RuntimeFixture.withCleanup {
        guard
          case let .created(created) = try await other.execute(
            .newWorkspace(
              NewWorkspaceRequest(
                launch: LaunchSpec(
                  command: ["/bin/sh"],
                  workingDirectory: "/tmp"
                )
              )
            )
          ),
          case .attached = try await other.execute(
            .attach(AttachRequest(.id(created.id)))
          )
        else {
          Issue.record("no second workspace")
          return
        }
        let connection = try await MuxConnection.connect(
          endpoint: f.endpoint,
          frontend: .native
        )
        ownedReplacement = connection
        // Held elsewhere and no takeover confirmed: refused, nothing left.
        await #expect {
          _ = try await MuxWorkspaceController.replace(
            c,
            with: .id(created.id),
            configuration: Configuration(),
            connection: connection
          )
        } throws: { ($0 as? MuxError)?.code == .leaseHeld }
        #expect(c.workspace?.id == f.workspace)
        #expect(c.window?.isVisible == true)
        // The new connection was closed: its event stream ends at once.
        #expect(await (try? connection.nextEvent()) == nil)
        // The current window still holds its lease and works.
        let pane = try #require(c.activePane)
        c.perform(.splitRight)
        #expect(await until { c.workspace?.panes.count == 2 })
        #expect(c.workspace?.pane(pane) != nil)
      } cleanup: {
        await ownedReplacement?.close()
        await other.close()
      }
    }
  }
  /// A window on workspace W with an open request, then detached because
  /// `phone` took W over: the window still shows W but holds no lease.
  struct DetachedFixture {
    let fixture: Fixture
    let phone: MuxConnection
    let item: AttentionItem
    let pane: PaneID
    let host = NavigationHost(id: UUID(), name: "This Mac")
  }

  /// Reads the service's inbox (as the gateway would) until `pane`'s
  /// request is listed.
  private func waitForRequest(
    at endpoint: SMXEndpoint,
    from pane: PaneID
  ) async throws -> AttentionItem {
    let metadata = try await MuxConnection.connect(
      endpoint: endpoint,
      frontend: .native
    )
    defer { Task { await metadata.close() } }
    var readyItem: AttentionItem?
    try #require(
      await until {
        guard
          case let .inbox(page)? = try? await metadata.execute(
            .inbox(InboxQuery(section: .needsYou))
          )
        else { return false }
        readyItem = page.items.first {
          $0.source.pane == pane && $0.category == .needsYou
        }
        return readyItem != nil
      }
    )
    return try #require(readyItem)
  }

  func detachedByTakeover() async throws -> DetachedFixture {
    let f = try await open()
    let c = f.controller
    var ownedPhone: MuxConnection?
    do {
      let pane = try #require(c.activePane)
      c.send(.text(Self.osc("state=blocked:kind=question:app=tool")), to: pane)
      let item = try await waitForRequest(at: f.endpoint, from: pane)
      try #require(c.holdsLease)
      let phone = try await MuxConnection.connect(
        endpoint: f.endpoint,
        frontend: .native
      )
      ownedPhone = phone
      guard
        case let .workspaces(list) = try await phone.execute(.listWorkspaces),
        let summary = list.first(where: { $0.id == f.workspace }),
        case .attached = try await phone.execute(
          .takeover(.id(f.workspace), expectedLease: summary.leaseGeneration)
        )
      else { throw MuxError(.invalidRequest, "no takeover") }
      try #require(await until { !c.holdsLease })
      // Still showing W: the old ownership check matched here.
      try #require(c.workspace?.id == f.workspace)
      try Task.checkCancellation()
      return DetachedFixture(fixture: f, phone: phone, item: item, pane: pane)
    } catch {
      await ownedPhone?.close()
      await retire(f)
      throw error
    }
  }

  func withDetachedFixture(
    _ work: @MainActor (DetachedFixture) async throws -> Void
  ) async throws {
    let d = try await detachedByTakeover()
    try await RuntimeFixture.withCleanup {
      try await work(d)
    } cleanup: {
      await d.phone.close()
      await retire(d.fixture)
    }
  }

  /// The router's opener over `AppDelegate`-style window replacement.
  func navigator(
    _ d: DetachedFixture,
    window: @escaping @MainActor (MuxWorkspaceController) -> Void
  ) -> AttentionNavigator {
    let endpoint = d.fixture.endpoint
    let connect: @Sendable () async throws -> MuxConnection = {
      try await MuxConnection.connect(endpoint: endpoint, frontend: .native)
    }
    var current: MuxWorkspaceController? = d.fixture.controller
    let opener = AttentionLinkRouter.Opener { target, lease in
      let shown = try await MuxWorkspaceController.reveal(
        target,
        in: current,
        configuration: Configuration(),
        connect: { try await connect() },
        takeover: lease
      )
      current = shown
      window(shown)
    }
    return AttentionNavigator(
      configuration: AttentionLinkConfiguration(),
      hosts: StaticHostDirectory([d.host]),
      connector: SMXAttentionConnector(opener: opener, connect: connect)
    )
  }

  func isSeen(
    _ d: DetachedFixture,
    _ destination: AttentionDestination
  ) async throws -> Bool {
    guard
      case let .attention(location) = try await d.phone.execute(
        .locateAttention(destination.reference)
      )
    else { return false }
    return location.item?.seen == true
  }

  @Test(.enabled(if: hasMetal))
  func `a window detached by a takeover does not own its workspace`()
    async throws
  {
    try await withDetachedFixture { d in
      let c = d.fixture.controller
      // Commands without a lease fail rather than only being logged.
      await #expect {
        try await c.revealAttention(pane: d.pane, tab: nil)
      } throws: { ($0 as? MuxError)?.code == .notAttached }
      let preview = AttentionPreview(
        item: d.item,
        target: PaneTarget(
          workspace: d.fixture.workspace,
          tab: nil,
          pane: d.pane
        ),
        leaseHeldElsewhere: true
      )
      #expect(
        AttentionLinkRouter.leaseNote(preview, owned: false)
          == "Another client controls this workspace."
      )
      #expect(AttentionLinkRouter.leaseNote(preview, owned: true) == nil)
    }
  }

  @Test(.enabled(if: hasMetal))
  func `revealing in a detached window offers a takeover, never silently`()
    async throws
  {
    try await withDetachedFixture { d in
      let c = d.fixture.controller
      var shown: MuxWorkspaceController?
      defer { shown?.close() }
      let navigator = navigator(d) { shown = $0 }
      let destination = AttentionDestination(
        hostProfileID: d.host.id,
        item: d.item,
        intent: .reveal
      )
      await navigator.open(destination)
      guard case .ready = navigator.state else {
        Issue.record("not ready: \(navigator.state)")
        return
      }
      await navigator.openInPane()
      // The plain attach is refused: an explicit offer, not `.opened`.
      guard case let .confirmTakeover(offer) = navigator.state else {
        Issue.record("no takeover offer: \(navigator.state)")
        return
      }
      #expect(shown == nil)
      #expect(try await isSeen(d, destination) == false)
      // The phone still controls W and the old window is kept.
      #expect(
        (try? await d.phone.execute(.newTab(name: nil, launch: nil))) != nil
      )
      #expect(c.window?.isVisible == true)
      #expect(!c.holdsLease)

      // Confirmed: the new window takes W over and shows the pane.
      await navigator.confirmTakeover()
      #expect(navigator.state == .opened(offer.preview.target))
      let window = try #require(shown)
      #expect(window !== c)
      #expect(window.holdsLease)
      #expect(window.attachedWorkspace == d.fixture.workspace)
      #expect(await until { window.activePane == d.pane })
      #expect(c.window?.isVisible != true)
      #expect(try await isSeen(d, destination))
    }
  }

  @Test(.enabled(if: hasMetal))
  func `revealing in a detached window reattaches once the lease is free`()
    async throws
  {
    try await withDetachedFixture { d in
      let c = d.fixture.controller
      var shown: MuxWorkspaceController?
      defer { shown?.close() }
      _ = try await d.phone.execute(.detach)
      let navigator = navigator(d) { shown = $0 }
      let destination = AttentionDestination(
        hostProfileID: d.host.id,
        item: d.item,
        intent: .reveal
      )
      await navigator.open(destination)
      await navigator.openInPane()
      guard case .opened = navigator.state else {
        Issue.record("not opened: \(navigator.state)")
        return
      }
      let window = try #require(shown)
      #expect(window !== c)
      #expect(window.holdsLease)
      #expect(await until { window.activePane == d.pane })
      #expect(c.window?.isVisible != true)
    }
  }
}

/// An app inbox over a stub of this Mac's gateway (no remote hosts).
@MainActor
func makeStubAppInbox(
  _ item: AttentionItem? = nil,
  host: NavigationHost = NavigationHost(id: UUID(), name: "This Mac")
) -> AppInbox {
  let stub = MuxNativeTests.StubLocalInbox(item: item)
  let links = AttentionLinkRouter(
    navigator: AttentionNavigator(
      configuration: AttentionLinkConfiguration(),
      hosts: StaticHostDirectory([host]),
      connector: stub
    ),
    ownsWorkspace: { _ in false },
    present: { _ in .alertSecondButtonReturn }
  )
  return AppInbox(
    local: LocalAttentionSource(host: host, connector: stub),
    links: links,
    // An empty saved-hosts store of the test's own: never the user's.
    makeRemoteModel: {
      RoamingAppModel(
        store: ConnectionStore(
          fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftty-inbox-\(UUID())")
            .appendingPathComponent("hosts.json")
        )
      )
    }
  )
}
