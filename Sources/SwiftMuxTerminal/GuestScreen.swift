import Foundation
import SwiftMuxProtocol
import TTYKit

// The guest view's drawing (docs/specs/swiftmux.md §14.4): one pane on the
// host's own screen, in the host's own colors, with rows that scroll off the
// pane pushed into the host's scrollback.

extension OuterStyle {
  /// A frame style in the host's palette: default and indexed colors stay
  /// symbolic so the editor's theme applies; only RGB is explicit.
  init(guest s: FrameStyle, underlineColors: [UInt32]) {
    self.init(
      foreground: OuterColor(raw: s.foreground),
      background: OuterColor(raw: s.background),
      underlineColor: s.underlineColor == 0
        || Int(s.underlineColor) > underlineColors.count
        ? .default
        : OuterColor(raw: underlineColors[Int(s.underlineColor) - 1]),
      flags: s.flags
    )
  }

  init(guest s: SavedOutputStyle) {
    self.init(
      foreground: OuterColor(raw: s.foreground),
      background: OuterColor(raw: s.background),
      underlineColor: OuterColor(raw: s.underline),
      flags: s.flags
    )
  }
}

public enum GuestScreen {
  static let blank = ScreenCell.blank

  /// The pane's frame as a whole outer screen, clipped or padded to
  /// `columns` × `rows`.
  public static func screen(
    _ frame: PaneFrame,
    columns: Int,
    rows: Int
  ) -> ScreenBuffer {
    var screen = ScreenBuffer(columns: columns, rows: rows)
    let g = frame.grid
    let w = min(columns, g.columns)
    let h = min(rows, g.rows)
    let reverse = frame.modes.contains(.reverseVideo)
    var styles: [Int: OuterStyle] = [:]
    for y in 0 ..< h {
      for x in 0 ..< w {
        let i = y * g.columns + x
        let kind = g.kind(at: i)
        if kind == .continuation { continue }
        let si = g.style(at: i)
        var style =
          styles[si]
          ?? OuterStyle(
            guest: frame.styles[si],
            underlineColors: frame.underlineColors
          )
        styles[si] = style
        if reverse { style = style.toggling(OuterStyle.inverse) }
        var width: UInt8 = 1
        let text: String
        switch kind {
        case .padding: text = " "
        case .wideLead:
          if x + 1 >= w {
            text = " "
          } else {
            text = String(
              String.UnicodeScalarView(frame.scalars(row: y, column: x))
            )
            width = 2
          }
        default:
          text = String(
            String.UnicodeScalarView(frame.scalars(row: y, column: x))
          )
        }
        screen.put(
          ScreenCell(
            text: text.isEmpty ? " " : text,
            width: width,
            style: style
          ),
          x: x,
          y: y
        )
      }
    }
    let c = frame.cursor
    if c.visible, c.x >= 0, c.y >= 0, c.x < columns, c.y < rows {
      screen.cursor = (c.x, c.y, c.style)
    } else {
      screen.cursor = nil
    }
    return screen
  }

  /// Decoded history rows as outer cell rows.
  public static func rows(_ output: SavedOutput) -> [[ScreenCell]] {
    let styles = output.styles.map(OuterStyle.init(guest:))
    return output.rows.map { row in
      var cells: [ScreenCell] = []
      for cell in row.cells {
        let text =
          Int(cell.grapheme) < output.graphemes.count
          ? output.graphemes[Int(cell.grapheme)] : " "
        let style =
          Int(cell.style) < styles.count ? styles[Int(cell.style)] : .plain
        cells.append(
          ScreenCell(
            text: text.isEmpty ? " " : text,
            width: cell.width == 2 ? 2 : 1,
            style: style
          )
        )
        if cell.width == 2 { cells.append(ScreenCell(text: "", width: 0)) }
      }
      return cells
    }
  }

  /// One row's cells up to its last visible cell, then reset and erase to
  /// the end of the line, so the host keeps no stale cells or trailing
  /// blanks.
  public static func line(_ cells: some Collection<ScreenCell>) -> String {
    var end = cells.count
    let array = Array(cells)
    while end > 0, array[end - 1] == blank { end -= 1 }
    var out = ""
    var pen = OuterStyle.plain
    for cell in array[..<end] where cell.width != 0 {
      if cell.style != pen {
        out += cell.style.sgr
        pen = cell.style
      }
      out += cell.text.isEmpty ? " " : cell.text
    }
    // A full row leaves the cursor in the pending-wrap state, where hosts
    // disagree on what EL erases (xterm and Swiftty clear the last column,
    // xterm.js keeps it): nothing is left to erase anyway.
    return out + "\u{1B}[0m" + (end == array.count ? "" : "\u{1B}[K")
  }

  /// Writes `lines` into the host's scrollback from a blank screen: they
  /// are printed from the top and then scrolled off from the bottom row,
  /// leaving the screen blank.
  /// `prefixes[i]`, when given, is written on line `i`'s row before its
  /// text (shell-integration marks, §14.5).
  public static func scrollback(
    _ lines: [[ScreenCell]],
    rows: Int,
    prefixes: [String]? = nil
  ) -> String {
    guard !lines.isEmpty, rows > 0 else { return "" }
    var out = "\u{1B}[H"
    for (i, cells) in lines.enumerated() {
      if let prefix = prefixes?[i], !prefix.isEmpty { out += prefix + "\r" }
      out += line(cells) + "\r\n"
    }
    let remaining = min(lines.count, rows - 1)
    if remaining > 0 {
      out += "\u{1B}[\(rows);1H" + String(repeating: "\n", count: remaining)
    }
    return out
  }
}

/// Row-granular renderer for the guest view: a changed row is rewritten
/// whole and erased to its end. Unlike `DiffRenderer` it never clears the
/// screen (which some hosts push into scrollback), and it can follow the
/// host scrolling rows off its top.
public struct GuestRenderer {
  /// Wrap each update in synchronized output (mode 2026); off for hosts
  /// whose pinned build paints back-to-back updates late.
  public var synchronized: Bool
  private var baseline: ScreenBuffer?

  public init(synchronized: Bool = false) { self.synchronized = synchronized }

  /// Forget the baseline: the next update rewrites every row.
  public mutating func invalidate() { baseline = nil }

  /// The host scrolled `count` rows off its top (line feeds at the bottom
  /// row); the baseline moves with them.
  public mutating func scrolled(by count: Int) {
    guard var old = baseline, count > 0 else { return }
    let n = min(count, old.rows)
    let w = old.columns
    old.cells.removeFirst(n * w)
    old.cells.append(contentsOf: repeatElement(GuestScreen.blank, count: n * w))
    old.rowKeys = Array(repeating: nil, count: old.rows)
    baseline = old
  }

  /// Rows from `row` down are rewritten by the next update, whatever the
  /// host shows.
  public mutating func forget(rowsFrom row: Int) {
    guard var old = baseline, row < old.rows else { return }
    let start = max(0, row) * old.columns
    for i in start ..< old.cells.count {
      old.cells[i] = ScreenCell(text: "\u{0}")
    }
    baseline = old
  }

  /// The host screen is known to be blank.
  public mutating func blank(columns: Int, rows: Int) {
    baseline = ScreenBuffer(columns: columns, rows: rows)
  }

  /// `prefix(y)` is written on row `y` before its text, top to bottom
  /// (shell-integration marks, which hosts read in stream order).
  public func update(
    to screen: ScreenBuffer,
    prefix: ((Int) -> String)? = nil
  ) -> [UInt8] {
    var out = synchronized ? "\u{1B}[?2026h" : ""
    out += "\u{1B}[?25l"
    let old = baseline.flatMap {
      $0.columns == screen.columns && $0.rows == screen.rows ? $0 : nil
    }
    let w = screen.columns
    for y in 0 ..< screen.rows {
      let row = screen.cells[(y * w) ..< ((y + 1) * w)]
      let marks = prefix?(y) ?? ""
      let same = old.map { $0.cells[(y * w) ..< ((y + 1) * w)] == row } ?? false
      if same, marks.isEmpty { continue }
      out += "\u{1B}[\(y + 1);1H" + marks
      if !same { out += (marks.isEmpty ? "" : "\r") + GuestScreen.line(row) }
    }
    if let c = screen.cursor {
      out += "\u{1B}[\(c.y + 1);\(c.x + 1)H"
      out += "\u{1B}[\(c.style == 1 ? 4 : c.style == 2 ? 6 : 2) q"
      out += "\u{1B}[?25h"
    }
    if synchronized { out += "\u{1B}[?2026l" }
    return Array(out.utf8)
  }

  public mutating func commit(_ screen: ScreenBuffer) { baseline = screen }
}

/// Re-emits a pane's shell-integration marks to a guest host
/// (docs/specs/swiftmux.md §14.5), in each command's A, B, E, C, D order,
/// once per row. Pane output never reaches the host as bytes, so programs
/// in the pane cannot inject marks; nothing is signed with a host nonce.
struct MarkEmitter {
  enum Family {
    /// OSC 133 and OSC 7 (Zed and other hosts).
    case finalTerm
    /// OSC 633 only: VS Code drops the command line of a command whose B
    /// arrived as OSC 133.
    case vscode
  }

  private static let a: UInt8 = 1
  private static let b: UInt8 = 2
  private static let c: UInt8 = 4
  private static let d: UInt8 = 8
  private static let skipped: UInt8 = 16

  let family: Family
  private var generation: UInt64?
  private var commands: [CommandMarks] = []
  private var done: [Int: UInt8] = [:]
  private var richSent = false
  private var directory: String?
  private var directorySent: String?
  private var rich = false

  init(family: Family) { self.family = family }

  init(host: GuestHost) {
    self.init(family: host == .vscode ? .vscode : .finalTerm)
  }

  /// The host lost every mark (cleared scrollback, another pane).
  mutating func reset() {
    done = [:]
    richSent = false
    directorySent = nil
  }

  mutating func update(_ semantics: PaneSemantics) {
    if generation != semantics.generation {
      generation = semantics.generation
      done = [:]
    }
    commands = semantics.commands
    let live = Set(commands.map(\.promptRow))
    done = done.filter { live.contains($0.key) }
    directory = semantics.workingDirectory
    rich = semantics.richCommands
  }

  /// Rich detection and the working directory; position independent.
  mutating func preamble() -> String {
    var out = ""
    if family == .vscode, rich, !richSent {
      out += "\u{1B}]633;P;HasRichCommandDetection=True\u{07}"
      richSent = true
    }
    if let directory, directory != directorySent {
      directorySent = directory
      switch family {
      case .vscode: out += "\u{1B}]633;P;Cwd=\(Self.escape(directory))\u{07}"
      case .finalTerm:
        var url = URLComponents()
        url.scheme = "file"
        url.host = ProcessInfo.processInfo.hostName
        url.path = directory
        if let text = url.string { out += "\u{1B}]7;\(text)\u{07}" }
      }
    }
    return out
  }

  /// The marks of `row`, written with the cursor on that row's line; the
  /// cursor ends on the same line at an unspecified column. Commands
  /// whose next mark lies above `row` were missed and are skipped whole.
  /// `shown` is the absolute row of the painted frame's cursor: the pane
  /// reports marks before the frames that show them, so a mark below it
  /// waits for a later frame.
  mutating func marks(forRow row: Int, shown: Int = .max) -> String {
    var out = ""
    for i in commands.indices {
      let command = commands[i]
      var state = done[command.promptRow] ?? 0
      if state & Self.skipped != 0 { continue }
      if state & Self.a == 0 {
        if command.promptRow > row || command.promptRow > shown { break }
        if command.promptRow < row {
          done[command.promptRow] = state | Self.skipped
          continue
        }
        if i > 0 { out += finish(commands[i - 1]) }
        out += "\r" + sequence("A")
        state |= Self.a
      }
      if state & Self.b == 0 {
        guard let inputRow = command.inputRow else {
          done[command.promptRow] = state
          break
        }
        if inputRow > row || inputRow > shown {
          done[command.promptRow] = state
          break
        }
        if inputRow == row {
          let column = max(0, command.inputColumn ?? 0)
          out += "\r" + (column > 0 ? "\u{1B}[\(column)C" : "") + sequence("B")
        }
        state |= Self.b
      }
      if state & Self.c == 0 {
        guard let outputRow = command.outputRow else {
          done[command.promptRow] = state
          break
        }
        if outputRow > row || outputRow > shown {
          done[command.promptRow] = state
          break
        }
        if outputRow == row {
          if family == .vscode, let line = command.commandLine {
            out += "\r\u{1B}]633;E;\(Self.escape(line))\u{07}"
          }
          out += "\r" + sequence("C")
        }
        state |= Self.c
      }
      done[command.promptRow] = state
    }
    return out
  }

  /// D for the newest command once it finished, written at the cursor
  /// (the next prompt's A writes it otherwise).
  mutating func trailing(shown: Int = .max) -> String {
    guard let last = commands.last, let output = last.outputRow,
      shown > output
    else { return "" }
    return finish(last)
  }

  private mutating func finish(_ command: CommandMarks) -> String {
    let state = done[command.promptRow] ?? 0
    guard command.finished, state & Self.c != 0, state & Self.d == 0,
      state & Self.skipped == 0
    else { return "" }
    done[command.promptRow] = state | Self.d
    return sequence("D" + (command.exitCode.map { ";\($0)" } ?? ""))
  }

  private func sequence(_ body: String) -> String {
    switch family {
    case .vscode: "\u{1B}]633;\(body)\u{07}"
    case .finalTerm: "\u{1B}]133;\(body)\u{07}"
    }
  }

  /// VS Code's escaping: `\` doubled; `;` and bytes up to 0x20 as `\xNN`.
  static func escape(_ text: String) -> String {
    var out = ""
    for byte in text.utf8 {
      switch byte {
      case 0x5C: out += "\\\\"
      case 0x3B, 0x00 ... 0x20, 0x7F:
        out += "\\x" + String(byte, radix: 16).leftPadded(to: 2)
      default: out.unicodeScalars.append(Unicode.Scalar(byte))
      }
    }
    // Multibyte UTF-8 was appended byte by byte above; rebuild it.
    return String(decoding: Self.bytes(out), as: UTF8.self)
  }

  private static func bytes(_ latin: String) -> [UInt8] {
    latin.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }
  }
}

extension String {
  fileprivate func leftPadded(to width: Int) -> String {
    count >= width ? self : String(repeating: "0", count: width - count) + self
  }
}
