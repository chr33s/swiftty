import AppKit
import SwiftMuxClient
import SwiftMuxProtocol
@testable import Swiftty
import SwifttyCore
import Testing

/// The Mac menu, pane headers and key bindings name workspace actions
/// from the one `WorkspaceAction` table.
@MainActor
struct WorkspaceActionMenuTests {
  @Test
  func `every workspace action has one menu item that performs it`() {
    let delegate = AppDelegate(
      gatewayApplication: MuxGatewayApplication(connect: {
        throw MuxError(.connectionLost, "no gateway in this test")
      })
    )
    func items(_ menu: NSMenu) -> [NSMenuItem] {
      menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) }
    }
    let performing = items(delegate.makeMenu())
      .filter {
        $0.action == #selector(
          MuxWorkspaceController.performWorkspaceAction(_:)
        )
      }
    let named = performing.compactMap {
      ($0.representedObject as? String)
        .flatMap { WorkspaceAction(rawValue: $0) }
    }
    #expect(named.count == performing.count)
    #expect(Set(named) == Set(WorkspaceAction.allCases))
    #expect(named.count == WorkspaceAction.allCases.count)
    for item in performing {
      let action = WorkspaceAction(rawValue: item.representedObject as! String)!
      #expect(item.title.hasPrefix(action.title))
    }
  }

  /// The default table keeps the shortcuts the menu used to hard-code.
  @Test
  func `default workspace shortcuts are the Mac menu's`() throws {
    func arrow(_ key: Int) -> String {
      String(Character(UnicodeScalar(UInt16(key))!))
    }
    let expected: [(WorkspaceAction, String, NSEvent.ModifierFlags)] = [
      (.newTab, "t", .command), (.splitRight, "d", .command),
      (.splitDown, "d", [.command, .shift]),
      (.floatPane, "f", [.command, .control]),
      (.closePane, "w", [.command, .option]),
      (.closeTab, "w", [.command, .control]),
      (.nextTab, "]", [.command, .shift]),
      (.previousTab, "[", [.command, .shift]),
      (.zoomPane, "\r", [.command, .shift]),
      (.focusLeft, arrow(NSLeftArrowFunctionKey), [.command, .option]),
      (.focusDown, arrow(NSDownArrowFunctionKey), [.command, .option]),
      (.resizeRight, arrow(NSRightArrowFunctionKey), [.command, .control]),
      (.resizeUp, arrow(NSUpArrowFunctionKey), [.command, .control]),
    ]
    for (action, key, modifiers) in expected {
      let trigger = try #require(
        Keybindings.defaults.trigger(for: .workspace(action))
      )
      let equivalent = try #require(AppDelegate.keyEquivalent(trigger))
      #expect(equivalent.key == key, "\(action)")
      #expect(equivalent.modifiers == modifiers, "\(action)")
    }
    #expect(Keybindings.defaults.trigger(for: .workspace(.dockPane)) == nil)
  }

  /// The header's buttons are workspace actions; the float button docks a
  /// floating pane.
  @Test
  func `header buttons emit workspace actions`() throws {
    let header = MuxPaneHeader()
    var emitted: [WorkspaceAction] = []
    header.onAction = { emitted.append($0) }
    #expect(Set(header.actionButtons.keys) == Set(MuxPaneHeader.actions))
    for action in MuxPaneHeader.actions {
      try #require(header.actionButtons[action]).performClick(nil)
    }
    #expect(emitted == MuxPaneHeader.actions)
    header.state.isFloating = true
    header.state.canFloat = true
    try #require(header.actionButtons[.floatPane]).performClick(nil)
    #expect(emitted.last == .dockPane)
    #expect(header.actionButtons[.floatPane]?.toolTip == "Dock Pane")
  }
}
