# Swiftty terminal core

Swiftty is a small Swift 6.4 terminal core with libghostty behavioral parity
for Apple frontends. This document specifies its scope, ownership rules,
storage, rendering, protocol coverage, configuration and acceptance gates.

Status: normative; scrollback compression is enabled on macOS, iOS and iPadOS.
Latest validation record 2026-11-01.

## 1. Scope

Prioritize native Swift APIs, Apple Silicon performance, borrowed storage and
direct Darwin/CoreText/Metal integration. Measure improvements; a small C
helper is acceptable when justified.

| Platform | Core | Local PTY | Frontend |
| --- | --- | --- | --- |
| macOS | required | required | AppKit, required |
| iOS/iPadOS | required | unavailable | UIKit, required |
| visionOS | must build | unavailable | UIKit reuse optional |

In scope: session lifecycle, parsing, terminal state and history, input
encoding, resize, Unicode and graphemes, snapshots, fonts, rendering and
frontend features. The embedder owns external transports, connections,
authentication and window/tab/split management; the app's own SwiftMux
workspace window is specified in [swiftmux.md §13](swiftmux.md).

Excluded: Linux, Windows, GTK, OpenGL, WebAssembly, plugin APIs, a stable core
C ABI and Sixel. On Linux [Package.swift](../../Package.swift) reduces itself
to the `swsh` shell and confined-execution targets of [shell.md](shell.md);
Shell supplies its own libghostty embedder API. Kitty graphics are specified in
[graphics.md](graphics.md). Implementation and verification status belong in
[README.md](../../README.md).

## 2. Architecture and ownership

```text
AppKit / UIKit frontend
          ↓
TerminalSession — one serial queue owns parser and terminal state
  ├─ PTYProcess (macOS) or embedder-supplied byte stream
  ├─ Parser → TerminalState (grid, history, modes, graphemes, status)
  ├─ InputEncoder
  └─ immutable RenderSnapshot → MetalRenderer + CoreTextFontManager
```

The diagram shows a direct byte-stream session. `SwifttyEngine` is headless;
`SwifttyCore` adds sessions and rendering; `SwifttyMac` and `SwifttyMobile`
host native views. `SwiftMuxService` depends on the headless engine, not AppKit
or Metal. Keep targets coarse and isolate platform code with conditional
compilation; avoid a portability layer or internal C-shaped APIs.

### 2.1 Layers, paths and lifetimes

Capabilities compose: engine and ordered runtime, persistent workspace service,
local/roaming attachments, then product workflows, with shared presentation
alongside. This is not an inheritance hierarchy, and no target must import the
next layer. The renderer owns no workspace policy, and ordinary SSH/SFTP does
not require roaming.

| Path | Parser and presentation | Lifetime |
|---|---|---|
| Direct local / embedding | Local runtime; retained renderer snapshots | Direct session / embedding API |
| Ordinary SSH | Client-side parser; locally parsed byte stream | Ends with SSH connection |
| Native SwiftMux | Agent-side runtime; validated owned pane frames | Outlives app window |
| Roaming workspace | Same agent-side runtime; validated RST snapshots | Outlives network attachment within service retention guarantees |
| Confined execution ([shell.md §11](shell.md)) | Confined pane PTY or headless `swsh` runner inside a per-context Linux VM | Bounded by execution-service lease and grant |

The durable SwiftMux topology ([durability.md](durability.md): a guardian
owning every PTY, per-workspace workers and the gateway) is the single
persistent workspace/PTY authority. Local SMX and roaming RST address the same
workspaces and leases.

Confined execution is a proposed design, not an implemented path: no process
hosts the service. As designed its clients gain no path around it, an agent
identity gets no host-pane writes, JavaScript bridge or SSH path to the host,
and an unreachable service reports `service_unavailable` instead of falling
back to host execution ([shell.md §11.5–§11.6](shell.md)).

- Applications own windows, navigation, trust prompts and credentials.
  Attachments own protocol identity, recovery and delivery. Surfaces own
  visible interaction.
- A workspace, tab, view, connection and PTY have distinct lifetimes. Hide,
  detach and end are separate operations.
- Neither an attachment nor a mux view creates another emulator. Direct
  rendering is never forced through network encoding or full-grid
  export/import.

### 2.2 Session API and threading

`TerminalSession` provides `start(_:)`, `receive(_:)`, `onWrite`,
`resize(columns:rows:)`, `send(_:)`, `snapshot()` and `stop()`. PTY I/O uses
Darwin `openpty`, `termios`, `ioctl`, `posix_spawn`, dispatch-source reads and
descriptor writes; always reap children, including after stop. External
transports deliver output through `receive`, forward encoded input and replies,
and propagate resize.

I/O enters the session queue; UI runs on the main actor; renderer access stays
on the main thread or render callback. Use immutable snapshots and coarse
synchronization, with no actors or locks in parser/grid loops and no
cross-thread terminal-state mutation.

### 2.3 Shared native presentation and interaction

`TerminalView` and `MuxPaneView` compose package-internal `SwifttyMac` helpers:
`TerminalComposition` (IME state, range clamping, preedit and candidate
geometry), `TerminalDisplay` (renderer setup, visibility, coalesced retries,
submission, blink and animation scheduling), `TerminalKeyboard` (bindings, key
equivalents, IME dispatch), `TerminalPointer` (gestures, click units, cell
geometry, fractional scrolling) and `TerminalAccessibility` (text, hit testing
and rectangles, cached by retained source identity and sequence).

Small adapters keep direct state/history access and mux live-selection
semantics (frozen-frame selection against a service without `liveSelection`).
They obtain complete immutable presentations without unbounded queues, coalesce
redraws, submit ordered bounded semantic input, propose geometry without
declaring authority acceptance, expose only supported capabilities, and route
history, search, links and actions to their owner. Dead keys, modifiers,
special keys, negotiated keyboard modes and exactly-once IME commits are
preserved. Invalid scroll deltas preserve accumulated fractions; report loops
stay bounded.

`TerminalView` remains a final `MTKView` with its nonoptional `session` and
existing initializers; mux gets no dummy session and there is no public plugin
API. The public `MetalRenderer.tryDraw(_:in:)` signature is preserved; native
presentation callbacks use a package-internal overload guarded to native macOS.

- Only an accepted renderer submission advances the snapshot/mode baseline for
  hit-testing, links, selection, IME, cursor placement and accessibility. Busy,
  unavailable or hidden rendering keeps the prior baseline. Direct pointer
  lookups are fenced to that presentation, without a full-grid copy.
- Selection-only overlay mutations may retain a source/revision ticket; any
  other published change retires it.
- Edge dragging selects the displayed edge before requesting a scroll, so new
  output cannot silently become selectable.
- View replacement cancels composition and releases subscriptions and resources
  without ending a service-owned process.

Standalone native UI input reserves a 64 KiB budget
(`TerminalInput.encodedByteReservation`) before encoding or semantic callbacks
are queued. Credit includes blocked PTY bytes and is released on drain or
teardown. Refusal beeps; paste/drop actions report failure. Explicit
LocalPTY/SSH backends keep their own admission policy, and public
`TerminalSession.send` stays unbounded. Semantic callbacks are captured at
submission, so queued input cannot follow a replacement attachment
([roaming.md §11](roaming.md)). Mux-specific requirements are in
[swiftmux.md §7](swiftmux.md).

### 2.4 Runtime extraction and deferred boundaries

Extract shared runtime behavior one proven behavior at a time, and only when
it removes more duplication than it adds wrappers, preserves single-owner
ordering, bounded backpressure and cleanup, and stays within the performance
gates. Avoid `isMux`/`isRemote`/`ownsWorkspace` switches in hot paths and
cross-executor indirection without a deletion benefit.

`TerminalSession` remains the embedding facade. `PaneRuntime` keeps workspace
identity, persistent launch/ownership, writer leases, bounded paste, observer
viewports, service exit/drain rules, frame identity/SMX encoding and attention.
They share parser/state, scrollback maintenance and the input reservation;
their reply, callback and lifetime policies differ, so the runtimes are not
consolidated.

Optional, not prerequisites: replacing borrowed queue-ordered
`MuxService.inspect` (only for an observed consistency, coupling or testability
limit, with bounded coherent capture, stable revisions and explicit viewport
semantics; RST clipping, palette/grapheme limits and encoding stay in its
adapter), and moving `runBootstrap` into `SSHBootstrapper` (only if that
removes generic SSH-layer RST policy without duplicating timeout,
path-validation or error handling). `SwiftMuxProtocol` stays split from
`SwiftMuxXPC`, because roaming clients on iOS, tvOS and visionOS link the SMX
contracts for attention metadata. Keep target/product names and the dependency
graph unless a concrete change needs a new boundary: no universal backend ABI,
wire DTO, extra parser/renderer/SSH stack, service or PTY owner. SFTP and watch
companion data stay outside the display pipeline.

### 2.5 SwiftPM C security settings

The Xcode app wrappers compile Swift only, so their C warnings do not reach the
SwiftPM C targets `SwiftMuxLauncher` and `CAllocCounter`. Two settings stay
deferred. Warning flags through `cSettings.unsafeFlags`
(`CLANG_WARN_SUSPICIOUS_IMPLICIT_CONVERSION`, `CLANG_WARN_ASSIGN_ENUM`,
`GCC_WARN_SIGN_COMPARE`, `CLANG_ANALYZER_SECURITY_BUFFER_OVERFLOW_EXPERIMENTAL`)
were not approved in the security-settings review and would block use of the
package products as remote dependencies. `ENABLE_C_BOUNDS_SAFETY` is a separate
annotation-based source-adoption task scoped to
[main.c](../../Sources/SwiftMuxLauncher/main.c). App-target settings are in
[roaming.md §2.5](roaming.md).

## 3. Memory, parsing and Unicode

- Common parser and cell-update paths avoid heap allocation, input-to-`String`
  conversion, repeated `Data` copies, unnecessary ARC and uncontrolled
  copy-on-write. Prefer borrowed `Span`, unique non-copyable ownership, small
  `InlineArray` storage and reusable contiguous buffers.
- Store `BitwiseCopyable` cells in contiguous row-major storage: no cell
  objects, row dictionaries or allocation during ordinary mutation. Reuse
  resize storage where practical. Extra cell metadata belongs in side tables
  keyed by ID.
- Parse borrowed bytes in batches with a non-copyable state machine, SIMD
  printable scanning and inline UTF-8 decoding optimized for Apple Silicon.
  Safely ignore unsupported or malformed sequences according to terminal rules.
- Use scalars, generated width/grapheme tables and explicit cell semantics, not
  `Character` storage. Preserve wide cells and grapheme behavior through wrap,
  scroll and resize/reflow.

## 4. Scrollback storage

Scrollback is a reclaimable, optionally compressed, in-memory page store in
`SwifttyEngine`. Idle history is LZ4-encoded with Apple's Compression framework
and its dedicated page-aligned mappings are reclaimed through a small Darwin
virtual-memory adapter; clearing history releases physical backing. Terminal
semantics, noncopyable ownership, physical row IDs and the zero-copy move of
rows from screen to history are unchanged.

### 4.1 Scope and exclusions

- No Ghostty runtime, Zig dependency, second emulator or persistent transcript.
  Ghostty 1.4 is the architectural reference only; its 50 MB default and byte
  accounting (which counts the active screen) do not apply.
- Excluded: unlimited history, disk spilling, durable scrollback, session
  restoration, renderer/GPU reclamation, an RST history protocol and
  constant-memory resize.
- Retention defaults are unchanged.
- A design decision recorded here first is required for persistent history,
  unlimited budgets, a larger default, public throwing row APIs, page-local
  grapheme IDs, new dependencies, SMX/RST protocol changes, and changes to
  fail-fast corruption handling or retention accounting.

### 4.2 Retention and state owners

```text
rowBytes    = columns × MemoryLayout<Cell>.stride
historyRows = historyLimitBytes <= 0 ? 0
            : min(max(0, maxHistoryRows), max(1, historyLimitBytes / rowBytes))
```

A positive budget keeps at least one row; all arithmetic is checked. The byte
budget counts uncompressed history cell payload only, not the active screen,
metadata, grapheme/hyperlink tables, allocation rounding, workspace, snapshots
or process memory. Rows are physical display rows at the current width,
soft-wrapped rows included.

| Context | Default or cap |
| --- | --- |
| Direct terminal / ordinary SSH emulator (programmatic) | 10,000,000 decimal bytes; 100,000 rows |
| SwiftMux pane | Up to 16 MiB and 10,000 rows |
| SwiftMux service history pool | 128 MiB of logical pane budgets, with existing future-pane reservations |
| Presentation-only session | History disabled |

SwiftMux admission uses logical committed budgets, not resident memory;
compressed bytes create no budget for another pane.

State is owned by `TerminalSession.queue` (direct PTY, ordinary SSH) or the
per-pane `PaneRuntime.queue` (SwiftMux, including the roaming host), where
storage operations run; `MuxService.queue` owns no pane state. RST/1 clients
receive owned active-screen snapshots with history and search disabled; the
exporter never reads scrollback or the controller's historical viewport.

### 4.3 Requirements

1. Compression on and off produce identical retained rows, cell attributes,
   wrapping, semantic marks, cursor state, selection text, search matches and
   exported viewport metadata.
2. Oldest-first eviction and the byte/row limits ignore compression ratio.
3. Live screen cells are resident before parser or renderer access.
4. Only historical backing outside the protected read/viewport set is eligible
   for compression.
5. Compression, restoration and reclamation do not change semantic damage,
   terminal revision, `addressingGeneration`, search generation or SwiftMux
   `changeCount`.
6. Borrowed views remain valid until the owner is mutated.
7. Engine-owned full-history scans use bounded decoded storage and do not
   permanently restore history. Callers that borrow every row through the
   public promoting API are outside this bound.
8. Clearing history discards compressed contents without decoding them.
9. Grapheme IDs, OSC 8 references, underline-color references and OSC 133
   marks stay valid across every storage transition.
10. Direct sessions and headless panes schedule maintenance; presentation-only
    sessions schedule none.
11. A scheduled operation is inert after owner teardown or a relevant
    storage-generation change.
12. Unsupported platforms and compression failures continue with valid
    uncompressed storage.

### 4.4 Components

Storage internals live in `Sources/SwifttyEngine/Terminal/` (`MappedCellChunk`,
`ScrollbackMemory`, `ScrollbackCodec` with the C target `CScrollbackChecksum`,
`CellStore.withRow` scans, `ScrollbackMaintenance`) behind the noncopyable
`Grid` and `Scrollback` facade, so consumers cannot bypass residency checks.

### 4.5 Storage representation

#### 4.5.1 Physical addressing

History is an oldest-first ring of `Int32` physical row IDs over logical 64-row
chunks. Moving a row from screen to history rotates IDs; nothing is serialized
or allocated per row. `Cell` is `BitwiseCopyable` with a 16-byte stride.

The mapped backend reserves each chunk as a dedicated anonymous mapping rounded
to the runtime VM page size, keeps its address while any live row ID refers to
it and unmaps it exactly once. Rows are initialized when they enter use.
`madvise` is never called on Swift heap allocations, `Array` storage or pages
that may hold unrelated objects. Row ownership, wrapped flags, marks, extents,
ring counters and descriptors live outside reclaimable cell memory. The
fallback backend keeps heap chunks and never enters mapped reclamation.

#### 4.5.2 Compression units

A chunk's backing is divided into VM-page-aligned units. A unit is the largest
positive page multiple ≤256 KiB that holds a whole row, so a row intersects at
most two units. Rows wider than one unit (more than 16,384 columns), and
platforms that cannot satisfy the rule, use the heap backend with an explicit
fallback reason.

- Row access restores every intersecting unit before returning its span;
  live-row protection covers every unit a row touches.
- A unit holding an active-screen row, or intersecting free or uninitialized
  rows, is ineligible. Fully free units may be discarded; mixed units keep the
  backing retained rows need.
- Candidate checks read row-state metadata (free, uninitialized, used) and the
  row map, at most 65 owner bytes per unit, never the whole history. A warm
  full-ring line feed adds one residency check.

#### 4.5.3 Descriptors and payload

A descriptor holds stable identity, reuse generation, mapping offset and
length, usable cell range, state, encoded byte count, a CRC-32C checksum of the
normalized decoded payload, the content/table epoch, recent access and an
incompressible-at-this-generation marker.

- Codec: `COMPRESSION_LZ4` through Apple's buffer API with caller-supplied
  scratch; a zero encode result is failure.
- Encode only `Cell` payload with a verified bitwise-copyable layout and
  normalized padding, never `String`, `Array`, `Data`, class or ARC-managed
  representations.
- Cells past a row's extent are blank by invariant, so a payload holds only row
  prefixes; restoration pattern-fills the tails.
- Compute the checksum before discarding resident backing and verify it after
  every decode, including scans, before exposing cells; codec success and
  length do not establish integrity. It detects accidental corruption only and
  counts in the latency gates. ARMv8 CRC32C instructions are primary; the Swift
  tables are the tested fallback.
- The representation is process-local, with no persisted ABI.

#### 4.5.4 State machine

| From | To | Condition |
| --- | --- | --- |
| Resident | Compressed | Profitable encode and reclaim succeed |
| Compressed | Resident | Restore before access |
| Resident | Discarded | No retained cells need backing |
| Compressed | Discarded | Clear or discard, without decode |
| Discarded | Resident | Initialize blank cells before row reuse |
| Any | Released | Owner destroys the mapping |

In Compressed the validated encoding is authoritative and the reserved mapping
is not read: after a successful reclaim the raw bytes are untrusted even if the
OS has not discarded them.

Keep the compressed form only when the encoded allocation plus overhead,
allocator rounding included, is smaller than the backing it replaces. An
unprofitable unit is not retried until the ring's eviction count, its ownership
or its content changes. Commit only after the encoded copy is complete and
reclamation succeeded; after a partial reclaim failure, restore from the
encoded copy. Restoration validates the decoded byte count before exposing a
pointer, then frees the encoded allocation.

### 4.6 Access, borrowing and scans

#### 4.6.1 Borrowed reads promote only

`Grid.historyCells(at:)`, `TerminalState.scrollbackCells(at:)` and viewport
access return lifetime-bound `Span<Cell>` views. A cold read restores its units
in place. During a borrowed read it never demotes another unit, unmaps or
relocates cell memory, recycles a row ID, changes retained content or address
generations, or exposes scratch that a later read overwrites, so two borrowed
rows can coexist. Compression and reclamation need exclusive owner access after
borrows end; a nonmutating method that can restore residency is not
concurrent-reader safe.

Warm row lookup is O(1) with no Swiftty heap allocation. Cold lookup is O(bytes
of intersecting cold units) plus VM page commitment, using preallocated codec
resources. Parser raw-pointer helpers assert residency, and no raw pointer
crosses an owner queue or outlives its borrow.

#### 4.6.2 Read-only scans keep source residency

A scoped iterator decodes one unit at a time into owned reusable scratch (one
decoded unit plus one row), which cannot escape its callback. Row identity,
column offset, extent, wrap flag and semantic marks travel separately;
consumers carry logical-line, Unicode and match state across unit boundaries.
An engine-owned scan decodes at most two units plus codec workspace, apart from
result memory.

Scans, not promoting reads, serve search and active-search refresh, selection
copy and text formatting, ANSI/plain dump (no pointer array over all history),
OSC 8 reachability including inactive primary history, URL detection, invariant
checks and reflow source collection. Wrap-only shell/selection traversal reads
resident metadata without decoding.

#### 4.6.3 Viewports, snapshots and multiple viewers

Active primary and alternate screen units are always protected. A capture
protects and restores its viewport and overscan for that owner-queue operation;
the resulting `RenderSnapshot` or `OwnedScreen` owns its cells and graphemes
and pins nothing afterwards. Direct sessions and SwiftMux viewers also keep
recently viewed ranges warm: at most eight extra units per owner, chosen by
recency. Compression or restoration alone never calls `publish()` or
`noteChange()`, redraws a view or invalidates a cached search result.

### 4.7 Mutation and lifecycle

#### 4.7.1 Output and row recycling

Before clearing or writing a recycled row in a compressed unit, restore the
intersecting units, because retained neighbors may share them. Invalidate any
stale encoded copy before the first cell write from the parser, mutable spans,
row replacement, grapheme remapping or reflow. Keep units covering the next
eviction horizon (up to 64 history rows) warm where practical. Encoding happens
only while idle; decoding can occur on the parser path.

#### 4.7.2 Clear, trim, reset and teardown

A clear, in order: invalidates pending maintenance generations; removes history
row ownership and resets history, selection and addressing state as before;
discards encoded units whose retained history is gone, without decoding;
reclaims fully free resident units, whose rows initialize lazily on reuse;
preserves live rows in mixed units; and releases idle encoding workspace not
needed for remaining cold reads.

A cold unit that still holds retained rows is never discarded. Reset and resize
storage replacement invalidate descriptor identities. Teardown cancels
registrations and releases every encoded allocation and mapping exactly once;
queued maintenance closures never retain the terminal.

#### 4.7.3 Graphemes, hyperlinks and shared tables

Grapheme compaction visits every referring cell in both grids and both
histories before publishing a replacement table: it restores all cold units
once, rewrites rows directly and starts a new table epoch; units stay resident
until the next idle pass, and a payload from an older epoch traps on decode.
This exception can temporarily restore the full history and hold old and new
tables together. OSC 8 reclamation never recycles a link slot still referenced
by compressed cells or a saved cursor.

#### 4.7.4 Resize and reflow

Reflow semantics and generation rules are unchanged; compressed source is read
through scans. Reflow still holds logical-line cells, reflowed output and
rebuilt storage at once; add no further full-history copies.

### 4.8 Idle maintenance and platform policy

#### 4.8.1 Owner-driven, bounded maintenance

One process coordinator holds weak owner registrations (owner generation and
next-eligible timestamp, never a cell pointer), one adaptive timer and an
injectable clock. Work is postponed 250 ms after relevant activity. A step
examines at most 8 candidate descriptors and encodes at most one unit (≤256 KiB
input); one step is in flight per process, and another pending step waits at
least 1 ms.

- A step runs on the owner queue and first rechecks owner/storage generation,
  shutdown, policy, activity and eligibility; a stale request is a no-op.
- Activity is terminal data, input admission, viewport operations, resize,
  clear and changes to history or shared-table meaning, recorded once per
  batch. Rendering and counter inspection do not postpone work.
- Owners are served round-robin. The coordinator never calls synchronously into
  a pane or waits on one queue while holding another.
- The timer stops when no work remains, including for incompressible or fully
  protected history.
- A cold promotion or eligibility change sets a coalesced dirty signal; after
  the read or capture the owner rearms work without publishing or redrawing.
- Standalone engine maintenance is caller-driven. The codec call is not
  preemptible; execution duration and queue wait are recorded separately.

#### 4.8.2 Platform policy

Native macOS, iOS and iPadOS use the mapped backend with compression on.
visionOS and tvOS use the heap backend until API support, memory accounting,
lifecycle and device latency/energy are measured on their hardware. The engine
API exposes requested and effective policy plus a fallback reason. Nothing runs
while an app is suspended, and no background entitlement is added. On memory
pressure release free backing and idle workspace only; never run an unbounded
encode pass or reduce configured retention.

### 4.9 Configuration and compatibility

File keys ([§7.3](#73-typed-model-and-editor-schema)):
`terminal.scrollback_limit` (history rows, JSONC default 10,000),
`terminal.scrollback_limit_bytes` and `terminal.scrollback_compression`.
Embedders and the SwiftMux service set the same fields programmatically.

- Zero bytes or zero lines disables history. Negative JSONC limits, overflow
  and `unlimited` are validation errors: defaults apply with diagnostics, never
  a silent zero.
- Limits apply when a terminal or pane is created. Resize recomputes capacity
  from the same budgets; retention is not resized retroactively.
- A live compression toggle stops or resumes maintenance. Turning it off does
  not decode; cold pages restore on demand.
- SwiftMux limits and pane admission stay authoritative. Policy flows through
  local `MuxServiceConfiguration` and `PaneRuntime`, not `MuxLimits` or SMX
  messages.

### 4.10 Accounting, failures and invariants

#### 4.10.1 Memory counters

Counters: `logicalHistoryCellBytes` (retained rows × columns × stride),
`reservedMappingBytes`, `residentUnitBytes` (store view, not OS RSS),
`compressedPayloadBytes` (with allocator rounding), `metadataBytes`,
`workspaceBytes`, `protectedUnitBytes`, `eligibleUnitBytes`,
`reclaimedFreeBytes`, and restore/compress counts and durations by reason
(read, recycle, compaction, other; scan decodes separately). Current resident
memory and physical footprint are sampled apart from peak RSS. Collection is
metadata-only and never restores history.

#### 4.10.2 Failure policy

| Failure | Required result |
| --- | --- |
| Unsupported backend | Uncompressed operation; effective policy reports fallback |
| Workspace or encoded allocation unavailable | Skip; keep resident source |
| Encode returns zero or is unprofitable | Keep resident source; no retry while unchanged |
| Reclamation fails before commit | Verified resident state, restored from the encoded copy if needed |
| Candidate stale before execution | Do nothing; never commit into a reused descriptor |
| Decode length/integrity failure after commit | Fail fast: never expose partial cells or fabricate blanks |

The borrowed accessors are infallible, so committed-payload corruption is an
internal invariant failure. Never publish a cold state whose restoration needs
a new full-size Swift buffer.

#### 4.10.3 Core invariants

Each allocated physical row has exactly one owner: screen, history or free
pool. Free or uninitialized rows are never read as `Cell` values. No valid
borrowed pointer references a compressed or discarded unit. A compressed
payload matches its unit content and table epochs.

### 4.11 Verification and release criteria

These are release targets; results are in
[§4.12](#412-implementation-notes). Pin build, corpus hashes, hardware, OS and
toolchain versions and power conditions. A platform that misses a target keeps
automatic compression off.

#### 4.11.1 Correctness matrix

Tests use a seeded array reference model, require identical results with
compression on and off, and cover:

- ring replay through every state transition and page boundary; capacities and
  row counts 0, 1, 2, 63, 64, 65; widths 1, 80, 120, 256, 257 and 512;
- retention under zero, negative programmatic, one-row and combined caps;
- two borrowed history rows valid across later cold reads; snapshots and owned
  frames unchanged through compress, clear, resize and teardown;
- cell fidelity (attributes, BCE, protection, wide cells, soft wrap, alternate
  screens, partial regions) and Unicode (combining marks, ZWJ emoji, CJK,
  reflow, compaction across both grids);
- cross-unit search, wrapped and rectangle copy, trim/eviction and addressing
  generations; link references across slot reclamation; prompt markers;
- a controller and two distant observers without contamination;
- clear with zero cold decodes, then output onto blank rows;
- fake-clock scheduling: idle delay, step size, fairness, no perpetual polling,
  stale-generation no-ops;
- injected encode, allocation and reclaim failures preserving the source;
  corrupt or truncated output rejected, with no partial row escaping;
- unchanged SwiftMux frame metadata, screen-only RST and no history in
  presentation sessions.

#### 4.11.2 Allocation and memory criteria

- No per-output-row heap allocation into a full-capacity ring once capacity and
  restore resources are warm.
- Text corpora: at least 70% reduction in the accounted physical backing of
  eligible cold storage, counting encoded allocation/rounding and attributable
  metadata/workspace, with the eligible fraction reported and the saving
  confirmed by RSS/footprint samples. A compressed-byte ratio alone fails.
- Read-only full scans leave units compressed; search/copy scratch stays within
  two units plus codec workspace.
- Clearing a filled history returns attributable physical use near a fresh
  terminal; mixed-unit and allocator residuals are reported.
- Resize and grapheme-compaction peaks are recorded against equal content;
  many-pane runs report aggregate workspace and current memory.

#### 4.11.3 Throughput and latency criteria

| Metric | Target |
| --- | --- |
| Steady-state output throughput | ≥98% of the uncompressed baseline per corpus |
| Resume into a compressed full ring | ≥98%, restoration timed |
| Idle encode execution | p99 below 1 ms per ≤256 KiB unit |
| Cold viewport capture, 120×80 fixture | p95 ≤4 ms and p99 ≤8 ms |
| Typing and frame pacing | The [§8.1](#81-gates) requirements |
| Idle behavior | No repeating wakeups after a no-work pass; no redraw caused by compression |

Use at least five alternating baseline/candidate throughput runs and 1,000
comparable samples for p99 data. Measure storage-only latency with warm
glyph/font caches, separately from end-to-end input/render.

#### 4.11.4 Benchmark stages and workloads

Stages, in one process with equal retained rows: empty → filled →
idle-compressed → cold-scroll → full-search/copy → resumed-output → resized →
cleared → closed. Workloads span text, styled, link-dense, CJK/emoji and
incompressible corpora, long lines, post-idle output beyond one history
capacity, one to many panes, distant observers, and compression on and off.

```bash
swift run -c release swiftty-bench --repeat 5 --only scrollback-memory,scrollback-compression,scrollback-resume
```

[test-ipad-scrollback.sh](../../Scripts/test-ipad-scrollback.sh) runs the gates
on a physical iPad, required before enabling a mobile platform. Correctness
runs through [test-native.sh](../../Scripts/test-native.sh), also with
`-Xswiftc -DSWIFTTY_INTERNAL_CHECKS`.

### 4.12 Implementation notes

Choices beyond the original design: whole-row units, hardware CRC-32C
(software cost twice the LZ4 decode), row-state metadata instead of occupancy
counters, and packed row-prefix payloads (half the restore time).

Acceptance Mac: Mac17,7 (M5 Max), 128 GB, macOS 27.0.1, Xcode 27.1, Swift
6.4.1, 16 KiB pages, Release, baseline `5eef5ae5`. All gates passed.

| Gate | Result |
| --- | --- |
| Throughput vs baseline | Steady state 99.2–104.4%; resume into a full compressed ring 98.0–100.8% |
| Unit timings | Restore 5–18 µs per 120 KiB; idle encode p99 3–43 µs on text, 109 µs random cells; cold 120×80 capture p99 ≤0.11 ms |
| Savings on eligible cold units | 88.9% (ascii) to 99.8% (OSC-heavy); random cells 50.5% |
| Physical footprint, compiler-log | One pane 18.4 → 9.1 MiB; 16 / 64 idle panes 175 → 25 / 685 → 81 MiB |
| 16 / 64 panes resuming | 1,264 / 5,056 restores in 41 / 156 ms |
| Clear | Decodes nothing; 128 KiB resident residual (3 mixed units), 10 MiB reclaimed, 10 MiB address space reserved |
| Allocations and scans | 0 heap allocations per row into a full compressed ring; read-only scans restore nothing |

iPad Pro 12.9-inch (5th generation), iPadOS 27.0.1: savings 94.8–98.8%, encode
p99 31–60 µs, cold capture p99 ≤0.077 ms, resume 98.9–99.8%, footprint 9–10 MiB
lower when idle.

## 5. Rendering and fonts

- Snapshots contain only renderer data and damage. Rebuild damaged rows, retain
  GPU buffers and avoid whole-grid copies per frame. Retain damage across
  missing drawables and retry a skipped final presentation.
- One Metal renderer serves all platforms, with shaders in `.metal` files.
- Draw only when needed. Suspend frame driving and blink timers for detached,
  hidden, fully transparent or empty views and occluded macOS windows. Retain
  pending output through fades and opacity pulses, and resume animation on
  restoration. UIKit also stops momentum while invisible and suspends rendering
  and momentum in the background.
- Blinking, animated post-processing and kitty graphics animation
  ([graphics.md §11](graphics.md)) are the only independent animation sources.
- CoreText supplies primary/bold/italic/bold-italic faces, fallback fonts,
  emoji and OpenType shaping, with family per style, point size, features,
  variations, synthetic-style controls and cell-size adjustments. Default iOS
  sizing follows Dynamic Type.
- Box, block, Braille, sextant and Powerline glyphs are drawn procedurally.
- Render underline styles/colors, blinking text, minimum contrast, opacity/blur
  and custom Metal post-processing shaders.

## 6. Frontends and protocols

### 6.1 Frontend milestones

| Milestone | Required behavior |
| --- | --- |
| 1: macOS | Shell PTY, typing/IME, colors, cursor, reflow, history, alternate screen, mouse, selection/copy, search, clipboard, common prompts and TUIs |
| 2: iOS/iPadOS | Metal `UIView`, `UITextInput` for keyboard/dictation/IME, hardware key press/release, Esc/Ctrl/Alt/Tab/arrows/symbol accessory bar, touch selection/handles/edit menu, momentum scrolling, touch/pointer mouse reporting, multitasking resize/keyboard avoidance, lifecycle pausing, local demo source |
| 3: protocols | Semantic prompt marks/jumps/output selection/redraw/click-to-move, underline colors/styles, blinking text, title/SGR stacks, pointer shapes, color-scheme and resize reports, alternate-key encoding and hyperlinks |
| 4: embedding | JSONC configuration/themes, keybinding actions, font/render options, find controls and VoiceOver on both frontends |

Milestones require behavioral tests and the gates in
[§8](#8-performance-and-acceptance).

### 6.2 Terminal protocols

| Family | Required support |
| --- | --- |
| C0 | BEL, BS, HT, LF, VT, FF, CR, SO, SI, CAN, SUB |
| ESC | DECSC/DECRC, IND, NEL, HTS, RI, RIS, DECKPAM/DECKPNM, G0/G1 designation including DEC Special Graphics, DECALN |
| CSI movement/editing | CUU/CUD/CUF/CUB/CNL/CPL/CHA/CUP/HVP/VPA/VPR/HPA/HPR/CHT/CBT; ED/EL/ECH/ICH/DCH/IL/DL/SU/SD/REP |
| CSI state | TBC, DECSTBM, DECSLRM, SGR (16/256/truecolor, colon subparameters, underline styles and SGR 58/59), SCOSC/SCORC, SM/RM, DECSET/DECRST/DECRQM, DECSCUSR, DECSTR |
| Reports/stacks | DSR 5/6, DA1/DA2, XTVERSION, XTWINOPS 14/16/18/22/23, XTPUSHSGR/XTPOPSGR (`# {`, `# }`, `# p`, `# q`), color scheme (`? 996 n`) |
| Modes | DEC 1, 3 (with 40), 5, 6, 7, 9, 12, 25, 45, 47, 69, 1000, 1002, 1003, 1004, 1005, 1006, 1007, 1045, 1047, 1048, 1049, 2004, 2026, 2027, 2031, 2048; ANSI 4, 20 |
| Input | Kitty keyboard query/push/pop/set and flags 1/2/4/8/16; X10/normal/any-motion, legacy/UTF-8/SGR mouse; bracketed paste and focus reports |
| OSC | 0/2 title, 7 cwd, 8 links, 52 clipboard writes, 133 prompts, 21 colors, 22 pointer, 4/10/11/12 set/query and 104/110/111/112 reset, 9 and `777;notify` notifications, `9;4` progress, opt-in 7501 status ([attention.md §6](attention.md)), 7577 resume ([attention.md §7](attention.md)) |
| DCS | Streamed tmux control mode (`1000 p`), XTGETTCAP (`+ q`), DECRQSS (`$ q`) |
| APC | Kitty graphics (`ESC _ G`, [graphics.md](graphics.md)) |

- Unknown sequences, other APC strings and DCS/PM/SOS strings are ignored
  safely.
- OSC 52 accepts padded or unpadded Base64 and an empty clipboard clear.
  Invalid characters, whitespace or malformed explicit padding reject the
  entire write. Clipboard reads are refused.
- Paste replaces editing, signal and escape controls with spaces. Unbracketed
  LF/CRLF becomes one CR. Bracketed paste preserves line endings and frames
  empty input.
- Committed typing/IME text without a physical key uses key code zero when
  Kitty flag 8 is set; flag 16 adds its Unicode scalars as associated text.
  Other flags retain UTF-8 commits. Key-report mode refuses committed text
  containing C0, DEL or C1 controls; control actions use key events and
  explicit byte writes stay raw.
- PTY and SSH admission reserve the largest possible encoding before queueing,
  because keyboard modes can change before encoding. This may refuse a large
  commit whose current UTF-8 encoding would fit the pending-byte limit.

## 7. Configuration

### 7.1 JSONC format and discovery

Terminal settings use JSONC: JSON with `//` and `/* ... */` comments and
trailing commas in objects and arrays. The shared `SwifttyConfig` library MUST
use only the Swift standard library and Foundation (`JSONDecoder`,
`JSONEncoder`), with no external parser. Resolution order:

1. Explicit `--config <path>`. A missing argument or file is an error, not
   permission to select a fallback.
2. Nonempty `$SWIFTTY_CONFIG`, with the same missing-file rule. It selects the
   file for processes without options: the durable gateway, `swifttyd` and test
   fixtures.
3. `${XDG_CONFIG_HOME:-~/.config}/swiftty/config.jsonc`.

- A `config.js` beside the selected or default file that calls
  `swiftty.configure` supplies the settings instead, with the same keys and
  checks; the JSONC file is the fallback ([javascript.md §2.3](javascript.md)).
- No other location is discovered, and Ghostty-style `key = value` files and
  includes are not supported; explicit files are always parsed as JSONC. The
  gateway and `swifttyd` never take `--config`;
  launchd starts the gateway with its own environment (HOME plus `launchctl
  setenv` values), not a login shell's.
- With no file, internal defaults apply. Edit Configuration File can create a
  commented template at the selected/default path; startup need not write one.
- Reload and Settings edits MUST retain the selected path, including a CLI
  override. Native settings behavior is in [apple.md A01](apple.md).

### 7.2 Parsing and diagnostics

The pipeline is UTF-8 source → byte-preserving sanitizer → syntax
validation/source index → Foundation decoding → typed validation. Reads MUST
require regular UTF-8 files and enforce the shared 1 MiB input limit.

The sanitizer MUST replace each comment byte and permitted trailing comma with
an ASCII space, keeping CR and LF at their offsets. It MUST operate outside
quoted strings and respect escaped quotes and backslashes, and it scans UTF-8
bytes, not `Character` values, so non-ASCII comments do not shift positions.
Reject unterminated comments, malformed JSON and duplicate keys; sanitization
must not make invalid comma placement valid.

Syntax errors, unknown keys, missing required values, type mismatches and range
errors MUST report the original file, one-based line and one-based UTF-8 byte
column (tabs count as one), plus the coding path when available, through a
preserved source index. The same syntax parser serves JavaScript JSONC data
([javascript.md §3](javascript.md)); terminal validation applies only when
loading terminal settings.

### 7.3 Typed model and editor schema

`SwifttyConfig` and its section models are mutable `Codable` values and the
only configuration model. The renderer's `Configuration` is built from it
(`Configuration(jsonc:)`, kept as `source`); Settings edits it
(`ConfigurationEditor.edit`); `swmux` reads `multiplexer`; the gateway and
`swifttyd` read `roaming`; the Mac's Remote Hosts window follows the loaded
file; the iOS, iPadOS, visionOS and tvOS clients store it as canonical JSON
(`UserDefaults` key `config`). Omitted settings use defaults:

| Section | Settings and defaults |
| --- | --- |
| `font` | `family: "Menlo"`, `size: 13`, `line_height: 1.2`, `cell_width: 1` (multipliers); `family_bold`, `family_italic`, `family_bold_italic` (default: derived from `family`); `style`, `style_bold`, `style_italic`, `style_bold_italic` (a face by style name, `"default"`; `false` uses the regular face, except for `style`); `features` (OpenType settings such as `-calt`, `ss01`, `cv05=2`); `variations` (axis tag to number); `synthetic_bold`, `synthetic_italic`, `synthetic_bold_italic: true` |
| `colors` | Optional overrides over the theme, with a theme file's keys ([§7.4](#74-themes)) |
| `window` | `opacity: 0.95`, `blur: true`, `padding: 8`, `tabs: "top"` (toolbar) or `"left"` (sidebar beside the panes, toggled by a toolbar button); optional `width` and `height` in content points |
| `terminal` | `shell: null` (default login shell; an executable path, not a command), `scrollback_limit: 10000` history rows, `scrollback_limit_bytes: 10000000`, `scrollback_compression: true`, `working_directory` (absolute or `~/` path, `home` or `inherit`; default home for the app), `rectangle_checksum_report: false` (DECRQCRA replies). SwiftMux panes apply the service's history limits, so the byte limit, compression and checksum keys affect direct-client terminals only |
| `roaming` | Optional; present enables the durable gateway's remote-client listener ([attention.md §1](attention.md)): `bind_address` and `advertised_host` (required), `port: 51222`, `state_directory` (default `~/Library/Application Support/SwiftMux/roaming`; relative to the file's directory). Read at gateway launch; holds no keys or certificates |
| `keybindings` | Empty array; each entry requires `trigger` and `action` strings |
| `multiplexer` | `prefix: "C-b"` (`C-<letter>`), `escape_delay_ms: 30` (0–1000), `remain_on_exit: false`, `guest_scrollback_rows: 1000` (0–100,000, [swiftmux.md §14.4](swiftmux.md)), `guest_detached_ttl_hours` (unset, 1–8,760, §14.3); read by `swmux` |
| `connection` | `auto_reconnect: true`, `attempts_per_burst: 3` (1–10), `health_checks: true`, `probe_interval: 30` (15–300 s), `keep_alive: true`, `force_ipv4: false`; ordinary SSH in the direct client ([roaming.md §9.1](roaming.md)) |

- Optional `theme`, `copy_on_select`, `mouse_hide_while_typing`, `cursor_style`
  and `cursor_style_blink` support native Settings edits.
- File-only renderer options: `minimum_contrast` (1–21 WCAG ratio, default 1),
  `custom_shader` (absolute or `~/` Metal shader path), `cursor_opacity` (0–1,
  default 1), `cursor_click_to_move` and `link_url` (default true). Settings
  edits keep every file-only value; a saved file omits unset ones.
- Keys are snake_case and `$schema` maps to the model's schema field. Embedders
  may set `Configuration` properties directly, but every renderer option has a
  key.

[schema.json](../../schema.json) MUST describe supported fields, defaults,
types and ranges and agree with runtime validation. The app rejects unknown
keys. Background readers (SwiftMux workers, the gateway, `swifttyd`) ignore
them, because an older build can keep running after an update adds a key.

The optional `$schema` value is the plain URL
`https://raw.githubusercontent.com/chr33s/swiftty/main/schema.json`.

### 7.4 Themes

Theme files use JSONC with color keys `foreground`, `background`, `cursor`,
`cursor_text`, `selection_foreground` and `selection_background`, and `palette`
mapping `"0"`–`"255"` to color strings. Names resolve in Swiftty's theme
directory, then the built-in light/dark themes, never Ghostty's directory; a
name containing a slash is an explicit path. Theme files are regular UTF-8
files of at most 64 KiB. An invalid theme document is rejected as a whole and
the next named-theme fallback applies.

### 7.5 Serialization and required coverage

Runtime settings mutations MUST round-trip through the typed model.
`ConfigLoader.save` validates, then writes atomically with
`JSONEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]`, replacing JSONC
comments and formatting with canonical JSON. It resolves a symlink's target so
linked dotfiles keep their links.

Required verification covers strings containing URLs, escaped quotes,
backslashes and comment markers; multiline and non-ASCII comments with
identical byte offsets and line endings after sanitization; trailing commas;
unterminated comments, malformed commas, duplicate and unknown keys, missing
required values, invalid types/ranges, oversized and non-UTF-8 input; exact
diagnostics (a type mismatch below a 20-line comment block, nested coding
paths, CRLF, non-ASCII); discovery precedence, missing explicit paths, defaults
and template creation; save and reload of canonical sorted JSON, including
validation failure and symlink targets; and the Native Settings and JavaScript
consumers of the shared contracts.

## 8. Performance and acceptance

### 8.1 Gates

| Metric | Requirement |
| --- | --- |
| Common parser-loop / cell-update heap allocations | 0 / 0 |
| Typing latency | No measurable regression |
| Supported-feature correctness tests | 100% pass |
| Scroll performance | No regression from milestone 1 |
| Text-only RSS | ≤15% above milestone 1 |
| Ordinary-use frame pacing | No dropped frames at display rate |
| UIKit energy behavior | No rendering while idle or backgrounded |

Parser throughput must reach ≥95% of upstream Ghostty for every comparison
input, or ≥90% for wide-character-heavy inputs
([compare-ghostty.py](../../Scripts/compare-ghostty.py)). Maintain 100 MB
ASCII/UTF-8, compiler-log, source-file, full-redraw, scroll, resize-stress,
OSC-heavy and CSI-heavy benchmarks. Measure throughput, CPU time, allocations,
peak RSS, frame time and p95 input-to-render latency on Apple Silicon Release
builds, and frame time on a physical iPad. Prioritize measurable latency,
throughput and iOS battery behavior over generic architecture or Swift purity.
Scrollback compression adds the gates of
[§4.11](#411-verification-and-release-criteria).

### 8.2 Required tests and parity

Tests cover parser/state golden cases (CSI/OSC/DCS/APC/SGR, malformed input,
cursor/erase/modes, UTF-8, history, reflow, alternate screens, wide cells,
graphemes, semantic prompts); Ghostty oracle cases driven through terminal
sequences; real macOS PTY sessions (`sh`, `vim`, `less`, `tmux`, `top`) and
recorded iOS replays through `receive`; and frontend key/IME/selection
behavior. Use window-independent tests where possible and hosted tests for
UIKit behavior.

Parity is complete only when all milestones pass their tests and gates; both
apps support daily shell/TUI work with supported behavior matching Ghostty; hot
paths allocate effectively zero; macOS input/render latency is
indistinguishable from Ghostty; and the Swift core remains materially smaller
and simpler than a mechanical port. Automated and offscreen results alone do
not establish the interactive acceptance requirements.

### 8.3 Shared-surface regression gates

Behavior fixes are inherited by both direct and mux adapters, with no second
frontend emulator and no unused parallel production attachment. Required
checks:

- A direct terminal and a native mux pane render the same content, widths,
  attributes, cursor and wraps.
- IME composition and commit, dead keys, modifiers, special keys and paste
  deliver intended input exactly once.
- A mux pane accepts frames only for the current
  server/attachment/pane/geometry.
- Renderer unavailable/busy/hidden does not advance the interaction baseline.
- A live selection follows ongoing output, clears on in-place edits under it
  and copies wrapped/wide text across history pages; the frozen-frame fallback
  survives ongoing output.
- Switching tabs, destroying a pane view, closing a window, app Quit and
  local/remote detach terminate no process; the service-owned shell and
  workspace last until an explicit end or applicable service failure.
- One writer is authoritative across local and remote transports; takeover
  fences old queued input. Lost or uncertain input is not replayed into a new
  shell, and ordinary SSH fallback is visibly separate.
- Hidden/detached panes keep parsing output, draining replies and maintaining
  bounded history.
- Final output, process exit and attention status arrive in established order.
- Search, prompt navigation, mouse reporting, clipboard security policy,
  accessibility, theme, focus and font zoom keep their supported behavior.
- Slow receivers cannot grow input, frame or UI queues without bound.

Compare before/after on the same hardware, OS, build mode (including
testability) and workload. A reproducible regression outside the gates calls
for revisiting the abstraction before optimizing around it.

### 8.4 Shared-surface validation record (2026-11-01)

Baseline `78ee561d`. Shared native behavior and the production roaming
attachment are implemented without new targets, dependency edges or public
embedding breaks. These are refactor validation results, not a rerun of every
acceptance gate or of the Ghostty comparison.

- 2,931 Debug and 2,930 Release tests passed across ten native bundles,
  including `BridgeTests.exportImportParity` and `MuxNativeTests`.
- Mac17,7, macOS 27.2, Swift 6.4.2, matching non-testable Release builds,
  `swiftty-bench --mb 100 --repeat 3`, baseline → current: parser ASCII 1135.5
  → 1139.3 MB/s, CSI-heavy 233.7 → 226.9; peak RSS 138.8 → 138.7
  MiB; p95 PTY-to-snapshot 0.059 → 0.060 ms, redraw GPU 1.470 → 1.478 ms;
  identical allocation counts.
- Native presentation p95 (three pairs): median paired change +0.019 ms at
  about 24 ms synthetic key-to-drawable latency, with zero idle draws and zero
  hidden drawable acquisitions.
- See also [apple.md A08](apple.md), [roaming.md §11](roaming.md) and
  [swiftmux.md §11](swiftmux.md).
