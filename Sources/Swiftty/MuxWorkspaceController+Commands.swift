import AppKit
import SwiftMuxProtocol

/// Workspace menu commands. They travel the responder chain, so each
/// reaches the focused window's controller (the window's delegate), never
/// another workspace; a text field or field editor that handles a
/// selector itself keeps it.
extension MuxWorkspaceController {
  /// Every workspace action's menu item: the action is its represented
  /// object (`WorkspaceAction.rawValue`).
  @objc
  func performWorkspaceAction(_ sender: NSMenuItem) {
    guard let name = sender.representedObject as? String,
      let action = WorkspaceAction(rawValue: name)
    else { return }
    perform(action)
  }

  /// `action`'s commands for `pane` (or the active pane) or `tab`, with the
  /// frames and ratios this window shows.
  func commands(
    _ action: WorkspaceAction,
    pane: PaneID? = nil,
    tab: TabID? = nil
  ) -> [MuxCommand] {
    guard holdsLease, var ws = workspace else { return [] }
    if action == .floatPane || action == .dockPane,
      !features.contains(.floatingLayers)
    {
      return []
    }
    var target = WorkspaceActionTarget(pane: pane, tab: tab)
    // Focus and resize follow the active tab as drawn (a divider drag
    // shown before the service commits it).
    if action.direction != nil, let shown = displayedTab(),
      tab == nil || tab == shown.id, pane.map(shown.contains) ?? true,
      let index = ws.tabs.firstIndex(where: { $0.id == shown.id })
    {
      ws.tabs[index] = shown
      target.frames =
        shown.placement(
          in: contentRect(for: shown, in: layoutView.bounds),
          divider: MuxLayoutView.divider,
          floatInset: MuxLayoutView.floatInset
        )
        .panes
    }
    return action.commands(in: ws, target)
  }

  /// Performs `action`: the one route for menu items, pane header buttons,
  /// the toolbar, the tab strip and key bindings. Ending a pane or tab
  /// asks first while a process runs. Returns whether it applied.
  @discardableResult
  func perform(
    _ action: WorkspaceAction,
    pane: PaneID? = nil,
    tab: TabID? = nil
  ) -> Bool {
    let commands = commands(action, pane: pane, tab: tab)
    guard !commands.isEmpty else { return false }
    if action.isDestructive {
      for command in commands { confirmEnd(command) }
      return true
    }
    for command in commands {
      switch command {
      // A keyboard resize moves the divider as a drag does: clamped to
      // the minimum pane size and coalesced.
      case let .setSplitRatio(_, path, ratio): setRatio(ratio, path: path)
      case let .setLayerRatio(layer, path, ratio):
        setRatio(ratio, path: path, layer: layer)
      case let .focusPane(next):
        focus(next)
        if action.isFocus, let view = views[next] {
          window?.makeFirstResponder(view)
        }
      default: self.command(command)
      }
    }
    return true
  }

  @objc
  func endCurrentWorkspace(_ sender: Any?) { endWorkspace() }

  @objc
  func renameActiveTab(_ sender: Any?) { beginRenamingActiveTab() }

  @objc
  func renameCurrentWorkspace(_ sender: Any?) { beginRenamingWorkspace() }

  /// Shows the active pane's saved output, read-only (§12.2.8).
  @objc
  func showPreviousOutput(_ sender: Any?) {
    guard let gateway, let id = attachedWorkspace, let pane = activePane else {
      return
    }
    let font = NSFont.monospacedSystemFont(
      ofSize: CGFloat(config.fontSize),
      weight: .regular
    )
    let title = "Previous Output — \(window?.title ?? "")"
    Task { @MainActor [weak self] in
      do {
        let output = try await gateway.previousOutput(id, pane: pane)
        let viewer = SavedOutputViewer(output: output, title: title, font: font)
        self?.previousOutputViewers.append(viewer)
        viewer.showWindow(nil)
      } catch {
        let alert = NSAlert(error: error)
        alert.messageText = "No previous output for this pane"
        alert.runModal()
      }
    }
  }

  @objc
  func discardPreviousOutput(_ sender: Any?) {
    guard let gateway, let id = attachedWorkspace else { return }
    offersPreviousOutput = false
    for viewer in previousOutputViewers { viewer.close() }
    previousOutputViewers.removeAll()
    Task { try? await gateway.discardPreviousOutput(id, pane: nil) }
  }

  @objc
  func increaseFontSize(_ sender: Any?) { adjustFontSize(by: 1) }

  @objc
  func decreaseFontSize(_ sender: Any?) { adjustFontSize(by: -1) }

  @objc
  func resetFontSize(_ sender: Any?) { setFontSize(nil) }

  /// Commands need this window's lease (a detached window offers none)
  /// and the target they name.
  @objc
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(increaseFontSize(_:)), #selector(decreaseFontSize(_:)),
      #selector(resetFontSize(_:)):
      return !isClosed
    default: break
    }
    if item.action == #selector(performWorkspaceAction(_:)) {
      guard let name = item.representedObject as? String,
        let action = WorkspaceAction(rawValue: name)
      else { return false }
      return !commands(action).isEmpty
    }
    guard holdsLease, let tab = activeTab else { return false }
    switch item.action {
    case #selector(showPreviousOutput(_:)),
      #selector(discardPreviousOutput(_:)):
      return offersPreviousOutput && gateway != nil
    case #selector(closeActiveLayer(_:)):
      return features.contains(.floatingLayers)
        && tab.layer(containing: tab.activePane) != nil
    case #selector(minimizeActiveLayer(_:)):
      guard features.contains(.floatingLayers),
        let layer = tab.layer(containing: tab.activePane)
      else { return false }
      return tab.canMinimize(layer)
    default: return true
    }
  }

}
