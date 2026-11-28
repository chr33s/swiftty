import SwiftMuxProtocol

/// RST/1 carries the workspace actions a roaming client offers as
/// `LayoutAction`, whose wire encoding is fixed (docs/specs/roaming.md §7.6).
/// Both ends translate through `WorkspaceAction`, so a roaming split is the
/// split every other frontend makes.
extension LayoutAction {
  /// The layout action a roaming client sends for `action` on `layout`'s
  /// shown tab and pane; nil for the actions RST/1 cannot carry (zoom,
  /// floating layers, focus and resize by direction).
  public init?(_ action: WorkspaceAction, layout: RemoteLayout?) {
    let tab = layout?.activeTabLayout
    switch action {
    case .newTab: self = .newTab
    case .splitRight, .splitDown:
      self = .split(axis: action.splitAxis ?? .leftRight)
    case .closePane:
      guard let tab else { return nil }
      self = .closePane(pane: tab.activePane)
    case .closeTab:
      guard let tab else { return nil }
      self = .closeTab(tab: tab.id)
    case .nextTab, .previousTab:
      guard let layout, let tab, layout.tabs.count > 1,
        let i = layout.tabs.firstIndex(where: { $0.id == tab.id })
      else { return nil }
      let n = layout.tabs.count
      let step = action == .nextTab ? 1 : n - 1
      self = .selectTab(tab: layout.tabs[(i + step) % n].id)
    default: return nil
    }
  }

  /// The workspace actions a roaming client can send.
  public static let workspaceActions: Set<WorkspaceAction> = [
    .newTab, .closeTab, .nextTab, .previousTab, .splitRight, .splitDown,
    .closePane,
  ]

  /// The workspace action this names, and its target, on the host.
  /// Nil for selection and renames, which name their own target.
  public var workspaceAction: (WorkspaceAction, WorkspaceActionTarget)? {
    switch self {
    case let .split(axis):
      (WorkspaceAction(split: axis), WorkspaceActionTarget())
    case let .closePane(pane): (.closePane, WorkspaceActionTarget(pane: pane))
    case .newTab: (.newTab, WorkspaceActionTarget())
    case let .closeTab(tab): (.closeTab, WorkspaceActionTarget(tab: tab))
    case .focusPane, .selectTab, .renameTab, .renameWorkspace: nil
    }
  }

  /// The service command applying this on the host, which holds the
  /// workspace lease for the client. A split grows the pane the client is
  /// shown (`workspace`'s active pane). Nil when the target is gone.
  public func command(in workspace: WorkspaceSnapshot) -> MuxCommand? {
    switch self {
    case let .focusPane(pane): .focusPane(pane)
    case let .selectTab(tab): .selectTab(tab)
    case let .renameTab(tab, name): .renameTab(tab, name: name)
    case let .renameWorkspace(name):
      .renameWorkspace(.id(workspace.id), name: name)
    default:
      workspaceAction.flatMap { action, target in
        action.commands(in: workspace, target).first
      }
    }
  }
}
