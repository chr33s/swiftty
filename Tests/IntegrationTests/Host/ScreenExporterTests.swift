#if os(macOS)
import RoamingKit
import ScreenProtocol
import SessionCore
import SwiftMuxExport
import SwiftMuxProtocol
import SwifttyCore
@testable import TerminalHost
import TestSupport
import Testing

private let esc = "\u{1B}"
private let session = SessionID(bytes: Array(repeating: 9, count: 16))!

private func export(
  _ input: String,
  columns: Int = 20,
  rows: Int = 6
) throws -> RoamingScreen {
  var configuration = SessionConfiguration()
  configuration.scrollbackLimitRows = 0
  configuration.scrollbackLimitBytes = 0
  let terminal = TerminalSession(
    columns: columns,
    rows: rows,
    configuration: configuration
  )
  terminal.feed(Array(input.utf8))
  // The roaming path: the worker's frame (its own budgets), the host's
  // RST/1 profile, the frame wire format and the client's mapping.
  let worker = try terminal.withState {
    try FrameExporter.frame(
      from: $0.captureOwnedWindow(top: nil),
      identity: .unbound,
      limits: .standard
    )
  }
  let (frame, header) = try #require(
    ScreenExporter.frame(
      from: worker,
      stamp: .init(sessionID: session, attachmentEpoch: 3, screenRevision: 7)
    )
  )
  let payload = try SnapshotFrame.encode(
    frame: [UInt8](SMXB.encode(frame, envelope: .rst(header.bytes)))
  )
  return try decodeScreen(payload)
}

struct ScreenExporterTests {
  @Test
  func `a full worker style table survives to the client`() throws {
    // Every style a worker frame can carry: the plain style and the rest
    // distinct truecolors, on the largest RST/1 grid.
    let distinct = MuxLimits.standard.maxStyles - 1
    var input = ""
    for index in 0 ..< RSTLimits.maxColumns * RSTLimits.maxRows {
      let color = index % distinct
      input += "\(esc)[38;2;0;\(color >> 8);\(color & 255)mX"
    }
    let snapshot = try export(
      input,
      columns: RSTLimits.maxColumns,
      rows: RSTLimits.maxRows
    )
    let frame = snapshot.frame
    #expect(frame.styles.count == distinct + 1)
    for (index, cell) in frame.cells.enumerated() {
      #expect(cell.text == "X")
      #expect(frame.styles[cell.style].foreground == UInt32(index % distinct))
    }
  }

  @Test
  func `graphemes keep complete text and server widths`() throws {
    let s = try export("e\u{301}界👩‍👩‍👧x")
    let row = s.frame.cells
    #expect(row[0] == .init(text: "e\u{301}", width: 1, style: 0))
    #expect(row[1] == .init(text: "界", width: 2, style: 0))
    #expect(row[2].width == 0 && row[2].text.isEmpty)
    #expect(row[3].text == "👩‍👩‍👧" && row[3].width == 2)
    #expect(row[4].width == 0)
    #expect(row[5].text == "x")
    #expect(s.columns == 20 && s.rows == 6)
    #expect(s.header.sessionID == session && s.attachmentEpoch == 3)
    #expect(s.screenRevision == 7)
  }

  @Test
  func `colors resolve through the palette and defaults stay nil`() throws {
    let s = try export(
      "\(esc)[31mR\(esc)[38;2;1;2;3mT\(esc)[48;5;21mB\(esc)[0mD"
    )
    let row = s.frame.cells
    let styles = s.frame.styles
    let palette = Palette.standard
    #expect(styles[row[0].style].foreground == palette.colors[1] & 0xFF_FFFF)
    #expect(styles[row[0].style].background == nil)
    #expect(styles[row[1].style].foreground == 0x010203)
    #expect(styles[row[2].style].background == 0x0000FF)
    #expect(styles[row[2].style].foreground == 0x010203)
    #expect(styles[row[3].style] == PresentationFrame.Style())
    #expect(styles[0] == PresentationFrame.Style())
    // Deduplicated: every blank cell shares the plain style.
    #expect(styles.count == 4)
  }

  @Test
  func `attributes map to the presentation profile`() throws {
    let s = try export(
      "\(esc)[1;3;4:3;9;53;58;2;10;20;30mX\(esc)[0m\(esc)[7mI\(esc)[0m"
        + "\(esc)[2;5;8;21mF\(esc)[0m\(esc)[4:4mo\(esc)[4:5ma\(esc)[0m"
    )
    let row = s.frame.cells
    let styles = s.frame.styles
    let x = styles[row[0].style]
    #expect(
      x.flags == [
        .bold, .italic, .underline, .underlineStyleA, .strikethrough, .overline,
      ]
    )
    #expect(x.underlineColor == 0x0A141E)
    #expect(styles[row[1].style].flags == [.inverse])
    #expect(
      styles[row[2].style].flags == [
        .faint, .blink, .invisible, .doubleUnderline,
      ]
    )
    #expect(styles[row[3].style].flags == [.underline, .underlineStyleB])
    #expect(
      styles[row[4].style].flags == [
        .underline, .underlineStyleA, .underlineStyleB,
      ]
    )
  }

  @Test
  func `wraps and wide characters that do not fit`() throws {
    let s = try export("abcdefg\r\nabcd界", columns: 5, rows: 4)
    #expect(s.frame.wrapped == [true, false, true, false])
    #expect(s.textLines == ["abcde", "fg", "abcd", "界"])
    // The padding head left by the wide character is a blank cell.
    #expect(s.frame.cell(2, 4) == .init(text: "", width: 1, style: 0))
    #expect(s.frame.cell(3, 0).width == 2 && s.frame.cell(3, 1).width == 0)
  }

  @Test
  func `cursor, title, modes and alternate screen`() throws {
    let s = try export(
      "\(esc)]0;my\u{7F}title\u{07}\(esc)[5 q\(esc)[?5h\(esc)[?1049hALT"
        + "\(esc)[3;4H\(esc)[?25l"
    )
    #expect(s.frame.alternateScreen)
    #expect(s.textLines.first == "ALT")
    #expect(s.frame.cursorY == 2 && s.frame.cursorX == 3)
    #expect(!s.frame.cursorVisible)
    #expect(s.frame.cursorStyle == .bar && s.frame.cursorBlinking)
    #expect(s.frame.title == "mytitle")
    #expect(s.frame.reverseVideo)

    let primary = try export("main\(esc)[?1049hALT\(esc)[?1049l")
    #expect(!primary.frame.alternateScreen)
    #expect(primary.textLines.first == "main")
    #expect(primary.frame.cursorVisible && primary.frame.cursorStyle == .block)
  }

  @Test
  func `long graphemes and titles are bounded`() throws {
    // The longest cluster a worker frame carries arrives whole; a longer
    // one is shown as the replacement character, not a missing screen.
    let budget = MuxLimits.standard.maxGraphemeScalars
    let fits = String(repeating: "\u{301}", count: budget - 1)
    let overlong = String(repeating: "\u{301}", count: budget + 8)
    let s = try export(
      "a\(overlong)b\(fits)c\(esc)]2;\(String(repeating: "é", count: 600))\u{07}"
    )
    #expect(s.frame.cells[0].text == RSTLimits.graphemePlaceholder)
    #expect(s.frame.cells[1].text == "b" + fits)
    #expect(s.frame.cells[2].text == "c")
    #expect(s.frame.title.utf8.count <= RSTLimits.maxTitleBytes)
    #expect(s.frame.title == String(repeating: "é", count: 512))
  }

  @Test
  func `title is cut on a character boundary`() {
    let title = String(repeating: "a", count: 1023) + "é"
    let bounded = ScreenExporter.boundedTitle(title)
    #expect(bounded == String(repeating: "a", count: 1023))
  }
}
#endif
