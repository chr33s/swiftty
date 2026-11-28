import SwiftMuxProtocol

/// A viewport move a key binding asks for. A local surface turns it into
/// lines (`delta`); a SwiftMux pane sends it to the service.
public enum ViewportScroll: Equatable, Sendable {
  case top, bottom, pageUp, pageDown
  /// Ghostty's `scroll_page_lines:n`: positive `n` scrolls down, toward
  /// the newest output.
  case lines(Int)

  public init?(_ action: KeyAction) {
    switch action {
    case .scrollToTop: self = .top
    case .scrollToBottom: self = .bottom
    case .scrollPageUp: self = .pageUp
    case .scrollPageDown: self = .pageDown
    case let .scrollPageLines(n): self = .lines(n)
    default: return nil
    }
  }

  /// Viewport lines, positive towards history, for `rows` shown and
  /// `history` lines above them.
  public func delta(rows: Int, history: Int) -> Int {
    switch self {
    case .top: history
    case .bottom: -history
    case .pageUp: rows
    case .pageDown: -rows
    case let .lines(n): n == .min ? .max : -n
    }
  }
}

/// What a terminal surface does for each key-binding action. Each view
/// (the direct Mac and UIKit terminals, the SwiftMux pane) implements these
/// primitives against its own state; `KeyActionPerformer` is the one
/// mapping from `KeyAction` to them. Each returns whether it did anything,
/// so a `performable:` binding can pass its key on.
@MainActor
public protocol KeyActionTarget: AnyObject {
  func copySelection() -> Bool
  func pasteClipboard() -> Bool
  /// Positive grows the font.
  func adjustFontSize(by points: Double)
  func resetFontSize()
  func selectAllText()
  func scrollViewport(_ scroll: ViewportScroll) -> Bool
  /// Previous (negative) or next prompt.
  func jumpToPrompt(_ offset: Int) -> Bool
  /// Shows the find bar, seeded with `text` when given.
  func startSearch(text: String?)
  /// The selection `search_selection` seeds the find bar with.
  var selectedSearchText: String? { get }
  func navigateSearch(next: Bool) -> Bool
  func endSearch() -> Bool
  func clearScreen() -> Bool
  func resetTerminal() -> Bool
  /// Bytes for `text:`, `csi:` and `esc:` bindings.
  func sendBindingBytes(_ bytes: [UInt8]) -> Bool
  /// A workspace action, which the surface's host performs; false when it
  /// has none (`workspaceActionHandler`).
  func performWorkspaceAction(_ action: WorkspaceAction) -> Bool
  /// A `js:` binding's handler; false when the surface has no JavaScript
  /// (only SwiftMux panes do).
  func performJavaScriptAction(_ name: String) -> Bool
}

extension KeyActionTarget {
  public func performJavaScriptAction(_ name: String) -> Bool { false }
}

/// Workspace actions a terminal surface's host performs for its key
/// bindings: the native workspace window, or a roaming client's layout
/// control. A surface with none passes those keys on.
public struct WorkspaceActionHandler {
  /// The actions `perform` takes; bindings for the rest pass their key on.
  public var actions: Set<WorkspaceAction>
  public var perform: @MainActor (WorkspaceAction) -> Bool

  public init(
    actions: Set<WorkspaceAction> = Set(WorkspaceAction.allCases),
    perform: @escaping @MainActor (WorkspaceAction) -> Bool
  ) {
    self.actions = actions
    self.perform = perform
  }
}

/// The one performer for terminal key-binding actions.
public enum KeyActionPerformer {
  @MainActor
  @discardableResult
  public static func perform(
    _ action: KeyAction,
    on target: some KeyActionTarget
  ) -> Bool {
    if let scroll = ViewportScroll(action) {
      return target.scrollViewport(scroll)
    }
    switch action {
    case .copyToClipboard: return target.copySelection()
    case .pasteFromClipboard: return target.pasteClipboard()
    case let .increaseFontSize(n): target.adjustFontSize(by: n)
    case let .decreaseFontSize(n): target.adjustFontSize(by: -n)
    case .resetFontSize: target.resetFontSize()
    case .selectAll: target.selectAllText()
    case let .jumpToPrompt(n): return target.jumpToPrompt(n)
    case .startSearch: target.startSearch(text: nil)
    case .searchSelection:
      guard let text = target.selectedSearchText, !text.isEmpty else {
        return false
      }
      target.startSearch(text: text)
    case let .navigateSearch(next): return target.navigateSearch(next: next)
    case .endSearch: return target.endSearch()
    case .clearScreen: return target.clearScreen()
    case .reset: return target.resetTerminal()
    case .text, .textBytes, .csi, .esc:
      guard let bytes = action.bytes else { return false }
      return target.sendBindingBytes(bytes)
    case let .workspace(workspace):
      return target.performWorkspaceAction(workspace)
    case let .javaScript(name): return target.performJavaScriptAction(name)
    case .ignore: break
    case .scrollToTop, .scrollToBottom, .scrollPageUp, .scrollPageDown,
      .scrollPageLines:
      break  // ViewportScroll above.
    }
    return true
  }
}

extension Keybindings.Binding {
  /// Whether a surface whose host performs `handler`'s workspace actions,
  /// and runs `js:` handlers when `javaScript`, takes this binding; one it
  /// cannot perform is left to the menu or the terminal, as if unbound.
  public func applies(
    to handler: WorkspaceActionHandler?,
    javaScript: Bool
  ) -> Bool {
    switch action {
    case let .workspace(action):
      return handler?.actions.contains(action) == true
    case .javaScript: return javaScript
    default: return true
    }
  }
}
