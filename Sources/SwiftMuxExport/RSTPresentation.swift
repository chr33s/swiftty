import ScreenProtocol
import SessionCore
import SwifttyEngine

/// How RST/1 presents cell text, titles and attributes (docs/specs/roaming.md
/// §6), shared by the host's frame export and the client's mapping of
/// shared frames, so both show the same screen.
public enum RSTPresentation {
  /// Complete grapheme text without control scalars; clusters over the
  /// grapheme limit display as `RSTLimits.graphemePlaceholder`.
  public static func text(_ scalars: [UInt32]) -> String {
    var view = String.UnicodeScalarView()
    var bytes = 0
    for value in scalars {
      guard let scalar = Unicode.Scalar(value), !isControl(scalar) else {
        continue
      }
      bytes += UTF8.width(scalar)
      guard bytes <= RSTLimits.maxGraphemeBytes else {
        return RSTLimits.graphemePlaceholder
      }
      view.append(scalar)
    }
    return String(view)
  }

  /// At most `RSTLimits.maxTitleBytes` UTF-8 bytes, cut on a character
  /// boundary, without control characters. Presentation only.
  public static func boundedTitle(_ title: String) -> String {
    var out = ""
    var bytes = 0
    for character in title {
      let filtered = String(
        String.UnicodeScalarView(
          character.unicodeScalars.filter { !isControl($0) }
        )
      )
      let size = filtered.utf8.count
      guard bytes + size <= RSTLimits.maxTitleBytes else { break }
      out += filtered
      bytes += size
    }
    return out
  }

  public static func isControl(_ scalar: Unicode.Scalar) -> Bool {
    scalar.value < 0x20 || (0x7F ... 0x9F).contains(scalar.value)
  }

  /// Presentation attributes only: hyperlinks, protection and structural
  /// flags are dropped, and one underline variant is kept (double, then
  /// Swiftty's SGR 4:n style bits: curly A, dotted B, dashed both).
  public static func flags(_ flags: CellFlags) -> CellFlags {
    let kept: CellFlags = [
      .bold, .faint, .italic, .blink, .inverse, .invisible, .strikethrough,
      .overline,
    ]
    var out = flags.intersection(kept)
    if flags.contains(.doubleUnderline) {
      out.insert(.doubleUnderline)
    } else if flags.contains(.underline) {
      out.formUnion(
        flags.intersection([.underline, .underlineStyleA, .underlineStyleB])
      )
    }
    return out
  }
}
