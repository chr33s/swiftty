# Kitty graphics

Swiftty implements the kitty graphics protocol with Ghostty `167acf0c` as the
oracle ([specs/graphics.md](specs/graphics.md)). Sixel is not supported.

| Path | Status |
|---|---|
| Engine | APC `G` commands, every action and delete target, chunking, RGB/RGBA/PNG, zlib, file/temp-file/shared-memory media for local programs, eviction, relative and virtual placements, Unicode placeholders, animation, region scrolls, reflow, checkpoints (section 15) |
| Direct sessions (Mac, iOS/iPadOS) | Metal image layers (below backgrounds, below text, above text), texture cache with memory-warning trimming, animation clocked by the view while visible; Reduce Motion holds animations; VoiceOver elements "Image, *c* by *r* cells" |
| SwiftMux panes (every app window) | Pane pixel geometry and `TIOCGWINSZ` pixels, the frame `images` section (SMXB tag 19) with animation frame sets for prefetch, pixels fetched with `imageChunk`, animations ticked on the pane queue |
| RST/1 roaming | `kittyGraphics` feature, `KGIB/1` image records (PNG; reduced variant PNG or HEIC), digest inventory and aliases across reattachment, `ImageRequest`, prefetched animation frames, 2 images/s after a burst of 8; with images off, boxes that load on tap (`ImageLoad`) |
| `swroam`, `swmux` | Outer-terminal detection, Unicode-placeholder re-emission (tmux passthrough when `$TMUX` is set), half-block fallback; `swroam --graphics auto\|kitty\|halfblocks\|off` |

## Settings

`terminal.image_storage_limit` (bytes per screen; default 320 MB on
macOS, 128 MB on iOS and iPadOS; 0 disables images; SwiftMux panes cap it at
256 MB and read it when the service or a workspace worker starts) and
`terminal.images_on_cellular` (`full`, `reduced` (default) or `off`) for
roaming on expensive paths; Low Data Mode always uses reduced images.

## tmux

Inside tmux, programs that use Unicode placeholders (`kitten icat
--unicode-placeholder`, yazi, timg, chafa) draw through passthrough:

```tmux
set -g allow-passthrough all
set -as terminal-features ',xterm-256color:RGB:usstyle'
```

tmux 3.4–3.8 drop the placeholders' diacritics when drawing new output, so an
image may show only its first row, or not appear, until tmux redraws the pane:
run `tmux refresh-client`, zoom, or switch windows. Directly placed images
(`a=T` without `U=1`) land at the outer cursor under tmux and are not supported
there. Swiftty supports the protocol in its own
engine only; tmux's own width tables decide how it lays out placeholder cells.

## Tests

About 209 of Ghostty's kitty graphics tests ported with Ghostty's
values (`GhosttyOracle/KittyGraphicsOracleTests.swift`); the real `kitten
icat` (stream, file, memory and placeholder modes), timg, chafa, yazi and
image.nvim on a real PTY (`KittyRealProgramTests`, each skipped when not
installed); tmux 3.4, 3.5a, 3.6a, 3.7c and 3.8 with the configuration above;
and device runs on an iPad Pro and iPhone 16
(`mise run test-ipad-frame-time <udid> <team>`). Gate measurements are in
[benchmarks.md](benchmarks.md#kitty-graphics-gates).
