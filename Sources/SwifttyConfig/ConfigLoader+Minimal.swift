import Foundation

extension ConfigLoader {
  /// Canonical JSON for `config` that names only what the file already
  /// named (`original`'s keys, kept while `config` still sets them) and
  /// values that differ from what an omitted key decodes to. A Settings
  /// edit then never writes default-valued sections or keys an older
  /// build may not know (live upgrade: older workers share the file).
  /// Comments are dropped, as for `encode`.
  public static func encodeMinimal(
    _ config: SwifttyConfig,
    over original: String?
  ) throws -> Data {
    let full = try JSONDecoder()
      .decode(JSONValue.self, from: JSONEncoder().encode(config))
    let defaults = try JSONDecoder()
      .decode(JSONValue.self, from: JSONEncoder().encode(decode("{}")))
    let kept = try original.map {
      try JSONDecoder()
        .decode(
          JSONValue.self,
          from: JSONCDocument($0, from: URL(fileURLWithPath: "config.jsonc"))
            .data
        )
    }
    let minimal = full.minimized(defaults: defaults, original: kept)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [
      .prettyPrinted, .sortedKeys, .withoutEscapingSlashes,
    ]
    var data = try encoder.encode(minimal)
    // Every omitted key must decode back to the edited value; otherwise
    // write the complete model rather than lose a setting.
    guard try decode(String(decoding: data, as: UTF8.self)) == config else {
      return try encode(config)
    }
    data.append(10)
    guard data.count <= maxFileBytes else { return try encode(config) }
    return data
  }

  /// Writes `encodeMinimal(config, over: original)` through `url`'s symlink.
  public static func save(
    _ config: SwifttyConfig,
    to url: URL,
    over original: String?
  ) throws {
    let data = try encodeMinimal(config, over: original)
    let target = url.resolvingSymlinksInPath()
    try FileManager.default.createDirectory(
      at: target.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try data.write(to: target, options: .atomic)
  }
}

/// A JSON document as values, for comparing an encoded model with its
/// defaults. Integers stay exact; other numbers are doubles.
enum JSONValue: Codable, Equatable {
  case null
  case bool(Bool)
  case integer(Int64)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  init(from decoder: any Decoder) throws {
    let value = try decoder.singleValueContainer()
    if value.decodeNil() {
      self = .null
    } else if let bool = try? value.decode(Bool.self) {
      self = .bool(bool)
    } else if let integer = try? value.decode(Int64.self) {
      self = .integer(integer)
    } else if let number = try? value.decode(Double.self) {
      self = .number(number)
    } else if let string = try? value.decode(String.self) {
      self = .string(string)
    } else if let array = try? value.decode([JSONValue].self) {
      self = .array(array)
    } else {
      self = .object(try value.decode([String: JSONValue].self))
    }
  }

  func encode(to encoder: any Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .null: try value.encodeNil()
    case let .bool(bool): try value.encode(bool)
    case let .integer(integer): try value.encode(integer)
    case let .number(number): try value.encode(number)
    case let .string(string): try value.encode(string)
    case let .array(array): try value.encode(array)
    case let .object(object): try value.encode(object)
    }
  }

  /// This object without the keys `original` lacks whose values equal
  /// `defaults`'; objects are compared key by key.
  func minimized(defaults: JSONValue?, original: JSONValue?) -> JSONValue {
    guard case let .object(object) = self else { return self }
    var result: [String: JSONValue] = [:]
    for (key, value) in object {
      let fallback = defaults?.member(key)
      let kept = original?.member(key)
      guard case .object = value else {
        if kept != nil || value != fallback { result[key] = value }
        continue
      }
      let nested = value.minimized(defaults: fallback, original: kept)
      // A section the file named stays, even when nothing in it differs;
      // an empty one stands for itself where omitting it decodes otherwise.
      var defaultsToObject = false
      if case .object = fallback { defaultsToObject = true }
      if kept != nil || nested != .object([:]) || !defaultsToObject {
        result[key] = nested
      }
    }
    return .object(result)
  }

  private func member(_ key: String) -> JSONValue? {
    guard case let .object(object) = self else { return nil }
    return object[key]
  }
}
