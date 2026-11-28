import AppKit
import MuxNavigation
import MuxNavigationSMX
import Observation
import RoamingApp
import SwiftMuxClient
import SwiftMuxProtocol
import SwiftUI

/// The app's one attention inbox (docs/specs/attention.md §3.5): this Mac's
/// workspaces, read through the durable gateway, merged with every saved
/// remote host's, in one model (`RoamingInboxModel`) and one view
/// (`AttentionInboxView`). Workspace windows show it in their toolbar
/// popover and the Remote Hosts window in its toolbar.
///
/// Opening an entry follows its link: one of this Mac's goes through
/// `AttentionLinkRouter` (the same path as a `swiftty://` link naming this
/// Mac) to the workspace window; a remote one goes to the Remote Hosts
/// window. The saved-hosts model is created only when first needed (the
/// Remote Hosts window, or showing the inbox), so a launch that never
/// looks at the inbox touches neither the Keychain nor CloudKit.
@MainActor
final class AppInbox {
  let inbox: RoamingInboxModel
  /// Local links and local inbox entries.
  let links: AttentionLinkRouter
  /// Shows the Remote Hosts window (the app delegate owns it).
  var presentRemoteHosts: (() -> Void)?
  /// Builds the saved-hosts model on first use.
  var makeRemoteModel: @MainActor () -> RoamingAppModel
  private(set) var remoteModel: RoamingAppModel?
  private var windows: [WeakWindow] = []
  private var pendingLocalRefresh: Task<Void, Never>?
  private var observing = false

  /// `gateway` is the app's shared control connection; `workspaces` reveals
  /// a local item's pane.
  convenience init(
    gateway: MuxGatewayApplication,
    workspaces: WorkspaceCoordinator,
    makeRemoteModel: @escaping @MainActor () -> RoamingAppModel
  ) {
    let connect: @Sendable () async throws -> MuxGatewayConnection = {
      try await gateway.connection()
    }
    let reveal: @MainActor @Sendable (PaneTarget, UInt64?) async throws -> Void
    reveal = { [weak workspaces] target, lease in
      guard let workspaces else { throw CancellationError() }
      NSApp.activate()
      try await workspaces.reveal(target, takeover: lease)
    }
    self.init(
      local: LocalAttentionSource(
        host: AttentionLinkRouter.thisMac,
        connector: GatewayAttentionConnector(
          opener: AttentionLinkRouter.Opener(reveal: reveal),
          connect: connect
        )
      ),
      links: AttentionLinkRouter(
        gateway: connect,
        ownsWorkspace: { [weak workspaces] id in
          workspaces?.controller(holding: id) != nil
        },
        reveal: reveal
      ),
      makeRemoteModel: makeRemoteModel
    )
  }

  /// `local` lists this Mac; `links` opens its entries (tests substitute
  /// both).
  init(
    local: LocalAttentionSource,
    links: AttentionLinkRouter,
    makeRemoteModel: @escaping @MainActor () -> RoamingAppModel
  ) {
    self.links = links
    inbox = RoamingInboxModel(local: local)
    self.makeRemoteModel = makeRemoteModel
    inbox.openDestination = { [weak self] in self?.open($0) }
  }

  /// The saved-hosts model, created (and added to the inbox) on first use.
  func roamingModel() -> RoamingAppModel {
    if let remoteModel { return remoteModel }
    let model = makeRemoteModel()
    remoteModel = model
    inbox.attach(model)
    return model
  }

  /// Reads this Mac's inbox for the first badge.
  func start() {
    observeCounts()
    inbox.refreshLocal()
  }

  // MARK: Windows

  /// A workspace window shows this inbox's badge and popover, and reports
  /// its worker's inbox updates.
  func adopt(_ controller: MuxWorkspaceController) {
    windows.removeAll { $0.value == nil || $0.value === controller }
    windows.append(WeakWindow(value: controller))
    controller.appInbox = self
    controller.workspaceToolbar.update(counts)
  }

  /// A worker's inbox changed: reread this Mac's (coalesced).
  func localChanged() {
    guard pendingLocalRefresh == nil else { return }
    pendingLocalRefresh = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(100))
      guard let self else { return }
      pendingLocalRefresh = nil
      inbox.refreshLocal()
    }
  }

  /// Puts the one inbox view in a window's popover. One hosting
  /// controller serves every window (a popover that held it elsewhere is
  /// closed first). Showing it rereads this Mac (a local gateway read,
  /// which also covers workspaces without a window) and, only when their
  /// last read is older than `remoteStaleAfter`, the remote hosts, never
  /// prompting for a password. Refresh and pull-to-refresh reread every
  /// host.
  func present(in popover: NSPopover, now: Date = .now) {
    _ = roamingModel()
    refreshForDisplay(now: now)
    let view = inboxView
    for window in windows {
      guard let other = window.value?.inboxPopover, other !== popover,
        other.contentViewController === view
      else { continue }
      other.close()
      other.contentViewController = nil
    }
    if popover.contentViewController !== view {
      popover.contentViewController = view
    }
  }

  /// Remote hosts are reread on display at most this often.
  static let remoteStaleAfter: TimeInterval = 60
  /// When showing the inbox last reread the remote hosts.
  private(set) var remoteReadAt: Date?
  private var hostingController: NSViewController?

  /// The shared hosting controller, built on first use.
  var inboxView: NSViewController {
    if let hostingController { return hostingController }
    let controller = NSHostingController(
      rootView: NavigationStack { AttentionInboxView(inbox: inbox) }
        .frame(width: 380, height: 420)
    )
    controller.sizingOptions = [.preferredContentSize]
    hostingController = controller
    return controller
  }

  private func refreshForDisplay(now: Date) {
    let remoteStale =
      remoteReadAt.map { now.timeIntervalSince($0) >= Self.remoteStaleAfter }
      ?? true
    guard remoteStale else {
      inbox.refreshLocal()
      return
    }
    remoteReadAt = now
    inbox.refresh(interactive: false)
  }

  var counts: InboxCounts {
    InboxCounts(needsYou: inbox.needsYouCount, results: inbox.resultsCount)
  }

  private func observeCounts() {
    guard !observing else { return }
    observing = true
    withObservationTracking {
      _ = counts
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self else { return }
        self.observing = false
        self.publishCounts()
        self.observeCounts()
      }
    }
  }

  private func publishCounts() {
    let counts = counts
    windows.removeAll { $0.value == nil }
    for window in windows { window.value?.workspaceToolbar.update(counts) }
  }

  // MARK: Opening

  /// This Mac's entries open in their workspace window, revealing the pane
  /// directly (the user already chose the item); others in the Remote
  /// Hosts window's navigator.
  func open(_ destination: AttentionDestination) {
    for window in windows { window.value?.inboxPopover?.performClose(nil) }
    if destination.localHostProfileID == AttentionLinkRouter.thisMac.id {
      var reveal = destination
      reveal.intent = .reveal
      links.open(reveal)
      return
    }
    presentRemoteHosts?()
    roamingModel().openAttentionLink(AttentionLink.customURL(for: destination))
  }

  private struct WeakWindow { weak var value: MuxWorkspaceController? }
}
