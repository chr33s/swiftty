# Roaming SSH

Apple-platform SSH clients attach to a persistent macOS terminal over Remote
Screen Transport (`RST/1`): SSH authenticates and bootstraps, QUIC carries
current-screen frames and ordered, deduplicated input, and SFTP runs on a
separate SSH connection. §1–§14 specify the product, protocol, lifecycle, limits
and acceptance tests, §15 specifies Connect to Mac pairing, and Appendix A
specifies the Swiftty integration, which supersedes terminal- and
frontend-specific choices in the main sections.

Status: design specification, revised 2026-11-28. Implementation status is in
[README.md](../../README.md). §7.7 (observers) was added 2026-12-09. [attention.md](attention.md) supersedes the
service ownership, lease, retention and input-acknowledgment rules here for the
unified service.

"MUST" marks a release requirement. Numeric limits are design defaults and test
targets, not measurements. First-party code is Swift 6.4 in Swift 6 language
mode.

## 1. Product decision

Build Apple-platform SSH clients with the profiles in §2.1 and a small,
unprivileged macOS terminal helper. Reuse macOS OpenSSH for authentication,
bootstrap, ordinary SSH and SFTP. Do not implement another SSH server, port
tssh/tsshd, or reproduce Mosh's implementation or wire protocol.

1. **The host owns the shell.** A lost connection does not destroy its PTY or
   emulator.
2. **The client receives current screen state.** Obsolete output is not replayed
   after an outage.
3. **Input stays ordered and deduplicated.** Reattachment never resends an
   applied keystroke to the PTY.

SFTP stays on a separate ordinary SSH connection; files never travel in terminal
snapshots. Speculative local echo is excluded, so v1 improves continuity and
catch-up, not echo latency, and MUST NOT advertise Mosh-equivalent typing
latency.

## 2. Minimum scope and exclusions

The table describes the full-client profile; §2.1 narrows it for tvOS and
watchOS.

| Included in v1 | Deliberately excluded |
|---|---|
| Explicit host, port, username and credential profiles | Full OpenSSH configuration evaluation, tssh host-picker parity |
| SSH host-key verification; password and app-managed Ed25519 authentication | Agent forwarding, FIDO, Kerberos, broad encrypted-key import |
| Ordinary SSH shell/exec with clean stdout/stderr handling | Port forwarding, ProxyJump, connection multiplexing |
| Persistent shell, current-screen recovery, resize, detach, close | Shared terminal writers, collaboration, session cloning |
| Foreground network recovery; reattachment after client suspension | Indefinite background execution, background SFTP guarantees |
| SFTP directory browsing and regular-file upload/download/resume | Recursive transfers, synchronization, filesystem mounting |
| Plain SSH fallback when the helper or UDP is unavailable | Automatic conversion of a roaming session into a plain SSH session |
| Unicode text, common attributes, alternate screen, keyboard/paste; kitty graphics with `kittyGraphics` ([graphics.md §16](graphics.md)) | Sixel, remote clipboard writes, speculative echo |

- A client attaches one roaming terminal at a time. Each server session has one
  controlling client across all platforms.
- Credentials are device-only by default; syncing identities or profiles is an
  explicit opt-in ([ssh-identity.md](ssh-identity.md)).

### 2.1 Product platform scope — mandatory

| Component | Deployment minimum | Required v1 profile |
|---|---|---|
| iPhone, iPad client | iOS / iPadOS 27.0 | Full client: SSH shell/exec, roaming terminal, SFTP |
| Mac client | macOS 27.0, in the native Swiftty.app | Full remote client in the **Window › Remote Hosts** (⌘⇧R) window; remote terminals have no app-local PTY |
| Spatial client | visionOS 27.0 | Full remote client in a native window; immersive presentation deferred |
| Television client | tvOS 27.0 | SSH shell/exec and roaming terminal; keyboard/focus UI; no SFTP |
| Watch companion | watchOS 27.0 with a paired iOS 27.x app | Read-only, timestamped session status and optional bounded text preview; no SSH, QUIC, SFTP or shell input |
| `rst-host` helper and per-user agent | macOS 27.0 | The sole persistent server for every direct client |

- The rows are product requirements, not claims of completed ports; each needs
  validation before release (§2.4).
- The supported runtime is 27.x. Earlier releases are out of scope and later
  major releases need explicit validation. There is no Mac Catalyst product.
- Linux and Windows clients are deferred; on Linux the package reduces to the
  `swsh` targets of [shell.md](shell.md). Unnamed platforms are not included.
- Remote clients submit confined workloads to an authenticated remote execution
  service ([shell.md §11.3](shell.md)). SSH authenticates and transports,
  confines nothing, and is never given to an agent identity as a way to reach
  the host.

### 2.2 Platform packaging and deployment

- Every first-party app, package, test host and helper MUST set its deployment
  minimum to 27.0, with tools version 6.4 and `swiftLanguageModes: [.v6]`.
  Component packages declare only their own platforms.
- A platform declaration does not prove that a dependency compiles there;
  per-target dependencies enforce component boundaries.
- The watch target MUST NOT link Swiftty's renderer, SSH, QUIC or PTY targets.
  An iPhone bridge may depend on the companion's message-model target without
  exposing credentials.
- Toolchain, SDK and dependency revisions are pinned. A platform that fails a
  dependency or API gate stays in-scope work, neither declared supported nor
  dropped.

### 2.3 Platform-specific behavior

**macOS client.** The Remote Hosts window hosts the shared client. It needs no
local gateway, and its remote terminals MUST NOT use the local-process backend.
Closing the window or quitting detaches the active remote terminal within a
bounded wait.

**visionOS.** A windowed terminal with SFTP through platform document access.
Gaze and gestures are never reinterpreted as shell commands. Immersive scenes
and multiple active roaming sessions are excluded.

**tvOS.** Explicit trust and authentication prompts, ordinary SSH and roaming
recovery, with focus navigation and keyboard/text input. Unavailable clipboard,
SFTP and local-process actions are disabled, not shown as dead controls.

**watchOS.** A SwiftUI companion for an explicitly selected iPhone session, over
an independently versioned WatchConnectivity message model whose delivery is
asynchronous, not a live connection.

- It shows cached status and, only after explicit opt-in, a bounded text
  preview. Every update carries its capture time and stale/unavailable state.
- The watch MUST NOT receive SSH credentials, TLS private keys, RST capabilities
  or a command/keystroke interface. It MUST NOT open an RST attachment, take the
  iPhone's writer lease, trigger an SSH login, or keep either app alive in the
  background.
- A refresh returns the latest iPhone-observed state. At most one refresh is
  pending.
- A decoded payload is at most 16 KiB, with at most one text preview and no
  output-history queue.
- Application context carries only nonsensitive status. Preview text travels
  only in a bounded immediate foreground request/reply, never in application
  context, background transfers or a durable cache.
- Previews are off by default, memory-only, removed when the companion becomes
  inactive, backgrounded or locked, and omitted from complications and
  notifications. A phone-side opt-out clears cached companion data.
- The watch adds no host-side protocol or observer role.

### 2.4 Release validation matrix

Every product in §2.1 needs its own build and device/runtime evidence: physical
devices as well as simulators; the Mac app and the headless helper tested
separately; the 27.0 baseline and the shipping 27.x runtime, with exact
toolchain, SDK, entitlements and dependency revisions recorded; SSH/RST tests on
every direct client, SFTP tests on every full client, companion tests on
watchOS; cellular handover on cellular devices only. The family is not claimed
released until every profile passes its gates.

Status 2026-10-27: Mac integration tests against real OpenSSH pass. Release
builds, other profiles and physical devices remain open.

### 2.5 Xcode security build settings

`Apps/project.yml` is the source of build settings for the four app targets
(Xcode 27, 2026-10-21).

- `ENABLE_ENHANCED_SECURITY` is set for all targets, and app packages build
  arm64e (`iOSPackagesShouldBuildARM64e`) for iOS, visionOS and watchOS.
  Simulator builds exclude `x86_64`.
- swiftty and VisionClient carry the `com.apple.security.hardened-process`
  entitlements, with `checked-allocations` in soft mode until reports are clean
  on A19 / M5 or later hardware.
- TVClient disables pointer authentication and the checked-pointer-arithmetic
  slice until Xcode builds arm64e package slices for tvOS. swiftty passes
  `-Xfrontend -no-sign-class-ro` until all linked dependencies use the signed
  class-metadata ABI.
- Deferred: checked pointer arithmetic on swiftty (A20 Pro or later, no
  soft mode); TVClient and WatchCompanion have no Enhanced Security
  entitlements.

## 3. Components and dependency boundary

```text
                         macOS: existing OpenSSH
                    +--> SSH authentication / helper bootstrap
Direct Apple client +--> SSH exec / ordinary shell
                    +--> separate SSH connection --> SFTP (full clients)
                    +--> QUIC + RST/1 --> rst-host user agent
                                          --> authoritative terminal
                                          --> PTY --> user's login shell
```

`rst-host` is the provisional helper name (§11 gives its current form). It has a
long-running `serve` mode and a short-lived `bootstrap --stdio` mode invoked
through SSH, and is not an SSH daemon.

- SSH uses SwiftNIO SSH, which supplies building blocks only; host trust, client
  policy and the SFTP request layer are project work.
- Roaming uses Network framework QUIC, CryptoKit / Swift Crypto, the Security
  framework and platform zlib.
- Swiftty is the only terminal engine (Appendix A). Non-Swift backends of
  reviewed dependencies are permitted.
- All first-party logic MUST be Swift 6.4, on one pinned dependency graph.

## 4. macOS deployment and session lifetime

Install one signed helper and a per-user launchd agent. The agent runs as the
account used for SSH, never as root. Logout and agent restart are outside the
session-survival guarantees.

**Host runtime.** Run the helper on macOS 27.2 or later. On 27.0.x, Network
framework can abort the whole QUIC connection when a partially sent stream is
reset; the transport avoids resets where it can, and ordinary reattachment (§9)
recovers the session.

**Installation.** A replacement app is staged, validated (bundle, signature,
expected signing team) and published atomically. Any failure preserves the
installed app.

**Control socket.** The helper exposes a Unix-domain control socket in an
owner-only directory and validates peer UID and socket ownership. `bootstrap
--stdio` talks to it, so a remote user cannot select another UID.

- A configured socket name is one nonempty, NUL-free filename component, with no
  separators and no dot or parent component.
- Client socket paths that are empty, contain NUL, or exceed the native path
  capacity including the terminator are rejected before use.
- One monotonic budget covers the whole client control exchange: connection,
  every partial request write, and the response. Progress and retries do not
  restart it, and completion after expiry is rejected.
- Frame lengths are checked before body allocation.

**Configuration.** Host settings are the `roaming` section of config.jsonc:
`bind_address`, `advertised_host`, `port`, `state_directory`
([terminal.md](terminal.md), configuration). The file is `$SWIFTTY_CONFIG`, else
`${XDG_CONFIG_HOME:-~/.config}/swiftty/config.jsonc`.

- Keys, the TLS identity and pairing state live only in the owner-only state
  directory.
- A relative `state_directory` resolves against config.jsonc's directory, so
  agent and bootstrap helper select the same socket from any working directory.
  Empty or NUL-containing paths are rejected.
- Configuration loads once, at gateway launch. No file at the default location,
  or no `roaming` section, permits local-only startup. A missing explicit
  `$SWIFTTY_CONFIG` file, an unreadable file or an invalid configuration
  disables roaming and is logged; it never stops the gateway's native service,
  and `swifttyd` never falls back to the default control socket after one.

**Sessions.** The agent owns one QUIC/UDP listener (project default UDP 51222,
not an assigned port) and up to eight sessions. Bind address and firewall
configuration are explicit.

- A session owns a PTY, shell process group, terminal emulator, input ledger and
  latest presentation state. The account shell starts with a genuine controlling
  terminal.
- The shell starts only after the first successful application attachment.
  Unattached reservations expire after 60 seconds. Once started, loss of SSH
  bootstrap, QUIC or any client process MUST NOT send SIGHUP to the shell.
- While detached, the host keeps reading and parsing PTY output. It keeps
  emulator state and the current screen, never a network replay log or unbounded
  scrollback.
- Detached retention defaults to 24 hours since the last authenticated client
  activity. Expiry or explicit termination closes the PTY, terminates the owned
  process group with bounded escalation, and revokes credentials. An exited
  shell keeps its final screen and status for five minutes.

**Limits.** The Mac must stay powered and reachable. Reboot, logout, helper
crash and helper restart can lose sessions. No disk checkpoint of a running
shell is promised, and child jobs that escape the shell's process group are not
supervised.

## 5. SSH bootstrap, identity, and authorization

### 5.1 Establish trust through SSH

The client MUST verify the SSH host key before sending credentials. An unknown
key needs an explicit trust decision; a changed key blocks automatic
reconnection. Trust is scoped to the configured host identity and port, not a
resolved IP address.

Bootstrap opens a no-PTY SSH exec channel running the fixed installed helper
path with the fixed argument `bootstrap --stdio`, and supplies structured
requests on stdin. Passwords, paths, tokens and session identifiers are never
interpolated into a shell command.

A request carries the operation (`create`, `resume`, `list` or `terminate`), the
session identifier where applicable, the supported protocol version and the
initial grid size. It cannot launch arbitrary commands. Responses use a bounded,
length-prefixed JSON envelope; unexpected stdout is a protocol error. Malformed
lengths and unsupported versions are rejected before a shell is created.

### 5.2 Bootstrap response

```text
protocol                  "RST/1"
serverInstanceID          random identifier for this agent lifetime
sessionID                 random 128-bit identifier
writerID                  identity of the permitted input sequence
endpoint                  approved host/address and UDP port
serverCertificateDER      certificate trusted through this SSH exchange
serverCertificateSHA256   exact certificate fingerprint
applicationToken          random 256-bit bearer capability
tokenExpiresAt            bounded validity, maximum 8 hours
initialGrid               columns and rows
limits                    negotiated protocol bounds
```

The certificate authenticates the QUIC server; the token authorizes access to
that user's session. They are separate checks.

**Limits.** The client validates every advertised limit before accepting a
grant.

- Grid and framing bounds are positive; input and paste budgets may be zero,
  which disables them. Each effective bound is the smaller of the advertised
  value and the client's hard cap.
- The granted grid fits those bounds, and the control budget fits the `Attach`
  record. Later grid proposals are clamped; an input operation over the paste,
  generated-input or control-record bound is refused.
- Snapshot encoded and decoded byte limits are enforced from the header, before
  buffering or decompressing.
- A refreshed grant updates limits without dropping accepted input. Retained
  operations survive a smaller pending-byte budget; new input is refused until
  acknowledgments free room. The client reconciles with `Attached` before
  replay. An unapplied operation that no longer fits the per-operation bounds
  fails that attachment with a protocol error and stays retained.

**Certificate.** The client MUST validate the exact SSH-delivered certificate
and TLS proof of possession before sending the token. A self-issued certificate
is acceptable only as an SSH-authenticated, connection-scoped trust anchor;
arbitrary self-signed certificates are refused. Replacing the certificate
requires fresh SSH authentication.

**Helper identity.** The certificate and key are agent-owned, independent of the
SSH host key (never exported), and persisted in an owner-only directory.
Final-component symlinks and nonregular files are refused, and reads and atomic
replacements are anchored to that directory. The raw P-256 key is exactly 32
bytes; certificate DER is capped at 64 KiB, before and during reading.

### 5.3 Application attachment

Use ALPN `rst/1`. After the authenticated TLS handshake, the client sends
`Attach(sessionID, serverInstanceID, writerID, applicationToken, features)` on
the control stream. `features` lists the additive behaviours the client supports
(§7.2). With `observe`, `Attach` may also carry a `role` (§7.7). Every other
application message is rejected before a successful attachment.

- The server validates capability, expiry, instance and session, then assigns a
  monotonically increasing `attachmentEpoch`. Attachment atomically fences the
  previous connection: later input from its epoch is rejected.
- The token lives only in client memory. Warm reconnects reuse it until expiry.
  After app termination or expiry, the client resumes through SSH, receives
  fresh credentials, and the previous capability is revoked.
- Application 0-RTT is disabled: no attach, input, resize or close runs as TLS
  early data.
- SSH private keys are stored in Keychain. Tokens, credentials, terminal
  contents and input MUST NOT appear in logs, argv, analytics, crash annotations
  or unprotected saved state.

## 6. The authoritative terminal

The server terminal engine is the only parser of the persistent PTY's output and
keeps hidden emulator state, including inactive buffers and modes. The client
receives only the presentation of the selected viewport.

A screen is the shared terminal frame (`paneFrames`): an `rstHeader` envelope
plus the common frame body ([swiftmux.md §4](swiftmux.md)). It carries the
content below plus row identities, the palette and palette-tagged colors.

```text
sessionID, attachmentEpoch, screenRevision, resizeRevision
columns, rows, activeBuffer
cursor: row, column, visible, shape
screen flags: reverseVideo
bounded title
row wrap flags
style table: resolved colors and supported text attributes
cells: grapheme text, display width/continuation, style index
lastFullyAppliedInputSequence   // informational; not proof of visible echo
```

- The server supplies cell widths. The client renderer MUST NOT reflow rows or
  recalculate character width. Combining marks and wide-cell continuations
  survive serialization.
- A snapshot is applied atomically after complete decoding and validation. One
  with an older revision or attachment epoch never overwrites a newer screen.
- Terminal-generated replies, such as cursor-position reports, return to the
  host PTY locally. The client MUST NOT generate replies or treat a snapshot as
  incoming ANSI output.
- The profile covers cursor movement, erase, scroll regions, SGR attributes,
  color, alternate screen, cursor/keypad modes and bracketed paste. Disabled
  graphics or clipboard features are never advertised.
- The client sends semantic text, keys and paste; the server encodes them with
  its current modes. IME composition stays local until committed. Mouse
  reporting is limited to wheel notches (§7.2).
- v1 exposes the current viewport and, where the profile permits, local
  selection and copy; `copySelection` (§7.5) extends selection into history.
  Complete scrollback, byte-exact recording and transient bells or titles are
  not promised.

## 7. RST/1 transport and framing

### 7.1 Why QUIC

Retained-session reattachment is required even when QUIC migration fails.

- One bidirectional stream carries control and input. Each screen snapshot
  travels on a new server-initiated unidirectional stream.
- QUIC DATAGRAM, application-level retransmission, FEC and custom congestion
  control are excluded.
- Each snapshot stream is self-contained: a full snapshot or a delta (§7.4)
  against a screen the client has acknowledged. Cancelling one never invalidates
  another.
- Streams share connection-level flow-control credit, so a peer that withholds
  reads can delay newer snapshots and control records. Work stays bounded and
  recovers when reads resume.

### 7.2 Record format

A control record is `UInt32BE(length)` followed by a UTF-8 JSON object; the
length excludes its own four bytes. Every object has a `type`. Binary data is
base64 and 64-bit counters are decimal strings. Unknown message types are
rejected; unknown optional fields are ignored.

A snapshot stream holds exactly one record, then FIN:

```text
UInt8       encoding: 2 = SMXB/1, 3 = RFC 1950 zlib SMXB/1
UInt32BE    decodedLength
UInt32BE    encodedLength
Byte[]      encoded screen
```

- Encodings 2 and 3 carry an `SMXB/1` payload with an `rstHeader` envelope: a
  full frame, or a delta when `screenDeltas` is negotiated. The host chooses
  zlib per record when it shrinks the payload.
- Encodings 0 and 1 (legacy JSON `ScreenSnapshot`) are retired and rejected as
  malformed, like any unknown encoding.
- A sender that abandons a snapshot before writing its record ends the stream
  with an empty FIN, and the receiver delivers nothing.
- Compression is per snapshot with no shared dictionary, in [RFC
  1950](https://www.rfc-editor.org/rfc/rfc1950) framing. Lengths are bounded
  before allocation and during decompression.

| Message | Purpose |
|---|---|
| `Attach` / `Attached` | Authorize one connection; return epoch and input progress |
| `Input` / `InputAck` | Submit an ordered operation; acknowledge completed PTY application |
| `ScreenAck` | Report the highest fully decoded and accepted screen revision |
| `RequestFullScreen` | With `screenDeltas`: acknowledge a refused delta's `screenRevision` without adopting it as a base, and ask for a full snapshot |
| `CopySelection` / `CopyChunk` / `CopyResult` | With `copySelection`: copy a selection's text from the host's grid (§7.5) |
| `Ping` / `Pong` | Application liveness and round-trip sampling |
| `Detach` / `Detached` | Stop this attachment without destroying the shell |
| `Terminate` / `Terminated` | Destroy the owned session |
| `SessionExited` | Report shell exit status and final screen revision |
| `Viewport` | With `historyViewport`: move this attachment's own history window |
| `Layout` / `LayoutAction` / `LayoutResult` | With `layoutControl`: report and change tabs and panes (§7.6) |
| `LeaseState` / `TakeControl` | With `observe`: report who controls the workspace, and ask to become its controller (§7.7) |
| `Error` | Bounded typed failure; never a stack trace or secret-bearing diagnostic |

`Attached` carries `attachmentEpoch`, `writerID`,
`lastFullyAppliedInputSequence`, any admitted partial-operation identifier and
the current resize revision. Every later control record is scoped to that epoch.
It may also carry `features`, the behaviours the host accepts; peers ignore
unknown names, and an absent list means none.

| Feature | Rule |
|---|---|
| `paneFrames` | Required. Screens are shared frames (§6). |
| `mouseWheel` | Required. Admits the `wheel` input operation: one notch with `direction` (`up`, `down`, `left`, `right`), zero-based viewport `column` and `row` within the grid limits, and optional `modifiers`, ordered and acknowledged like a key. |
| `keypadKeys` | Admits keypad key names (`kp:one`, `kp:enter`, `kp:pageUp`, …). Without it, clients send the main-keyboard key a keypad key types and drop Keypad Begin. |
| `historyViewport` | Admits `Viewport` (`attachmentEpoch`, signed `lines`, at most ±1,000,000; positive reveals older output), sent only to hosts that advertise it. |
| `screenDeltas` | §7.4; requires `paneFrames`. |
| `copySelection` | §7.5; requires `paneFrames` and `historyViewport`. |
| `layoutControl` | §7.6. |
| `kittyGraphics` | [graphics.md §16](graphics.md). |
| `observe` | §7.7. Requires `paneFrames`. |

A host refuses an `Attach` that lacks a required feature (`unsupported`,
`RSTFeatures.required`), and a client refuses such an `Attached`.

**Wheel.** The host forwards `wheel` to the pane as a mouse press. The pane
reports it in the program's own mouse encoding while the program tracks the
mouse, and drops it otherwise. Frames keep the `mouseTracking` view mode while
the program tracks the mouse. Clients then route scrolling to wheel notches,
never to alternate-scroll arrow keys.

**Viewport.** The host moves that attachment's own window through the primary
screen's history, clamped to the retained rows and anchored to an absolute row,
and exports it in place of the live screen with the cursor hidden. The host's
own view never moves, and the alternate screen has no window. Input, or moving
past the newest line, returns the window to live output.

### 7.3 Bounded snapshot scheduling

The host retains at most **two in-flight snapshot streams and one latest unsent
snapshot reference**:

- One in-flight snapshot is protected: changed output alone never cancels it, so
  a frame can finish during continuous output.
- The second is replaceable by newer state, with cancellations limited to ten
  per second.
- Acknowledging revision R retires all streams older than R. A surviving newer
  stream is promoted to protected, or one is created from current state.
- When transport credit is exhausted, the unsent reference is replaced, never
  queued behind.

**Cadence.** Capture at most 30 times per second, only while attached and dirty,
and less often under backpressure. A `Viewport` move captures at up to 120 per
second, under the same bounds. Control and input processing never waits for
compression or rendering.

**Display.** The client displays only the newest complete revision. Partial
snapshots are never visible.

**Acknowledgment bound.** A `ScreenAck` beyond the highest revision submitted
for sending on that attachment closes the attachment with `malformed`, before
any state advances, and the session is retained. An acknowledgment may precede
completion of its transport send; zero, duplicate and older acknowledgments are
harmless.

**Client delivery.** An incoming snapshot keeps its stream credit until its
delivery callback finishes, which bounds queued plus active deliveries to four.
Every admitted complete payload is kept until decoding, because arrival order is
not revision order.

**Host work.** One snapshot encoder runs at a time and shares two work slots
with transport sends. A canceled send keeps its slot until the transport call
returns. Superseded captures are discarded before encoding, and a stale encoding
result cannot start a send.

**Transport admission.** Unfinished native snapshot sends, including stream
creation, are capped at eight per connection. A canceled caller's slot returns
only at native completion.

**Outage.** After an outage the host discards old streams and sends a full
snapshot of current state, never the missed screens. A new attachment epoch
always starts from a full snapshot; delta baselines never survive an epoch.

### 7.4 Screen deltas

With `screenDeltas` and `paneFrames` listed by both sides, the host may send a
`FrameDelta` in place of a full frame. A peer that lists `screenDeltas` without
`paneFrames` is treated as listing neither. The delta rules are the
multiplexer's ([swiftmux.md §4](swiftmux.md)); only the RST/1 differences
follow.

- **Row identity.** Every frame row carries the host engine's `(HistoryAddress,
  version)`, including rows from a history window.
- **Record.** An `SMXB/1` delta (`kind` 1) whose `rstHeader` adds
  `baseRevision`. The body is the shared `FrameDelta`: row map, replaced rows,
  tables for those rows only, complete metadata and the row-identity CRC-32C.
  There is no JSON form.
- **Baseline.** The base is the latest revision the client reported in
  `ScreenAck`. The host keeps only that revision's row identities. A delta is
  never based on an unacknowledged revision or on another delta in flight.
- **Client retention.** The client keeps its installed revisions from the last 2
  seconds, up to 16, sharing rows with equal identity, and always its newest one
  however old.
- **Refusal.** A delta whose base is not retained, whose identity or checksum
  does not match, or whose result fails frame validation is discarded. The
  client sends `RequestFullScreen` with that delta's `screenRevision` instead of
  a `ScreenAck`; this retires the stream without the host adopting the refused
  screen as a base. A valid result that is not newer than the displayed revision
  is discarded silently.
- **Scheduling.** §7.3 applies unchanged: deltas count as snapshots, and the
  protected stream may be a delta.
- **Full snapshot instead.** The host sends a full snapshot when the delta would
  encode to at least half the full size, on the first screen of an epoch, after
  the resize revision changes, when `activeBuffer` or the history generation
  changes, and in answer to `RequestFullScreen` (at most one answer per
  in-flight full snapshot).
- **Limits.** A delta obeys the snapshot limits of §12. The worker's budgets
  apply first (`MuxLimits.standard`: 4,096 styles, graphemes up to 32 scalars):
  a longer cluster is shown as U+FFFD, and the host then clips to the RST/1
  grid. A screen with more distinct styles than the budget is not sent; the host
  captures again on the next change.

### 7.5 Selection across history

With `copySelection` listed by both sides, clients follow the multiplexer's
live-selection rules ([swiftmux.md §4](swiftmux.md)). The selection is
client-local and keyed by row identity; it clears on an in-place edit, a
history-generation change or eviction. Dragging past an edge sends `Viewport`,
at most one outstanding. A selection inside the displayed frame is copied
locally. Otherwise the client sends:

```text
CopySelection: attachmentEpoch, requestID, generation, start {row, column},
               end {row, column}, unit (character | word | line),
               screenRowVersions: [[row, version], ...]
```

- The host validates the request on the session's ordered path, extracts text
  from its own grid, and answers with ordered `CopyChunk { requestID, index,
  text }` records. Chunk text is at most 48 KiB as JSON encodes it (an escaped
  newline, quote or backslash counts two bytes, another control character six).
- `CopyResult { requestID, totalBytes }` ends a successful copy. A failed one
  carries `historyUnavailable`, `selectionChanged` or `limitExceeded`. Copied
  text is capped at 2 MiB and never truncated silently.
- One copy is in flight per attachment; a second request fails with `busy`.
- One chunk is in flight at a time. The host sends a `Ping` after each chunk and
  queues the next only on the matching `Pong`, waiting at most 2 s. It also
  queues no chunk while a screen awaits acknowledgment, again for at most 2 s.
  Input acknowledgments and screens therefore wait behind at most one chunk.
- A new attachment epoch cancels an unfinished copy. The client discards partial
  text and never writes it to the pasteboard.
- Copied text is terminal content under §5.3. Copy is read-only and needs no
  writer lease.

### 7.6 Workspace layout

With `layoutControl` listed by both sides, a client sees and changes the
attached workspace's tabs and panes. Without it, RST/1 shows only the
workspace's active pane.

**`Layout`** (host to client): `attachmentEpoch` and the layout, which holds the
workspace name, layout revision, active tab, and each tab's ID, name, panes in
display order and active pane. A pane has an ID, a title and an exited flag.

- The host sends it after `Attached` and whenever anything but the revision
  changes.
- It carries names and titles only: no geometry, processes or working
  directories.
- Limits: 64 tabs, 64 panes across all tabs, 256 bytes per name or title. The
  host cuts longer names at a character boundary; a client rejects an over-limit
  layout as malformed.
- A layout fits one control record. If its JSON would leave less than 512 bytes
  of the 64 KiB record for the enclosing message, the host halves the bytes
  every name and title may keep until it fits.

**`LayoutAction`** (client to host): `attachmentEpoch`, a client-chosen
`requestID` and one action: split the shown pane (`leftRight` or `topBottom`),
focus a pane, close a pane, new tab, select a tab, rename a tab, close a tab, or
rename the workspace. Names are nonempty and at most 256 bytes.

**`LayoutResult`** (host to client): the `requestID` and no error, or
`writerBusy`, `limitExceeded`, `inputInvalid`, `notAttached` or `internalError`.

- The host applies an action with the SwiftMux lease it already holds for the
  attachment, as the native frontend would, with no launch. Next and previous
  tab travel as select-tab. The screen follows the workspace's active pane.
- A new epoch cancels unanswered actions on the client; the host may still apply
  them. A client keeps at most eight unanswered.
- `LayoutAction` from a client that did not list the feature is malformed.
  Ending the last pane or tab is `Terminate`.

### 7.7 Observers

Implemented 2026-12-09. This is the RST/1 side of [swiftmux.md
§14.6](swiftmux.md); [attention.md §1.4–§1.6](attention.md) has the matching
service rules. With `observe` listed by both sides, a client can show a
workspace that another frontend controls without taking its lease, and take
control later.

**Grant.** An ordinary resume ([attention.md §1.6](attention.md)) authorizes
either role; the role is chosen at `Attach`. A workspace still has one roaming
attachment at a time: a second device's attach fences the first, whatever
either's role. The host's in-process service client becomes a SwiftMux
observer, counted with local observers against the workspace's cap of four
([swiftmux.md §3](swiftmux.md)); a fifth fails `limitExceeded`.

**Attach.** `role` is `controller` (the default) or `observer`; the host honours
`observer` only from a client that lists `observe`, and `Attached` echoes the
granted role. A host without `observe` ignores `role`, so the client gets
today's behaviour: a held workspace fails `writerBusy`, and the chooser falls
back to confirming a takeover (§15.1.3).

**Observer messages.** An observer may send `ScreenAck`, `RequestFullScreen`,
`Viewport`, `CopySelection`, `Ping`, `Detach` and `TakeControl`. `Input`,
`LayoutAction` and `Terminate` fail `writerBusy` and change nothing. The client
sends no resize: its screen crops or pads the controller's grid, and wheel
notches move its own `Viewport` instead of reaching the program. The host sends
it snapshots and deltas of the shown pane at the controller's geometry,
`Layout` (with `layoutControl`), `SessionExited`, `Detached`, `Terminated`, and
`LeaseState`. Observer screen exports run only while no controller export is
waiting ([swiftmux.md §4](swiftmux.md), bounded frame delivery), so an observer
never delays the controller.

**`LeaseState`** (host to client): `attachmentEpoch`, `leaseGeneration`, and
the holder's `transport` and `frontend` ([attention.md §2.1](attention.md)), or
no holder. The host sends it after `Attached` and on every lease change.

**`TakeControl`** (client to host): `attachmentEpoch` and `expectedLease`. The
host calls `takeover(selector, expectedLease:)`.

- The observer's SwiftMux attachment leaves, then takes over: SwiftMux never
  promotes an observer in place.
- Success fences the previous controller and is reported as a new `Attached` on
  the same connection: a new epoch, role `controller`, the grant's `writerID`
  (an observer never applied input) and the current resize revision. A full
  snapshot follows.
- Failure (for example a moved generation) reattaches it as an observer: a
  new `Attached` with role `observer` and a new epoch, followed by the current
  `LeaseState`. The host never retries.
- §8 still holds: while the displaced writer has an admitted operation that
  cannot finish, `TakeControl` fails `writerBusy`.
- Input typed while observing is never queued for after the takeover.

**Demotion.** A controller displaced by another frontend's takeover, with
`observe` negotiated and an observer slot free, receives a new `Attached` with
role `observer` and a new epoch instead of failing `writerBusy`; its host
reconnects to the service for the new attachment. Its unacknowledged input is
retired under §8 and never replayed. Otherwise it ends with `writerBusy`, as
today.

**Presentation.** The screen says it is viewing and names the controller from
`LeaseState`, with a Take Control button. Typing asks to take control
(`InputRefusal.observing` from the client); confirming sends `TakeControl`
with the generation last shown, and the keystroke that prompted the question
is discarded. After one confirmation, later takeovers on the same screen need
none until the screen closes. `swroam` asks by message: the next keystroke
takes control. The workspace chooser opens a workspace held elsewhere as an
observer (`WorkspaceIntent.observe`).

Tests: `RoamingObserverTests` (observer view, refused input, stale and granted
takeover, demotion, a real `RoamingClient`, and a client without `observe`),
`ObserverWireTests`.

## 8. Reliable input across reattachment

An input operation is identified by `(sessionID, writerID, sequence)`; sequences
start at one and increase without gaps. `Input` carries the active attachment
epoch and one operation:

```text
committedText(text)
key(name, modifiers)
paste(text)
resize(columns, rows, resizeRevision)
```

`mouseWheel` adds `wheel` (§7.2). The client keeps unacknowledged operations in
a bounded memory queue. The host MUST:

1. Admit only the next sequence for the authorized writer, or an identical
   retry. Reject conflicts and gaps.
2. Serialize operations with other PTY writes. Encode an operation once with the
   current terminal modes and keep those exact bytes until completed.
3. Track partial writes. Advance the applied sequence and send `InputAck` only
   when the PTY has accepted all generated bytes, or the resize has completed.
4. Ignore retries of fully applied sequences, and continue an admitted partial
   operation without rewriting its prefix.

`InputAck` means accepted by the host PTY, not executed by the shell, visible on
screen or durably committed.

- **Warm reconnect.** The client keeps `writerID`, queries server progress, then
  retries the remaining operations under the new attachment epoch with their
  original identifiers.
- **Cold restart.** There is no replay queue. Fresh SSH authorization creates a
  new writer identity once previously admitted operations have completed. If an
  admitted write cannot finish, the host reports pending input and refuses
  writer takeover rather than discarding a partly delivered paste.
- **No exactly-once execution.** Deduplication lasts only while the same server
  session and ledger survive. A lost server process is a lost session, never a
  reason to replay commands.
- **Offline.** New remote input is disabled while offline or reconnecting;
  nothing is queued, inserted into the screen locally, or autocorrected.
  Operations already submitted may still apply, and their pending state is
  shown.

## 9. Apple-client lifecycle and network recovery

```text
idle -> SSH bootstrap -> attaching -> active
active -> suspect -> reconnecting -> attaching -> active
active -> background-detached -> attaching -> active
any -> session-exited / session-lost / user-closed
```

`NWPathMonitor` is a reachability hint, combined with connection viability,
application acknowledgments and foreground state.

**Reconnect.** On a network-path change the transport may migrate. If that
fails, the client opens a fresh QUIC connection, verifies the pinned identity
and attaches to the same session.

- At most one reconnect attempt runs at a time, with jittered backoff of 0.5, 1,
  2, 4, 8, then at most 15 seconds.
- Connect, `Attached` and the first current screen share one 15 s attach
  deadline.
- After the handshake, the client expects `Attached` within four handshake
  durations, at least 1.5 s and at most the larger of 1.5 s and a third of the
  attach deadline. A silent attempt is abandoned. The first such attempt in a
  reconnect sequence is retried at once; later ones back off.

**Liveness.** In the foreground the client sends a heartbeat every 20 seconds
when idle. With pending input or a path-change probe, the connection is stale
after `max(2 seconds, 4 × measured RTT)` without response. Idle screen silence
alone is not a failure.

**Background.** When a mobile, spatial or TV scene is backgrounded or
unavailable, the client stops accepting input, checkpoints nonsecret session
metadata and SFTP progress, and attempts a bounded detach; server retention
covers a detach that never arrives. Networking then stops. No
background-execution workaround is used.

**Mac.** Losing window focus MUST NOT be treated as suspension. The client
honors explicit disconnect, termination, sleep and network loss.

**Return.** On foreground return or wake, the client reconnects and obtains a
complete current screen before enabling input. On cold launch it reauthenticates
with SSH and resumes by session ID. "Temporarily unreachable" is distinguished
from an authenticated "session no longer exists". A client attaches only to a
workspace the user chose or explicitly created; a remembered session ID is never
permission to create a replacement (§15.1.3).

**Remembered workspace choices.**

- A choice belongs to the saved host UUID, its account scope (or local-only
  scope), normalized hostname, port and remote username. Renames and credential
  rotation preserve it; a different account or endpoint has its own choice.
- A retained terminal's status and close callbacks update only its captured
  owner.
- The identifiers are nonsecret and never replace fresh SSH authorization.
- Binding a formerly local host to an account does not adopt its earlier choice.
- Pending create, resume and reveal intents belong to one terminal screen and
  are discarded when it closes.

**UDP blocked.** The client offers ordinary SSH, which opens a different shell;
the roaming shell stays available until expiry.

### 9.1 Ordinary SSH recovery and transport options

Ordinary SSH has no continuity: a replacement transport is a new shell and is
always reported as one. The settings are the configuration's `connection`
section ([terminal.md](terminal.md), configuration), stored per device and never
synced; on the Mac they are in config.jsonc.

| Key | Default | Effect |
|---|---|---|
| `auto_reconnect` | On | A dropped ordinary SSH connection opens a new shell in the same screen |
| `attempts_per_burst` | 3 (1–10) | Attempts before slowing to the cooldown |
| `health_checks` | On | Probe the connection while a shell is shown in the foreground |
| `probe_interval` | 30 s (15–300) | Time between probes |
| `keep_alive` | On | TCP keepalive: 30 s idle, 10 s interval, 3 probes |
| `force_ipv4` | Off | Network.framework connects over IPv4 only; the POSIX transport refuses the option |

- Keepalive and IPv4 apply to every SSH connection the app opens, from the next
  connection onward.
- **Loss versus exit.** Only a dropped connection is recovered. A shell that
  exits, or a channel the server closes while the connection still answers a
  probe, ends with no replacement.
- **Bursts.** One recovery runs at a time. A burst waits 1, 2, 4, 8 then 15 s
  before successive attempts; once spent, attempts continue every 60 s.
  Foreground return, a path change or an explicit reconnect starts a fresh
  burst. Recovery pauses in the background.
- **Credentials.** Each attempt resolves credentials again. An error that needs
  the user (rejected credentials, a changed or unknown host key, an unavailable
  key, a cancelled prompt) stops recovery.
- **Health checks.** A probe asks the server to open a session channel and
  closes it at once; any answer, including a refusal, proves the server is
  reading, and no bytes reach the shell. A probe unanswered within 10 s closes
  the connection. With periodic checks off, one probe still runs on foreground
  return and on a path change.
- **Honest outcome.** A recovery shows, outside the terminal byte stream, that a
  new shell opened and the previous one was not resumed. Earlier output stays
  visible. Input typed while disconnected is refused, never queued.

Physical Wi-Fi/cellular handover validation is pending.

## 10. SFTP: independent, resumable file operations

SFTP is required on the iOS/iPadOS, native macOS and visionOS full clients only.

**Protocol.** The SFTP v3 subset
([draft-ietf-secsh-filexfer-02](https://datatracker.ietf.org/doc/html/draft-ietf-secsh-filexfer-02))
runs over an SSH `sftp` subsystem channel: initialization, directory listing,
stat, open, read, write, close, and rename to complete an upload. Reconnecting
creates a new subsystem and new handles.

- Outgoing encoding obeys the same packet and field caps as incoming decoding,
  validated before a request is queued or allocated.
- Supplied UID/GID and access/modification-time fields are complete pairs.
- Directory listing makes bounded progress: empty NAME replies are rejected, at
  most two excluded dot entries are permitted, retained entries are limited, and
  the handle is always closed.
- Transfers start with eight outstanding 32 KiB reads/writes and a bounded
  queue, and yield when terminal input is stalled.

**Scope.** Regular files only: recursive transfer and special files are
rejected. No remote shell is used to quote or manipulate filenames. Superseded
listing and upload-preparation results never reach a reopened browser.

**Checkpoints.** A checkpoint is nonsecret JSON of at most 64 KiB per file, in
an owned envelope; any other file is ignored. Size and type are validated on the
opened descriptor before reading.

- The envelope records the saved host UUID, owning account scope, configured SSH
  endpoint and remote username. A changed account, endpoint or username cannot
  resume, remove or export the old target's files; key rotation and renames do
  not change the owner.
- Resuming or removing a transfer acquires its latest durable checkpoint with
  exclusive use, so stale cached progress cannot replace a newer checkpoint or
  repeat a completed transfer.
- Checkpoints saved while a host was local-only need explicit review before
  assignment to its cloud account. Assignment starts no connection or transfer,
  and recovered transfers restart with fresh temporary paths and no inherited
  overwrite approval.
- Removing a download unlinks only its named local file and an empty containing
  directory.

**Upload.** Stage an immutable local source, create a uniquely named remote
temporary file beside the destination, and use positioned writes, never append
mode. Track the highest contiguous acknowledged offset.

**Download.** Write to a local temporary file and persist only its contiguous
verified prefix and the remote identity metadata. Publish to a user-selected
destination after completion.

**Resume.** After reconnect, discard old handles, check metadata, and compare
SHA-256 of the complete retained prefix, reading it back through SFTP as needed.
Matching size and mtime is insufficient. On mismatch, restart into a new
temporary file or ask the user.

**Completion.** Verify the entire staged content against the source and check
close results, then rename or publish. An existing destination needs an explicit
decision. An uncertain rename outcome is inspected before any retry. A write
acknowledgment is not a power-loss durability guarantee.

**Lifecycle.** Suspension pauses SFTP; Mac focus loss alone does not.
Cancellation removes unpublished staging.

## 11. Swift structure and ownership rules

The provisional `rst-host` helper became the roaming host of the durable
SwiftMux gateway plus the `swifttyd` bootstrap relay ([attention.md
§1](attention.md)); other `rst-host` references describe that role. Modules:
`SessionCore` (IDs, input ledger, limits), `SSHClient`, `ScreenProtocol` (RST
messages, scheduler), `AppleTransport` (QUIC, TLS policy), `TerminalHost` (RST/1
host over the SwiftMux service; owns no PTYs), `RoamingKit` (client core),
`HostConnection` (§15) and `CompanionModel` (watch DTOs).

- Each terminal and input ledger has one serialized owner. Isolation boundaries
  are crossed with immutable `Sendable` values, never raw file descriptors or
  mutable terminal buffers.
- PTY and file operations use nonblocking I/O or bounded dedicated executors.
  Compression and screen capture never monopolize the UI or network executor.
- Byte counts are bounded as well as message counts. Screen notifications are
  coalesced; input operations are never coalesced or dropped.
- Connection tasks are scoped to an attachment and the host PTY task to the
  server session, so canceling an attachment never cancels the shell. Every
  close and cleanup path is idempotent and deadline-bounded.
- The watch companion model stays independent of Swiftty, NIO, QUIC and PTY
  code.

### Production attachment ownership

`RoamingScreenBackend` is the single production binding for frames, semantic
input, connection status, geometry and explicit close; no parallel wrapper may
be added. The application keeps trust prompts, host and credential selection and
lifecycle intent.

- A semantic-input callback is captured when input is submitted, not when a
  queued operation drains, so an old operation never follows a replacement
  attachment.
- Each input pump refers weakly to its original client, and close fences the
  pump before awaiting lifecycle work.
- Retries keep workspace identity and never create a replacement shell or replay
  uncertain input into another session.
- The same workspace and writer authority serve native SMX and roaming RST
  attachments ([terminal.md](terminal.md), architecture and ownership).

## 12. Resource and security limits

| Resource | v1 limit |
|---|---|
| Host sessions / active writers | 8 per account / 1 per session |
| Grid | 200 columns × 80 rows maximum |
| Control record | 64 KiB decoded JSON |
| Snapshot | 4 MiB encoded and 4 MiB decoded maximum |
| In-flight snapshots | 2, plus one replaceable unsent reference (deltas included) |
| Client retained delta baselines | 16 revisions or 2 s, whichever is fewer |
| `CopySelection` | 1 in flight per attachment; 48 KiB per `CopyChunk`; 2 MiB total |
| Client/server pending input | 64 KiB generated/pending data each; admission accounts for expansion |
| Paste operation | 32 KiB committed UTF-8 maximum |
| Cell grapheme | 64 UTF-8 bytes; over-limit display uses a placeholder |
| Terminal title | 1 KiB; no executable interpretation |
| SFTP outstanding data | 8 × 32 KiB initially |
| Watch companion payload | 16 KiB decoded maximum; one pending refresh |
| Detached retention / token lifetime | 24 hours / maximum 8 hours |

- Unsupported sizes are rejected explicitly. Integer arithmetic is validated
  before allocation, and decoder nesting, compression output, terminal control
  strings and malformed UTF-8 are limited.
- Sixel, remote clipboard changes, remote URL opening and filesystem actions
  carried by escape sequences are disabled. Client-side graphics parsers allow
  only direct transmission ([graphics.md §7.1](graphics.md)). A server screen is
  untrusted presentation content even after SSH authentication.
- Unauthenticated handshakes and attachment attempts are rate-limited. No PTY is
  created on the basis of UDP packets alone.
- The host exposes no broad root service, never silently alters firewall policy
  or auto-installs unsigned helper code, and sends no application capability
  before peer authentication. Raw terminal capture is opt-in. The terminal is
  hidden in the app-switcher preview.
- NAT traversal, public relays and a VPN service are out of scope.

## 13. Acceptance tests

Each test is a release gate for its applicable profile: A1–A13 and A16 for
direct clients, A14–A15 for full clients, A0, A17 and A18 for the profile
matrix.

| ID | Criterion |
|---|---|
| A0 | Every profile builds at 27.0 and is validated separately under §2.4 |
| A1 | Closing the bootstrap SSH connection leaves the same host PTY and shell PID alive |
| A2 | 50 Wi-Fi/cellular switches on real devices keep the session, with no duplicate input |
| A3 | Under loss, duplication, reordering and kills at every acknowledgment boundary, applied input matches the oracle |
| A4 | Partial PTY writes and a blocked paste: retries preserve the exact unwritten suffix; no premature acknowledgment |
| A5 | Through a 60-second outage the host keeps draining; recovery sends current state; memory stays bounded |
| A6 | With the screen changing faster than delivery, protected snapshots still finish; no old-frame regression |
| A7 | Repeated resizes during alternate-screen use and reconnect end with correct dimensions, cursor and buffer |
| A8 | Shell editing, `vim`, `less`, `top`, Unicode, combining marks and wide characters: server and client cells agree |
| A9 | Terminal queries reply once, on the host; malicious clipboard/graphics/control sequences and fuzzed `KGIB/1` records have no side effects |
| A10 | Background, sleep, window-close and relaunch reattach to the same shell; Mac focus loss alone does not detach |
| A11 | Wrong SSH key, wrong TLS pin, expired capability, old epoch or early input fail closed |
| A12 | Helper restart or reboot is reported as session loss; nothing is replayed into a new shell |
| A13 | With UDP blocked, ordinary SSH is offered and not presented as the resumed session |
| A14 | Interrupted SFTP, an altered prefix or a lost rename response never yields a false completed file |
| A15 | File transfer during typing keeps queues bounded, with no deadlock |
| A16 | Fuzzing bootstrap, message, decompressor, parser, input and companion decoders causes no crash, unbounded allocation or unauthorized operation |
| A17 | Mac, visionOS and tvOS profiles pass; tvOS exposes no SFTP; no direct client has a local PTY |
| A18 | A paired watch stays read-only, honest about staleness, within bounds, and never logs the phone in |
| A19 | Attachment from two client platforms keeps one writer; a replaced attachment cannot replay stale input |
| A20 | With `screenDeltas` under the A3 profile, every displayed screen equals the host's full snapshot at that revision; a missing base or checksum mismatch recovers through one full snapshot |
| A21 | `SMXB/1` frames display the worker's cells; out-of-limit, wrong-envelope and retired-encoding payloads are rejected; a peer without the required features is refused |
| A22 | With `copySelection` under the A3 profile, copied text equals the host's grid text; a failed or interrupted copy writes nothing; typing waits behind at most one chunk |
| A23 | With `observe` (§7.7): an observer never writes, resizes, changes layout or ends the workspace; `TakeControl` with a stale generation changes nothing; a displaced controller becomes an observer without replaying input; observer exports never delay the controller's; a fifth observer fails `limitExceeded`; a host without `observe` keeps the `writerBusy` flow |

**Recovery target, not a measured claim:** after a path becomes usable, warm
reattachment plus an 80×24 current screen completes within 3 seconds at p95
under 200 ms RTT, 5% independent loss, 2% reordering and 1 Mbit/s, over at least
100 recoveries.

## 14. Implementation gates and independent-development record

- **Gate 0, platform boundary:** dependencies, builds and the SSH, QUIC,
  snapshot and Keychain paths proven on every profile (A0).
- **Gate 1, first vertical slice:** one host and shell with full snapshots,
  semantic input, resize and reattach.
- **Gate 2, continuity:** A0–A13, A16, A19.
- **Gate 2a, shared frames, deltas, copy:** A21, then A20, then A22. Implemented
  2026-11-19; `paneFrames` and `mouseWheel` have been required since 2026-11-23.
- **Gate 3, profile completion:** SFTP, SSH fallback, tvOS and the watch
  companion (A14–A18).

RST message formats, state machines and fixtures are implemented in this
project. Mosh files, protobuf definitions and its prediction algorithm are not
reused, and its wire format is not targeted. This document is not a clean-room
certification. Version 1 is complete when every platform meets its §2.1 profile.

## 15. Connect to Mac

Connect to Mac pairs an iPhone, iPad or another Mac's Remote Hosts window with
the native Swiftty Mac app, then has the user choose a workspace. It changes
neither SMX/2 nor RST/1, nor the ownership and lease rules of
[attention.md](attention.md). Nearby Macs is enabled on iPhone, iPad and Mac,
camera scanning on iPhone and iPad, and pasting a code on every direct client
except tvOS. The watch companion is unchanged.

Decision IDs, as code comments cite them (reconstructed from those citations;
the source specification no longer listed them):

| ID | Decision | Section |
|---|---|---|
| D1 | A client connects through a temporary candidate, then attaches only to a workspace the user chose or explicitly created. | [§15.1.2](#1512-on-the-client-connect-to-mac), [§15.1.3](#1513-mac-to-workspace) |
| D2 | The Mac's Connect a Device panel shows connection details, a pairing code and foreground discovery, and changes nothing on the Mac. | [§15.1.1](#1511-on-the-mac-connect-a-device) |
| D3 | Discovery is a foreground `_swiftty._tcp` registration of the existing SSH endpoint, browsed with validated, bounded results. | [§15.3](#153-bonjour-discovery) |
| D4 | The pairing code is a bounded descriptor of SSH details and expected host-key fingerprints, never an authorization. | [§15.2](#152-pairing-code) |
| D5 | Local Network and Bonjour declarations, camera on the mobile client only, no multicast entitlement. | [§15.4](#154-permissions-and-packaging) |
| D6 | SSH and roaming use two addresses; an unreachable roaming endpoint is reported as its own stage. | [§15.5](#155-two-addresses-ssh-then-roaming) |

### 15.1 User flow

#### 15.1.1 On the Mac: Connect a Device

The Connect a Device panel (D2) shows:

- **Connection details:** SSH host, port and account. Wildcard and loopback
  addresses (`0.0.0.0`, `::`, `::1`, `localhost`, `127.*`) are refused, and a
  nondefault SSH port must be confirmed before it is shared.
- **Roaming endpoint:** the configured `advertised_host` and UDP `port` (§4),
  shown as configured, not verified.
- **SSH host keys:** fingerprints of `/etc/ssh/ssh_host_*_key.pub`. Only `.pub`
  files are opened and symlinks are not followed. With no readable supported
  key, no pairing code is offered.
- **Pairing code and discoverability:** the §15.2 descriptor as a QR code, and a
  `_swiftty._tcp` registration (§15.3) withdrawn when the user turns it off,
  edits the endpoint, closes the panel or quits.

Opening the panel creates no workspace, mints no grant and changes nothing on
the Mac: Remote Login, the firewall, `authorized_keys`, the agent and the
`roaming` section stay under explicit setup.

#### 15.1.2 On the client: Connect to Mac

The client offers Nearby Macs (§15.3), Scan Mac Code, Paste Mac Code and manual
entry. The camera runs only in the scanning sheet, and the pasteboard is read
only through an explicit Paste control.

Discovery and scanning produce a temporary host candidate (D1, D4). A candidate
saves and trusts nothing: it does not authenticate, create a workspace, acquire
a lease or detach the active terminal, and cancelling discards it. A code
requires the user to confirm it came from the intended Mac; a nearby name is not
proof of identity and never merges saved hosts.

Connecting proceeds in this order:

1. With a code, the key check precedes any credential request. If the trust
   store holds a key for that host and port that the code does not name, pairing
   is blocked without contacting the server. Otherwise a credential-free probe
   checks the presented key against the code, then against the trust store. An
   unknown key that matches still needs an explicit trust decision.
2. The stored key is the server's actual key, never the code's fingerprint. A
   changed key still blocks, and a code never replaces a trusted key.
3. The user signs in as usual.
4. The confirmed host is saved ([ssh-identity.md](ssh-identity.md)); pairing
   adds no stored password or pin. The account generation and record revision
   reviewed before pairing must still match after SSH closes; otherwise saving
   fails and the chooser does not open.
5. The workspace chooser opens (§15.1.3).

**Stale actions.** Host editors, row actions and choosers keep the account
generation, scope and record revision they reviewed. An account switch
(including away and back) or a changed target invalidates them: a replacement
record with the same UUID is never overwritten, created in, resumed or taken
over, and a refused save never reports success.

#### 15.1.3 Mac to workspace

Opening a saved host shows the workspace chooser (D1). It signs in (host-key
verification, then authentication) and lists workspaces from lease-free
metadata, each with its name, tab and pane counts, running panes, and control
state: not attached, shown on this device, controlled on the Mac, or controlled
by another device.

"Shown on this device" requires the active roaming screen's captured owner to
match the selected host UUID, account scope, normalized endpoint and remote
username. Reused UUIDs under another owner never suppress takeover confirmation.

| Action | Result |
|---|---|
| Choose a free workspace | Resume that session ID |
| Choose one held elsewhere | Confirm, then re-read metadata. If the service epoch and lease generation are unchanged, resume with the displayed generation as the expected lease; otherwise refresh the list without retrying. With `observe` (§7.7): open it as an observer with no confirmation; taking control later is confirmed for the generation then shown. |
| New Workspace | The only create request. An empty list offers it but never runs it automatically. |
| Cancel, refresh or dismiss | Closes the metadata connection and nothing else |

- Opening a workspace detaches the previous terminal and never ends its
  processes.
- A screen attaches according to its explicit intent. A retry reattaches the
  workspace that was granted, so a create is never repeated.
- Without an explicit choice, a screen resumes only a remembered workspace (§9)
  and otherwise creates nothing until the user chooses New Workspace. Resume
  Last Workspace resumes the exact remembered ID and never falls back to
  creating.
- An intent belongs to the terminal screen opened for it; closing the screen
  discards it.
- Deleting a saved host closes only a terminal with that host's captured owner.

### 15.2 Pairing code

The descriptor (D4) is shared by the Mac exporter and the client importer:

```json
{"hostKeys":[{"algorithm":"ssh-ed25519","sha256":"SHA256:<43 base64 chars>"}],
 "kind":"swiftty-host","name":"My MacBook",
 "ssh":{"host":"macbook.local","port":22,"username":"chris"},"version":1}
```

The decoder enforces:

- total input of at most 2,048 bytes;
- `kind` = `swiftty-host` and `version` = `1`;
- no unknown fields at any level;
- `host`: an LDH DNS name of 1–253 bytes, or an IPv4 or unscoped IPv6 literal.
  URLs, ports, user info, scopes and trailing dots are refused;
- `port`: an integer from 1 to 65535. Booleans and fractions are refused;
- `username`: a POSIX-style short name;
- `name`, if present: at most 64 characters of printable display text, with no
  controls, URLs or shell syntax;
- `hostKeys`: one to four distinct entries, each `ssh-ed25519` or
  `ecdsa-sha2-nistp256/384/521`, with a canonical unpadded `SHA256:` fingerprint
  of a 32-byte digest.

A fingerprint is the SHA-256 of the SSH public-key wire blob, never a QUIC
certificate or SPKI pin. Decoding makes no network request. A code holds no
passwords, private keys, RST tokens, session or workspace identifiers, commands,
helper paths or actions, and is not a bearer authorization. No URL scheme or
Universal Link is added.

### 15.3 Bonjour discovery

| Item | Value (D3) |
|---|---|
| Service type | `_swiftty._tcp`, a product identifier, not an assigned port or protocol |
| Domain | `local.` only; no wide-area registration or browsing, no NAT mapping |
| TXT | `txtvers=1`, `product=swiftty`; nothing else |
| Port | The Mac's existing SSH port, as chosen in the panel |

**Mac.** The registration opens no listener and starts no SSH or pairing server.

**Client.** One browse for the declared type runs only while Nearby Macs is
shown and stops on dismissal or backgrounding. Results are bounded:

- at most 256 candidates;
- TXT records of at most 512 bytes with the right product and version;
- the right type and domain;
- instance names of at most 63 bytes that sanitize to non-empty display text;
- records with the same raw name are grouped for display only; matching names
  are never proof of identity.

Choosing a candidate resolves only that one, on its own interface, and
supersedes any earlier resolution; late, superseded and withdrawn answers are
ignored. The result is the record's host name and port; the host name is
preferred over a transient address. The browser never scans other types, probes
a subnet, uses raw multicast, or connects by itself. It reports policy denial
only for `kDNSServiceErr_PolicyDenied`; an empty result says nothing about
permission.

### 15.4 Permissions and packaging

The declarations (D5):

- Every direct client and the Mac app declare `NSLocalNetworkUsageDescription`
  and `NSBonjourServices` = `[_swiftty._tcp]`. Only the mobile client declares
  `NSCameraUsageDescription`. The watch has no new permissions.
- No configuration requests `com.apple.developer.networking.multicast`.
- Manual entry and scanning do not bypass Local Network policy. Refusing the
  camera leaves paste and manual entry available. No camera frame is captured or
  stored.
- A permission-specific message appears only when the API reports a policy
  denial.

### 15.5 Two addresses: SSH, then roaming

A connection has two stages (D6):

1. **SSH** to the profile's host and port: verification, sign-in and the no-PTY
   bootstrap.
2. **QUIC** to the endpoint the authenticated grant names, which is the Mac's
   configured `roaming.advertised_host` and UDP port.

The two can differ: a `.local` or LAN `advertised_host` may be unreachable over
the route used for SSH.

- When SSH grants an attachment but the endpoint does not answer, the client
  reports a separate stage, "SSH connected; roaming endpoint unavailable", with
  the grant's `host:port`. It does not blame authentication, infer a firewall or
  permission problem from a timeout, or show tokens.
- The grant's endpoint is used as is, never replaced by the SSH host, a
  discovered host, or TXT or QR data. TLS pinning is unchanged. There is no
  multi-route selection.
- The ordinary SSH shell stays a separately labelled fallback, never presented
  as the resumed workspace.
- Connectivity is never tested by sending a create request.

### 15.6 Acceptance evidence

| ID | Criterion |
|---|---|
| T1 | Saved hosts round-trip; manual entry is unchanged |
| T2, T3, T5 | Browse results are validated, bounded and superseded correctly, and never act on their own |
| T4 | Advertising uses the chosen port and is withdrawn on every exit path |
| T6 | The pairing code round-trips within the §15.2 bounds |
| T7 | Key expectations are enforced before credentials, for new and known hosts |
| T8 | A failed pairing saves nothing; the camera runs only while scanning |
| T9–T11 | Listing and cancelling create nothing; selection resumes by identity; takeover is confirmed for the observed generation |
| T12 | An unreachable roaming endpoint is reported as its own stage |
| T13 | SSH and roaming work over a separately configured VPN route |
| T14 | Packaged plists and entitlements match §15.4 |

Device runs (2026-10-15) covered LAN pairing, camera scanning and a VPN route.
The Mac client's pairing flows have no UI-test run yet.

### 15.7 Exclusions

Excluded: a cloud device directory, a pairing server, automatic key
installation, network scanning, firewall or router automation, NAT traversal,
VPN integration, multi-route QUIC negotiation, and additional concurrent mobile
writers.

## Appendix A. Swiftty integration

This appendix defines the Swiftty integration and supersedes terminal- and
frontend-specific choices in the main sections. `§A.n` refers to it.

### A.1 Decision

Swiftty is the terminal engine and presentation foundation on every direct
client, with no second engine. The watch companion uses a separate SwiftUI view.

### A.2 Verified integration points

The engine core serves ordinary SSH parsing and authoritative host emulation,
and the existing frontends are extended. Engine snapshots are data to map into
RST/1, not a wire contract.

### A.3 The three terminal paths

#### A. Local macOS shell

A native view drives a terminal session with a local PTY. Its lifetime never
follows a remote connection; persistent remote sessions belong to the helper.

#### B. Ordinary SSH on direct-client platforms

SSH shell-channel output passes through a bounded byte adapter into a local
parser and renderer; native input is encoded locally and written to a bounded
SSH channel writer.

- Only terminal-session bytes enter this parser. Terminal replies return over
  the same session channel.
- View size changes propagate to both the local emulator and the remote SSH PTY.
- Enqueuing bytes is not a backpressure acknowledgment; consumption is bounded
  and serialized.

#### C. Roaming terminal on direct-client platforms

```text
gateway: worker-owned PTY output and parser/state
    -> SMX frame -> RST/1 frame (clipped to the RST/1 profile) -> QUIC
client:  complete validated frame -> ordered screen store -> native view
input:   client semantic input -> RST/1 input ledger
    -> server-side input encoder + tracked PTY writer
```

The roaming client is a presentation endpoint, not a second parser. It never
converts snapshots into synthetic ANSI or reconstructs hidden terminal state
from the visible grid. The host alone owns mode negotiation, inactive buffers,
query replies and input encoding.

#### D. Read-only watch companion

The iPhone app sends its latest observed, bounded status or opt-in preview over
WatchConnectivity to a SwiftUI watch view (§2.3). The watch enters neither
terminal backend, receives no RST frame, encodes no terminal input and opens no
host attachment.

### A.4 Required Swiftty adapter work

#### A.4.1 Frontend session interface

Frontends use a project-owned surface-backend abstraction instead of a concrete
terminal session. A backend:

- returns an immutable owned presentation frame, and signals a newer frame
  without queuing every historical one;
- accepts semantic committed text, key and paste events before terminal-byte
  encoding;
- submits requested columns and rows, keeping the authoritative resize revision
  distinct from local view geometry;
- performs selection and copy on the displayed frame without mutating the host
  terminal;
- states its capabilities (scrollback, search, mouse reporting, local PTY
  actions, SFTP), so unavailable actions are disabled, not implied;
- distinguishes temporary attachment failure from session exit.

Remote selection and copy cover the current viewport, and history only with
`copySelection` (§7.5). watchOS uses a read-only companion store, not a backend.

#### A.4.2 Export semantic screen data, not memory layout

The RST/1 screen is the multiplexer's shared frame under an `rstHeader` envelope
(§6), which the client maps directly to the engine's presentation frame. Export
rules:

- Copy complete grapheme text, cell widths/continuations and row-wrap
  information.
- Resolve palette and other table references into bounded semantic style values.
- Preserve cursor shape and visibility, reverse video, dimensions and revision
  identifiers.
- Copy only protocol-supported attributes, with a defined downgrade for the
  rest.
- Exclude pointers, object layout, GPU state, glyph-atlas coordinates, local
  selection and search highlights.
- Copy from an owned snapshot while its storage is valid and release it
  promptly, so a network stall cannot pin the renderer's snapshot pool.

#### A.4.3 Import snapshots through a validated public boundary

- Frames are imported through one supported builder for an owned presentation
  frame, never through exposed mutable storage.
- Validation precedes allocation and rendering: dimensions, cell/style counts,
  grapheme limits, widths and continuations, cursor bounds, colors, compression
  limits, attachment epoch, and screen/resize revisions.
- An import replaces the visible state atomically and preserves host row/cell
  layout. The client may change font size and request a resize, but never
  reflows the frame.
- Every imported frame is fully damaged.
- A client-local, monotonically increasing render generation complements wire
  revisions, so a reconnect never looks like an unchanged frame.

#### A.4.4 Intercept input before `onWrite`

In roaming mode, committed text, keys and paste go from the frontend straight to
RST/1 instead of through local encoding, and the host encodes each admitted
operation once with authoritative modes (§8). IME preedit stays a local overlay.
Local copy and app commands stay local.

### A.5 Host I/O and lifetime changes

A return from an asynchronous send does not prove the PTY accepted input. The
host uses an explicitly tracked PTY writer such that:

1. One serialized owner coordinates terminal state, the input ledger and PTY
   writes.
2. Every admitted operation is encoded once and keeps a byte offset through
   partial writes.
3. `InputAck` advances only after the PTY accepts the whole operation or its
   resize completes.
4. Terminal-generated replies join the same ordered writer, are never mistaken
   for user input, and are not echoed to the client.
5. A warm retry cannot reapply an accepted prefix, and an I/O error is never
   reported as success.
6. The session registry owns the shell, emulator and ledger across attachment
   changes.

Snapshot capture, compression and network sends stay off the terminal owner and
the UI executor. Headless operation needs no native view or Metal device.

### A.6 Platform and packaging decision

All Apple profiles are in scope at a 27.0 minimum under §2.1–§2.4. Linux and
Windows are deferred.

#### A.6.1 Shared code and dependency boundaries

Packages follow §2.2. The host depends only on macOS code, and the watch
companion only on its bounded model. tvOS needs its own frontend.

#### A.6.2 Platform adapters

Each client adapts input, document access and lifecycle to its platform (§2.3,
§9). The Mac client is Swiftty.app's Remote Hosts window on the AppKit terminal
surface, with Mac sleep, window-close and quit handling; its remote terminals
never reuse the local PTY path and do not depend on the local gateway. The watch
needs no new RST message or host observer API.

#### A.6.3 Lifecycle, files, and release evidence

SFTP applies only to full clients (§10). Support is claimed only after each
destination passes its gates (§2.4). Configuration, credentials, lifecycle, SFTP
and RST/1 stay outside the engine core, and the macOS helper is the sole server
target.

### A.7 Safety and independence

- Remote clipboard writes, remote URL/file actions and unnegotiated terminal
  side effects are disabled behind a policy gate (§12). Local user-initiated
  copy stays available.
- RST frames are authenticated and validated before import. A trusted SSH
  identity does not make malformed dimensions, grapheme references or compressed
  payloads safe.
- RST/1 stays independent of Mosh (§14). Redistribution rights and third-party
  notices must be established before release.

### A.8 Scope retained from the main specification

This appendix changes no trust, authorization, input-ordering, retention, SFTP,
scheduling or memory-bound rule of the main sections, and all §13 tests are
retained.

### A.9 Integration acceptance gates

| Gate | Required outcome |
|---|---|
| Platform build | Every profile builds and runs at 27.0 (A0, §2.4) |
| Plain SSH | Bidirectional shell I/O, query replies, resize, clean exit, bounded buffering |
| Snapshot round-trip | Export/import preserves cells, widths, colors, wraps, cursor and attributes |
| Frame loss | Skipped revisions leave no stale rows |
| Input mapping | Software and hardware keys, IME commit and bracketed paste work in shell/vim/less/tmux |
| Input acknowledgment | No duplicated prefix or premature acknowledgment under short writes and disconnects |
| Resize races | Stale frames never restore old geometry |
| Session lifetime | Destroying a client view or connection leaves the host session alive |
| Safety policy | Remote clipboard/URL actions disabled; malformed snapshots rejected before rendering |
| Resource behavior | A blocked network exhausts no snapshot, UI, terminal or input bound |
| SFTP independence | Transfer bytes bypass terminal parsing; tvOS/watchOS expose no SFTP |
| Platform input and lifecycle | A17 passes |
| Watch companion | A18 passes |
| Cross-platform ownership | A19 passes |

### A.10 Minimal delivery order

Ordinary SSH on each frontend, then an in-process export/import round trip, then
the host with tracked PTY writes and RST/1 attachment, then SFTP and the watch
companion. Staging removes no platform from scope.

## Evidence boundaries

External standards establish existing behavior only: QUIC ([RFC
9000](https://www.rfc-editor.org/rfc/rfc9000), [RFC
9001](https://www.rfc-editor.org/rfc/rfc9001), [RFC
9002](https://www.rfc-editor.org/rfc/rfc9002)), SSH channels ([RFC
4254](https://www.rfc-editor.org/rfc/rfc4254)) and the SFTP v3 draft, which is
not a final RFC. RST names, schemas, limits, scheduling and acceptance targets
are original to this project. The Mosh paper contributed ideas only; no Mosh
source, tests, protobuf definitions or wire format were consulted or reproduced.
