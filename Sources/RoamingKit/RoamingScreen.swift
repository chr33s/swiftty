import ScreenProtocol
import SessionCore
import SwiftMuxExport
import SwiftMuxProtocol
import SwifttyEngine

/// A validated RST/1 screen as the client presents it: the shared-model
/// frame (`paneFrames`, docs/specs/roaming.md §6), its envelope, and the
/// presentation it maps to.
public struct RoamingScreen: Sendable {
  public var header: RSTFrameHeader
  public var frame: PresentationFrame
  /// The shared-model frame it came from: a delta base.
  public var paneFrame: PaneFrame

  /// Maps and validates `paneFrame`; nil when it is not presentable.
  public init?(_ paneFrame: PaneFrame, header: RSTFrameHeader) {
    guard let frame = FramePresentation.frame(paneFrame) else { return nil }
    self.header = header
    self.frame = frame
    self.paneFrame = paneFrame
  }
}

/// Maps a shared-model frame to the presentation the client draws:
/// palette tags resolve against the frame's own palette, styles are
/// deduplicated, and cell structure and widths are kept exactly; nothing
/// is reflowed or re-measured.
public enum FramePresentation {
  /// The presentation of `frame`, or nil when its grid, styles, cursor
  /// or cell structure fall outside the RST/1 profile (spec §6, §12,
  /// §A.4.3).
  public static func frame(_ frame: PaneFrame) -> PresentationFrame? {
    let g = frame.grid
    guard
      NegotiatedLimits().effective
        .contains(GridSize(columns: g.columns, rows: g.rows)),
      frame.title.utf8.count <= RSTLimits.maxTitleBytes,
      // The cursor may sit one past the last column (pending wrap).
      (0 ..< g.rows).contains(frame.cursor.y),
      (0 ... g.columns).contains(frame.cursor.x)
    else { return nil }
    let plain = PresentationFrame.Style()
    var styles: [PresentationFrame.Style] = [plain]
    var styleIndex: [PresentationFrame.Style: Int] = [plain: 0]
    var mapped = [Int](repeating: -1, count: frame.styles.count)
    var cells: [PresentationFrame.Cell] = []
    cells.reserveCapacity(g.columns * g.rows)
    var wrapped: [Bool] = []
    wrapped.reserveCapacity(g.rows)
    for y in 0 ..< g.rows {
      wrapped.append(g.isWrapped(row: y))
      var lead = false
      for x in 0 ..< g.columns {
        let i = y * g.columns + x
        let s = g.style(at: i)
        if mapped[s] < 0 {
          let style = self.style(frame.styles[s], frame: frame)
          if let known = styleIndex[style] {
            mapped[s] = known
          } else {
            mapped[s] = styles.count
            styleIndex[style] = styles.count
            styles.append(style)
          }
        }
        let style = mapped[s]
        let kind = g.kind(at: i)
        // A wide lead is followed by exactly one continuation.
        guard lead == (kind == .continuation) else { return nil }
        lead = kind == .wideLead
        switch kind {
        case .continuation:
          cells.append(.init(text: "", width: 0, style: style))
        case .padding: cells.append(.init(text: "", width: 1, style: style))
        case .wideLead:
          cells.append(.init(text: text(frame, i), width: 2, style: style))
        case .narrow:
          cells.append(.init(text: text(frame, i), width: 1, style: style))
        }
      }
      guard !lead else { return nil }
    }
    guard styles.count <= RSTLimits.maxStyles,
      styles.count <= g.columns * g.rows + 1
    else { return nil }
    let cursorStyle: CursorStyle =
      switch frame.cursor.style {
      case 1: .underline
      case 2: .bar
      default: .block
      }
    var out = PresentationFrame(
      columns: g.columns,
      rows: g.rows,
      cells: cells,
      wrapped: wrapped,
      styles: styles,
      cursorX: frame.cursor.x,
      cursorY: frame.cursor.y,
      cursorVisible: frame.cursor.visible,
      cursorStyle: cursorStyle,
      cursorBlinking: frame.cursor.blinking,
      reverseVideo: frame.modes.contains(.reverseVideo),
      alternateScreen: g.alternateScreen,
      title: frame.title
    )
    out.mouseTracking = frame.modes.contains(.mouseTracking)
    out.rowKeys = frame.rowKeys
    return out
  }

  static func text(_ frame: PaneFrame, _ i: Int) -> String {
    let glyph = frame.grid.glyph(at: i)
    return RSTPresentation.text(
      glyph & FrameGrid.graphemeFlag != 0
        ? frame.graphemes[Int(glyph & ~FrameGrid.graphemeFlag)]
        : glyph == 0 ? [] : [glyph]
    )
  }

  static func style(
    _ style: FrameStyle,
    frame: PaneFrame
  ) -> PresentationFrame.Style {
    func resolve(_ raw: UInt32) -> UInt32? {
      switch TerminalColor(rawValue: raw).kind {
      case .default: nil
      case let .palette(index): frame.palette.colors[Int(index)] & 0xFF_FFFF
      case let .rgb(value): value & 0xFF_FFFF
      }
    }
    let underline =
      style.underlineColor == 0
      ? nil : resolve(frame.underlineColors[Int(style.underlineColor) - 1])
    return PresentationFrame.Style(
      foreground: resolve(style.foreground),
      background: resolve(style.background),
      underlineColor: underline,
      flags: RSTPresentation.flags(CellFlags(rawValue: style.flags))
    )
  }
}
