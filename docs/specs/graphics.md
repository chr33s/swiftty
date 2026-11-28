# Kitty graphics protocol

Swiftty implements the [kitty graphics protocol][K01] in `SwifttyEngine`, with
Ghostty [`167acf0c`][G01] as the behavioural oracle, and carries the resolved
result to every presentation path: direct sessions, ordinary SSH, SwiftMux
panes, RST/1 roaming and the `swmux`/`swroam` terminal clients.

Status: Implemented 2026-11-24, last measured 2026-11-25.
[§26](#26-implementation-record) lists what differs from the original design.

## 1. Decision and intended outcome

- Sixel is not implemented, now or as a fallback; DCS `q` stays ignored. The
  only downgrade is Unicode half-blocks in the terminal clients (§16.5).
- `kitten icat`, yazi, timg, chafa, viu, ranger, neovim image plugins and
  matplotlib kitty backends draw on Mac, iPhone and iPad.
- Images live in the authoritative host engine, so a roaming session keeps
  them through network changes, sleep and reattachment.
- A terminal without images pays nothing: no allocation, no extra snapshot
  work, no parser throughput loss.
- Platforms: macOS 27+, iOS and iPadOS 27+. visionOS must build, tvOS follows
  iOS, and the watch companion shows no images.

### Assumptions

- Parity means the Ghostty *app* profile: all media on a local Mac, PNG,
  animation, relative placements and placeholders. Where the program does not
  run on the engine's Mac, media are `direct` only (§7.1).
- Images are presentation state: never written to disk, synced, or included
  in saved output, transcripts or crash reports.
- Pixels from a remote host are untrusted and decoded with bounded resources.

## 2. Scope

Included: every key, action and delete target of Ghostty `167acf0c`; media
`d f t s` on a local Mac and `d` elsewhere; formats RGB (24), RGBA (32) and
PNG (100) with zlib (`o=z`); relative and virtual placements; animation;
SwiftMux and RST/1 transport; the half-block fallback in `swroam`/`swmux`.

Excluded:

- Sixel, iTerm2 inline images (OSC 1337), ReGIS, and encoders for them in
  the terminal clients.
- File, temp-file or shared-memory media for remote programs.
- JPEG, HEIC, GIF or other formats through `f=`.
- Image editing, saving or sharing; kitty's on-disk frame cache.
- tmux control-mode (`-CC`) graphics.
- Images surviving worker restart, crash or reboot.
- Image transfer to the watch companion; half-blocks in the native Metal
  frontends.

## 3. Engine constraints

- A graphics response is at most 1 KiB, within `maxQueryReplyBytes = 64 KiB`
  and every pane reply reserve.
- `underlineColor` is a 6-bit id into a table of at most 63 colours (§10.3).
- Allocations: SMXB frame tag 19, `ServiceFeatures` bit 15, `RSTFeatures`
  bit 7, checkpoint section 15.

## 4. Architecture and ownership

`KittyGraphics`, one per `TerminalState`, holds a `KittyImageStorage` per
screen. `KittyRenderState` resolves placements to viewport coordinates for
each presenter.

- `SwifttyEngine` owns parsing, decoding, storage, anchoring, placeholders,
  animation state, responses and checkpoints. It has no Metal or UI; ImageIO,
  Compression and CryptoKit are allowed.
- `TTYKit` owns `TTYGraphics`, CPU only; `Scripts/check-layering.sh` forbids
  renderer and Metal imports.

Transports carry *resolved presentation* (placements in viewport coordinates
and the pixels they reference), never APC bytes, and no client re-parses
graphics commands from a host ([roaming.md §6](roaming.md)). The exception is
`TTYGraphics`, which *emits* kitty commands to an outer terminal.

## 5. Framing and command parsing

### 5.1 APC state machine

- `ESC _` enters `.apcIdentify`. A first body byte `G` enters `.apcKitty`;
  anything else, and SOS (`ESC X`) and PM (`ESC ^`), go to `.stringIgnore`
  (D1).
- `ESC` ends the string and a following `\` is consumed as ST. BEL does not
  end an APC. CAN and SUB abort and discard it. Other C0 bytes, CR and LF
  included, are payload. 0x9C is not ST, and APC bytes ≥ 0x80 are dropped
  (D1).
- The body is scanned in bulk with SIMD, out of line (`kittyBulk`,
  `apcStep`), so `step` and the ground and OSC paths do no extra work.
- `maxAPCBytes = 64 MiB`. A longer command is dropped with no response; its
  bytes are consumed to the terminator without buffering.
- The parser buffers each body, base64 included, and splits it at the first
  `;` when the command completes. The control part has no separate cap.

### 5.2 Grammar

`key=value(,key=value)*[;payload]`, with the rules of Ghostty's
`graphics_command.zig`.

- **Keys.** One ASCII letter; a repeat overwrites. Longer and non-letter keys
  are ignored with their values. A control part ending after a key with no
  `=` is malformed.
- **Values.** A single non-digit character is stored as its ASCII code (so
  `i=a` is image id 97). Anything else is a decimal integer: `Int32` for `z`,
  `H`, `V`; `UInt32` otherwise. A value longer than 11 bytes makes the key
  absent. Overflow, an empty value, or a negative `UInt32` value is
  malformed. `+` and `_` are rejected (D2).
- **Defaults.** `a=t`, `t=d`, `f=32`, `q=0`. `d` defaults to `a`.
- **Malformed commands** are dropped with no response and no state change:
  also an unknown action, medium, compression or delete letter, and bad
  base64.

| Key | Meaning | Key | Meaning |
|---|---|---|---|
| `a` | action `t T q p d f a c` | `x y w h` | source rect (px) / frame origin / compose size |
| `t` | medium `d f t s` | `X Y` | cell pixel offset / compose source origin / frame blend mode and background |
| `f` | 24, 32 (or 0), 100; else `EINVAL: unsupported format` | `c r` | columns and rows / base and edit frame |
| `o` | `z` only | `C` | 1 = do not move the cursor |
| `s v` | width, height (px); `s` is also the `a=a` state | `U` | nonzero = virtual placement |
| `S O` | read size, offset | `z` | z-index / frame gap (ms) |
| `i I p` | image id, image number, placement id | `P Q H V` | parent image, parent placement, cell offsets |
| `m` | more chunks follow; honoured only for `t=d` | `N` | usage hints; bit 0 = transient |
| `q` | 1 suppresses OK; ≥2 suppresses all replies | `d` | delete target `aAiInNcCfFpPqQrRxXyYzZ` |

### 5.3 Base64

- Each APC payload must be valid base64 *by itself*: standard alphabet,
  padding optional. ASCII whitespace is skipped, as in Ghostty's SIMD build.
- A payload is decoded when its command completes (NEON in `CKittyBase64`,
  with a scalar fallback). A decode error drops that chunk's command with no
  response and leaves the rest of the load untouched.

## 6. Actions and responses

### 6.1 Actions

Two gates apply first:

1. When graphics is disabled (§12), nothing is answered, not even `a=q`.
2. `i` and `I` together reply
   `EINVAL: image ID and number are mutually exclusive` before any state
   changes.

| Action | Behaviour |
|---|---|
| `q` | Requires `i`. Runs the full load (medium, decompression, PNG decode, length check) and discards the result. |
| `t` / `T` | Validates medium and format, then accumulates chunks; the final chunk adds the image. `T` then displays it with the display keys of the *first* chunk. |
| `p` | Requires `i` or `I`; `I` resolves to the newest image with that number. Errors: `EINVAL: virtual placement cannot refer to a parent` (checked first), `ENOENT: image not found`, and those of §9.4. |
| `d` | Abandons any chunked load and applies the delete (§8.3). |
| `f` `a` `c` | Animation (§11). |

### 6.2 Ids

| Request | Id assigned |
|---|---|
| `I` without `i` | The smallest free id from 1 |
| Neither | An implicit id counting up from 2147483647, wrapping at `UInt32.max`, skipping 0 and ids in use |
| Existing `i` | Replaces the image: its placements and animation are removed. The old image stays displayed until the replacement completes, and is deleted even if the replacement fails or is abandoned. |

### 6.3 Responses

- **Format.** `ESC _ G i=<id>[,I=<num>][,p=<pid>][,r=<frame>];<message> ESC \`.
  Keys are written only when nonzero, in that order; nothing is written when
  `i` and `I` are both 0. Success reports the resolved id. A chunked load
  replies with the identifiers and `q` of its first chunk unless a later
  chunk raises `q`. The parser yields after each reply.
- **Quiet.** `q=0` suppresses only replies that would carry no id, `q=1` OK
  replies, `q≥2` everything.
- **Never answered:** deletes, a successful `a=a`, non-final chunks,
  implicit-id images, a disabled protocol, malformed commands.
- **I/O failures** all map to `EINVAL: invalid data`, with no errno detail.
- **Messages** are Ghostty's exact strings: `OK`; `ENOMEM: out of memory`;
  `ENODATA: insufficient data`; `ENOENT: image not found`; `EINVAL:` with
  `invalid data`, `decompression failed`, `unsupported format`,
  `unsupported medium`, `dimensions required`, `dimensions too large`,
  `temporary file not in temp dir`, `temporary file not named correctly`,
  `image ID required`, `image ID or number required`,
  `image ID and number are mutually exclusive`,
  `virtual placement cannot refer to a parent`,
  `failed to prepare terminal state` or `placement cannot be its own parent`;
  `ENOPARENT: parent image not found`;
  `ENOPARENT: parent placement not found`;
  `ECYCLE: parent chain creates a cycle`; `ETOODEEP: parent chain too deep`;
  `ENOENT: parent chain ancestor not found`; and the messages in §11.

## 7. Transmission

### 7.1 Media by presentation path

| Path | Engine runs on | `d` | `f` `t` `s` |
|---|---|---|---|
| Local macOS shell (direct session or pane) | The program's Mac | ✓ | ✓ |
| RST/1 roaming pane | The host Mac, with the program | ✓ | ✓ |
| Ordinary SSH (client-side parser) | The client; the program is remote | ✓ | — |
| Embedder byte stream (`receive(_:)`) | Unknown | ✓ | Opt-in |
| tmux on a remote host | The outer engine | ✓ | As that engine's row |

A refused medium, or a PNG over one, replies `EINVAL: unsupported medium`
before any I/O (D6): for a remote program the path names a file on the
*client*. `SessionConfiguration.kittyGraphicsMedia` defaults to `.direct` and
is `.all` only on the local PTY and pane launch paths
([roaming.md §12](roaming.md)).

### 7.2 File and temporary file (`t=f`, `t=t`)

In Ghostty's order (`graphics_image.zig`):

1. The decoded payload is the path. An internal NUL is invalid data.
2. Open with `O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK`, then take
   the canonical path of the *opened* descriptor with `fcntl(F_GETPATH)`.
   Refuse any path under `/dev` (D8).
3. `t=t`: the canonical path must lie inside `/tmp`, `/private/tmp`,
   `/var/tmp`, `/private/var/tmp`, or `confstr(_CS_DARWIN_USER_TEMP_DIR)` or
   its realpath, matched at separator boundaries; else
   `EINVAL: temporary file not in temp dir`.
4. `t=t`: the canonical path must contain `tty-graphics-protocol`; else
   `EINVAL: temporary file not named correctly`.
5. `t=t`: once 3 and 4 pass, the file is unlinked when the command finishes,
   whatever happens later.
6. Require a regular file (`fstat`).
7. `O` seeks. `S > 0` reads exactly `S` bytes and a short read is an error;
   without `S` the rest is read, up to 400 MB.
8. Read at most 64 KiB per `read` call. A read lasting over 250 ms is
   abandoned with `EINVAL: invalid data` (D3).

### 7.3 Shared memory (`t=s`)

- The payload goes to `shm_open(O_RDONLY)` unmodified. It must be 1 to
  `PSHMNAMLEN` (31) bytes, not `/`, and without NUL; a leading slash is not
  required.
- Require size > 0 from `fstat`, map read-only, and always `shm_unlink` once
  the object is open.
- The range starts at `O` (≤ object size). Its length is `S`, else `w·h·bpp`
  for uncompressed raw formats (dimensions above 10000 rejected *before*
  multiplying), else the remainder. It must be ≤ 400 MB and fit the object.

### 7.4 Decode pipeline

In order, with checked arithmetic:

1. **Decompress (`o=z`).** RFC 1950 zlib with the header and Adler-32
   trailer validated, output capped at the smaller of 400 MB and the
   remaining storage budget. Failure replies `EINVAL: decompression failed`;
   exceeding the storage budget replies `ENOMEM` (D4).
2. **PNG (`f=100`).** ImageIO with `kCGImageSourceTypeIdentifierHint =
   public.png` and `kCGImageSourceShouldCache = false`. Require
   `CGImageSourceGetType == public.png`; any other container replies
   `EINVAL: invalid data`. Read the dimensions from the properties *before*
   decoding and reject 0 or more than 10000 per side. Decode the first image
   only into a caller-allocated RGBA8 premultiplied-last sRGB context.
3. **Dimensions.** 0 replies `EINVAL: dimensions required`; above 10000
   replies `EINVAL: dimensions too large`.
4. **Length.** Must equal `w·h·bpp`, else `EINVAL: invalid data`. For
   animation frames longer data is truncated and shorter data replies
   `ENODATA: insufficient data`.

Undecoded chunk data in flight is capped at `min(400 MB, storageLimit)`:
exceeding the storage limit abandons the load with `ENOMEM: out of memory`,
and past 400 MB the reply is still `EINVAL` (D4). Decoding runs
synchronously on the session queue, because later commands depend on the
result (§21.3).

## 8. Storage

### 8.1 Model

- `KittyImageStorage` is noncopyable, one per screen, created lazily on the
  first graphics command. The alternate screen inherits limit and media.
- A `KittyImage` (one per screen and image id) has `id`, `number`,
  `implicitID`, `transient`, `pixels` (immutable and shared, or pending while
  restored pixels stream in), `transmission`, `serial` (unique per worker
  lifetime), `animation`, and `generation`, a process-global monotonic stamp
  bumped when displayed pixels change (the texture and blob cache key).
- `dirty` is a wrapping counter bumped whenever placements may have moved
  (scroll, resize, history erase, viewport movement). On a screen switch the
  new screen's `dirty` jumps past both screens' values.

### 8.2 Limits and eviction

| Profile | Per screen |
|---|---|
| macOS direct session | 320 MB (Ghostty app default); `image_storage_limit` |
| iOS / iPadOS ordinary SSH | 128 MB ([apple.md A08](apple.md)) |
| SwiftMux pane | `min(config, MuxLimits.imageBytesPerScreen = 256 MB)`, plus `MuxLimits.totalImageBytes = 1 GiB` per worker (§14.4) |
| Embedder | The platform default; `SessionConfiguration.imageStorageLimitBytes` |

- An image larger than the limit replies `ENOMEM: out of memory`.
- Otherwise evict in Ghostty's order (`evictImageExcept`), never the image
  being replaced: transient and unplaced; unplaced; transient and placed;
  placed. Within a class, the oldest transmission first, then the lowest id.
- Eviction removes the image's placements and their orphaned relative
  placements. If it cannot free enough, reply `ENOMEM`.
- A limit of 0 wipes storage and disables the protocol.

### 8.3 Deletes

Lowercase deletes placements; uppercase also frees images left without
placements. Orphaned relative placements cascade. Geometric targets never
match virtual or relative placements directly.

| Target | Selects |
|---|---|
| `a A` | Anchored placements visible in the active area, including ones anchored in history that extend into it. `A` frees only images selected this way. |
| `i I` | `p=0`: all placements of the image, virtual included. `p>0`: that placement. `I` frees the image only if the selector matched. |
| `n N` | The newest image with that number, then as `i I` |
| `c C` | Placements intersecting the cursor cell |
| `p P` / `q Q` | The cell at 1-based `x,y` / the same, also matching `z`. Zero coordinates are a no-op. |
| `x X` / `y Y` | The 1-based column, including history / the 1-based active row |
| `z Z` | Anchored and relative placements with that `z` |
| `r R` | Image ids `x…y`; `y=0` or `x>y` selects nothing. `R` also frees unplaced images in the range. |
| `f F` | Animation frames (§11) |

### 8.4 Terminal operations

| Operation | Effect |
|---|---|
| ED 2, ED 22 | Delete visible anchored placements, then free *every* unplaced image |
| ED 3, `clearHistory`, scrollback limit change | Remove placements anchored in the erased rows |
| History eviction | A placement whose anchor row leaves retained history is removed; its image stays until evicted or deleted |
| RIS | Rebuild storage, keep limits and media, carry `dirty` forward, drop the alternate storage, abandon any chunked load |
| 1049 enter, 1047 leave | Their ED-complete clears alternate-screen placements |
| 47 | Alternate-screen images are kept |
| Clear screen and scrollback (Cmd-K, the iOS action) | `delete(all: true)` on the active screen |
| Resize and reflow | Anchors move with reflow (§9.1); only `dirty` changes |
| DECSTR, `compactGraphemes`, scrollback compression | No effect |

## 9. Placements

### 9.1 Anchoring without pins

Swiftty has no page pins. It stores
`KittyAnchor { screen, absoluteRow, column, addressingGeneration }` in a side
table keyed by absolute row, never in cells or physical rows. `absoluteRow`
is `screenAbsoluteRow`, stable while a line moves into history; on the
alternate screen it is the screen row. Only these hooks update anchors:

| Hook | Rule |
|---|---|
| SU, SD, IND, RI, LF at the bottom margin *with a scroll region or left/right margins set* | A placement entirely inside the region moves with the content and is clipped at the margins by shrinking its source rect proportionally; fully clipped, it is deleted. Others stay put. |
| Full-screen scroll on the alternate screen | Placements move and clip as in a region scroll (D9) |
| IL, DL, ICH, DCH, ECH, EL, ED 0/1 | Anchors do not move; erasing cells deletes no placement |
| `reflowPrimary` | Anchors ride through as auxiliary reflow marks; the column is clamped to the new width |
| `addressingGeneration` change without reflow | Remap or drop, per §8.4 |

Anchors whose row is no longer retained are reaped on the next placement add
or parent resolution; the render state skips them meanwhile.

### 9.2 Geometry

Ghostty's `Placement` maths, with saturating `UInt64` intermediates.

- **Source rect.** `x,y,w,h` intersected with the image; `w=0` or `h=0` means
  the full remainder.
- **Offset.** `X`/`Y` are clamped to `cellSize − 1` at display time.
- **Pixel size.** Neither `c` nor `r`: the source rect at native size. Both:
  `c·cw − X` by `r·ch − Y`. One: that axis as above, the other from the
  aspect ratio, rounded to nearest.
- **Grid size.** `ceil((px + offset) / cell)`; 0 when the cell size is 0.
- **Cell size** is the engine's `cellPixelSize` in backing pixels.

### 9.3 Cursor movement

Only anchored placements with `C≠1` move the cursor. Call `index()`
`(rows − 1) + wraps` times, where `wraps` is 1 when
`anchor.column + cols ≥ terminal columns`, capped at the rows left to the
bottom of the scroll region plus the screen rows. Then clear pending wrap and
set the column to `anchor.column + cols`, or 0 if the placement wrapped.

### 9.4 Placement ids, relative placements, z layers

- **Ids.** `p=0` gets an internal auto-incrementing id. `p>0` is keyed by
  (image, p) and replaces a placement with that key. An image has at most
  2³⁰ placements; beyond that reply `ENOMEM`.
- **Relative placements** (`P Q H V`) follow Ghostty's `resolveParent`. The
  parent chain is at most 8 deep and cycles are rejected. Without `Q` the
  preferred parent placement is the external one, then the lowest id. The
  position is the root's anchor cell, or the top-left of the root virtual
  placement's placeholder run, plus the summed `H`/`V`. Removing a parent
  removes its children transitively.
- **Layers.** `z < −1,073,741,824` (`Int32.min / 2`) draws below cell
  backgrounds; `−1,073,741,824 ≤ z < 0` below text; `z ≥ 0` above text,
  sorted by z, then image id. Placeholder runs always draw below text at
  z = −1 (Ghostty parity, unlike kitty).

## 10. Virtual placements and Unicode placeholders

### 10.1 Cell encoding

U+10EEEE is the placeholder. Each cell carries:

| Source | Meaning |
|---|---|
| Foreground colour | Low 24 bits of the image id: a palette index, or `r<<16 \| g<<8 \| b` |
| Underline colour | Placement id; 0 means none |
| 1st, 2nd, 3rd combining diacritic | Row, column, high byte of the image id |

- The 297 diacritics come from kitty's [`rowcolumn-diacritics.txt`][K02] via
  `Scripts/gen-kitty-diacritics.py`. Invalid diacritics count as absent and
  extra ones are ignored.
- **Runs.** A cell continues the run to its left when its image-low bits and
  placement id are equal, its row is missing or equal, its column is missing
  or the next column, and its high byte is missing or equal. A run's first
  cell defaults a missing row or column to 0.
- **Target.** The exact external virtual placement, or with placement id 0
  the image's preferred virtual placement.
- **Fitting.** The virtual grid is `c`×`r`, or `ceil(image px / cell)`. The
  image is fitted with its aspect ratio preserved and centred. The virtual
  placement's `x,y,w,h` and `X,Y` are ignored.

### 10.2 Storage and rendering of placeholder cells

- U+10EEEE with its diacritics is an ordinary width-1 cluster in
  `GraphemeTable`.
- The grid has no placeholder row flag. `SnapshotBuilder` keeps each viewport
  row's runs and rescans only damaged rows that may hold a placeholder.
- The renderer draws no glyph for a placeholder cell; background, selection
  and cursor draw as usual, and the slice goes in the below-text layer.
- Copy, search and VoiceOver yield the stored scalars, diacritics included
  (Ghostty parity, final).

### 10.3 Placement ids and the 63-entry underline table

When the underline table is full, a placeholder with a further distinct
underline colour resolves to placement id 0, the image's preferred virtual
placement (D7, KG17).

## 11. Animation

Ghostty's model (`graphics_animation.zig`).

- **Frames** are composed eagerly into full RGBA buffers of the image's
  size; frame 1 is the image's own data. Frame bytes count against the
  storage limit, and a failed reservation replies
  `ENOSPC: animation frame storage full`.
- **`a=f`.** The image must exist. Chunked loads are supported, and
  continuation chunks without `a=f` still go to the frame. `r` in 1…count
  edits that frame; any other `r` appends. The default gap is 40 ms and a
  negative gap is gapless. `c` names a base frame, which must exist; without
  one the canvas starts as background colour `Y` (RGBA). `X=1` overwrites,
  otherwise the frame alpha-blends. The reply includes `r=<frame>`. Errors:
  `EINVAL: image data incomplete`, `EINVAL: frame dimensions exceed image`,
  `EINVAL: base frame not found`, `EINVAL: frame data incomplete`,
  `ENOENT: image not found`.
- **`a=c`** copies or blends a rectangle between frames (bounds checked in
  `UInt64`) and replies OK. Errors: `ENOENT: source frame not found`,
  `ENOENT: destination frame not found`,
  `EINVAL: source rectangle out of bounds`,
  `EINVAL: destination rectangle out of bounds`,
  `EINVAL: source and destination rectangles overlap`.
- **`a=a`** never replies. `s` sets the state (1 stop, 2 run-wait, 3 run);
  any state change resets the loop counter. `r` with `z` sets that frame's
  gap, `c` the current frame, `v` the loops (`v=1` loops forever). Invalid
  values are ignored.
- **Playback.** Images start stopped, and only placed images animate. At most
  one frame advances per tick, with no catch-up; gapless frames are skipped
  and run-wait parks on the last frame. The engine owns the state; the clock
  is the presenter's.
- **`d=f`/`F`.** The frame number is clamped and 0 means the root frame.
  Deleting the root promotes frame 2. Lowercase on a non-animated image is a
  no-op; uppercase removes the image.
- **Reduce Motion** holds animations on their current frame. A tap on the
  image, or the accessibility action "Play animation", plays it once (D5).

## 12. Advertisement and terminal identity

- `a=q` is answered only when `TerminalState.kittyGraphicsEnabled` is true
  and the limit is nonzero. Direct sessions and ordinary SSH enable it when
  `image_storage_limit > 0`. SwiftMux and roaming panes enable it when the
  workspace setting is on (default) *and* the worker supports
  `ServiceFeatures.kittyGraphics`, whatever client is attached.
- DA1, DA2, XTVERSION, XTGETTCAP and `TERM_PROGRAM` are unchanged.
- `TIOCGWINSZ` `ws_xpixel`/`ws_ypixel` and XTWINOPS 14/16 t report the
  text-area pixel size wherever the engine knows the cell size.

## 13. Rendering

### 13.1 Render state

`KittyRenderState` ports Ghostty's `render.zig` `Kitty`. It is computed under
the session queue; the renderer never reads anchors.

- `roots` is rebuilt when the storage `generation`, cell pixel size or grid
  size changes; `placed` when the viewport moves, `dirty` changes or
  placeholder rows are rescanned. `placementsGeneration` bumps only when the
  output changes.
- Output: `ResolvedPlacement { imageRef, layer, z, sourceRect (px),
  destOriginCell (row may be negative), destOffsetPx, destSizePx }` for the
  viewport plus smooth-scroll overscan. Pending images and zero-size results
  are skipped. A placeholder run is a one-row placement.
- At most 4,096 resolved placements per snapshot; the lowest layers and z
  values are dropped first.
- `RenderSnapshot.images` holds the list and one retained pixel reference
  per distinct image.

### 13.2 Textures

- `ImageTextureCache` is keyed by `(pixels identity, generation)`; a texture
  is reuploaded only when the generation changes.
- Textures are uploaded by copy, RGB expanded to RGBA. Uploads never block
  the draw callback: a placement whose texture is not ready is skipped for
  that frame. Sampling is linear, clamp to edge, premultiplied alpha.
- The budget is 256 MB on macOS and 128 MB on iOS. Textures not referenced
  by the last snapshot are evicted least-recently-used first. A memory
  warning, backgrounding (UIKit) or view detach drops all of them.

### 13.3 Passes

Ghostty's draw order within the single encoder: clear and window background
image; **images below cell backgrounds**; cell backgrounds; **images below
text**; glyphs; **images above text**; decorations and the cursor;
post-processing. When the below-background layer is non-empty, a per-instance
flag skips cells with the default background so those images show through.

One pipeline (premultiplied source-over) draws an instanced quad per
placement at `origin + destOriginCell × cellSize + destOffsetPx`. A scissor
rect equal to the text area keeps images out of padding. Pixels are sRGB,
composited with the colour space and opacity rules of cell backgrounds.

### 13.4 Frame driving and accessibility

- **Clock.** Kitty animation is the third independent animation source,
  after blinking and animated post-processing. The presenter's display link
  schedules the next deadline and is suspended for hidden, occluded, detached
  or backgrounded views; the frame does not advance while suspended.
- **Accessibility.** `RenderSnapshot.imageRegions` merges placeholder runs
  and clips placements to the viewport. Each region larger than one cell is
  an element labelled "Image, *c* by *r* cells", on iOS while VoiceOver
  runs. There is no OCR, and images take no part in selection.
- **Damage.** A change in `placementsGeneration` or the graphics revision
  forces a redraw without marking text rows dirty.

## 14. SwiftMux

Every app window is a SwiftMux workspace ([swiftmux.md §13](swiftmux.md)).

### 14.1 Negotiation

- `ServiceFeatures.kittyGraphics = 1 << 15`, in `supported`.
- `ClientCapabilities.images = 1 << 8`, opt-in for clients that can draw or
  re-emit images. Others receive frames without the §14.3 section.

### 14.2 Pane pixel geometry

- `GeometryBatch.Entry` carries `cellWidthPixels` and `cellHeightPixels`
  (`UInt16`, 0 = unknown) from the controller's renderer. `PaneRuntime` calls
  `setCellPixelSize`, and the guardian sets `ws_xpixel`/`ws_ypixel`.
- On a controller change, placements keep their pixel size and their grid
  extent is recomputed.
- Observers and roaming viewers render the host's cell grid in their own
  cells.

### 14.3 Frame section

SMXB tag 19, `images`, is emitted only for clients with `images`.

```text
hostCellPixelSize: UInt16 × 2
images ≤ 64: { key: ImageKey(serial: UInt64, generation: UInt64), width, height: UInt32,
    format: rgb|rgba, byteCount: UInt64, animation: { frameKeys, gaps, state }? }
placements ≤ 1,024: { imageIndex: UInt16, layer: UInt8, z: Int32, placeholder: Bool,
    sourceRect: UInt32 × 4, row: Int32, column: UInt16,
    offset: UInt16 × 2 (host px), size: UInt32 × 2 (host px) }
prefetch ≤ 64: { key, width, height, bpp }
```

- `prefetch` lists the other frames of visible animations; clients fetch
  them after the shown images (§16.4).
- `row` is relative to the frame's first row and may be negative or past the
  bottom. Placements are reported for exported history rows too.
- Clients scale host pixels by `clientCell / hostCell` on each axis.
- Validation: counts within the limits above; `imageIndex` in range; source
  rect within the image; sizes nonzero and at most `4 × 10000` host pixels;
  `byteCount = width × height × bpp`.
- Placements are not part of row versions; `FrameDelta` always carries the
  complete section.

### 14.4 Blob transfer

- The client fetches pixels by key with `MuxCommand.imageChunk`, at most
  4 MiB of raw pixel bytes per reply. An evicted or replaced image is
  reported unavailable.
- Only the controller's lease path serves image requests; observers get
  frames without fetchable pixels.
- Image transfer never delays frames, control events or input. Until its
  pixels complete an image is *pending*: nothing is drawn for it.
- Each client keeps a per-connection `MuxImageStore` keyed by `ImageKey`
  (256 MB on macOS), shared by every pane view.
- `totalImageBytes` caps the worker: a transmission that would exceed it
  evicts within its own pane first, then replies `ENOMEM`. Pane admission
  accounts images separately from history ([swiftmux.md §4](swiftmux.md)).

### 14.5 The `swmux` terminal client

`swmux` uses `TTYGraphics` (§16.5). Its outer terminal is always Swiftty, so
half-blocks apply only when that terminal has graphics disabled.

## 15. Ordinary SSH and embedders

- **SSH.** The client parses. Media are `direct` only. `SSHStreamBackend`
  sends the pixel size in `pty-req` and every `window-change`.
- **Embedders.** `SessionConfiguration.imageStorageLimitBytes` and
  `kittyGraphicsMedia` (default `.direct`); enable file media only for local
  programs.

## 16. RST/1 roaming and `swroam`

### 16.1 Negotiation

`RSTFeatures.kittyGraphics = 1 << 7` (wire name `kittyGraphics`) is optional.
Native clients and `swroam` list it; the watch companion does not. Without
it frames carry no images section, and tag 19 from a peer that did not
negotiate it is rejected.

### 16.2 Geometry

`Attach` carries the cell pixel size (device pixels), image inventory and
variant; later changes go in `CellSize`, never in resize operations. The host
applies it as pane geometry when the roaming client is the controller
(§14.2). Frames always carry `hostCellPixelSize`.

### 16.3 Image streams

Frames carry the §14.3 section unchanged. Pixels travel on their own
server-initiated unidirectional streams, never inside snapshots:

```text
UInt8    encoding: 4 = KGIB/1 image blob
UInt32BE headerLength, then header (SMXB-style tags): key (serial, generation),
         digest: SHA-256 of the full-size RGBA pixels, width, height (this variant),
         variant: full | reduced, codec: png | heic
UInt32BE encodedLength, then the encoded image and FIN
```

Records reuse the 9-byte snapshot header, so an encoded image is at most
4 MiB.

- **Encoding.** ImageIO, off the session queue.
  - `full`: lossless PNG, downsampled only to the largest size displayed on
    the client when that is smaller, and capped at 4096 px per side.
  - `reduced`: at most 1024 px per side and 1 MiB. PNG if it fits; otherwise
    HEIC at quality 0.75 with alpha, stepping down by 0.1 to 0.5; then halve
    the dimensions and retry.
  - An image transmitted as PNG at full size and not composed may be sent as
    its original bytes.
- **Digest.** Computed lazily, when a remote attachment first needs the
  image, and cached per `(serial, generation)`.
- **Push.** The host pushes blobs for keys that newly appear in a frame and
  that the attachment is not known to hold. On `Attach` the client lists up
  to 256 cached digests (`imageInventory`). A delivery is recorded when the
  send completes.
- **Aliases.** The host sends an alias instead of a blob when the digest is
  already delivered or in flight. A client given an alias for a digest it
  lacks requests the key only if no blob arrives within 2 s. The host ignores
  a request for a digest in flight.
- **Messages.**
  - `ImageRequest { attachmentEpoch, keys ≤ 32, variant }`: after client
    eviction, or to upgrade. A variant change asks only for `full` over
    cached `reduced`; a `reduced` blob never replaces cached `full` pixels.
  - `ImageLoad { attachmentEpoch, keys ≤ 32, variant }`: send once without
    changing the attachment's variant.
  - `CellSize { attachmentEpoch, cellWidth, cellHeight }` (1–4096 device
    pixels each): the host gives the pane's PTY the new pixel size.
  - `ImageUnavailable { key }`: the requested image is gone.
- **Scheduling** keeps the guarantees of [roaming.md §7.3](roaming.md). At
  most two image streams are in flight, separate from the two snapshot
  streams. A stream starts only when no snapshot waits for a slot, and at
  most 2 start per second after a burst of 8. A stream is cancelled when no
  current or installed frame references its image. Image streams yield
  encoder and send slots to snapshots and never block input, control records
  or snapshot acknowledgement.
- **Display.** A frame with pending images is complete, not partial; each
  image draws when its blob decodes. `screenDeltas` carries the complete
  section in every delta, and a row map does not move images.

### 16.4 Client cache and network policy

- **Cache.** `RoamingImageCache` is keyed by digest with a per-session
  key-to-digest map, memory-only, one per terminal surface. It survives
  attachment epochs, outages and replacement of the `RoamingClient`, but not
  session end or app termination.
- **Budget.** 128 MB on iPhone and iPad, 256 MB on macOS, least-recently-used
  eviction, purged on memory warnings, trimmed to 16 MB in the background.
- **Path policy** follows `NWPath` and `images_on_cellular` (Full, Reduced by
  default, Off): unconstrained Wi-Fi or wired requests `full`; `isExpensive`
  uses the setting; `isConstrained` (Low Data Mode) requests `reduced`
  whatever the setting.
- **Off.** The host still sends the images section but pushes no pixels. The
  client draws a neutral rounded box with an image symbol over the
  placement's cells. A tap sends `ImageLoad` with `reduced` for the visible
  keys the cache lacks.
- **Animation.** The host's clock changes frames; with `prefetch` each tick
  sends only a frame record whose key the client holds.

### 16.5 `TTYGraphics`

`TTYGraphics` adds images to `TTYKit`'s cell-diff output.

**Detection.**

- At startup and after `SIGCONT`, write
  `ESC _ G i=31,s=1,v=1,a=q,t=d,f=24;AAAA ESC \` then `CSI c`. A `G` reply
  before DA1 means kitty graphics; DA1 first, or nothing within 500 ms, means
  none.
- With `$TMUX` set, the query is wrapped as passthrough
  (`ESC P tmux; … ESC \`, inner ESC doubled). No reply then prints a one-time
  hint naming `set -g allow-passthrough on`.
- `--graphics auto|kitty|halfblocks|off` overrides detection.
- `InputDecoder` consumes every `ESC _ G … ESC \` reply from the outer
  terminal and never forwards it to the remote PTY.

**Kitty mode.**

- Transmit each image once with `a=t,f=32,t=d,q=2` in base64 chunks of at
  most 4096 bytes, then one virtual placement
  `a=p,U=1,i=<outer id>,c=<cols>,r=<rows>,q=2`.
- Outer ids come from a private 24-bit namespace. There is one virtual
  placement per `(image, cell size)`; its placement id is the underline
  colour.
- Every resolved placement is drawn as placeholder cells *in the composed
  screen buffer*, so clipping and scrolling happen in the cell diff.
- Above-text placements draw below text, offsets snap to cells, and the
  image is fitted to its cell rectangle with its aspect ratio preserved.
- Images are re-sent on every full redraw (attach, resize, Ctrl-L, outer
  `SIGWINCH`) and when more than 64 MB has been emitted since the last one.
- At most 2 MiB of image bytes go in one outer write batch.

**Half-block mode** (no kitty support, or `--graphics halfblocks`) is the
only fallback.

- Each cell shows two vertical samples as `▀` (U+2580): foreground is the top
  half, background the bottom. Samples are box-filtered from the cell's image
  region and alpha-composited over the frame's default background.
- Truecolor is used when `COLORTERM` is `truecolor` or `24bit`, or XTGETTCAP
  `RGB`/`Tc` answers; otherwise colours are quantised to 256.
- Placements with z < 0 and placeholder runs fill only blank cells; z ≥ 0
  replaces the cell's text.

**Off mode** leaves image cells as their underlying text.

## 17. tmux and Mosh

### 17.1 tmux inside a Swiftty terminal

tmux forwards graphics only through passthrough, and Swiftty then sees
ordinary APC commands. Programs that transmit with `U=1` and print
placeholders work. Direct placements (`a=T` without `U=1`) land at the
*outer* cursor, a tmux limitation.

Recommended configuration ([graphics guide](../graphics.md)):

```tmux
set -g allow-passthrough all                          # 3.4+; `on` drops passthrough from hidden panes
set -as terminal-features ',xterm-256color:RGB:usstyle' # 24-bit ids in fg; placement ids in underline colour
set -ga update-environment 'TERM_PROGRAM'
```

- **Support boundary.** Swiftty measures U+10EEEE as 1 column and its
  diacritics as 0 (KG16), and does not compensate for a tmux that measures
  differently. KG27 checks the guidance; it is not a release gate.
- **Observed in KG27** (tmux 3.4, 3.5a, 3.6a, 3.7c, 3.8): tmux drops each
  placeholder's diacritics when drawing cells as they arrive. Only a full
  redraw (`refresh-client`, zoom, window switch, reattach) sends them. Until
  then every row shows the image's first row, and an id with a nonzero high
  byte (as `kitten icat` chooses) resolves to no image.

### 17.2 Mosh and why roaming is different

Mosh strips graphics sequences. Swiftty roaming is also server-authoritative,
but its synchronised state includes images.

## 18. Durability and checkpoints

Extends [durability.md §6](durability.md) and the pane migration checkpoint.

- **Section 15, `kittyGraphics`,** per screen: storage limit, media and
  counters; images (id, number, generation, transmission, flags, pixels);
  animation frames and state; placements (anchors, geometry, ids, z,
  relative links); virtual placements.
- It is written only when non-empty, so checkpoints of terminals without
  images are byte-identical to earlier ones (MR2 fixtures unchanged).
- Pixels restore after the grid, and images are *pending* until their pixel
  records are read.
- Serials are not preserved: a migrated worker assigns new ones and clients
  fetch again.
- An in-flight chunked load (`m=1`) is abandoned at the migration cut with no
  reply and is not checkpointed (KG30).
- The parser checkpoint holds the APC state and the control part of a
  partial command; an interrupted payload is dropped.
- Image bytes count against the migration transfer bound, which grows by
  `totalImageBytes`. A pane over the bound migrates without pixels, with a
  diagnostic.
- Saved output and layout restoration
  ([durability.md §12.2.3](durability.md)) never save images.

## 19. Deviations from Ghostty

Every deviation has a test that states it.

| ID | Deviation |
|---|---|
| D1 | SOS and PM are not parsed as graphics; APC bytes ≥ 0x80 are dropped (no 8-bit C1 controls) |
| D2 | Integers reject `+` and `_` |
| D3 | A file read is abandoned after 250 ms, which bounds the session queue on network filesystems and FIFOs |
| D4 | In-flight chunk data and zlib output are capped by the storage limit, replying `ENOMEM` (past 400 MB still `EINVAL`) |
| D5 | Reduce Motion holds animations |
| D6 | File media are refused for remote programs |
| D7 | Placeholders printed after the 63-entry underline table is full resolve to placement id 0 |
| D8 | Darwin temp-directory set and `F_GETPATH` |
| D9 | Full-screen alternate-screen scrolls move and clip placements as region scrolls do (kitty); Ghostty would pin the image to the top row |

## 20. Edits to other documents

Done: the other specs defer to this one for graphics.

## 21. Verification

### 21.1 Correctness matrix

| ID | Required result |
|---|---|
| KG1 | Framing: non-`G` APC, SOS, PM ignored; CAN/SUB abort; every byte split; over-limit dropped unbuffered |
| KG2 | Grammar: Ghostty's `graphics_command.zig` tests |
| KG3 | Base64: whitespace, optional padding, per-chunk validity, bad-chunk rollback |
| KG4 | Responses: exact bytes, quiet levels, chunk-inherited ids and `q`, never-answered cases |
| KG5 | Ids: `i`/`I` exclusive; smallest free id; implicit ids never replace client ids; old image kept until replaced |
| KG6 | Media: temp dirs, prefix lookalikes, name rule, deletion, symlink swap after open, `/dev`, short reads, shm rules; remote profiles refuse `f t s` |
| KG7 | Decoding: zlib bounds and Adler-32; JPEG or HEIC as `f=100` rejected; dimension pre-check; exact length; fuzzing |
| KG8 | Storage: eviction order; ENOMEM; zero limit; alternate inherits; RIS keeps limits |
| KG9 | Deletes: every target letter in both cases |
| KG10 | Anchors: history scroll and eviction; ED 2/3/22; 1047/1049/47 |
| KG11 | Margins: Ghostty's "scroll margins" series; IL/DL; left and right margins |
| KG12 | Reflow: anchors and placeholder rows through widen, narrow, rewrap |
| KG13 | Geometry: every `c`/`r` combination; offset clamping; zero cell size |
| KG14 | Cursor: movement, wrap, `C=1`, hostile `r` |
| KG15 | Relative placements: cycle, depth 8, missing parent, transitive delete |
| KG16 | Placeholders: U+10EEEE is 1 column, diacritics 0; palette and RGB ids; third diacritic; run joining; preferred placement |
| KG17 | Underline placement ids, and the full table (D7) |
| KG18 | Animation: Ghostty's "animation" series; ENOSPC; root promotion; Reduce Motion hold |
| KG19 | Oracle: Ghostty's own tests at `167acf0c` ported with its exact values; not a live libghostty replay |
| KG20 | Rendering: layer order by pixel readback; default-background skip; scissor; texture reuse; budget eviction |
| KG21 | Snapshot: text-only snapshots unchanged and allocation-free; no full refills from placeholder rows |
| KG22 | Mux frames: tag 19 round trip; every validation bound; complete section in deltas; none without `images` |
| KG23 | Mux pixels: pending until complete; unavailable after eviction; never delays frames or input; cell pixel size reaches the winsize |
| KG24 | RST/1: negotiation; KGIB/1 validation and fuzzing; no resend of inventoried digests after reattachment; `reduced` when constrained; never blocks snapshots under the A3 loss profile |
| KG25 | TTYGraphics: detection (reply, none, tmux); outer replies never reach the remote PTY; clipping; resend on full redraw; half-block golden images |
| KG26 | Programs on a real macOS PTY: `kitten icat` (direct, `--transfer-mode` file, stream, memory, `--unicode-placeholder`), yazi, timg, chafa, `image.nvim` |
| KG27 | tmux, guidance only: the §17.1 configuration through splits, zoom, window switch, copy mode; hidden-pane transmit with `all` versus `on` |
| KG28 | Devices: iPhone switching cellular and Wi-Fi 20 times with images on screen (images remain, no cached digest re-sent); iPad memory warnings; Reduce Motion |
| KG29 | Security: `t=f` naming `~/.ssh/id_ed25519` over ordinary SSH refused; malicious PNG, HEIC, zlib corpora bounded; 64 MiB APCs; 10,000 placements |
| KG30 | Durability: section 15 round trip; image-free checkpoints byte-identical (MR2); pending restore; chunked load abandoned at the cut |

Suites: KG1–KG18 and KG30 in `KittyGraphicsTests`; KG19 in
`GhosttyOracle/KittyGraphicsOracleTests` (about 209 of Ghostty's 234 tests);
KG20–KG21 in `KittyGraphicsRenderTests`; KG22–KG23 in
`KittyGraphicsMuxTests`; KG24 in `HostImageTests`; KG25 in
`TTYGraphicsTests`; KG26–KG27 in `KittyGraphicsProgramTests` and
`KittyRealProgramTests`; KG28 in `KittyDeviceTests` and
`KittyDeviceViewTests`.

### 21.2 Memory criteria

- With no graphics command received, the per-terminal heap (`CAllocCounter`)
  and text-only RSS gates are unchanged.
- Storage accounting equals the sum of pixel and frame bytes. Released images
  return memory within one second (`footprint`).
- Texture memory stays within the §13.2 budget across a 1,000-image `icat`
  slideshow.

### 21.3 Throughput and latency gates

| Gate | Requirement |
|---|---|
| Parser throughput, existing `compare-ghostty.py` inputs | ≥ 99% of the baseline; the APC state adds no work to ground or OSC paths |
| kitty `__benchmark__` Images payload | ≥ 95% of Ghostty throughput |
| 3840×2160 RGBA, direct, 4096-byte chunks | Session-queue time ≤ 1.1× Ghostty's, paired `--repeat 5` runs |
| 2000×2000 PNG decode | ≤ 25 ms p95 on an M-series Mac, ≤ 60 ms on a recent iPad |
| Texture upload | No dropped frames at 120 Hz while a 33 MB image uploads |
| Placeholder screen (80×40 of U+10EEEE, typing elsewhere) | Snapshot build time within 10% of the same screen of ASCII |
| RST/1 80×24 typing with one image on screen | No change in bytes per screen after the first blob; typing latency unchanged under the recovery-target network profile |

Benchmarks: `swiftty-bench --only
kitty-transmit,kitty-png,kitty-placeholders,kitty-render`.

## 22. Source changes

The engine lives in
[Sources/SwifttyEngine/Graphics](../../Sources/SwifttyEngine/Graphics). Each
engine file opens with a header naming the Ghostty source it ports and its
deviations by D-number. The parser hot path stays allocation-free. Pixel
buffers are the only large allocations, bounded before allocation.
Configuration keys: `image_storage_limit` (bytes; 0 disables) and
`images_on_cellular` (`full`, `reduced`, `off`).

## 23. Delivery phases

All five phases are delivered: engine; direct rendering; SwiftMux; RST/1,
`swroam` and `TTYGraphics`; remote animation frame sets.

## 24. Decisions to validate

Open: the items in §26.3. Decided 2026-11-24:

- The 250 ms file-read bound (D3) stays: a 381 MB local file reads in
  23.8 ms.
- Shared-memory pixel transfer over SwiftMux is not built: a 33 MB image
  fetches locally in 98 ms (debug), once per key.

## 25. Sources

Ghostty file names refer to [`167acf0c`][G01] (2026-11-23).

[K01]: https://sw.kovidgoyal.net/kitty/graphics-protocol/
[K02]: https://github.com/kovidgoyal/kitty/blob/master/gen/rowcolumn-diacritics.txt
[G01]: https://github.com/ghostty-org/ghostty/tree/167acf0c4e3c29c1037c4fa935dfe5c053e04849

## 26. Implementation record

### 26.1 Built

As of 2026-11-24: the engine (§5 to §11), checkpoint section 15, direct
rendering, SwiftMux, RST/1, `TTYGraphics`, accessibility, Off mode and frame
sets.

KG28 passed on 2026-11-24: an iPhone 16 switched between Wi-Fi and cellular
with a `kitten icat` image on screen, and the gateway's image log read
`attachments=20 blobs=2 aliases=18 not_held=2 resends=0` (both blobs were
first sends to a freshly installed app).

### 26.2 Different from the proposal

Proposed and not built: `ImageAck` and 8 MiB encoded images (§16.3);
client-side animation playback (§16.4); a placeholder row flag (§10.2); a
1 KiB control-part cap with streaming payload decode (§5.1); a lossless
placement-id side table (§10.3); pushed `imageBlob` events under a 128 MiB
`pendingImageBudget` (§14.4); cell size in resize records (§16.2); preserved
pixel serials (§18); a 10 MB embedder default (§8.2); page-aligned `mmap`
pixel buffers, no-copy texture upload, mipmaps and downsampling of oversized
images (§13.2).

### 26.3 Not built or not measured

- Reduce Motion on: the device runs checked that the animation clock matches
  the device setting, which was off. The Mac covers the held branch.
- A hitch trace on the display during texture upload; §26.4 uses offscreen
  render times.

### 26.4 Gate measurements

Measured 2026-11-24, Apple Silicon, Release. Every §21.3 gate is met.

| Gate | Result |
|---|---|
| Parser throughput | Paired `--repeat 5` runs against the parent commit: text workloads 99.2–101.2%; `osc-heavy` 100.5% over eight interleaved `--repeat 10` rounds |
| Images payload | CPU time 28.6–29.2 ms against Ghostty's 29.6–30.7 ms (ReleaseFast): 103.7–105.2% |
| 4K transmit | `transmit-4k` (127 MB): 36.1 ms against 36.4 ms, 100.7% of Ghostty's throughput |
| 2000×2000 PNG | Mac p50 22.98 ms, p95 23.05 ms. iPad Pro 12.9″ (M1) p95 34.6 ms. iPhone 16 p95 26.9 ms. |
| 33 MB texture upload | Mac: upload frame 4.93 ms, steady 1.14 ms (budget 8.33 ms). iPad Pro (120 Hz): 6.85–7.25 ms upload, 1.7 ms steady. iPhone 16 (60 Hz, budget 16.7 ms): 8.55 ms upload. |
| Placeholder screen against ASCII | Interleaved 500-frame batches: Mac 1.03–1.06 (0.74 against 0.77 µs), iPad Pro 1.03–1.05, iPhone 16 1.04 |
| RST/1 typing with one image | No blob after the first; typing frames at most 927 bytes at 80×24, about 93 of them the images section |

A later comparison (2026-11-25, [benchmarks.md](../benchmarks.md)) measured
the Images payload at 26.5 ms against Ghostty's 30.4 ms, 114.9%
(113.9–116.2%), and `transmit-4k` at 33.3 ms against 36.4 ms, 109.2%.
