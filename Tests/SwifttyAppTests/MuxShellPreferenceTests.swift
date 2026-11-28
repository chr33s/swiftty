import CoreTestSupport
import AppKit
import SwiftMuxClient
import SwiftMuxProtocol
@testable import Swiftty
import SwifttyConfig
import SwifttyCore
import Testing

extension MuxInboxRefreshTests {
  /// The window names no launch for a tab or split, whatever shell it
  /// prefers: the service applies the preference and the inherited
  /// directory, as for every other entry point (`WorkspaceAction`).
  @Test(arguments: [false, true])
  func tabsAndSplitsLeaveTheLaunchToTheService(preferred: Bool) async throws {
    _ = NSApplication.shared
    let pane = PaneID()
    let tab = TabID()
    let service = InboxReplyService(
      workspace: WorkspaceSnapshot(
        id: WorkspaceID(),
        name: "Test",
        tabs: [
          TabSnapshot(id: tab, name: "1", layout: .pane(pane), activePane: pane)
        ],
        activeTab: tab,
        panes: [PaneSummary(id: pane, columns: 80, rows: 24)],
        layoutRevision: 1
      )
    )
    let connection = try await MuxConnection.connect(
      endpoint: service.listener.endpoint,
      frontend: .native
    )
    var config = Configuration.configured([
      ("command", "direct:/bin/echo configuration-default"),
      ("working-directory", "/tmp"),
    ])
    if preferred { config.preferredShell = .bash }
    let controller = try await MuxWorkspaceController.open(
      .id(service.workspace.id),
      configuration: config,
      connection: connection
    )
    defer { controller.close() }
    let menu = NSMenuItem(
      title: "",
      action: #selector(MuxWorkspaceController.performWorkspaceAction(_:)),
      keyEquivalent: ""
    )
    menu.representedObject = WorkspaceAction.splitRight.rawValue
    #expect(controller.perform(.newTab))
    controller.performWorkspaceAction(menu)
    #expect(controller.perform(.splitDown))
    try #require(
      await until { service.state.withLock { $0.splitLaunches.count == 2 } }
    )
    #expect(service.state.withLock { $0.tabLaunches } == [nil])
    #expect(service.state.withLock { $0.splitLaunches } == [nil, nil])
    await controller.detach()
  }

  /// A worker without `js:` key actions (an older build) performs none: the
  /// key reaches the pane's program as if unbound, never swallowed.
  @Test
  func javaScriptKeysPassThroughWithoutKeyActions() async throws {
    _ = NSApplication.shared
    let pane = PaneID()
    let tab = TabID()
    let service = InboxReplyService(
      workspace: WorkspaceSnapshot(
        id: WorkspaceID(),
        name: "Test",
        tabs: [
          TabSnapshot(id: tab, name: "1", layout: .pane(pane), activePane: pane)
        ],
        activeTab: tab,
        panes: [PaneSummary(id: pane, columns: 80, rows: 24)],
        layoutRevision: 1
      )
    )
    service.state.withLock { $0.acknowledgeInputs = true }
    let connection = try await MuxConnection.connect(
      endpoint: service.listener.endpoint,
      frontend: .native
    )
    var config = Configuration()
    #expect(config.keybindings.apply("ctrl+k=js:demo") == nil)
    let controller = try await MuxWorkspaceController.open(
      .id(service.workspace.id),
      configuration: config,
      connection: connection
    )
    defer { controller.close() }
    #expect(!controller.features.contains(.javaScriptKeyActions))
    #expect(!controller.performsJavaScriptActions)
    let view = try #require(controller.views[pane])
    #expect(controller.window?.makeFirstResponder(view) == true)
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: .control,
        timestamp: 0,
        windowNumber: controller.window?.windowNumber ?? 0,
        context: nil,
        characters: "\u{b}",
        charactersIgnoringModifiers: "k",
        isARepeat: false,
        keyCode: 40
      )
    )
    #expect(view.binding(for: event) == nil)
    #expect(!view.performKeyEquivalent(with: event))
    view.keyDown(with: event)
    #expect(await until { service.state.withLock { !$0.inputRecords.isEmpty } })
    await controller.detach()
  }
}
