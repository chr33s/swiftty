/// A workspace layout action, named once for every entry point: menu items,
/// pane header buttons, key bindings (`keybindings` in the configuration),
/// `swiftty.action` in JavaScript, swmux prefix keys and roaming clients.
/// `commands(in:_:)` is the one mapping to the service's commands. A split
/// or new tab never names a launch: the service applies the same default
/// (shell preference, inherited directory) whichever frontend asked.
public enum WorkspaceAction: String, CaseIterable, Codable, Sendable {
  case newTab = "new_tab"
  case closeTab = "close_tab"
  case nextTab = "next_tab"
  case previousTab = "previous_tab"
  case splitRight = "split_right"
  case splitDown = "split_down"
  case closePane = "close_pane"
  case zoomPane = "zoom_pane"
  case floatPane = "float_pane"
  case dockPane = "dock_pane"
  case focusLeft = "focus_left"
  case focusRight = "focus_right"
  case focusUp = "focus_up"
  case focusDown = "focus_down"
  case resizeLeft = "resize_left"
  case resizeRight = "resize_right"
  case resizeUp = "resize_up"
  case resizeDown = "resize_down"

  /// Menu, help and discoverability title.
  public var title: String {
    switch self {
    case .newTab: "New Tab"
    case .closeTab: "End Tab"
    case .nextTab: "Next Tab"
    case .previousTab: "Previous Tab"
    case .splitRight: "Split Right"
    case .splitDown: "Split Down"
    case .closePane: "End Pane"
    case .zoomPane: "Zoom Pane"
    case .floatPane: "Float Pane"
    case .dockPane: "Dock Pane"
    case .focusLeft: "Focus Pane Left"
    case .focusRight: "Focus Pane Right"
    case .focusUp: "Focus Pane Up"
    case .focusDown: "Focus Pane Down"
    case .resizeLeft: "Resize Pane Left"
    case .resizeRight: "Resize Pane Right"
    case .resizeUp: "Resize Pane Up"
    case .resizeDown: "Resize Pane Down"
    }
  }

  /// The default key binding (Ghostty trigger syntax, `super` is Cmd).
  /// The Mac menu shows whichever trigger the configuration binds.
  public var defaultTrigger: String? {
    switch self {
    case .newTab: "super+t"
    case .closeTab: "super+ctrl+w"
    case .nextTab: "super+shift+bracket_right"
    case .previousTab: "super+shift+bracket_left"
    case .splitRight: "super+d"
    case .splitDown: "super+shift+d"
    case .closePane: "super+alt+w"
    case .zoomPane: "super+shift+enter"
    case .floatPane: "super+ctrl+f"
    case .dockPane: nil
    case .focusLeft: "super+alt+arrow_left"
    case .focusRight: "super+alt+arrow_right"
    case .focusUp: "super+alt+arrow_up"
    case .focusDown: "super+alt+arrow_down"
    case .resizeLeft: "super+ctrl+arrow_left"
    case .resizeRight: "super+ctrl+arrow_right"
    case .resizeUp: "super+ctrl+arrow_up"
    case .resizeDown: "super+ctrl+arrow_down"
    }
  }

  /// The swmux key after the prefix: a character, an arrow (`left`), or
  /// an arrow with Meta or Control (`M-left`).
  public var prefixKey: String? {
    switch self {
    case .newTab: "c"
    case .closeTab: "&"
    case .nextTab: "n"
    case .previousTab: "p"
    case .splitRight: "%"
    case .splitDown: "\""
    case .closePane: "x"
    case .zoomPane: "z"
    case .floatPane: "f"
    case .dockPane: "F"
    case .focusLeft: "left"
    case .focusRight: "right"
    case .focusUp: "up"
    case .focusDown: "down"
    case .resizeLeft: "M-left"
    case .resizeRight: "M-right"
    case .resizeUp: "M-up"
    case .resizeDown: "M-down"
    }
  }

  /// The action a swmux prefix key names.
  public init?(prefixKey: String) {
    guard let action = Self.allCases.first(where: { $0.prefixKey == prefixKey })
    else { return nil }
    self = action
  }

  /// Ends processes: frontends confirm while one is still running.
  public var isDestructive: Bool { self == .closePane || self == .closeTab }

  /// The split a split action makes.
  public var splitAxis: SplitAxis? {
    switch self {
    case .splitRight: .leftRight
    case .splitDown: .topBottom
    default: nil
    }
  }

  /// The split action making `axis`.
  public init(split axis: SplitAxis) {
    self = axis == .leftRight ? .splitRight : .splitDown
  }

  /// Where a focus or resize action points.
  public var direction: Direction? {
    switch self {
    case .focusLeft, .resizeLeft: .left
    case .focusRight, .resizeRight: .right
    case .focusUp, .resizeUp: .up
    case .focusDown, .resizeDown: .down
    default: nil
    }
  }

  public var isFocus: Bool {
    switch self {
    case .focusLeft, .focusRight, .focusUp, .focusDown: true
    default: false
    }
  }

  public var isResize: Bool {
    switch self {
    case .resizeLeft, .resizeRight, .resizeUp, .resizeDown: true
    default: false
    }
  }
}

/// What a `WorkspaceAction` applies to. Everything defaults to the active
/// tab and its active pane.
public struct WorkspaceActionTarget: Sendable, Equatable {
  /// The pane a header button or roaming client names.
  public var pane: PaneID?
  /// The tab a tab strip or roaming client names.
  public var tab: TabID?
  /// Pane frames as the frontend draws them, for focus moves. Nil uses a
  /// nominal square placement.
  public var frames: [PaneID: LayoutRect]?
  /// `float_pane`'s rectangle.
  public var bounds: LayerRect = .standard
  /// `dock_pane`'s neighbour; nil docks beside the first tiled pane.
  public var beside: PaneID?
  /// `dock_pane`'s split.
  public var axis: SplitAxis = .leftRight

  public init(
    pane: PaneID? = nil,
    tab: TabID? = nil,
    frames: [PaneID: LayoutRect]? = nil,
    bounds: LayerRect = .standard,
    beside: PaneID? = nil,
    axis: SplitAxis = .leftRight
  ) {
    self.pane = pane
    self.tab = tab
    self.frames = frames
    self.bounds = bounds
    self.beside = beside
    self.axis = axis
  }
}

extension WorkspaceAction {
  /// Keyboard resize moves a divider by this share of its split.
  public static let resizeStep = 0.05

  /// The commands performing `self` in `workspace`, in order. Empty when
  /// it does not apply there: no such pane or tab, one tab to cycle, no
  /// neighbour that way, a pane already floating (or not, to dock).
  public func commands(
    in workspace: WorkspaceSnapshot,
    _ target: WorkspaceActionTarget = WorkspaceActionTarget()
  ) -> [MuxCommand] {
    let tab: TabSnapshot? =
      if let id = target.tab {
        workspace.tabs.first { $0.id == id }
      } else if let pane = target.pane { workspace.tab(containing: pane) } else
      { workspace.activeTabSnapshot }
    guard let tab else {
      return self == .newTab ? [.newTab(name: nil, launch: nil)] : []
    }
    let pane = target.pane ?? tab.activePane
    let paneExists = workspace.pane(pane) != nil && tab.contains(pane)
    switch self {
    case .newTab: return [.newTab(name: nil, launch: nil)]
    case .closeTab: return [.endTab(tab.id)]
    case .nextTab, .previousTab:
      let tabs = workspace.tabs
      guard tabs.count > 1, let i = tabs.firstIndex(where: { $0.id == tab.id })
      else { return [] }
      let step = self == .nextTab ? 1 : tabs.count - 1
      return [.selectTab(tabs[(i + step) % tabs.count].id)]
    case .splitRight, .splitDown:
      guard paneExists, let axis = splitAxis else { return [] }
      return [.split(pane: pane, axis: axis, launch: nil)]
    case .closePane:
      guard paneExists else { return [] }
      return [.endPane(pane)]
    case .zoomPane:
      guard paneExists else { return [] }
      let focus: [MuxCommand] = pane == tab.activePane ? [] : [.focusPane(pane)]
      return focus + [.toggleZoom(tab.id)]
    case .floatPane:
      guard paneExists, tab.layer(containing: pane) == nil else { return [] }
      return [.floatPane(pane: pane, bounds: target.bounds)]
    case .dockPane:
      guard paneExists, tab.layer(containing: pane) != nil else { return [] }
      return [.dockPane(pane: pane, beside: target.beside, axis: target.axis)]
    case .focusLeft, .focusRight, .focusUp, .focusDown:
      guard let direction else { return [] }
      let frames =
        target.frames
        ?? tab.placement(
          in: LayoutRect(x: 0, y: 0, width: 1000, height: 1000),
          divider: 1,
          floatInset: 1
        )
        .panes
      guard
        let next = LayoutGeometry.focusNeighbor(
          of: pane,
          direction: direction,
          tab: tab,
          frames: frames
        ), next != pane
      else { return [] }
      return [.focusPane(next)]
    case .resizeLeft, .resizeRight, .resizeUp, .resizeDown:
      guard let direction else { return [] }
      let axis: SplitAxis =
        direction == .left || direction == .right ? .leftRight : .topBottom
      guard
        let split = tab.tree(containing: pane)?
          .enclosingSplit(of: pane, axis: axis)
      else { return [] }
      let grow = direction == .right || direction == .down
      let ratio = min(
        0.95,
        max(0.05, split.ratio + (grow ? Self.resizeStep : -Self.resizeStep))
      )
      if let layer = tab.layer(containing: pane) {
        return [.setLayerRatio(layer: layer.id, path: split.path, ratio: ratio)]
      }
      return [.setSplitRatio(tab: tab.id, path: split.path, ratio: ratio)]
    }
  }
}
