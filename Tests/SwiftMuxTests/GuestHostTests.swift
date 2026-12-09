import Foundation
import SwiftMuxClient
import SwiftMuxProtocol
@testable import SwiftMuxService
@testable import SwiftMuxTerminal
import Testing
@testable import TTYKit

/// Guest hosts (docs/specs/swiftmux.md §14): origins, `historyRows`,
/// agent workspaces, outer input decoding and the guest renderer.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct GuestHostTests {
  // MARK: Service

  @Test
  func originIsValidatedKeptAndListed() async throws {
    let harness = try Harness()
    let client = try await harness.connect()
    defer { Task { await client.close() } }
    let origin = WorkspaceOrigin(host: "vscode", project: "/tmp/project")
    _ = try await client.execute(
      .newWorkspace(NewWorkspaceRequest(launch: shellLaunch(), origin: origin))
    )
    guard case let .workspaces(list) = try await client.execute(.listWorkspaces)
    else { throw MuxError(.invalidRequest, "list reply") }
    #expect(list.count == 1)
    #expect(list[0].origin == origin)
    #expect(list[0].observerCount == 0)
    for bad in [
      WorkspaceOrigin(host: "", project: "/tmp"),
      WorkspaceOrigin(host: "vscode", project: "relative"),
      WorkspaceOrigin(host: "vs\ncode", project: "/tmp"),
      WorkspaceOrigin(
        host: "vscode",
        project: "/tmp",
        key: String(repeating: "k", count: WorkspaceOrigin.maxKeyBytes + 1)
      ),
    ] {
      do {
        _ = try await client.execute(
          .newWorkspace(NewWorkspaceRequest(launch: shellLaunch(), origin: bad))
        )
        Issue.record("accepted invalid origin \(bad)")
      } catch let error as MuxError { #expect(error.code == .invalidRequest) }
    }
  }

  @Test
  func historyRowsReturnRowsByAbsoluteAddress() async throws {
    let harness = try Harness()
    let client = try await harness.connect()
    defer { Task { await client.close() } }
    _ = try await client.execute(
      .newWorkspace(NewWorkspaceRequest(launch: shellLaunch()))
    )
    let shown = try await client.attachAndShow(.latest, columns: 60, rows: 10)
    let pane = shown.tabs[0].activePane
    try await client.send(
      .text(
        "i=0; while [ $i -lt 300 ]; do printf 'row-%03d\\n' $i; i=$((i+1)); done; echo end-marker\r"
      ),
      to: pane
    )
    let frame = try await client.frame(of: pane) {
      $0.lines.contains { $0.hasPrefix("end-marker") }
    }
    let history = frame.history
    #expect(history.scrollbackRows > 250)
    // The row printed as `row-100` sits at some absolute address; find it
    // by reading everything retained in pages.
    func rows(_ output: SavedOutput) -> [String] {
      output.rows.map { row in
        row.cells.map { output.graphemes[Int($0.grapheme)] }.joined()
      }
    }
    var text: [String] = []
    var next = history.firstRow
    while next < history.viewportTop {
      guard
        case let .historyRows(page) = try await client.execute(
          .historyRows(
            pane: pane,
            generation: history.generation,
            first: next,
            count: min(HistoryRows.maxRows, history.viewportTop - next)
          )
        )
      else { throw MuxError(.invalidRequest, "historyRows reply") }
      #expect(page.first == next)
      let output = try SavedOutput(decoding: page.output)
      #expect(output.rows.count <= HistoryRows.maxRows)
      #expect(!output.rows.isEmpty)
      text += rows(output)
      next += output.rows.count
    }
    #expect(text.count == history.viewportTop - history.firstRow)
    #expect(text.contains("row-000"))
    #expect(text.contains("row-250"))
    // One row by address matches the same row of the full read.
    let index = try #require(text.firstIndex(of: "row-123"))
    guard
      case let .historyRows(one) = try await client.execute(
        .historyRows(
          pane: pane,
          generation: history.generation,
          first: history.firstRow + index,
          count: 1
        )
      )
    else { throw MuxError(.invalidRequest, "historyRows reply") }
    #expect(rows(try SavedOutput(decoding: one.output)) == ["row-123"])
    // A stale generation is refused; the viewport did not move.
    do {
      _ = try await client.execute(
        .historyRows(
          pane: pane,
          generation: history.generation &+ 1,
          first: history.firstRow,
          count: 1
        )
      )
      Issue.record("stale generation accepted")
    } catch let error as MuxError { #expect(error.code == .historyUnavailable) }
    try await client.send(.text("echo after\r"), to: pane)
    let live = try await client.frame(of: pane) {
      $0.lines.contains { $0.hasPrefix("after") }
    }
    #expect(live.history.viewportOffset == 0)
  }

  @Test
  func endWhenDetachedEndsTheWorkspaceOnDetach() async throws {
    let harness = try Harness()
    let control = try await harness.connect()
    defer { Task { await control.close() } }
    _ = try await control.execute(
      .newWorkspace(
        NewWorkspaceRequest(launch: shellLaunch(), endWhenDetached: true)
      )
    )
    _ = try await control.execute(
      .newWorkspace(NewWorkspaceRequest(name: "kept", launch: shellLaunch()))
    )
    let agent = try await harness.connect()
    guard
      case let .workspaces(before) = try await control.execute(.listWorkspaces)
    else { throw MuxError(.invalidRequest, "list reply") }
    let ended = try #require(before.first { $0.name != "kept" })
    _ = try await agent.attachAndShow(.id(ended.id))
    _ = try await control.attachAndShow(.name("kept"))
    _ = try await control.execute(.detach)
    await agent.close()
    let deadline = ContinuousClock.now + .seconds(5)
    while true {
      guard
        case let .workspaces(list) = try await control.execute(.listWorkspaces)
      else { throw MuxError(.invalidRequest, "list reply") }
      if !list.contains(where: { $0.id == ended.id }) {
        // Detaching an ordinary workspace keeps it.
        #expect(list.contains { $0.name == "kept" })
        return
      }
      guard ContinuousClock.now < deadline else {
        Issue.record("agent workspace survived its detach")
        return
      }
      try await Task.sleep(for: .milliseconds(30))
    }
  }

  @Test
  func detachedTimeoutEndsOnlyUnattachedWorkspaces() async throws {
    let harness = try Harness()
    let control = try await harness.connect()
    defer { Task { await control.close() } }
    for name in ["idle", "held"] {
      _ = try await control.execute(
        .newWorkspace(
          NewWorkspaceRequest(
            name: name,
            launch: shellLaunch(),
            detachedTimeout: 1
          )
        )
      )
    }
    let holder = try await harness.connect()
    defer { Task { await holder.close() } }
    _ = try await holder.attachAndShow(.name("held"))
    do {
      _ = try await control.execute(
        .newWorkspace(
          NewWorkspaceRequest(launch: shellLaunch(), detachedTimeout: 0)
        )
      )
      Issue.record("accepted a zero timeout")
    } catch let error as MuxError { #expect(error.code == .invalidRequest) }
    try await Task.sleep(for: .milliseconds(1800))
    guard
      case let .workspaces(list) = try await control.execute(.listWorkspaces)
    else { throw MuxError(.invalidRequest, "list reply") }
    #expect(list.map(\.name) == ["held"])
  }

  // MARK: Input

  @Test
  func decoderReadsSGRMouseAndFocus() {
    var decoder = InputDecoder()
    let events = decoder.feed(
      Array(
        "\u{1B}[<0;5;3M\u{1B}[<0;5;3m\u{1B}[<64;1;1M\u{1B}[<48;2;2M\u{1B}[I\u{1B}[O"
          .utf8
      )
    )
    #expect(
      events == [
        .mouse(MuxMouse(.press, .left, column: 4, row: 2)),
        .mouse(MuxMouse(.release, .left, column: 4, row: 2)),
        .mouse(MuxMouse(.press, .wheelUp, column: 0, row: 0)),
        .mouse(
          MuxMouse(.motion, .left, column: 1, row: 1, modifiers: .control)
        ), .focus(true), .focus(false),
      ]
    )
    // Malformed reports are dropped, not typed.
    #expect(decoder.feed(Array("\u{1B}[<0;0;1M".utf8)).isEmpty)
  }

  // MARK: Rendering

  private func screen(_ rows: [String], columns: Int = 10) -> ScreenBuffer {
    var screen = ScreenBuffer(columns: columns, rows: rows.count)
    for (y, row) in rows.enumerated() {
      for (x, ch) in row.enumerated() where x < columns {
        screen.put(ScreenCell(text: String(ch)), x: x, y: y)
      }
    }
    return screen
  }

  @Test
  func rendererRewritesOnlyChangedRowsAndNeverClears() {
    var renderer = GuestRenderer()
    let first = screen(["abc", "def", ""])
    let full = String(decoding: renderer.update(to: first), as: UTF8.self)
    #expect(!full.contains("\u{1B}[2J"))
    #expect(!full.contains("\u{1B}[?2026h"))
    #expect(full.contains("\u{1B}[1;1Habc\u{1B}[0m\u{1B}[K"))
    #expect(full.contains("\u{1B}[3;1H\u{1B}[0m\u{1B}[K"))
    renderer.commit(first)
    let next = screen(["abc", "dXf", ""])
    let diff = String(decoding: renderer.update(to: next), as: UTF8.self)
    #expect(diff.contains("\u{1B}[2;1HdXf"))
    #expect(!diff.contains("\u{1B}[1;1H"))
    #expect(!diff.contains("\u{1B}[3;1H"))
    renderer.commit(next)
    // After the host scrolled one row off, the baseline follows it.
    renderer.scrolled(by: 1)
    let scrolled = screen(["dXf", "", "ghi"])
    let after = String(decoding: renderer.update(to: scrolled), as: UTF8.self)
    #expect(after.contains("\u{1B}[3;1Hghi"))
    #expect(!after.contains("\u{1B}[1;1H"))
    #expect(!after.contains("\u{1B}[2;1H"))
  }

  @Test
  func fullRowsAreNotErasedInThePendingWrapState() {
    let full = Array(repeating: ScreenCell(text: "x"), count: 4)
    #expect(GuestScreen.line(full) == "xxxx\u{1B}[0m")
    #expect(
      GuestScreen.line(full.prefix(3) + [ScreenCell.blank])
        == "xxx\u{1B}[0m\u{1B}[K"
    )
  }

  @Test
  func scrollbackLinesLeaveTheScreenBlank() {
    let lines = (0 ..< 5)
      .map { i in "line\(i)".map { ScreenCell(text: String($0)) } }
    let out = GuestScreen.scrollback(lines, rows: 3)
    // From the top, every line then a line feed; the two still on screen
    // are scrolled off from the bottom row.
    #expect(out.hasPrefix("\u{1B}[H"))
    #expect(out.components(separatedBy: "\r\n").count == 6)
    #expect(out.hasSuffix("\u{1B}[3;1H\n\n"))
    #expect(
      GuestScreen.scrollback(Array(lines.prefix(1)), rows: 3)
        .hasSuffix("\u{1B}[3;1H\n")
    )
  }

  @Test
  func onlyVSCodeAgentTerminalsAreAgents() {
    #expect(WorkspaceOrigin.isAgentTerminal(["COPILOT_AGENT": "1"]))
    #expect(
      WorkspaceOrigin.isAgentTerminal([
        "AI_AGENT": "github_copilot_vscode_agent"
      ])
    )
    // Inherited from another tool's environment: an ordinary terminal.
    #expect(
      !WorkspaceOrigin.isAgentTerminal(["AI_AGENT": "claude-code_2_agent"])
    )
    #expect(!WorkspaceOrigin.isAgentTerminal(["COPILOT_AGENT": ""]))
    #expect(!WorkspaceOrigin.isAgentTerminal([:]))
  }

  @Test
  func guestHostsFromTermProgram() {
    #expect(GuestHost.from(termProgram: "swiftty") == nil)
    #expect(GuestHost.from(termProgram: "vscode") == .vscode)
    #expect(GuestHost.from(termProgram: "zed") == .zed)
    #expect(GuestHost.from(termProgram: "iTerm.app") == .other)
    #expect(GuestHost.from(termProgram: nil) == .other)
  }
}
