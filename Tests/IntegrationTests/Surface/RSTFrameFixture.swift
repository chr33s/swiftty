import Foundation
import RoamingKit
import ScreenProtocol
import SessionCore
import SwiftMuxProtocol
import SwifttyEngine

/// A fake host's screen, built cell by cell and sent as the RST/1 frame
/// record a real host sends. Cell styles index `styles`.
struct RSTTestScreen {
  var header: RSTFrameHeader
  var columns: Int
  var rows: Int
  /// `rows` rows of exactly `columns` cells.
  var cells: [[PresentationFrame.Cell]]
  var wrapped: [Bool]
  var styles: [FrameStyle] = [.plain]
  var underlineColors: [UInt32] = []
  var cursorX = 0
  var cursorY = 0
  var cursorVisible = true
  var cursorStyle: CursorStyle = .block
  var cursorBlinking = false
  var title = ""
  var alternateScreen = false
  var reverseVideo = false
  var mouseTracking = false

  static func blank(
    sessionID: SessionID,
    columns: Int,
    rows: Int
  ) -> RSTTestScreen {
    RSTTestScreen(
      header: RSTFrameHeader(
        sessionID: sessionID,
        attachmentEpoch: 0,
        screenRevision: 0,
        resizeRevision: 0,
        lastFullyAppliedInputSequence: 0
      ),
      columns: columns,
      rows: rows,
      cells: Array(
        repeating: Array(repeating: PresentationFrame.Cell(), count: columns),
        count: rows
      ),
      wrapped: Array(repeating: false, count: rows)
    )
  }

  /// Narrow cells of `text`, blank-padded to `columns`.
  static func row(_ text: String, columns: Int) -> [PresentationFrame.Cell] {
    var cells = text.prefix(columns)
      .map { PresentationFrame.Cell(text: String($0)) }
    while cells.count < columns { cells.append(.init()) }
    return cells
  }

  var paneFrame: PaneFrame {
    var glyphs: [UInt32] = []
    var kinds: [UInt8] = []
    var styleIndices: [UInt16] = []
    var graphemes: [[UInt32]] = []
    for row in cells {
      for cell in row {
        let scalars = cell.text.unicodeScalars.map(\.value)
        switch scalars.count {
        case 0: glyphs.append(0)
        case 1: glyphs.append(scalars[0])
        default:
          glyphs.append(FrameGrid.graphemeFlag | UInt32(graphemes.count))
          graphemes.append(scalars)
        }
        let kind: CellKind =
          switch cell.width {
          case 0: .continuation
          case 2: .wideLead
          default: .narrow
          }
        kinds.append(kind.rawValue)
        styleIndices.append(UInt16(cell.style))
      }
    }
    let cursorStyle: UInt8 =
      switch cursorStyle {
      case .underline: 1
      case .bar: 2
      default: 0
      }
    var modes: SupportedViewModes = []
    if alternateScreen { modes.insert(.alternateScreen) }
    if reverseVideo { modes.insert(.reverseVideo) }
    if mouseTracking { modes.insert(.mouseTracking) }
    return PaneFrame(
      identity: header.frameIdentity,
      grid: FrameGrid(
        columns: columns,
        rows: rows,
        alternateScreen: alternateScreen,
        wrapped: Data(wrapped.map { $0 ? 1 : 0 }),
        glyphs: glyphs.map(\.littleEndian).withUnsafeBytes { Data($0) },
        styles: styleIndices.map(\.littleEndian).withUnsafeBytes { Data($0) },
        kinds: Data(kinds)
      ),
      graphemes: graphemes,
      styles: styles,
      underlineColors: underlineColors,
      palette: FramePalette(
        colors: Array(repeating: 0x10_2030, count: 256),
        foreground: 0xFF_FFFF,
        background: 0,
        cursor: 0xFF_FFFF
      ),
      cursor: FrameCursor(
        x: cursorX,
        y: cursorY,
        visible: cursorVisible,
        style: cursorStyle,
        blinking: cursorBlinking
      ),
      modes: modes,
      history: HistoryWindow(
        generation: 0,
        firstRow: 0,
        availableRows: rows,
        viewportTop: 0,
        viewportOffset: 0,
        scrollbackRows: 0
      ),
      search: nil,
      title: title
    )
  }

  /// The RST/1 frame record (encoding 2 or 3) a host sends.
  func record() throws -> [UInt8] {
    let record = SMXB.encode(paneFrame, envelope: .rst(header.bytes))
    return try SnapshotFrame.encode(frame: [UInt8](record))
  }
}

extension PresentationFrame {
  /// Plain text of each row, trailing blanks trimmed.
  var textLines: [String] { (0 ..< rows).map(line) }

  /// The cell at `row`, `column`.
  func cell(_ row: Int, _ column: Int) -> Cell { cells[row * columns + column] }
}

/// Test shorthand for a decoded screen's envelope and presentation.
extension RoamingScreen {
  var textLines: [String] { frame.textLines }
  var attachmentEpoch: UInt64 { header.attachmentEpoch }
  var screenRevision: UInt64 { header.screenRevision }
  var resizeRevision: UInt64 { header.resizeRevision }
  var columns: Int { frame.columns }
  var rows: Int { frame.rows }
}
