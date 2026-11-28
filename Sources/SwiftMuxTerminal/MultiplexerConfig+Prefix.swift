import SwiftMuxProtocol
import SwifttyConfig

extension MultiplexerConfig {
  /// The prefix as a key event; an invalid prefix (the loader rejects
  /// one) falls back to `C-b`.
  var prefixKey: (MuxKey, MuxKeyModifiers) {
    (.character(UInt32(prefixByte ?? 0x02) + 0x60), .control)
  }
}
