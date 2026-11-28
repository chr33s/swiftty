import Foundation

/// Colors set directly in the configuration, over the selected theme. The
/// keys are a theme file's: each value is a color string (`ConfigColor`),
/// and `palette` maps indexed-color numbers (`"0"`–`"255"`) to colors.
public struct ColorsConfig: Codable, Equatable, Sendable {
  public var foreground: String?
  public var background: String?
  public var cursor: String?
  public var cursorText: String?
  public var selectionForeground: String?
  public var selectionBackground: String?
  public var palette: [String: String]?

  public init(
    foreground: String? = nil,
    background: String? = nil,
    cursor: String? = nil,
    cursorText: String? = nil,
    selectionForeground: String? = nil,
    selectionBackground: String? = nil,
    palette: [String: String]? = nil
  ) {
    self.foreground = foreground
    self.background = background
    self.cursor = cursor
    self.cursorText = cursorText
    self.selectionForeground = selectionForeground
    self.selectionBackground = selectionBackground
    self.palette = palette
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case foreground, background, cursor
    case cursorText = "cursor_text"
    case selectionForeground = "selection_foreground"
    case selectionBackground = "selection_background"
    case palette
  }

  /// The named colors by JSON key, in schema order.
  var named: [(String, String?)] {
    [
      ("foreground", foreground), ("background", background),
      ("cursor", cursor), ("cursor_text", cursorText),
      ("selection_foreground", selectionForeground),
      ("selection_background", selectionBackground),
    ]
  }
}

/// Color strings in configuration and theme files.
public enum ConfigColor {
  /// `#rrggbb`, `rrggbb`, `#rgb`, or a basic color name.
  public static func parse(_ value: String) -> UInt32? {
    let names: [String: UInt32] = [
      "black": 0x000000, "white": 0xFFFFFF, "red": 0xFF0000, "green": 0x00FF00,
      "blue": 0x0000FF, "yellow": 0xFFFF00, "cyan": 0x00FFFF,
      "magenta": 0xFF00FF, "gray": 0x808080, "grey": 0x808080,
    ]
    if let named = names[value.lowercased()] { return named }
    let hex = value.hasPrefix("#") ? value.dropFirst() : Substring(value)
    guard hex.allSatisfy(\.isHexDigit), let v = UInt32(hex, radix: 16) else {
      return nil
    }
    switch hex.count {
    case 6: return v
    case 3:
      return (v >> 8 & 0xF) * 0x110000 | (v >> 4 & 0xF) * 0x1100 | (v & 0xF)
        * 0x11
    default: return nil
    }
  }

  /// An indexed-color number, `"0"` through `"255"`, without leading zeros.
  public static func paletteIndex(_ key: String) -> Int? {
    guard key.utf8.allSatisfy({ (0x30 ... 0x39).contains($0) }),
      (1 ... 3).contains(key.utf8.count), key == "0" || !key.hasPrefix("0"),
      let i = Int(key), (0 ..< 256).contains(i)
    else { return nil }
    return i
  }
}

/// A font face chosen by style name (`font.style`, `font.style_bold`...):
/// a string names the face (`"default"` is the family's own), and `false`
/// uses the regular face in place of a bold or italic one.
public enum FontFaceConfig: Codable, Equatable, Sendable {
  case named(String)
  case disabled

  public init(from decoder: any Decoder) throws {
    let value = try decoder.singleValueContainer()
    if let name = try? value.decode(String.self) {
      self = .named(name)
    } else if let flag = try? value.decode(Bool.self), !flag {
      self = .disabled
    } else {
      throw DecodingError.dataCorruptedError(
        in: value,
        debugDescription: "Expected a face style name or false"
      )
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .named(let name): try value.encode(name)
    case .disabled: try value.encode(false)
    }
  }
}
