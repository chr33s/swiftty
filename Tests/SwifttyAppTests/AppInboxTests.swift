import AppKit
@testable import Swiftty
import Testing

/// The app inbox popover reuses one hosting controller and rereads remote
/// hosts only when their last read is stale (docs/specs/attention.md §3.5).
@MainActor
@Suite
struct AppInboxTests {
  @Test
  func popoversShareOneViewAndRemoteReadsAreThrottled() throws {
    let app = makeStubAppInbox()
    let start = Date()
    let first = NSPopover()
    app.present(in: first, now: start)
    let view = try #require(first.contentViewController)
    #expect(view === app.inboxView)
    #expect(app.remoteReadAt == start)
    // Shown again (in this or another window) soon after: same view, no
    // remote reread.
    let second = NSPopover()
    app.present(in: second, now: start.addingTimeInterval(5))
    #expect(second.contentViewController === view)
    app.present(in: first, now: start.addingTimeInterval(10))
    #expect(app.remoteReadAt == start)
    // Once stale, showing it rereads the remote hosts.
    let later = start.addingTimeInterval(AppInbox.remoteStaleAfter + 1)
    app.present(in: first, now: later)
    #expect(app.remoteReadAt == later)
    #expect(first.contentViewController === view)
  }
}
