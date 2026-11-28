import SwiftMuxProtocol
import Testing
@testable import SwifttyCore

/// The one `KeyAction` performer: each action reaches its primitive, and a
/// workspace action reaches the surface's host.
@MainActor
struct KeyActionPerformerTests {
  final class Recorder: KeyActionTarget {
    var calls: [String] = []
    var selection: String?
    var result = true

    func copySelection() -> Bool { record("copy") }
    func pasteClipboard() -> Bool { record("paste") }
    func adjustFontSize(by points: Double) { calls.append("font \(points)") }
    func resetFontSize() { calls.append("font reset") }
    func selectAllText() { calls.append("select all") }
    func scrollViewport(_ scroll: ViewportScroll) -> Bool {
      record("scroll \(scroll)")
    }
    func jumpToPrompt(_ offset: Int) -> Bool { record("prompt \(offset)") }
    func startSearch(text: String?) { calls.append("search \(text ?? "-")") }
    var selectedSearchText: String? { selection }
    func navigateSearch(next: Bool) -> Bool { record("find \(next)") }
    func endSearch() -> Bool { record("end search") }
    func clearScreen() -> Bool { record("clear") }
    func resetTerminal() -> Bool { record("reset") }
    func sendBindingBytes(_ bytes: [UInt8]) -> Bool { record("bytes \(bytes)") }
    func performWorkspaceAction(_ action: WorkspaceAction) -> Bool {
      record(action.rawValue)
    }

    private func record(_ call: String) -> Bool {
      calls.append(call)
      return result
    }
  }

  @Test
  func `each action reaches one primitive`() {
    let target = Recorder()
    let cases: [(KeyAction, String)] = [
      (.copyToClipboard, "copy"), (.pasteFromClipboard, "paste"),
      (.increaseFontSize(2), "font 2.0"), (.decreaseFontSize(1), "font -1.0"),
      (.resetFontSize, "font reset"), (.selectAll, "select all"),
      (.scrollToTop, "scroll top"), (.scrollToBottom, "scroll bottom"),
      (.scrollPageUp, "scroll pageUp"), (.scrollPageDown, "scroll pageDown"),
      (.scrollPageLines(3), "scroll lines(3)"),
      (.jumpToPrompt(-1), "prompt -1"), (.startSearch, "search -"),
      (.navigateSearch(next: false), "find false"), (.endSearch, "end search"),
      (.clearScreen, "clear"), (.reset, "reset"),
      (.csi("A"), "bytes [27, 91, 65]"),
      (.workspace(.splitRight), "split_right"),
    ]
    for (action, call) in cases {
      target.calls = []
      #expect(KeyActionPerformer.perform(action, on: target))
      #expect(target.calls == [call], "\(action)")
    }
    target.calls = []
    #expect(KeyActionPerformer.perform(.ignore, on: target))
    #expect(target.calls.isEmpty)
  }

  @Test
  func `search selection needs selected text and failures pass on`() {
    let target = Recorder()
    #expect(!KeyActionPerformer.perform(.searchSelection, on: target))
    target.selection = "needle"
    #expect(KeyActionPerformer.perform(.searchSelection, on: target))
    #expect(target.calls == ["search needle"])
    target.result = false
    #expect(!KeyActionPerformer.perform(.workspace(.newTab), on: target))
  }

  /// A `js:name` binding names a `config.js` handler; a surface without
  /// JavaScript (the default) passes the key on.
  @Test
  func `javascript bindings parse and default to unperformed`() {
    var bindings = Keybindings()
    #expect(bindings.apply("super+k=js:split-below.v2") == nil)
    #expect(
      bindings.action(for: KeyTrigger(.character("k"), modifiers: .command))
        == .javaScript("split-below.v2")
    )
    for invalid in [
      "js:", "js:a b", "js:" + String(repeating: "a", count: 129),
    ] { #expect(bindings.apply("super+j=\(invalid)") != nil, "\(invalid)") }
    #expect(!KeyActionPerformer.perform(.javaScript("x"), on: Recorder()))
  }

  @Test
  func `scrolls become local viewport lines`() {
    #expect(ViewportScroll.top.delta(rows: 24, history: 500) == 500)
    #expect(ViewportScroll.pageDown.delta(rows: 24, history: 500) == -24)
    #expect(ViewportScroll.lines(3).delta(rows: 24, history: 500) == -3)
    #expect(ViewportScroll(.copyToClipboard) == nil)
  }

  /// A surface takes a workspace binding only when its host performs that
  /// action; otherwise the key goes on to the menu or the terminal.
  @Test
  func `workspace bindings need a host`() throws {
    let split = try #require(
      Keybindings.defaults.binding(
        for: KeyTrigger(.character("d"), modifiers: .command)
      )
    )
    #expect(split.action == .workspace(.splitRight))
    #expect(!split.applies(to: nil, javaScript: true))
    let roaming = WorkspaceActionHandler(actions: [.newTab]) { _ in true }
    #expect(!split.applies(to: roaming, javaScript: true))
    #expect(
      split.applies(to: WorkspaceActionHandler { _ in true }, javaScript: false)
    )
    let copy = try #require(
      Keybindings.defaults.binding(
        for: KeyTrigger(.character("c"), modifiers: .command)
      )
    )
    #expect(copy.applies(to: nil, javaScript: false))
    #expect(ActionDispatch.title(for: .workspace(.splitDown)) == "Split Down")
  }

  /// A `js:` binding is taken only where a handler can run; elsewhere
  /// (direct and roaming terminals, iOS, a pane without control or with an
  /// older worker) its key reaches the terminal as if unbound.
  @Test
  func `javaScript bindings pass their key on without JavaScript`() throws {
    let trigger = KeyTrigger(.character("e"), modifiers: [.command, .shift])
    let bindings = Keybindings([trigger: .javaScript("split-below")])
    let binding = try #require(bindings.binding(for: trigger))
    let host = WorkspaceActionHandler { _ in true }
    #expect(binding.applies(to: host, javaScript: true))
    #expect(!binding.applies(to: host, javaScript: false))
    #expect(!binding.applies(to: nil, javaScript: false))
  }
}
