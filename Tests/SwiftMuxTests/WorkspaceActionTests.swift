import Foundation
import ScreenProtocol
import SwiftMuxProtocol
@testable import SwiftMuxService
@testable import SwiftMuxTerminal
import SwifttyConfig
import SwifttyCore
import SwifttyJS
import Testing

/// One `WorkspaceAction` table and one mapping to `MuxCommand`, whichever
/// entry point names the action.
@Suite
struct WorkspaceActionTests {
  let left = PaneID()
  let right = PaneID()
  let other = PaneID()
  let first = TabID()
  let second = TabID()

  var workspace: WorkspaceSnapshot {
    WorkspaceSnapshot(
      id: WorkspaceID(),
      name: "w",
      tabs: [
        TabSnapshot(
          id: first,
          name: "1",
          layout: .split(
            axis: .leftRight,
            ratio: 0.5,
            first: .pane(left),
            second: .pane(right)
          ),
          activePane: right
        ),
        TabSnapshot(
          id: second,
          name: "2",
          layout: .pane(other),
          activePane: other
        ),
      ],
      activeTab: first,
      panes: [left, right, other]
        .map { PaneSummary(id: $0, columns: 80, rows: 24) },
      layoutRevision: 1
    )
  }

  @Test
  func `names, default keys and prefix keys are unique`() {
    let all = WorkspaceAction.allCases
    #expect(Set(all.map(\.rawValue)).count == all.count)
    let triggers = all.compactMap(\.defaultTrigger)
    #expect(Set(triggers).count == triggers.count)
    let prefixes = all.compactMap(\.prefixKey)
    #expect(Set(prefixes).count == prefixes.count)
    for action in all {
      #expect(action.rawValue.allSatisfy { $0.isLowercase || $0 == "_" })
      #expect(
        action.prefixKey.flatMap(WorkspaceAction.init(prefixKey:)) == action
      )
      // Every action can be bound by its name, and only by its name.
      var bindings = Keybindings()
      #expect(bindings.apply("ctrl+a=\(action.rawValue)") == nil)
      #expect(
        bindings.action(for: KeyTrigger(.character("a"), modifiers: .control))
          == .workspace(action)
      )
      #expect(bindings.apply("ctrl+a=\(action.rawValue):1") != nil)
      if action.defaultTrigger != nil {
        #expect(Keybindings.defaults.trigger(for: .workspace(action)) != nil)
      }
    }
  }

  /// A split from the Mac menu, a header button, a key binding, swmux's
  /// prefix key, JavaScript and a roaming client is one command, and it
  /// never names a launch: the service applies the default.
  @Test
  func `every entry point splits with the same command`() throws {
    let ws = workspace
    let expected = MuxCommand.split(pane: right, axis: .leftRight, launch: nil)
    // Menu, header (the active pane), key binding.
    #expect(WorkspaceAction.splitRight.commands(in: ws) == [expected])
    #expect(
      WorkspaceAction.splitRight.commands(in: ws, .init(pane: right)) == [
        expected
      ]
    )
    var bindings = Keybindings()
    _ = bindings.apply("super+d=split_right")
    guard
      case let .workspace(bound)? = bindings.action(
        for: KeyTrigger(.character("d"), modifiers: .command)
      )
    else { throw Failure("binding") }
    #expect(bound.commands(in: ws) == [expected])
    // swmux prefix key.
    #expect(WorkspaceAction(prefixKey: "%")?.commands(in: ws) == [expected])
    // JavaScript: the action the script emits.
    let script = try JSONDecoder()
      .decode(
        JavaScriptAction.self,
        from: Data(#"{"kind":"action","action":"split_right","pane":"x"}"#.utf8)
      )
    #expect(script.action?.commands(in: ws, .init(pane: right)) == [expected])
    // Roaming: the client's LayoutAction (wire-compatible) on the host.
    let wire = try #require(LayoutAction(.splitRight, layout: RemoteLayout(ws)))
    #expect(wire == .split(axis: .leftRight))
    #expect(wire.command(in: ws) == expected)
    let down = try #require(LayoutAction(.splitDown, layout: RemoteLayout(ws)))
    #expect(
      down.command(in: ws) == .split(pane: right, axis: .topBottom, launch: nil)
    )
  }

  @Test
  func `tab, pane and layer actions map to their commands`() {
    let ws = workspace
    #expect(
      WorkspaceAction.newTab.commands(in: ws) == [
        .newTab(name: nil, launch: nil)
      ]
    )
    #expect(WorkspaceAction.closeTab.commands(in: ws) == [.endTab(first)])
    #expect(
      WorkspaceAction.closeTab.commands(in: ws, .init(tab: second)) == [
        .endTab(second)
      ]
    )
    #expect(WorkspaceAction.nextTab.commands(in: ws) == [.selectTab(second)])
    #expect(
      WorkspaceAction.previousTab.commands(in: ws) == [.selectTab(second)]
    )
    #expect(WorkspaceAction.closePane.commands(in: ws) == [.endPane(right)])
    #expect(WorkspaceAction.zoomPane.commands(in: ws) == [.toggleZoom(first)])
    // A header's zoom on another pane focuses it first.
    #expect(
      WorkspaceAction.zoomPane.commands(in: ws, .init(pane: left)) == [
        .focusPane(left), .toggleZoom(first),
      ]
    )
    #expect(
      WorkspaceAction.floatPane.commands(in: ws) == [
        .floatPane(pane: right, bounds: .standard)
      ]
    )
    // Docking needs a floating pane.
    #expect(WorkspaceAction.dockPane.commands(in: ws).isEmpty)
    #expect(WorkspaceAction.focusLeft.commands(in: ws) == [.focusPane(left)])
    #expect(WorkspaceAction.focusRight.commands(in: ws).isEmpty)
    #expect(WorkspaceAction.focusUp.commands(in: ws).isEmpty)
    #expect(
      WorkspaceAction.resizeLeft.commands(in: ws) == [
        .setSplitRatio(tab: first, path: [], ratio: 0.45)
      ]
    )
    #expect(WorkspaceAction.resizeUp.commands(in: ws).isEmpty)
    // A pane the workspace does not have.
    #expect(
      WorkspaceAction.splitDown.commands(in: ws, .init(pane: PaneID())).isEmpty
    )
  }

  @Test
  func `roaming carries only what RST-1 can`() throws {
    let ws = workspace
    let layout = RemoteLayout(ws)
    for action in WorkspaceAction.allCases {
      let wire = LayoutAction(action, layout: layout)
      #expect((wire != nil) == LayoutAction.workspaceActions.contains(action))
      // Both ends agree: the host maps the wire action back to the same
      // commands the action has everywhere else.
      if let wire, let mapped = wire.command(in: ws) {
        #expect(action.commands(in: ws).first == mapped, "\(action)")
      }
    }
    #expect(LayoutAction(.closePane, layout: layout) == .closePane(pane: right))
    #expect(LayoutAction(.nextTab, layout: layout) == .selectTab(tab: second))
  }

  @Test
  @MainActor
  func `swmux help lists every prefix key`() {
    let help = TerminalClient.help.joined(separator: "\n")
    for action in WorkspaceAction.allCases {
      #expect(help.contains(action.title.lowercased()), "\(action)")
    }
  }

  /// A split's default launch is decided in the service, so every entry
  /// point gets the same shell, directory and environment.
  @Test
  func `the service resolves a split's launch`() {
    let ws = Workspace(
      name: "w",
      tabs: [],
      activeTab: TabID(),
      remainOnExit: false,
      launch: LaunchSpec(
        command: ["/usr/bin/top"],
        workingDirectory: "/start",
        environment: ["A": "workspace", "B": "kept"]
      )
    )
    // No preference: a split is a login shell in the pane's directory, a
    // tab repeats the workspace's command.
    let split = ws.defaultLaunch(
      preferred: nil,
      directory: "/pane",
      keepsCommand: false
    )
    #expect(split.command == nil)
    #expect(split.workingDirectory == "/pane")
    #expect(split.environment == ["A": "workspace", "B": "kept"])
    let tab = ws.defaultLaunch(
      preferred: nil,
      directory: nil,
      keepsCommand: true
    )
    #expect(tab == ws.launch)
    // A preferred shell runs for both, its environment over the workspace's.
    let preferred = PreferredShellLaunch(
      .bash,
      profiles: [
        "bash": ShellLaunchProfile(
          arguments: ["--login"],
          environment: ["A": "profile"]
        )
      ]
    )
    for keepsCommand in [false, true] {
      let launch = ws.defaultLaunch(
        preferred: preferred,
        directory: keepsCommand ? nil : "/pane",
        keepsCommand: keepsCommand
      )
      #expect(launch.command == ["/bin/bash", "--login"])
      #expect(launch.environment == ["A": "profile", "B": "kept"])
      #expect(launch.workingDirectory == (keepsCommand ? "/start" : "/pane"))
    }
    let directory = PreferredShellLaunch(workingDirectory: "/profile")
    #expect(
      ws.defaultLaunch(
        preferred: directory,
        directory: "/pane",
        keepsCommand: false
      )
      .workingDirectory == "/profile"
    )
    // `custom` without an executable keeps the configured command.
    let custom = PreferredShellLaunch(.custom, profiles: [:])
    #expect(custom.keepsCommand)
    #expect(
      ws.defaultLaunch(preferred: custom, directory: nil, keepsCommand: true)
        .command == ["/usr/bin/top"]
    )
  }

  struct Failure: Error {
    let message: String
    init(_ message: String) { self.message = message }
  }
}
