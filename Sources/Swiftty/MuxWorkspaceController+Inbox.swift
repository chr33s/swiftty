import AppKit
import MuxNavigation
import SwiftMuxClient
import SwiftMuxProtocol
import SwifttyCore

/// The attention inbox in a workspace window: the toolbar badge and a
/// popover showing the app's one inbox (`AppInbox`), across this Mac's
/// workspaces and every saved remote host. The window reports its
/// worker's inbox updates so that inbox rereads this Mac's promptly.
/// Opening an item goes through the app's link router, which reveals the
/// pane in whichever window holds its workspace (spec.inbox.md §3.5).
extension MuxWorkspaceController {
  /// Subscribes to this worker's inbox updates: no lease, frames or
  /// resize involved. The updates are only a prompt to reread.
  func startInbox() {
    let connection = connection
    // Without updates the inbox still rereads whenever it is shown.
    Task { _ = try? await connection.execute(.subscribeInbox(true)) }
  }

  func toggleInbox() {
    if let popover = inboxPopover, popover.isShown {
      popover.performClose(nil)
      return
    }
    guard let appInbox else { return }
    let popover = inboxPopover ?? NSPopover()
    popover.behavior = .transient
    popover.contentViewController = appInbox.makeView()
    inboxPopover = popover
    // Tabs on the left keep the inbox over the sidebar; on top, in the
    // toolbar's trailing corner.
    let button = workspaceToolbar.sidebarControls.inboxButton
    if tabPosition == .left, button.window != nil {
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
      return
    }
    let content = workspaceContent
    popover.show(
      relativeTo: NSRect(
        x: content.bounds.maxX - 40,
        y: content.bounds.maxY - 2,
        width: 1,
        height: 1
      ),
      of: content,
      preferredEdge: .minY
    )
  }

  /// Reports a failed attention or takeover command as an alert (or the
  /// test hook), never while closed.
  func inboxFailed(_ error: any Error, alert: Bool = true) {
    guard !isClosed, alert else { return }
    notice(Self.describeFailure(error))
  }

  /// Plain wording for a failed attention, reveal or takeover command.
  static func describeFailure(_ error: any Error) -> String {
    guard let error = error as? MuxError else {
      return "SwiftMux could not complete the request: \(error)"
    }
    switch error.code {
    case .leaseHeld:
      return
        "Another window or device controls this workspace. Open the item again to take over."
    case .staleRevision:
      return
        "Control of the workspace changed while you were deciding. Nothing was taken over."
    case .connectionLost, .quiescing:
      return "The SwiftMux service is not reachable."
    case .serverInstanceChanged:
      return "The SwiftMux service restarted; the inbox was reloaded."
    case .notFound: return "That workspace or pane no longer exists."
    case .resourceLimit:
      return "SwiftMux is at a limit: \(DisplayText.sanitize(error.message))"
    default:
      let detail = DisplayText.sanitize(error.message)
      return detail.isEmpty
        ? "SwiftMux refused the request (\(error.code.rawValue))."
        : "SwiftMux refused the request: \(detail)"
    }
  }

  /// Shows `target` in a new window on a new connection, replacing this
  /// one that lost its lease (`MuxWorkspaceController.reveal`) in its
  /// place. A workspace held elsewhere is taken over silently or after
  /// confirmation (`MuxTakeControl.decide`). `done` receives the window
  /// that took control, or nil when declined or failed.
  func reattach(
    _ target: PaneTarget,
    takeover lease: UInt64? = nil,
    done: @escaping @MainActor (MuxWorkspaceController?) -> Void = { _ in }
  ) {
    Task { [weak self] in
      guard let self else { return done(nil) }
      let frame = window?.frame
      var replacement: MuxWorkspaceController?
      do {
        let shown = try await Self.reveal(
          target,
          in: self,
          configuration: config,
          connect: connectService,
          takeover: lease
        ) { controller in
          replacement = controller
          if let frame { controller.window?.setFrame(frame, display: false) }
          controller.connectService = self.connectService
          controller.decideTakeControl = self.decideTakeControl
          controller.observesAfterTakeover = self.observesAfterTakeover
          controller.onReplaced = self.onReplaced
          self.onReplaced?(controller)
        }
        done(shown)
      } catch is CancellationError { done(nil) } catch let error as MuxError
        where replacement == nil && !isClosed
        && (error.code == .leaseHeld || error.code == .staleRevision)
      {
        confirmTakeover(
          target.workspace,
          moved: lease != nil,
          declined: { done(nil) }
        ) { [weak self] lease in
          guard let self else { return done(nil) }
          reattach(target, takeover: lease, done: done)
        }
      } catch {
        let recipient = replacement ?? self
        if !recipient.isClosed { recipient.inboxFailed(error, alert: true) }
        done(replacement)
      }
    }
  }

  /// Takes over `wsID` at the lease generation listed now, asking first
  /// unless `MuxTakeControl.decide` allows it silently, then calls `take`
  /// with it. If the lease moves meanwhile, the takeover fails
  /// `staleRevision` and `take`'s caller decides again.
  func confirmTakeover(
    _ wsID: WorkspaceID,
    moved: Bool,
    declined: @escaping @MainActor () -> Void = {},
    take: @escaping @MainActor (UInt64) -> Void
  ) {
    let connection = connection
    Task { [weak self] in
      let summary: WorkspaceSummary
      do {
        guard
          case let .workspaces(list) = try await connection.execute(
            .listWorkspaces,
            timeout: .seconds(5)
          )
        else {
          throw MuxError(.invalidRequest, "unexpected workspace-list reply")
        }
        guard let found = list.first(where: { $0.id == wsID }) else {
          throw MuxError(.notFound)
        }
        summary = found
      } catch {
        if let self, !isClosed { inboxFailed(error, alert: true) }
        return declined()
      }
      guard let self, !isClosed else { return declined() }
      let decision = decideTakeControl(summary)
      guard case .ask = decision else { return take(decision.generation) }
      let name = DisplayText.workspaceName(summary.name)
      let holder = MuxTakeControl.describe(summary.leaseHolder)
      askTakeover(
        moved
          ? "Control of workspace “\(name)” changed while you were deciding. Take control now?"
          : "Take control of workspace “\(name)”?",
        holder: holder,
        declined: declined
      ) { take(decision.generation) }
    }
  }
}
