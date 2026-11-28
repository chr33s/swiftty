import AppKit
import RoamingApp
import SwiftUI

/// Window › Remote Hosts: the direct client shared with the iPhone and
/// iPad apps (docs/specs/roaming.md), on the AppKit terminal surface. Saved
/// hosts, QUIC roaming (RST/1) and ordinary SSH shells to other Macs,
/// SSH keys, SFTP, pairing, the app's one attention inbox (`AppInbox`,
/// this Mac's and the remote hosts') and the client's own settings.
/// Needs no local gateway.
///
/// One window over the app's one `RoamingAppModel`, which owns the single
/// active remote terminal. Closing the window detaches that terminal, as
/// closing a workspace window detaches its workspace; the host shell is
/// kept for a later resume.
@MainActor
final class RemoteHostsWindowController: NSWindowController, NSWindowDelegate {
  let model: RoamingAppModel

  init(model: RoamingAppModel, inbox: RoamingInboxModel? = nil) {
    self.model = model
    let root = RoamingRootView(model: model, inbox: inbox)
      .environment(
        \.terminalSurfaceFactory,
        LiveTerminalSurfaceFactory(app: model)
      )
      .frame(minWidth: 640, minHeight: 420)
    let hosting = NSHostingController(rootView: root)
    hosting.sizingOptions = []
    let window = NSWindow(contentViewController: hosting)
    window.title = String(localized: "Remote Hosts")
    window.identifier = NSUserInterfaceItemIdentifier("RemoteHosts")
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
    window.isReleasedWhenClosed = false
    // Its toolbar and navigation are SwiftUI's; workspace tabs never
    // merge into it.
    window.tabbingMode = .disallowed
    window.setContentSize(NSSize(width: 900, height: 600))
    window.center()
    window.setFrameAutosaveName("RemoteHosts")
    super.init(window: window)
    window.delegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func present() {
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }

  func windowWillClose(_ notification: Notification) { model.close(.detach) }
}
