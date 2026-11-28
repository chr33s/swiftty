import AppKit
import SwiftMuxProtocol
import SwifttyCore
import SwifttyMac

/// User key bindings (`keybind`), matched as the direct terminal view
/// matches them. Actions a service from an older build does not offer
/// (prompt jumps, clear screen, reset, scroll to top) are not performed
/// there, so a binding that requires a performable action passes its key
/// on.
extension MuxPaneView {
  func binding(for event: NSEvent) -> Keybindings.Binding? {
    // The window performs every workspace action; a `js:` key without
    // control or a worker that runs it reaches the terminal unbound.
    TerminalView.trigger(for: event)
      .flatMap { config.keybindings.binding(for: $0) }
      .flatMap {
        $0.applies(
          to: WorkspaceActionHandler { _ in false },
          javaScript: controller?.performsJavaScriptActions == true
        ) ? $0 : nil
      }
  }

  /// Key bindings run before the menu's key equivalents.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    return keyboard.keyEquivalent(
      in: self,
      composing: hasMarkedText(),
      binding: binding(for: event),
      perform: { perform($0.action) },
      sendUnbound: { sendUnbound(event) }
    ) ?? super.performKeyEquivalent(with: event)
  }

  /// A non-consuming binding's key, as the terminal would get it unbound.
  private func sendUnbound(_ event: NSEvent) {
    if let key = Self.semanticKey(
      for: event,
      keypadKeys: features.contains(.keypadKeys)
    ) {
      clearSelection()
      controller?.send(.key(key.0, key.1), to: pane)
    } else if let text = event.characters, !text.isEmpty {
      clearSelection()
      controller?.send(.text(text), to: pane)
    }
  }

  @discardableResult
  func perform(_ action: KeyAction) -> Bool {
    KeyActionPerformer.perform(action, on: self)
  }
}

/// Key-binding primitives through the workspace's service
/// (`KeyActionPerformer`).
extension MuxPaneView: KeyActionTarget {
  func copySelection() -> Bool {
    guard controller != nil, selection != nil else { return false }
    copy(nil)
    return true
  }

  func pasteClipboard() -> Bool {
    guard controller != nil,
      NSPasteboard.general.string(forType: .string) != nil
    else { return false }
    paste(nil)
    return true
  }

  func adjustFontSize(by points: Double) {
    controller?.adjustFontSize(by: points)
  }

  func resetFontSize() { controller?.setFontSize(nil) }

  func selectAllText() { selectAll(nil) }

  /// Positive requests scroll toward older history.
  func scrollViewport(_ scroll: ViewportScroll) -> Bool {
    guard let controller else { return false }
    switch scroll {
    case .top:
      guard controller.features.contains(.historyJumps) else { return false }
      controller.scroll(pane, .oldest)
    case .bottom: controller.scroll(pane, .bottom)
    case .pageUp: controller.scroll(pane, .pages(1))
    case .pageDown: controller.scroll(pane, .pages(-1))
    case let .lines(n): controller.scroll(pane, .lines(-n))
    }
    return true
  }

  func jumpToPrompt(_ offset: Int) -> Bool {
    guard let controller, controller.features.contains(.historyJumps),
      presented?.frame.modes.contains(.alternateScreen) == false
    else { return false }
    controller.scroll(pane, .prompt(offset))
    return true
  }

  func startSearch(text: String?) { controller?.showSearch(text: text) }

  var selectedSearchText: String? { selectedText }

  func navigateSearch(next: Bool) -> Bool {
    guard let controller else { return false }
    controller.performFind(next ? .next : .previous)
    return true
  }

  func endSearch() -> Bool {
    guard let controller, controller.searchBar?.isHidden == false else {
      return false
    }
    controller.hideSearch()
    return true
  }

  func clearScreen() -> Bool {
    guard let controller, controller.holdsLease,
      controller.features.contains(.terminalControl)
    else { return false }
    controller.clearScreen(pane)
    return true
  }

  func resetTerminal() -> Bool {
    guard let controller, controller.holdsLease,
      controller.features.contains(.terminalControl)
    else { return false }
    controller.resetTerminal(pane)
    return true
  }

  func sendBindingBytes(_ bytes: [UInt8]) -> Bool {
    guard let controller, let text = String(validating: bytes, as: UTF8.self)
    else { return false }
    clearSelection()
    controller.send(.text(text), to: pane)
    return true
  }

  /// The workspace window performs every workspace action on this pane.
  func performJavaScriptAction(_ name: String) -> Bool {
    controller?.performJavaScriptAction(name, pane: pane) == true
  }

  func performWorkspaceAction(_ action: WorkspaceAction) -> Bool {
    controller?.perform(action, pane: pane) ?? false
  }
}
