# SwiftMux: the Swiftty-only macOS multiplexer

SwiftMux is a persistent per-user terminal-session service for Swiftty on macOS
27.0 (Swift 6.4 or a later tested toolchain, Swift 6 language mode). It owns
shells, PTYs, terminal emulation, bounded history and workspace layouts; Swiftty
is the only frontend. §1–§12 specify the service, its owned-frame contract, the
`swmux` terminal client and the native pane adapter; §13 specifies the native
workspace window; §14 proposes `swmux` as a guest in other applications'
terminals, such as VS Code and Zed.

Status: implemented (version 0.2); evidence in [§11], latest 2026-11-21. [§14]
is proposed and not implemented.

## 1. Product decision and delivery sequence

Two delivery phases share one service, identities, input semantics and frame
contract: a small `swmux` terminal client inside a supported Swiftty build
([§6]), then native Swiftty pane views drawing owned frames with Metal ([§7]).
Native integration does not gate the terminal release; skipping the terminal
phase is an optional product choice.

### Minimum product

Named workspaces (tmux sessions) of ordered terminal tabs (tmux windows), each
holding a split tree of panes (one PTY, process lifecycle and authoritative
terminal each); focus, zoom, resize, detach/reattach, bounded scrollback,
selection/copy and literal text search. A native window is an AppKit
presentation container, not a server object. Each workspace has one controller
and at most four local observers ([§3]). Other workspaces and inactive tabs keep
running.

Deferred: tmux command/config/plugin compatibility, linked tabs/session groups,
broad scripting, third-party frontend APIs, advanced keyboard protocols, network
transports, multi-user sharing and crash/reboot restoration. Native pointer
selection and scrolling belong to the native phase; mouse reporting to programs
is a separate extension ([§7.5]). SSH/SFTP and RST are separate specifications.

Pin the compiler, SDK, Swiftty revision and terminal profile together, and
publish only combinations actually built and tested. Numerical limits are
starting budgets, not measured capabilities.

## 2. Shared architecture and ownership

Both frontends connect to one local attachment endpoint of one service. They are
never simultaneous writers, and the service never needs a connected view to
retain a pane.

| Owner | Responsibilities |
|---|---|
| SwiftMux service | Workspace graph, stable IDs, one writer lease and local observer records, layout revisions, environment snapshots, lifecycle and limits |
| Pane runtime | PTY master, child PID, terminal engine, modes, history, query replies, ordered input writer and final-output drainage |
| Terminal frontend | Outer tty state, fixed-profile input decoder, prefix, composed display and local copy action |
| Native frontend | AppKit windows/views, pixel layout, fonts, Metal resources, focus, IME, native gestures and accessibility presentation |

The service persists logical split axes, ratios, pane order, active tab/pane and
zoom state, never AppKit objects, screen coordinates, font atlases or Metal
buffers.

### One service activation model

Superseded by [durability.md §9 and §13.79](durability.md): the single
LaunchAgent this section described (`swiftmux-agent`) has been removed. The app
carries separately signed guardian and gateway helpers, each registering its own
agent through `SMAppService`; clients connect to the gateway's native control
service, and per-workspace workers speak SMX/2. Two rules of the original design
stand: a helper status or registration connection is not a workspace attachment
and never takes the interactive lease; and registration is user-controlled, so
denied or disabled status is reported accurately and a second service is never
spawned instead.

## 3. Shared state, geometry and attachment

IDs (`ServerInstanceID`, `WorkspaceID`, `TabID`, `PaneID`, `AttachmentID`) are
opaque; names and indexes are display labels. A new service process has a new
instance ID, and old handles and input leases are invalid even if names match.

A workspace owns tabs; a tab owns a split tree with `leftRight` or `topBottom`
axes. Tabs are not shared across workspaces. The service validates layout
mutations before committing them. Spawn completion carries a creation
generation: if its pane was removed meanwhile, the child is terminated and
reaped and its descriptors released.

**Floating layers.** A tab may own floating layers in front of the tiled tree,
each with its own split tree, fractional bounds (`x`, `y`, `w`, `h` in the unit
square, origin top left), a stack position and an optional minimized state. The
service stores fractions and each frontend snaps them into its area. One layout
revision covers the tree and the stack.

- The tiled tree is the back layer; lowering a float never puts it behind the
  tile. Floating the last tiled pane leaves the tiled tree empty and the tab
  open.
- Minimized layers keep running, keep their bounds and stack position, and are
  not drawn. Hiding the last visible pane is refused.
- `floatPane`, `newLayer`, `placeLayer`, `orderLayer`, `minimizeLayer`,
  `closeLayer`, `dockPane` and `setLayerRatio` are controller commands;
  `setSplitRatio` remains the tiled tree's ratio.
- Closing a layer ends its panes; closing the last content closes the tab. Zoom
  shows one pane and hides floats; floating clears zoom.
- A hello without the `floatingLayers` capability cannot attach to a workspace
  that has a floating layer or an empty tiled tree.

**Geometry.** The frontend submits a bounded batch of pane cell sizes with its
attachment ID, layout revision and geometry generation. The service validates
membership, positive dimensions and limits, then applies each engine resize and
`TIOCSWINSZ` in the pane's ordered path. Frames are labelled with the accepted
geometry, never a pending one. A frame's geometry revision belongs to the pane
and advances with every applied resize from any lease; the batch generation
orders only its own lease's batches.

Decoration belongs to the frontend: the terminal client subtracts its one-cell
dividers and status row; the native app subtracts AppKit divider/header space
and derives columns/rows from content pixels and font cell metrics. The protocol
has no mandatory border. Inactive tabs and detached panes keep their last valid
dimensions; zoom changes displayed sizes but keeps the split tree. Split minima
default to 10 columns by 2 rows. In too small an area, keep valid pane
dimensions and clip; never resize a PTY to zero.

**Attachment and versions.** Attachment establishes the controller lease or
observer record and the workspace snapshot at a server ordering barrier, then
subscribes to visible pane frames. An attach always names its role (`{selector,
role}`). The protocol version changes only when a running service of the
previous version could not decode a request (version 2 changed `attach` to carry
`{selector, role}`). Additive requests are negotiated with hello capabilities
and `ServiceFeatures`, so a stale agent is reported as a different version
instead of failing to decode. Hello capabilities name attach readiness,
observers and viewer viewports, and the service enforces them: an observer
attach or `setViewport` the hello did not negotiate is refused, and a hello that
omits them attaches only as the controller and is not sent `ready`.

**Ready.** An attachment that asked for attach readiness is Ready only once it
has installed and acknowledged a complete current owned cell frame for every
required visible pane: the subscription intersected with the visible tab, or the
zoomed pane alone. Hidden panes do not block Ready, history fetch is not on this
path, and an empty subscription while visible panes exist never publishes Ready.
The `ready` event names the attachment, the server instance and those panes'
frame and geometry revisions; the client records it only when both identities
match the connection. Reattach presents the current screen from owned frames and
never replays PTY bytes. A stale server instance, attachment, geometry revision,
layout revision or older frame revision never replaces a newer installed frame;
a complete frame resent at the installed revision (on resubscription) is
accepted.

**Input lease.** Each input record names a pane and an attachment. Controller
input is admitted only after that attachment's lease exists, and a replacement
lease is granted only after the previous writer's cancellation cleanup is queued
ahead of the new input. Input does not wait for Ready: Ready is the display
barrier, and the lease is the write barrier. The client never replays uncertain
writes. Closing the connection rejects later old-generation messages.

**Observers and takeover.** A workspace grants one controller and at most four
observers (a fixed cap); a second controller or fifth observer is refused, and a
connection requesting no role attaches as the controller. Observers are
authenticated local same-user peers; remote clients are refused and roaming
observers are not authorized ([§14.6] proposes roaming observers and takeover on
input). Each attachment has its own identity and
capabilities. Observers may subscribe and unsubscribe, receive frames, scroll
and search history, and read workspace metadata, including status and workspace
lists. The server rejects observer shell input, paste, resize, focus or layout
mutation, takeover and destructive actions before handling the command.
Controller disconnect releases only the writer lease: pending input is
cancelled, an open paste drops its unwritten suffix, bytes the kernel has
accepted stay, and observers and PTYs remain. Observer disconnect drops only
that viewer's state and frame queues. Takeover is an explicit command naming the
lease generation the user agreed to displace; it is not an observer command and
never promotes an observer. The previous writer's pending input and unwritten
paste suffix are cancelled before the new lease admits input.

## 4. Owned frames and local messages

`SMX/2` is the internal, versioned message contract: bounded value payloads over
XPC, which supplies message boundaries. Control records are explicitly tagged
Codable JSON in `Data`. Frames use the binary `SMXB/1` codec when negotiated,
with JSON as the debuggable fallback. No remote proxies for terminal objects or
raw Swiftty representations cross it.

The handshake identifies protocol version, build, server instance, frontend
kind, accepted terminal profile and limits; only explicitly compatible versions
proceed. Peers are authenticated by OS-provided identity (expected user and
shipped executable), never by a PID or bundle ID claimed in a message. The
product is local and unprivileged, not a security boundary against the account
owner.

The agent fixes its signing policy before listening. Confirmed unsigned or valid
ad-hoc development code uses the mandatory same-user check; other valid signed
code requires a nonempty team identifier and a parseable same-team peer
requirement. Unexpected lookup or validity errors and incomplete signing
metadata abort startup with exit status 78 and never select the development
fallback. Identity is validated before signing metadata is read.
`PeerSigningPolicy` can also identify callers of the execution service
([shell.md §11.5](shell.md)); code identity is not task authorization, and
development same-user fallbacks must not become production assumptions.

For confined execution ([shell.md §11](shell.md)), the service and app are
clients of the execution service with no path around it: a confined pane is a
PTY attached to one execution context, input goes to that context only, and an
agent identity never gets pane writes into a host pane.

Commands have request IDs and explicit targets. Mutations return typed
results/errors such as `alreadyAttached`, `staleGeometry`, `paneExited`,
`historyUnavailable`, `resourceLimit` and `incompatibleVersion`. A command
acknowledgement means the operation committed; an input acknowledgement means
admission to the ordered writer, not execution by the shell. Uncertain input and
mutating commands are never replayed automatically after connection loss.

### Full pane frames first

A frame contains the complete visible terminal state of one pane:

| Group | Contents |
|---|---|
| Identity | Server instance, attachment, pane, frame revision, accepted layout/geometry and viewport revisions |
| Grid | Columns, rows, active screen, row metadata, explicit wide-cell continuation structure |
| Text | Owned Unicode scalars/graphemes and bounded frame-local lookup tables; a cluster longer than `maxGraphemeScalars` is shown as U+FFFD rather than failing the frame |
| Appearance | Cell styles, colors/palette, row wraps, cursor position/style/visibility and supported overlays |
| Interaction | Relevant terminal modes, history generation/range, stable row addressing for supported history actions |

- Export only implemented fields. Hyperlinks need a validated URL table, not a
  cell's internal link ID. Enhanced keyboard reporting needs its own mode
  metadata and tests and is disabled in the first profile.
- Capture cells and metadata in one operation on the pane's terminal queue,
  retaining the source snapshot while copying it into owned values.
- Validate byte size before decoding large structures, then dimensions, checked
  arithmetic, total cells, scalar validity, text/table budgets, references,
  cursor coordinates and lead/continuation-cell consistency. An invalid message
  never partially updates a presentation. Valid state over an export budget
  keeps the session and reports the resource limit; cells are never silently
  omitted.
- Frames contain no Swift memory layout, pointers, borrowed `Span`, pooled
  storage IDs, Metal resources or encoded screen images. Kitty graphics
  placements travel as the `images` section, which references pixels by key;
  pixels are fetched separately ([graphics.md §14](graphics.md)).
- The server determines column widths. The native renderer uses them, shapes and
  rasterizes glyphs locally, and never recomputes layout from `String.count`.

### Bounded frame delivery

Per subscribed pane, the controller and each observer have one frame delivery in
flight and one newest pending complete frame, under one global byte cap and fair
scheduling. Observer captures run only while no controller is waiting on that
budget, so a slow or disconnected observer cannot stall PTY consumption, control
messages or the controller. An acknowledgement releases transport credit and
proves neither GPU completion nor user observation. A newer complete frame may
replace an unsubmitted older one; ordered input and terminal output bytes are
never discarded.

Only subscribed visible panes are exported, when exported state changes, at an
initial maximum of 60 Hz. Dirty state includes modes, cursor, palette, geometry,
history/viewport and search metadata, so the trigger is the ordered state-change
boundary, not a damaged-cell callback. Initial subscription, reattachment and
resuming a paused subscription force a complete current frame. Detached or
hidden panes still parse output and keep bounded history but produce no display
frames.

The codec and deltas below are negotiated. A full frame stays the unit of
recovery, so reconnecting needs no delta baseline. Compression, shared memory
and IOSurface transfer are deferred until profiling shows a real bottleneck.

### Row identity and versions

Every exported row carries an identity `(HistoryAddress, version)`. The address
is the absolute row address (history generation, screen, row). `version` is a
`UInt64` from a monotonic sequence kept by each attachment's exporter: at
export, a row whose canonical content (cells, resolved underline colors,
graphemes, wrap flag; not hyperlink ids) differs from what that attachment last
exported at the same address gets the next value, and an unchanged row keeps its
version. Versions are assigned at export, not in the engine's write paths. Rows
with equal identity have identical content.

Each attachment numbers its own rows, but all trackers draw from one
process-wide sequence, so a replaced tracker (a reattach, an evicted attachment)
never reissues an identity a client may still hold. A detached attachment's
tracker is dropped; at most 16 are kept per pane, least recently captured
evicted first. A tracker keeps row content only for the screen and the two
screens above it.

History rows are immutable within a history generation. Anything that rewrites
history (reflow on resize, clear scrollback, reset, eviction that renumbers
rows) advances the generation instead of editing a row in place. Only screen and
alternate-screen rows change under a stable address. Row versions are the single
mechanism by which deltas and live selection detect in-place edits.

Palette, cursor, modes, title, search and history-window metadata are not row
content. Cell colors stay palette-tagged, so a palette change alters no row
version.

### Binary frame codec

`SMXB/1` is a little-endian binary encoding of exactly the `PaneFrame` and
`FrameDelta` value models; it adds no fields JSON lacks. A client that decodes
it sets `ClientCapabilities.binaryFrames` in its hello, and a service that sends
it lists `ServiceFeatures.binaryFrames` in the welcome. Deltas are negotiated
the same way (`frameDeltas`), and row versions with copy as
`ServiceFeatures.liveSelection`. Binary frame records are their own XPC
payloads, recognised by the `SMXB` magic; control records stay JSON. A hello
without `binaryFrames` receives JSON frames (and JSON `frameDelta` events with
`frameDeltas`). `SWMUX_FRAME_CODEC=json` drops the client's `binaryFrames` for
debugging.

```text
magic "SMXB", UInt8 version = 1, UInt8 kind (0 = full frame, 1 = delta)
UInt32 payload length (excludes this 10-byte header)
sections, each: UInt8 tag, UInt32 length, bytes
  envelope: exactly one of identity (SwiftMux) or rstHeader (RST/1)
  grid header, row identities, wrap bytes, glyphs, styles, kinds,
  grapheme table, style table, underline colors, palette, cursor, modes,
  history window, search, title (UTF-8), drop target, (delta) row ops
```

The grid's `glyphs`, `styles` and `kinds` buffers are raw little-endian arrays,
not base64. Integers that JSON writes as `Int` are fixed-width on the wire,
within the existing validation limits. Unknown section tags are an error in
version 1; an additive section requires a new negotiated codec version.

Decoding checks the total length against the frame budget before reading
sections; checks every section length, count and multiplication with
overflow-checked arithmetic before slicing; rejects duplicate, missing or
out-of-order sections; then runs `PaneFrame` validation. It never yields a
partially valid frame. A payload whose envelope belongs to the other protocol is
malformed. The codecs must agree exactly: `decode(SMXB(f)) == decode(JSON(f)) ==
f` for every frame and delta.

### One frame model for SwiftMux and RST/1

SwiftMux and the roaming protocol ([roaming.md §6](roaming.md)) share one
terminal frame model: a protocol envelope plus a common body.

- **Envelope.** SwiftMux: `FrameIdentity` (server, attachment, pane, revision,
  layout, geometry and viewport revisions). RST/1: `rstHeader` (session,
  attachment epoch, screen revision, resize revision,
  `lastFullyAppliedInputSequence`).
- **Body** (`PaneFrame` without its identity): grid with row identities,
  graphemes, style and underline-color tables, palette, cursor, modes, history
  window, search, title, drop target.

`FrameDelta` uses the same body parts, so one delta builder, applier, `SMXB/1`
codec and validator serve both protocols. Each passes its own limits to the
validator: SwiftMux the [§5 budgets][budgets]; RST/1 its 200×80 grid, 64-byte
grapheme, 1 KiB title and 4 MiB snapshot limits. A body field a protocol does
not offer must be absent or zero; RST/1 rejects `search`, `dropTarget` and mouse
modes unless a negotiated feature enables them.

Colors stay palette-tagged and the client resolves them, so a roaming host does
not pre-resolve RGB. Validation and the mapping to the engine's presentation
types stay below the renderer, so the headless roaming core uses them without
reaching it; native mux import builds on the same validation. RST/1 requires
`paneFrames`; the retired JSON `ScreenSnapshot` (encodings 0 and 1) is rejected
on the wire.

### Frame deltas

A delta updates one subscription from a baseline the client has **installed**:
decoded, validated and imported as its newest presentation, which is not
evidence of drawing. The frame acknowledgement carries `installedRevision`. The
service records each subscription's baseline as the row identities of the frame
named by the latest installed acknowledgement.

A `FrameDelta` carries the full-frame identity plus `baseRevision`; a row map
that, per viewport row, either copies baseline row k (an unchanged or moved row,
matched by identity) or replaces it with an encoded row; the replaced rows'
cells, wrap flags and identities; the grapheme, style and underline-color tables
those rows reference; and complete cursor, modes, palette, history window,
search, title and drop target. The client resolves table references when it
imports a row, so copied rows never refer to an earlier delta's tables.

- **Never chained.** Each delta targets the latest installed-acknowledged
  revision, so a newer pending delta can replace an unsent older one, as full
  frames do.
- **Retain recent baselines.** The client keeps its last four installed
  presentations, keyed by revision and sharing storage for rows with equal
  identity. The service never names a base older than the latest installed
  acknowledgement it received, so four covers one in-flight delivery, one
  pending replacement and the acknowledgement round trip.
- **Apply atomically.** The client builds the new presentation from an immutable
  copy of the named baseline plus the delta, validates it as a full frame and
  only then installs it, if its revision is newer than the installed one; an
  older result is discarded without a request.
- **Refuse on mismatch.** A delta whose base is not retained, or whose server
  instance, attachment, pane, geometry revision, history generation or active
  screen does not match that base, is discarded, and the client sends
  `requestFullFrame` naming its revision instead of acknowledging it. The
  request releases that frame's credit as an acknowledgement would but never
  adopts it as a base. The service drops the base, discards a viewer's queued
  frame encoded against it and answers with a full frame.
- **Full frame instead of a delta** on subscription, resubscription,
  reattachment, resuming a paused subscription, geometry change,
  history-generation change, active-screen switch, a `requestFullFrame`, or when
  at least half the rows would be replaced.
- **Integrity.** Each delta carries a CRC-32C over the new frame's ordered row
  identities, checked after applying; a mismatch is handled like a base
  mismatch.
- **Per viewer.** The controller and each observer have their own baselines;
  deltas do not change the queue bounds.

`MuxConnection` applies deltas itself, so its consumers only see complete
frames. RST/1 reuses these rules through the same builder and applier, differing
only in row payload encoding and baseline retention bound ([roaming.md
§7.4](roaming.md)). Every delta-applied presentation must equal the full frame
captured at the same revision (C11, [§10]).

### Shared history and selection

The service owns one PTY grid, bounded history and literal search per pane. Each
attachment has its own viewport over it: history generation, anchor row and
`followTail`. Observers can rest at different history positions of one pane
without moving the controller's viewport or changing the PTY size. New output
does not move a viewer that is not following the tail; `followTail` resumes the
latest screen. An evicted or reflowed anchor fails with `historyUnavailable`. A
follow-tail or search resolution that moves the window reports the anchor it
applied, which is the only replacement; unrelated text is never shown under an
old address. Frontends request bounded viewport frames by pane, screen, history
generation and stable row address; the whole history is never sent.

A viewer's display size may crop or pad the authoritative grid. Only the
controller changes PTY geometry, through the geometry batch; its viewport
request does not crop the grid.

### Live selection across pages

With `ServiceFeatures.liveSelection`, selection does not freeze the
presentation: frames keep installing, and a selection may span any rows of the
pane's current history generation, including rows the client never fetched.

- **Client state.** A selection is client-local: anchor and head as
  `(HistoryAddress, column)`, its unit (character, word or line) and the version
  of every selected row the client has seen. The service holds no selection
  state.
- **Presentation.** On each installed frame the client maps the selection's
  addresses to viewport rows and draws the overlay there, so it follows scrolled
  text. The selection is cleared when a selected row's version differs from the
  recorded one, when the history generation changes, or when a selected address
  falls below the frame's `firstRow` (evicted).
- **Extending.** Dragging past the top or bottom edge, or shift-click after
  scrolling or searching, issues ordinary viewport requests: at most one
  outstanding, at a bounded autoscroll rate. Word and line expansion uses the
  endpoint's row and its wrapped neighbours, fetched the same way if off screen.
- **Copy.** If every selected row is in the installed frame, the client copies
  locally. Otherwise it sends `copySelection { pane, generation, start, end,
  unit, screenRowVersions }`, listing the recorded versions of selected screen
  rows; history rows need none. The service runs it on the pane's ordered path,
  checks the generation, eviction and every listed version, and extracts text
  from its grid with the same wrap-joining, wide-cell and grapheme rules as
  local copy.
- **Results.** The text in the reply (`MuxReply.copied`), up to 8 MiB;
  `historyUnavailable` when the generation changed or a row was evicted;
  `selectionChanged` when a listed version no longer matches; `resourceLimit`
  above 8 MiB. The service never truncates silently. On an error the client
  clears the selection and says why.
- **Asynchrony.** Copy never blocks the main actor. The pasteboard is written
  only if the same selection is still current when the result arrives. Observers
  may copy; copy is not a mutation. Accessibility exposes the selected text
  within the installed presentation and never calls the service synchronously.
- **Fallback.** Without `liveSelection`, selection and copy are local operations
  on one frozen owned viewport frame, including one reached by scrolling or
  search, and selection across fetched pages is unavailable.

### Illustrative application boundary

`MuxConnection` is a concrete actor with one bounded event consumer
(`nextEvent()`), `execute(_:)`, `send(_:to:)` and a bounded `detach()` that
retains panes; there is no unbounded event stream. `detach` and
`endPane`/`endWorkspace` are separate actions: a generic `close()` must not
sometimes destroy a shell and sometimes dismiss a view.

## 5. Terminal engine, processes and bounded execution

### One inner terminal per pane

Every PTY output byte enters the pane's parser in order, including while
detached. The engine answers terminal queries through the same pane's writer,
independent of focus or a connected frontend.

Install an inner terminfo entry, provisionally `swmux-256color`, for the tested
engine/input profile, and keep `TERM`, `COLORTERM`, identity/capability replies
and accepted mode negotiation consistent with it. Do not claim tmux identity or
enable unsupported protocols because upstream Swiftty recognizes them.

The inner engine, not the outer host, defines terminal semantics.

### PTY and process correctness

Allocate a PTY with deliberate cooked interactive termios and valid dimensions.
Use `posix_spawn` to enter a fresh setup executable, establish the new session
and controlling terminal with a checked `login_tty` or equivalent sequence, set
standard streams/signals/directory, and exec the shell in place. The launcher
does not remain as an extra process, and the session is created once.

The launcher may be Swift or a small reviewed native shim. Never run ordinary
Swift code in a forked pre-exec child of the service; a C wrapper around only
`fork` does not solve inherited-runtime state. Controlling-terminal and
job-control validation is a required gate.

Preserve argv boundaries, snapshot the environment per workspace creation and
use an explicit initial directory. Finder-launched apps lack a terminal shell's
environment, so apply a deliberate user-shell/login policy. Never mutate pane
environments on attachment. Inheriting a live shell's latest directory is
deferred.

Ctrl-C/Ctrl-Z are terminal input; the PTY line discipline and foreground group
decide their effects. Track child status and PTY completion separately. Reap
nonblocking, drain remaining output through EOF, and handle descendants
retaining the slave. Explicit termination is bounded and reports truncation if
forced. A launcher error-pipe EOF alone does not prove a successful shell exec;
combine it with setup messages and child status.

### Execution and budgets

A small service actor owns workspace/lease state, and each pane has one ordered
engine/I/O owner. Coalesce readiness and redraw notifications and cap work
before admitting it to queues; an actor or `AsyncStream` alone is not
backpressure, and no task is created per byte, cell or read notification.
Main-actor code never blocks on PTY, IPC, engine work or GPU completion.

| Resource | Initial policy |
|---|---|
| Panes | 32 total; reject excess creation |
| History | 10,000 rows and 16 MiB per pane; 128 MiB logical history total |
| PTY input | 256 KiB per pane plus reserved bounded replies/cleanup |
| Read work | Start at 64 KiB per pane turn; measure fairness |
| Frame size | 16 MiB encoded maximum, plus cell/text/table limits |
| Pane dimensions | At most 512 columns by 256 rows |
| Pending frames | One in-flight delivery and one replacement per subscribed pane, for the controller and each observer; global 64 MiB budget |
| Paste | 1 MiB total, 32 KiB maximum chunks, admitted under writer credit |
| Ordinary control records | 256 KiB maximum |

History eviction removes oldest eligible rows and updates addressing
generations. These are logical budgets, not an RSS guarantee: global memory
admission and measurement include grids, grapheme pools, frame copies, parser
control strings and allocator overhead.

### Shared input and paste rules

Committed text, supported keys/modifiers, paste operations and native focus
events are sent as semantic input, which the service encodes using authoritative
pane modes. One ordered writer handles input and terminal replies.

A paste fixes pane and attachment identity at its start, and the service
controls its inner bracketed-paste envelope. On user cancellation or a limit
failure, stop accepting payload, finish a partly written chunk, discard
unstarted chunks and commit a reserved closing marker if needed. When the writer
lease ends, on disconnect or explicit takeover, also drop the unwritten suffix
of a chunk that has already started, so that tail cannot run as the next
writer's input; bytes the kernel has accepted stay, and the reserved closing
marker is committed if the envelope is still open. New input follows that
cleanup and never interleaves inside the old envelope. Replies are deferred with
bounded reserved capacity while necessary.

For unbracketed destinations, a user cancellation stops at a completed chunk
boundary. Report partial/aborted paste accurately; written text cannot be rolled
back. A blocked PTY may delay physical completion, so expose pending state and
keep order instead of blocking the UI or replaying input.

## 6. Initial frontend: swmux inside Swiftty

This is the complete extra presentation scope of the terminal phase, which has
two terminal layers: the service emulates each pane, and the Swiftty host
emulates the outer display `swmux` emits.

Use one fixed, tested outer profile from the shipped Swiftty build, implementing
only its verified cursor/erase/SGR, truecolor, alternate-screen and input
sequences, with no capability discovery, fallback palette, compatibility
override or outer terminfo lookup. The inner terminfo entry remains required.
[§14.4] proposes a second pinned profile for guest hosts; it adds no capability
discovery.

Decode outer bytes incrementally into text, standard special keys, modifiers,
prefix commands and bracketed paste. Keep a documented ESC inter-byte policy,
initially 30 ms, because a single host does not resolve ambiguity in
ESC-prefixed encodings. Prefix bytes inside paste stay literal. Advanced key and
application mouse protocols are disabled for this first profile.

Compose owned pane frames into one terminal-sized workspace with minimal
borders/status, copy/search overlays and the active cursor, and diff against the
last fully completed output update. Complete a bounded update once output
begins: dropping an encoded suffix could leave the host inside an escape
sequence or invalidate the diff baseline. Reconnect, resize or output failure
resets the baseline.

**Keyed row diffing.** The compositor gives each composed output row a source
key. For a row showing pane content the key is: pane ID, the row's identity
`(HistoryAddress, version)` ([§4][row-identity]), the source column range, the
destination column, the palette generation, and an overlay generation covering
any selection, search, copy-mode or cursor-cell decoration drawn on that row.
Chrome rows (borders, status) are keyed by a chrome generation that advances
whenever their text or style changes. A composed row that spans several panes
keys every segment. `DiffRenderer` skips comparing and encoding any row whose
key equals the baseline's key for that row, and compares cells otherwise. Keys
are only an optimization: a missing key, an unkeyed row, a palette change,
`invalidate()`, reconnect, resize or output failure all fall back to the full
cell comparison. The same applies to `swroam`, a one-pane composition over RST/1
frames ([roaming.md §7.4](roaming.md)). Keyed and unkeyed diffing must emit
identical bytes, including under mutation tests that change a row's content
without advancing its version.

Save outer termios before entering raw mode. Track enabled terminal modes,
restore them on ordinary detach, errors and handled termination, and restore
local state before waiting for service cleanup. Signal handlers only notify
normal execution code. Cleanup after an uncatchable kill is outside this
guarantee.

The command surface is `new`, `list`, `attach` and `detach`, with typed
in-session actions for tabs, splits, focus, zoom, copy/search and ending panes.
A target grammar, format language, arbitrary configuration evaluation and a
general automation API are deferred. Settings are a small validated model, with
no scripting language.

## 7. Later frontend: native Swiftty with Metal

This section specifies the native pane adapter, renderer flow and window chrome.
Application-level rules are in [§13].

### 7.1 What the application becomes

A native Swiftty workspace window attaches to the persistent service. AppKit
supplies tabs, split dividers, toolbar, menus, focus and window behavior; each
visible pane has one `MTKView` and one pane presenter/Metal renderer. Every app
terminal window is such a workspace window ([§13]), with its own connection and
lease; panes are not shared across windows.

The service still owns each pane's virtual terminal. The app draws received
terminal cells directly: no second pane emulator, no ANSI regenerated for a
local `TerminalSession`, no server-side composed bitmap or border grid. Font and
window preferences stay local; theme changes that affect reported terminal
default colors must update the authoritative engine.

### 7.2 Existing renderer versus required adapter

The direct `TerminalView` owns a local `TerminalSession`, and `RenderSnapshot`
construction is internal, so the service frontend needs three narrow additions:

1. **Owned-frame exporter**, inside the engine module: capture terminal cells
   and interaction metadata atomically, with bounded queue admission rather than
   synchronous snapshot APIs.
2. **Owned-frame importer**, inside Swiftty's rendering boundary: validate
   `PaneFrame` and build independent immutable `RenderSnapshot` storage.
   Decode/validate off the main actor, then publish the finished presentation
   atomically.
3. **Concrete pane presenter (`MuxPaneView`)**: retain local snapshots, schedule
   drawing, send semantic input, request geometry/history operations, and
   subscribe/unsubscribe to its pane through the shared connection. The
   workspace controller owns the single connection and lease, so closing or
   rebinding one presenter does not detach the workspace.

The presenter routes state-dependent operations to the service instead of a
direct session, and composes the same package-internal presentation helpers as
the public direct view; see [terminal.md](terminal.md) (shared native
presentation and interaction). Do not keep parallel IME, pointer, accessibility
or display orchestration behind a new wrapper, subclass `TerminalSession`, or
create a dummy local session/PTY. Service-side encoding is authoritative; typed
mux input is never encoded against a speculative local mode mirror.

The engine is a headless target; the service holds no native renderer resources.

### 7.3 Frame-to-Metal flow and lifetime

The service captures a consistent snapshot and exports a complete owned
`PaneFrame`. The app validates identities, limits and geometry, imports it into
app-owned snapshot storage with full damage, and stores it as the newest pending
frame with a monotonically increasing local presentation sequence. The Metal
renderer then attempts drawable submission; only an accepted submission advances
the presentation baseline.

- **Baseline.** Keep the latest decoded/pending frame separate from the frame
  admitted for drawing. Busy/no-drawable must not publish unseen content as the
  selection, IME-cursor or accessibility baseline: a snapshot is recorded as
  shown only after the renderer reports its submission result. Bind gestures to
  the presentation actually shown.
- **Overlays.** Local selection overlays are applied through the
  importer/presenter without changing imported terminal content. A live
  selection ([§4][live-selection]) re-maps its overlay only when a frame is
  admitted for drawing.
- **Nonblocking submission.** On the mux path `TerminalDisplay` checks GPU
  capacity before acquiring a drawable. Refusal keeps the newest pending frame
  and coalesces retries until capacity returns; never queue unlimited command
  buffers or block AppKit behind a slow GPU. Pending command-output selection
  and file-drop registration advance only with accepted submission; a frozen
  selection (without `liveSelection`) keeps its displayed content while output
  arrives.
- **Caches.** Reset caches on pane rebind, reattach and server-instance change.
  Keep the renderer's detection of skipped snapshot sequence numbers and force
  full damage on initial imports. Accessibility cache identity includes the
  retained source as well as sequence, because separate imports and different
  panes may reuse sequence values.
- **Lifetimes.** CPU snapshot lifetime and GPU resource lifetime differ. CPU
  cells/graphemes are copied into GPU resources while encoding; retain the
  snapshot through extraction and any local use (redraw, selection,
  accessibility). Retain GPU instance buffers/atlas resources until command
  completion; an IPC acknowledgement never authorizes reusing them. Sharing
  devices or atlases across panes may follow measurement, with explicit
  ownership.

### 7.4 Native geometry and display changes

AppKit lays out the split tree in points. For each pane, drawable content pixels
divided by the current cell metrics give integer rows/columns. A divider drag,
window resize, font change, backing-scale change or pane zoom may require a new
geometry batch even if the logical tree did not change.

Coalesce superseded pending batches. Apply frames only to their matching
pane/geometry binding. While awaiting valid geometry, clip/retain the last valid
presentation and reject stale coordinate-based actions. The service returns a
complete frame after accepting the resize.

Hidden tabs receive no display subscription. Closing a view releases only its
presenter, subscription and GPU resources, after their local lifetimes finish.

### 7.5 Keyboard, IME, selection and accessibility

Preserve AppKit's text-input path: menu shortcuts handle application actions,
and the text system handles ordinary characters, dead keys and IME. Marked
composition stays in the local preedit overlay. Send committed text once through
`insertText`, or one semantic special-key operation, never both the raw key
event and its text. Cancel composition on pane rebind/detach.

Pointer actions focus panes, select/copy text and browse history. Paste is an
explicit AppKit operation under the service-side paste envelope and bounds.
Ctrl-C is terminal input; native Copy is a separate app command writing to
`NSPasteboard`. OSC 52 clipboard writes stay disabled.

The kitty clipboard protocol (OSC 5522) is offered instead. With
`ServiceFeatures.kittyClipboard`, the service defers each read and committed
write to the controller as a `clipboardRead` or `clipboardWrite` event, sent
only to a client whose hello lists `ClientCapabilities.clipboardRequests`
(otherwise the service refuses at once); the controller answers with
`clipboardReadResult` or `clipboardWriteResult`. Reads the user handed over are
served without asking, and everything else prompts. Replies that would not fit
the pane's reply reserve answer EIO. A paste while the program enabled kitty
paste events (frame mode `kittyPasteEvents`) is sent as
`MuxInput.clipboardPaste(types:)`, and the service reports it with a one-time
password instead of typing.

Selection and copy follow [§4][live-selection], with its asynchronous
history/search policy. Visible accessibility text, selected text and IME cursor
positioning come from the retained interaction presentation, never from live
`TerminalSession` state, and a main-actor accessibility callback never blocks on
IPC. Per-attachment viewports are in [§4][shared-history].

Resolved hyperlinks, prompt navigation and application mouse reporting are
explicit contracts, advertised in `Welcome.features` (`ServiceFeatures`) so a
frontend uses them only with a service that offers them:

- `mouseReporting`: frames carry `mouseTracking`, `mouseButtonMotion`,
  `mouseAnyMotion` and `alternateScroll` view modes; `MuxInput.mouse` carries
  viewport-cell events that the service encodes with the pane's authoritative
  modes and drops while the program is not tracking.
- `historyJumps`: `ScrollRequest.oldest` and `.prompt(n)` (OSC 133 prompts;
  `notFound` when there is none).
- `terminalControl`: `clearScreen` and `resetTerminal` (RIS of the emulator; the
  process keeps running).
- `shellIntegration`: `link` (OSC 8 or, on request, a detected URL at a history
  address), `commandOutput` (scrolls the output into view and returns its rows
  and full text) and `MuxInput.moveCursor` (click-to-move arrows, written only
  while the shell edits a command line there; at most
  `MuxInput.maxCursorMoves`).
- `keypadKeys`: `MuxKey.keypad`, the numeric keypad keys, encoded by the service
  with the pane's keypad modes. Without it, frontends send keys that type
  through the input method and the main-keyboard key for the rest.
- `kittyClipboard`: the clipboard events and result commands above,
  `MuxInput.clipboardPaste` and the `kittyPasteEvents` frame mode.
- `kittyGraphics`: `PaneFrame.images` for clients whose hello lists
  `ClientCapabilities.images`, and `MuxCommand.imageChunk` ([graphics.md
  §14](graphics.md)).
- `dropTargets`: `PaneFrame.dropTarget` (the types a program registered with
  kitty drag-and-drop, OSC 72, and its answer for the current drag) and
  `MuxInput.drag` (move, drop with the dropped data, and leave). Native panes
  take drops only while their program is registered; dropped items that would
  not fit one control record or one reply are left out.

### 7.6 Workspace window

**The window is not a terminal-character compositor.** AppKit draws the chrome
(tab strip, pane headers, split handles, focus); Metal draws only the cell
grids; the service keeps the canonical tree of [§3]. The reference composition
is a `leftRight` split of a `topBottom` split (panes A and B) beside a tall pane
C.

The frontend guarantees:

- **Chrome is a view of service state.** The tab strip shows one item per
  service tab, and renaming calls `renameTab`. Pane headers sit outside the cell
  grid. Icons are chosen locally from a fixed table; a program never supplies an
  image.
- **Sanitized text.** Titles lose control, format (including bidi overrides),
  private-use and unassigned scalars, have whitespace folded and are limited to
  120 characters before they reach chrome or accessibility labels. Foreground
  program names are bare (ASCII letters, digits and `._+-`, at most 64 bytes)
  and are sent as `MuxEvent.program` only to clients whose hello lists
  `ClientCapabilities.paneProgram`.
- **Activity.** `MuxEvent.activity(pane)` is sent once when an unsubscribed pane
  in another tab of the attached workspace changes, and is re-armed when the
  pane is subscribed again. Starting a pane is not activity.
- **Splitters.** A drag updates the tree locally at once; `setSplitRatio`
  requests are coalesced to one in flight and the newest pending. Ratios are
  clamped so every pane keeps at least 10 columns by 2 rows plus its header.
  Dividers are accessible and keyboard-adjustable.
- **Focus and keys.** Clicking a pane focuses its stable ID and routes input to
  it; focus changes never end processes. App shortcuts never reach a shell:
  window commands are menu key equivalents, and the [workspace
  actions](../configuration.md#workspace-actions) are default key bindings that
  the pane performs before menu key equivalents. Pasted text, including shortcut
  characters, travels only through the paste envelope ([§5][paste]).
- **Hide, detach and terminate are distinct.** Hide (switching tabs) drops views
  and subscriptions; panes keep parsing and keep their last accepted size.
  Detach (closing the window or quitting) releases the lease. Terminate (end
  pane, close tab) ends only its targets, after confirmation while a process is
  running. Disposing a view never terminates anything.
- **Programs.** Full-screen programs keep their alternate screen, raw keys,
  cursor visibility, terminal queries, bracketed paste and resize notifications.
  A pane too small for its program keeps a valid PTY size and is clipped.

Required regression tests ([§13.11] adds the application-level ones): three
independent shells in the reference layout with distinct input routing and
process IDs; a hidden tab, and a full-screen program across quit and reopen,
that converge when shown again; rapid resize, zoom and display moves in which
stale frames never restore old dimensions; one pane flooding output while
another takes input, with bounded queue memory; pasted shortcut characters that
change no layout; IME composition, grapheme widths and selection over changing
output; renderer failure, missing drawables and a client crash that neither end
a PTY nor advance the presentation baseline early; destructive actions that end
only their target.

## 8. Lifetime and upgrades

| Event | Required behavior |
|---|---|
| Detach, window close, Quit, client crash or Force Quit | Release the attachment, cancelling remaining input ([§3]); panes, layout, history and valid dimensions are retained |
| Reopen/reattach | Discover the same service instance, obtain complete state/frames and continue existing shells |
| End Pane/Tab/Workspace | Explicitly terminate only the targeted processes under the bounded close policy |
| Shell exits naturally | Drain output and settle status; close the pane or retain its final screen under `remainOnExit` |
| Service crashes or is terminated | Mark its old sessions lost; restart creates a new empty instance |
| Logout/reboot/background item disabled | No process-retention guarantee; accurately reflect unavailable service state |
| Sleep/wake | Retain sessions if the OS retains their processes; no progress guarantee while asleep |

App Quit must not unregister the LaunchAgent or call local terminal teardown for
service-owned panes. `remainOnExit` screens keep their workspace present. Live
detached sessions have no inactivity expiry in this edition.

Updates are staged separately while workspaces exist; staging alone changes
neither admission nor the installed bundle. Installation then proceeds in order:

1. Quiesce new workspace creation and pane launches.
2. Reach an ordered empty-state barrier, after workspaces, retained exit
   screens, interactive attachments, pending launches and teardowns are gone. An
   explicit "End workspaces and update" action uses normal bounded termination
   to reach the same barrier.
3. At the barrier, reject new attachments/mutations while allowing status
   responses.
4. Await successful unregistration, replace the bundle, register the new service
   and verify its instance/version. Order by completion, never by sleeps; a
   changed agent executable or plist requires re-registration.

Cancellation before unregistration returns normal admission. The connection that
began quiescing owns the update barrier: other connections cannot acquire or
release it, and losing its owner restores admission unless terminal service
shutdown has begun.

Never replace a bundle beneath a live old service that will later spawn its
launcher from it. Incompatible clients must preserve the old service and explain
how to reopen a compatible version or deliberately end sessions. There is no
live PTY handoff, engine hot migration or command replay. One installed Swiftty
bundle/service identity per user is supported initially.

### Native packaging security

The native `Swiftty.app`, its SwiftMux helpers and `swifttyd` are built with
`swift build`; packaging and signing are handled by
[package-swiftmux.sh](../../Scripts/package-swiftmux.sh). The Xcode app targets'
`ENABLE_ENHANCED_SECURITY` setting and arm64e package configuration do not apply
to these SwiftPM products. Enhanced Security hardened-process entitlements at
`codesign` time remain deferred pending separate Developer ID validation;
existing hardened-runtime signing does not establish that coverage. [roaming.md
§2.5](roaming.md) holds the mobile, visionOS, tvOS and watchOS decisions.

## 9. Modules and delivery gates

Boundaries: the SwiftMux service; shared messages (IDs, frames, codec,
validation, client connection); the engine/render bridge; the optional `swmux`
frontend; the native app; and the PTY launcher. Reuse Swiftty's engine and Metal
implementation behind narrow Darwin and Dispatch adapters; add no new VT parser,
terminfo parser, SSH stack or transport framework. Preserve notices for reused
code, tables, resources and fixtures. The `swmux` presentation work may be
skipped in favor of an earlier native single-pane proof; the shared behavior and
gates of [§10] still apply.

## 10. Acceptance criteria

| ID | Gate | Required result |
|---|---|---|
| C1 | Compiler and package | Pinned Swift 6.4+ and macOS 27 build; signed helper activation and dependency graph verified |
| C2 | PTY/job control | `tty`, `/dev/tty`, foreground groups, Ctrl-C/Ctrl-Z, `bg`/`fg` work |
| C3 | Lifetime | Detach, client death, window close, Quit, crash and Force Quit preserve service instance, shell PID, variables and background jobs; explicit termination ends only its target |
| C4 | Completion | Final output survives natural exit; inherited slave, forced close and late spawn are handled |
| C5 | Terminal behavior | Incremental VT/UTF-8, wide cells, alternate screen, colors and detached query replies pass |
| C6 | Geometry and identity | Pane sizes agree after split/zoom/resize/reattach; stale geometry, old leases and replaced server instances are rejected |
| C7 | Input and paste | Exactly ordered input; bounded paste and disconnect cleanup; no automatic replay |
| C8 | Bounds and fairness | Noisy panes and a slow client stay within budgets without starving input/control |
| C9 | Owned frames/history | Malformed frames fail safely; metadata-only changes produce frames; stale history never copies different text |
| C10 | Registration and upgrades | Denied/disabled service is respected; pending updates preserve sessions; an incompatible app preserves the old server |
| C11 | Binary codec and deltas | `SMXB/1` and JSON decode to equal values; corrupt or oversized payloads fail within the budget; every applied delta equals the service's full frame; base or checksum mismatch recovers through one full frame |
| C12 | Live selection | Output renders during a drag; an edit, generation change or eviction clears the selection; copy returns exactly the service's text or an error, and never blocks the main actor |

Frontend gates: the TTY client passes the fixed-profile decoder/encoder
fixtures, restores tty/modes on detach and errors, and emits identical bytes
with keyed and unkeyed diffing. The native client keeps export/import parity,
same-shell reattachment after close, Quit, crash and Force Quit, single delivery
of IME and key input, correct targeting under divider, font and scale changes,
no reuse of in-flight GPU buffers or pending content as the interaction
baseline, and accessibility without synchronous remote calls.

Measure parser throughput, input-to-display latency, CPU, GPU work and memory at
the configured limits. Targets: 512×256 full-frame encode+decode p95 under 4 ms
with `SMXB/1`; a 200×50 typing-echo delta under 2 KiB.

## 11. Acceptance and measurement record

Recorded from 2026-10-10 to 2026-11-21 on one Apple silicon MacBook Pro (18
cores, 128 GiB), macOS 27.0.1 to 27.2, Swift 6.4 to 6.4.2; only these
combinations have been built and tested. Open items are in
[todo.md](../../todo.md).

| ID | Result |
|---|---|
| C1 | Passed for ad-hoc and Developer ID signed builds; notarization has not run |
| C2 | Passed |
| C3 | Passed on both packages after Force Quit, Quit and a crash |
| C4 | Passed; forced close is SIGHUP, then SIGKILL after 2 s |
| C5, C6, C7 | Passed |
| C8 | Passed, including the 32-pane load |
| C9, C10 | Passed |
| C11 | Passed; every record prefix and 2,000 random byte flips fail or yield a valid frame |
| C12 | Passed; copy spanned 300 unfetched history lines |
| Frontend gates | Passed with real Metal and shells, without a display link |

Measured with `swiftmux-bench` (release; real XPC and PTY shells): parser
throughput 230 MiB/s detached and 271 MiB/s attached; input to received frame
p95 1.55 ms; 32 visible noisy panes at 422% CPU and 624 MiB; idle footprint 39
MiB. A 512×256 frame is 953 KiB in `SMXB/1` against 1,300 KiB in JSON, with
encode+decode p95 about 1.2 ms (target 4 ms). A 200×50 typing delta is 1,911
bytes (target 2 KiB).

Shaped real QUIC (2026-11-21, 101–102 ms one-way delay; [roaming.md §7.5 and
§9](roaming.md)): A20 and A22 copy passed; a key typed during a 2 MiB copy
echoed in 0.85 s; recovery p95 was 2.29 and 2.83 s against a 3 s target. Open: a
Secure Enclave prompt longer than the connect timeout fails with
`connectTimeout`.

## 12. Primary sources and evidence boundary

Statements about Swiftty's direct renderer, session and view describe revision
`32a57d8945db68a397a58ae3cbe75e63372ea242`. Apple documentation establishes
intended API models; actual macOS 27 runtime behavior is an acceptance gate
([§10]).

## 13. Native workspace

This section specifies the app's workspace window at the application level; [§7]
holds the pane adapter, frame flow and chrome guarantees. Remote attachment,
leases, the attention inbox and deep links are in [attention.md](attention.md).
The `swmux` terminal client remains a secondary frontend.

**One window type.** Every terminal window the app opens is a workspace window,
and a plain shell is the smallest workspace: one tab, one pane, one login shell.
Adding a tab or splitting grows the same workspace and never restarts, transfers
or recreates the original process. There is no app-owned terminal window:
`TerminalView` and `TerminalSession` remain reusable library APIs, but a shell
in a workspace is never an app-owned `TerminalView` session, and there is no
second authoritative emulator.

### 13.1 Commands

*Workspace* names the persistent thing a person creates, opens, renames and
ends; *window* names only its on-screen view. The workspace chooser and
lifecycle commands are never hidden.

- New Workspace creates one workspace with one shell in its own window. New Tab
  and Split Right/Down add a shell to the focused workspace.
- Open Workspace… reveals a workspace this app shows or attaches it in another
  window; it never creates a shell.
- Renames change metadata only. Close Window detaches and leaves processes
  running.
- End Pane, End Tab and End Workspace terminate exactly that scope, confirming
  while processes run.

Layout commands are [workspace actions](../configuration.md#workspace-actions):
the menu, header buttons, toolbar and key bindings all perform a
`WorkspaceAction` through one route. A tab or split sends no launch; the service
resolves it. Commands go to the key window's controller and are validated
against that window's actual attachment (connected, controller, target present).
Text fields and IME composition keep their own editing commands.

### 13.2 Startup and discovery

- First launch creates a one-shell workspace.
- Later launches reopen the last workspace when it is free, or the only free
  workspace when the last is unknown or gone; otherwise they offer the existing
  workspaces before creating another. The remembered value is an identity, never
  a copy of the split tree.
- Opening a workspace this app shows reveals its window. One held by another
  client needs an explicit takeover; declining or failing leaves the current
  windows usable.
- When the service is unavailable (helper missing, awaiting approval,
  unreachable or a different running version), the app says so and offers a
  retry. It never starts a non-persistent local shell instead.

### 13.3 App coordination

The app-level registry guarantees:

- create, open and reveal are distinct operations, and a repeat while one is
  pending joins it;
- windows are keyed by service instance and workspace identity, never by name,
  so a window that lost its lease or connection matches nothing;
- each window has its own connection and holds its workspace's lease; reopening
  a shown workspace reveals it rather than adding a writer;
- configuration reload, staged-update detachment and Quit apply to every window;
  closing one window never detaches another; attention links never detach an
  unrelated window.

The service stays authoritative for workspace and process state; no client-side
workspace tree mirrors it.

### 13.4 Launch settings

A new workspace's launch follows the direct-session configuration rules:

- `command` keeps Ghostty's `shell:` expansion and `direct:` arguments; unset
  runs the login shell;
- `working-directory` is an explicit path, `home`, or `inherit`, which resolves
  in the frontend because the agent runs elsewhere;
- the frontend's environment is snapshotted; the service still sets the terminal
  variables it requires over it.

New tabs reuse the workspace's launch; splits start a login shell in the split
pane's directory. `scrollback-limit`, `scrollback-limit-bytes`,
`scrollback-limit-lines` and `scrollback-compression` are not carried: the
service applies its own history limit and idle-compression setting to every
pane.

### 13.5 Layout model

Each tab holds the split tree of [§3], never absolute pixel coordinates. `ratio`
is the share given to the first (left or top) child, in (0, 1). A tab or pane
title is a user label or a bounded, sanitized program title.

### 13.6 Ownership

[§2] gives the owners. Destroying a view never ends the lease or a PTY. On
reconnect the app requests the workspace tree and a complete frame for every
visible pane.

### 13.7 Pane presenter and frame bridge

The pane presenter follows [§7.2] and [§7.3]. It keeps the displayed frame, one
frame in preparation and the newest pending replacement, never a backlog, and
its interaction baseline also serves hit testing.

### 13.8 Interaction

Chrome, focus and keys follow [§7.6]; selection, search and accessibility follow
[§7.5]. Find runs the service's bounded history search and is never forwarded as
terminal input. The attention inbox is specified in [attention.md
§3.5](attention.md).

**Terminal parity.** A workspace pane offers what a direct terminal window did:
mouse reporting to programs (Shift still selects), `copy-on-select`,
`cursor-click-to-move`, `mouse-hide-while-typing`, `custom-shader`, ⌘-click
links (OSC 8, or detected URLs with `link-url`), prompt jumps, scroll to top,
Select Command Output, Clear Screen, Reset Terminal, user key bindings, search,
font zoom, theme and padding. A frontend disables the menu items of a feature
the service does not advertise ([§7.5]) rather than leaving them inert.

### 13.9 Resize and full-screen programs

The app computes each visible pane's columns and rows from the real font
metrics, backing scale and content rectangle, excluding header, padding and
divider, and submits one batch per [§3] and [§7.4]. The service accepts a valid
batch atomically; stale frames and batches are ignored. Full-screen programs and
small or hidden panes follow [§7.6].

### 13.10 Lifetime

A window, tab, pane view or app process never owns the last reference to a shell
([§7.6], [§8]). A shell that exits follows the service's exit and remain-on-exit
rules; no empty workspace snapshot is invented. Another client taking control
stops this window's input and shows it detached. After an agent restart,
workspaces are listed and identities resolved again; old leases, process IDs and
queued input are never reused. "Persistent" means shells outlive windows and the
app while the service runs: a service crash, logout or reboot is not restored
transparently, and no submitted command is ever replayed to recreate a process.

### 13.11 Required coverage

The tests of [§7.6], and:

- New Workspace makes exactly one workspace, tab and shell; New Tab and Split
  keep the original shell.
- Two windows are controlled independently; Open Workspace never duplicates a
  writer or PTY.
- Closing a window during create, open or takeover retires the pending
  operation; a timeout after a possible create does not create again.
- Custom commands and directory policies match the direct-window rules; the
  parity features of [§13.8] work, including text-field focus and IME.
- Helper approval, absence, unavailability and a different version are
  recoverable, with no direct-shell fallback.
- Configuration reload and Quit reach every window; stale service instances and
  frames are rejected.

## 14. Guest hosts

Status: implemented 2026-12-09. This section amends [§3] (observers and
takeover) and [§6] (a second outer profile). Its RST/1 side is [roaming.md
§7.7](roaming.md), with service rules in [attention.md
§1.4–§1.6](attention.md). In-process (roaming) clients may now observe.

A guest host is another application's terminal that runs `swmux` as its
process; VS Code's integrated terminal and Zed's terminal panel come first. The
shell is then an ordinary SwiftMux pane: it survives the editor quitting, and
the Swiftty app, `swmux` and roaming clients show it through Open Workspace… and
the workspace chooser. The host keeps what it already does well (tabs, splits,
scrollback, find, selection and link detection), so `swmux` shows one pane and
adds no chrome. [§14.1]–[§14.6] need no code in the host; [§14.7] is an optional
VS Code extension.

### 14.1 Hosts and identity

| Host | `TERM_PROGRAM` | Outer profile and view | Marks ([§14.5]) |
|---|---|---|---|
| Swiftty | `swiftty` | `swiftty-xterm-256color/1`, multiplexer view ([§6]) | — |
| VS Code | `vscode` | `swiftty-guest-xterm/1`, guest view ([§14.4]) | OSC 633 only |
| Zed | `zed` | `swiftty-guest-xterm/1`, guest view | OSC 133, OSC 7 |

- `swmux` chooses the view from `TERM_PROGRAM` before the environment snapshot
  drops it. An unlisted host still needs `--allow-host` and gets the guest
  view, unqualified.
- Hosts never speak SMX. The host launches the signed `swmux` in the app bundle,
  and the gateway authenticates that executable as it does any client ([§4]);
  the host's own identity grants nothing.
- The nesting guard stays: inside a pane (`SWMUX` set), `open` and `attach`
  refuse.
- Qualified host versions are pinned together with the build ([§1]).

Setup is a host setting that runs `swmux open` ([§14.2]):

```jsonc
// VS Code settings.json
"terminal.integrated.profiles.osx": {
  "Swiftty": {
    "path": "/Applications/Swiftty.app/Contents/MacOS/swmux",
    "args": ["open"]
  }
},
"terminal.integrated.defaultProfile.osx": "Swiftty"

// Zed settings.json
"terminal": {
  "shell": {
    "with_arguments": {
      "program": "/Applications/Swiftty.app/Contents/MacOS/swmux",
      "args": ["open"]
    }
  }
}
```

### 14.2 Origin and `swmux open`

**Origin.** `NewWorkspaceRequest.origin` and `WorkspaceSummary.origin` carry an
optional `WorkspaceOrigin`: the host (a bare `ProgramName`, at most 64 bytes),
the project directory (an absolute, symlink-resolved path of at most 1,024
bytes) and an optional client key of at most 256 bytes, none with control
characters. The worker keeps the origin with the workspace and carries it
through planned replacement. An origin is a selection label, not authority: any
same-user client may still attach any workspace. Summaries also carry
`observerCount`.

**`swmux open [--key KEY] [-c DIR] [-s NAME] [-- COMMAND...]`** builds the
origin from `TERM_PROGRAM`, `-c` (default: the current directory) and `--key`,
lists the gateway's workspaces, and tries to attach, as controller and oldest
first, each available one with an equal origin, no controller and at least one
live pane. The worker's lease decides races: a workspace another `open`
attached first refuses this one, which tries the next, and only an `open` that
finds none left creates a workspace with the origin. So N restored terminals
take N detached workspaces, and only an (N+1)th creates one. A creation the
gateway refuses for capacity (`resourceLimit`, refused before anything is
created) is retried with jitter for up to 60 s. Workspaces from an older
service carry no origin and are never chosen.

### 14.3 Ending

- Closing the terminal or the editor window, quitting the editor and the editor
  crashing all hang up `swmux`; each is a detach ([§8]). `exit` in the shell
  ends the pane, and the workspace with its last pane, as everywhere else.
- A host does not tell `swmux` which of these happened, so a closed terminal
  stays detached and the next `open` from the same origin resumes it. This is
  tmux's model: closing detaches and `exit` ends. [§14.7] ends a VS Code
  terminal the user closed deliberately.
- `multiplexer.guest_detached_ttl_hours` (default unset, 1–8,760) makes `open`
  create workspaces with `NewWorkspaceRequest.detachedTimeout`: the worker ends
  one that has had no controller or observer for that long, through the
  ordinary End path. A later attachment restarts the wait; workspaces created
  before the setting changed keep their own. Unset, no shell is ever ended
  automatically.

### 14.4 Guest view

**Profile.** `swiftty-guest-xterm/1` is the subset of [§6]'s sequences that the
pinned xterm.js (VS Code) and `alacritty_terminal` (Zed) implement identically,
plus CSI 3 J; bracketed paste (2004); focus events (1004); mouse modes 1000,
1002 and 1003 with SGR encoding (1006); OSC 2 titles; BEL; and the marks of
[§14.5]. Synchronized output (2026) is used only where the pinned host
qualifies it. VS Code's xterm.js supports it, but back-to-back synchronized
updates paint only on its 1 s safety flush (xterm.js issue 6071), so the guest
does not use it in VS Code until a pinned build has the fix. There is still no
capability discovery. The kitty keyboard protocol stays off, and the guest does
not request images ([graphics.md §14](graphics.md)).

**One pane.** The guest shows the workspace's active pane at the full outer
size, with no borders, status row or prefix. A split or tab made elsewhere
changes only which pane is shown, as RST/1 does without `layoutControl`
([roaming.md §7.6](roaming.md)). As controller, the guest's geometry batch
sizes only the shown pane; other panes keep their last valid dimensions
([§3]). Rows are painted with [§6]'s keyed row diff.

**Native scrollback.** The guest always follows the tail; browsing history
belongs to the host. A row can change after it was painted and before it
scrolls off, because frames coalesce, so the rows leaving the screen are never
taken from what was painted. When a frame on the normal screen advances the
absolute top row by k within one history generation, the guest fetches rows
`oldTop ..< newTop` with `historyRows`, writes them from the host screen's top
row over the stale ones, and line-feeds them into the host's scrollback from
the bottom row. Fewer than a screen of rows leaves the rest of the painted
screen, moved up, as the diff baseline; more leaves the screen blank. Drawing
waits for the fetch and then repeats it for frames that moved further, so the
host's scrollback holds every row once and in order.

- At most `multiplexer.guest_scrollback_rows` rows (default 1,000, VS Code's
  default scrollback, 0–100,000) are written per catch-up; skipped rows are
  replaced by one dim line giving their count.
- Against a worker without `historyRows`, the guest line-feeds the painted
  rows instead and counts the rows it never saw.
- Each changed row is rewritten whole and erased to its end; the guest never
  writes ED 2 outside reattachment, because some hosts push it into their
  scrollback.
- The guest draws on the outer normal screen and enters the outer alternate
  screen only while the pane's frame is on its alternate screen. The alternate
  screen never adds scrollback; leaving it repaints the normal screen. Hosts
  read the outer screen as the program's: VS Code's agent terminal tools return
  no output once the outer alternate screen is active.
- A history generation change in a frame that also changes geometry is a
  reflow: the host has reflowed its own copy, so the guest rebaselines without
  writing. Any other generation change (clear scrollback, reset, an eviction
  that renumbers rows) writes CSI 3 J and prefills again.

**`historyRows`.** A new bounded request (`ServiceFeatures.historyRows`): pane,
history generation, first absolute row and a count of at most 256, answered
with owned rows in the frame row encoding (cells, styles, graphemes, wraps and
marks) under the frame budget ([budgets]). It moves no viewport. A stale
generation fails with `historyUnavailable` ([shared-history]).

**Attach.** When `open` attached an existing workspace, and on `attach`, the
guest writes CUP, ED 2 and CSI 3 J, then up to `guest_scrollback_rows` of the
newest history rows, then the screen. This replaces any buffer the host
restored from its own saved session, so the service's history is the only copy
and no row appears twice. A newly created workspace needs no prefill.

**Input.** Outer bytes are decoded as in [§6], with its ESC policy and no
prefix. An outer bracketed paste becomes one paste ([paste]), and the decoder
accepts one even when the guest has not enabled mode 2004: VS Code on macOS
brackets all input its agent tools send. Focus events are
forwarded while the pane's `focusEvents` mode is set. While the frame's
`mouseTracking` modes are set, the guest enables the matching outer modes with
SGR encoding and forwards reports as `MuxInput.mouse` at the same cell
coordinates, since one pane needs no translation; it disables them when the
program does. Selection with the host's modifier stays the host's.

**Title and links.** The pane title goes to the host as OSC 2. OSC 8 hyperlinks
are resolved by request (`link`, [§4]) rather than carried in frames, so the
guest does not re-emit them; the host's own URL detection applies.

### 14.5 Shell-integration marks

Hosts drive command decorations, sticky scroll, command navigation and agent
terminal tools from shell-integration marks. The pane's engine consumes them
([§5]), so the guest re-emits them from owned state.

- **Engine.** OSC 633 A, B, C, D[;status] and P;Cwd= are parsed as OSC 133
  A/B/C/D and OSC 7. The command line of OSC 633 E (sanitized, at most 4 KiB)
  is kept on the command it belongs to; other 633 properties are ignored. The
  input-start mark (B) records its column.
- **Engine records.** Each command is one record of absolute rows in its
  history generation: prompt (A), input start row and column (B), output (C),
  the command line, and D with its exit status. The 128 newest are kept.
- **Transport** (`ServiceFeatures.semanticMarks` with
  `ClientCapabilities.semanticMarks`). Marks travel beside frames, not in them,
  so `SMXB/1` is unchanged: a `semantics(PaneSemantics)` event carries the
  pane's current-generation records as `CommandMarks`, its working directory
  and `richCommands`. The pane sends it whenever any of them change, and the
  service sends the latest to each attachment that subscribes to the pane.
- **Emission.** The guest writes a command's marks in A, B, E, C, D order,
  each once, with the outer cursor at the row's start (A, C) or at the input
  column (B): during each paint, before the row's text (hosts take the command
  line from where the cursor last was at C, and `execution.read()` returns
  only bytes after C), and on each history row as catch-up writes it. The pane
  sends marks before the frames that show them, so a mark waits until the
  painted frame's cursor has reached its row, and D until it has passed the
  output. A C written over rows already painted repaints them after it. A command whose next mark lies on a row already in the
  host's scrollback unmarked is skipped whole, so no command arrives out of
  order. D;status is written before the next command's A, or at the cursor
  once the newest command finished. CSI 3 J and a pane switch reset what was
  written. Pane output never reaches the host as bytes, so a program in the
  pane cannot inject marks of its own.
- **Families.** Zed gets OSC 133 A/B/C/D and OSC 7. VS Code gets only the OSC
  633 family, because VS Code discards the command line of any command whose
  input start arrived as OSC 133 B, even when a 633 E follows:
  - 633 A, B, E;commandline, C and D;status, with E immediately before C. The
    command line escapes `\` as `\\`, and `;` and bytes up to 0x20 as `\xNN`.
  - 633 P;Cwd= for the directory, in place of OSC 7.
  - 633 P;HasRichCommandDetection=True, written once the pane's `richCommands`
    becomes set, ahead of later marks. The engine sets it once the pane's shell
    has reported a command line (633 E), which makes the A, B, E, C, D order
    dependable. Rich detection lets VS Code's agent tools run a command
    and read its exit status and output between the C and D rows; without it
    they fall back to basic detection and idle polling.
- **No nonce.** VS Code gives each terminal process a secret in `VSCODE_NONCE`
  and treats 633 E and P;Cwd as trusted only when signed with it. The guest
  signs nothing: command lines and directories come from pane output that any
  program can print, and signing them would let a spoofed command skip VS
  Code's confirmation before rerunning it. Unsigned marks cost only that
  confirmation, the extension API's `isTrusted` and the `${shellCommand}`
  title. Signing nothing also keeps VS Code's agent tools using the reported
  directory, which they ignore once a signed one has been seen. `swmux` removes
  `VSCODE_NONCE` from the environment snapshot, so the secret never reaches a
  pane, which outlives the terminal it belonged to.
- **Shells.** A shell is Rich in VS Code when it reports its command line with
  633 E, as VS Code's own integration script does inside the pane; `swsh`
  writes 633 E (escaped, at most 4 KiB) before its 133 C. Without E, the guest
  sends the command line the engine read back at C.
- A worker without `semanticMarks` sends none and the guest emits none, as
  other emulator-side features degrade ([§13.8]).

The same marks could later serve the native app and RST/1; that is outside this
section.

**Agent terminals.** VS Code's agent tools start their own hidden terminals
from the default profile, so they would run `swmux open` too. When the
environment has `COPILOT_AGENT`, or an `AI_AGENT` that starts with
`github_copilot`, `open` always creates a
workspace, never resumes one, gives it the origin key `agent` so no other
`open` chooses it, and sets `NewWorkspaceRequest.endWhenDetached`, so the
worker ends it once nothing is attached to it. An agent's commands therefore
never type into a person's resumed shell, and agent terminals do not
accumulate.

### 14.6 Shared viewing and input-driven control

This replaces "roaming observers are not authorized" in [§3] and, for local
guests, the confirmation before takeover.

- **Role.** A guest attaches as controller when the lease is free, and as an
  observer otherwise. An observing guest appends " (viewing)" to the outer
  title.
- **Takeover on input.** The first key, paste or mouse report of an observing
  guest sends `takeover(selector, expectedLease:)` with the lease generation
  from its latest summary. That input is held, at most 64 KiB for at most 1 s,
  and sent only after the takeover reply. On failure it is discarded, and the
  guest rings BEL and stays an observer. Held input is never replayed after
  connection loss ([§4]). The keystroke is the user's explicit intent, so a
  local guest does not ask for confirmation.
- **Displacement.** A guest whose lease is taken (`detached`) reattaches as an
  observer instead of exiting. The native window keeps the behavior of
  [§13.10].
- **Geometry.** The pane takes the controller's size. An observing guest crops
  or pads ([shared-history]) and keeps writing scrollback; the host wraps wider
  rows. After taking control, the guest's first message is its geometry batch,
  so full-screen programs redraw at its size.
- **Roaming.** RST/1 has an observer attach under the same four-observer cap,
  authorized by an ordinary SSH resume. A roaming observer receives frames,
  `Layout` and `LeaseState` and never sends input. A roaming screen takes over
  on input after one confirmation per screen, and a displaced roaming
  controller becomes an observer instead of failing `writerBusy`
  ([roaming.md §7.7](roaming.md)).

### 14.7 Optional VS Code extension

`Integrations/vscode`, plain JavaScript with no build step; `npm test` runs
its helper and activation tests. VS Code can report why a terminal closed and
can host views; Zed's extension API has no terminal surface, so Zed stops at
[§14.6].

- The extension never speaks SMX. It runs the signed `swmux` as each terminal's
  process through a terminal profile provider, and runs `swmux list --json`
  and `swmux inbox --json` for listings.
- Each terminal gets a key, kept in the editor's workspace state and passed as
  `open --key`, so restored terminals resume exactly their own workspaces
  rather than the oldest free one.
- `open -s vscode-<key prefix>` names each workspace, so a terminal the user
  closed (exit reason `User`) runs `swmux end -t NAME` (`swiftty.endOnClose`);
  one closed by shutdown is left detached. On startup, remembered keys no
  revived terminal shows reopen (`swiftty.restoreTerminals`).
- A view lists every workspace with its origin, including ones started in the
  Swiftty app or on another device, and opens any of them as a terminal
  (`swmux attach -t ID`).
- Attention items, polled every 30 s from `swmux inbox --json`, appear as
  notifications whose Open attaches the item's workspace in a terminal.

### 14.8 Required coverage

Implemented in `GuestHostTests` and `GuestClientTests` (the guest against an
outer PTY that the Swiftty engine parses as the host, standing in for xterm.js
and `alacritty_terminal`): origins, `historyRows`, agent and timed endings,
SGR mouse and focus decoding, the renderer, slow and coalesced output into the
host scrollback, reattach prefill, the alternate screen, and both mark families
reaching the host once per command with their command lines and exit statuses.
Roaming observers are covered by `RoamingObserverTests` and
`ObserverWireTests`, and command records by `ShellCommandRecordTests`.

Verified 2026-12-09 beyond the unit suites:

- **Host engines.** `GuestClientTests` transcripts replayed into
  `@xterm/headless` 6.1.0-beta.337 and `alacritty_terminal` 0.26.0
  (`Integrations/hosts`) match the Swiftty host line for line; VS Code
  receives only OSC 633 marks and Zed only OSC 133. The replay found the
  pending-wrap EL difference that [§14.4]'s renderer now avoids.
- **Signed `swmux`.** Against a Developer ID–signed private gateway
  (`Scripts/durable-fixture.py`), `open` as VS Code starts a shell without
  `VSCODE_NONCE`, lists its origin, survives the client's hangup, resumes
  the same shell with prefill, and gives VS Code's agent terminals a fresh
  workspace that ends on detach.
- **Zed.** In Zed itself, with a project `.zed/settings.json` running the
  signed `swmux open`: the guest view drew styled and wide output in Zed's
  theme, the workspace listed origin `zed`, and after the terminal closed a
  new one resumed the same shell and its output.
- **iOS simulator.** `RoamingRuntimeTests` (the client in the simulator
  runtime against a signed roaming host) and the XCUITest
  `testHeldWorkspaceOpensAsObserverAndTakesControl` (the app against a real
  OpenSSH server and signed host, with a terminal on the Mac holding the
  workspace: `RST_UI_HOLD_LEASE=1 Scripts/test-app-ui.sh`) pass.

- **VS Code.** `npm run e2e` (`Integrations/vscode/test/e2e`) in VS Code
  1.149.1 with the signed `swmux` and `swsh`: the terminal gets shell
  integration, `executeCommand` returns the command line, output and exit
  status through VS Code's API, the workspace lists origin `vscode`, and a
  closed terminal's shell resumes by key with its earlier commands decorated.
  The run found that marks must precede their rows' text and wait for frames,
  and an exclusivity crash in the repaint; both are fixed.

`SWIFTTY_GUEST_TRACE=FILE` records every byte a guest writes, for such
diagnosis.

- **Open races.** `GuestOpenTests` (the selection `swmux open` uses, with a
  worker-style lease and gateway-style creation capacity) runs N+1
  concurrent opens over N free workspaces, N = 1, 4, 8 and 32, twenty times
  each. `Scripts/guest-open-race.py` against a signed gateway does the same
  for real (N = 4, 8, 12, 16): each free workspace is resumed once and one is
  created. The run found that the gateway admits four creations at a
  time and refuses the rest before creating anything; `open` now retries
  those for up to 60 s.
- **Physical device.** The observer XCUITest passes on an iPad Pro (5th
  generation) over Wi-Fi (`RST_PUBLIC_HOST`), with a terminal on the Mac
  holding the workspace.

- **Host fidelity.** Guest output fed to the pinned `@xterm/headless` and
  `alacritty_terminal` yields a screen and scrollback equal to the service's
  screen and history rows: wide cells, wraps, SGR, alternate screen entry and
  exit, catch-up with k ≤ rows and k > rows, the scrollback cap, reflow and
  clear.
- **Open.** N concurrent opens over N free workspaces of one origin attach N
  distinct workspaces and create none; the next creates exactly one; exited,
  ending and other-origin workspaces are never chosen; an older gateway fails
  with no client-side fallback.
- **Reattach.** After the host quits and reopens, each terminal shows the same
  shell PID, the host's restored buffer is cleared before prefill, and no
  history row appears twice.
- **Marks.** Each command yields its marks exactly once, in order, at the right
  rows and columns, across deltas, repaints and prefill: OSC 133 A, B, C and D
  in Zed; OSC 633 A, B, E, C and D in VS Code, with no OSC 133. The pinned VS
  Code reports Rich detection for a `richCommands` pane, and its agent
  terminal tool reads a command's exit status and output. No mark carries a
  nonce, no pane environment contains `VSCODE_NONCE`, and an older worker
  emits no marks.
- **Agent terminals.** With `COPILOT_AGENT` set, or `AI_AGENT` naming VS
  Code's agent (other tools export `AI_AGENT` to everything they run), `open`
  creates a
  fresh workspace even when free ones of the same origin exist, and that
  workspace ends when its `swmux` disconnects.
- **Control.** Observer input never reaches the PTY before a granted takeover;
  a stale lease generation writes nothing; a displaced guest becomes an
  observer; a roaming observer cannot write; alternating typists exchange the
  lease without interleaving inside a paste ([paste]).
- **Lifetime.** Closing a tab or window, quitting and a host crash detach;
  `exit` ends; the TTL ends only idle workspaces with an origin, through the End
  path.

### 14.9 Open questions

Settled 2026-12-09 from VS Code and xterm.js sources: the nonce question
([§14.5]) and synchronized output ([§14.4]). Still open:

- Which pinned xterm.js build first fixes back-to-back synchronized updates
  (issue 6071), so the guest can use mode 2026 in VS Code.
- A default for `guest_detached_ttl_hours`.
- Whether a displaced native window should also become an observer, as guests
  do.

[§1]: #1-product-decision-and-delivery-sequence
[§2]: #2-shared-architecture-and-ownership
[§3]: #3-shared-state-geometry-and-attachment
[§4]: #4-owned-frames-and-local-messages
[§5]: #5-terminal-engine-processes-and-bounded-execution
[§6]: #6-initial-frontend-swmux-inside-swiftty
[§7]: #7-later-frontend-native-swiftty-with-metal
[§7.2]: #72-existing-renderer-versus-required-adapter
[§7.3]: #73-frame-to-metal-flow-and-lifetime
[§7.4]: #74-native-geometry-and-display-changes
[§7.5]: #75-keyboard-ime-selection-and-accessibility
[§7.6]: #76-workspace-window
[§8]: #8-lifetime-and-upgrades
[§10]: #10-acceptance-criteria
[§11]: #11-acceptance-and-measurement-record
[§13]: #13-native-workspace
[§13.8]: #138-interaction
[§13.10]: #1310-lifetime
[§13.11]: #1311-required-coverage
[§14]: #14-guest-hosts
[§14.1]: #141-hosts-and-identity
[§14.2]: #142-origin-and-swmux-open
[§14.4]: #144-guest-view
[§14.5]: #145-shell-integration-marks
[§14.6]: #146-shared-viewing-and-input-driven-control
[§14.7]: #147-optional-vs-code-extension
[row-identity]: #row-identity-and-versions
[live-selection]: #live-selection-across-pages
[shared-history]: #shared-history-and-selection
[budgets]: #execution-and-budgets
[paste]: #shared-input-and-paste-rules
