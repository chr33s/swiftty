# Unified service, attention inbox and deep links

One durable SwiftMux service owns every shell and serves it over local XPC and
remote RST/1 roaming, with the OSC 7501 attention inbox and deep links on top.
§6 and §7 specify OSC 7501 program status and OSC 7577 program resume. See also
[swiftmux.md](swiftmux.md) and [roaming.md](roaming.md).

Status: implemented, 2026-10-10; link routing is untested on devices
([§5](#5-verification)).

## 1. One service, two transports

The durable topology ([durability.md](durability.md)) is the only owner of
shells and PTYs (guardian) and terminal state (per-workspace workers). The
gateway serves local clients over authenticated per-user XPC and remote clients
over SSH bootstrap plus QUIC RST/1. The RST/1 host runs in the gateway process
and never spawns shells.

- Losing a client or network path never ends a shell the service owns.
- A workspace has at most one interactive writer, whatever the transport.
- Remote clients attach to existing workspaces; they never start a duplicate
  PTY.

### 1.1 Roaming configuration

Roaming is on when config.jsonc has a `roaming` section. `bind_address` and
`advertised_host` are required; `port` defaults to 51222. The gateway reads the
section at launch only, and sessions survive its restart. An invalid or
unreadable file disables roaming, never native control. With roaming on, the
agent never idle-exits and starts at login. The owner-only state directory
(`…/SwiftMux/roaming`, mode 0700, or `state_directory`) holds the control socket
and QUIC TLS identity; config.jsonc holds no key material.

### 1.2 Bootstrap helper

`swifttyd` is the fixed, no-PTY helper sshd runs; it refuses root and owns no
sessions. `swifttyd bootstrap --stdio` reads one length-prefixed request
envelope, relays it to the service's control socket and writes exactly one
response envelope, treating `create`, `resume`, `list`, `terminate` and the
lease-free `attention` (§3.6) alike. `swifttyd status` sends `list` to report
whether roaming is available.

### 1.3 Identity mapping

| RST/1 | SwiftMux |
|---|---|
| `SessionID` (16 bytes) | `WorkspaceID` (UUID bytes) |
| Grant `serverInstanceID` | `MuxService.instance` (the one service epoch) |
| Displayed screen | Active pane of the workspace's active tab |

A grant's session ID is the authorized workspace ID. `list` returns the
service's workspaces, most recent first.

### 1.4 In-process SMX client

Each RST/1 attachment is an in-process SMX client under the same lease, fencing
and input-ledger rules as XPC clients; its lease records
`LeaseHolder{transport: .remote}`. It cannot subscribe to frames. Its screen
exports include every byte parsed before them, even final output after exit.
With `observe` ([roaming.md §7.7](roaming.md)), an attachment that
names `role: observer` is instead an observer ([swiftmux.md §3](swiftmux.md)):
it holds no lease, records no `LeaseHolder` and admits no input.

### 1.5 Roaming session (`RoamingSession`)

`RoamingSession` holds the RST/1 side of one workspace, not the shell.

- **Attach order:** fence the previous RST/1 attachment; release its lease once
  in-flight input is answered; request `attach`; send `Attached` and a full
  snapshot. A superseded attach fails `staleEpoch` and returns any lease it got.
- **Takeover** needs a resume with `takeover: true` or `target.expectedLease`:
  on `leaseHeld` the session calls `takeover(expectedLease:)` with that value,
  else the generation it just listed. A moved generation, or neither option,
  fails `writerBusy`.
- **Focus:** a `target.pane` in the workspace is focused once the lease is held.
  Takeover and focus apply to the first successful attachment only, not to
  reconnects with the same token.
- **Endings:** another frontend's takeover fails the attachment `writerBusy`
  (with `observe`, it is demoted to an observer when a slot is free;
  [roaming.md §7.7](roaming.md)); an ended workspace sends
  `terminated`; an active-pane exit sends `sessionExited`, then the final
  screen.
- **Input:** operations reach the pane one at a time in ledger order, whole or
  not at all, never twice. Admitted operations count against the 64 KiB limit;
  an empty ledger always admits one. A new writer never replays the old writer's
  unsent operations. If the pane is gone, admitted operations are retired and
  acknowledged, never written to another pane. `resourceLimit` and stale-layout
  errors are retried after 20 ms; any other refusal retires that operation only.

### 1.6 Grants and retention (`SessionRegistry`)

- **Create:** one pane with `remainOnExit`, running a login shell.
- **Resume:** any existing workspace. It issues a fresh token, revokes the old
  one and keeps the writer only if the client names the current writer.
  `takeover` and `target` apply to that credential's attachment only. The
  same grant may attach as an observer ([roaming.md §7.7](roaming.md)), which
  takes no lease.
- **Attention** (§3.6) creates no grant and needs no session. **Terminate** ends
  the workspace.

Grants expire independently of shells:

| Grant state | Expiry | Effect |
|---|---|---|
| Reserved, never attached remotely | 60 s | Grant revoked; workspace ended only if this host created it and no local frontend ever attached |
| Detached | 24 h | Grant revoked; the workspace keeps running |
| Exited (shown pane) | 5 min | Workspace ended only if this host created it and every pane exited |

An attached entry is never swept, and a failed workspace list decides nothing.
"Exited" tracks the shown pane. A removed entry leaves its revision floor (up to
1,024 kept), so a later resume starts above it. An older host rejects
`attention`.

### 1.7 Launcher descriptors

`PaneLauncher` moves an `openpty` or `pipe` result of fd 3 or 4 to fd 5 or above
before spawning, so the child's fds 3 and 4 are never closed or wrong.

### 1.8 QUIC pin

- Each grant carries `serverSPKISHA256`: lowercase hex SHA-256 of the DER
  SubjectPublicKeyInfo as encoded in the agent's TLS certificate, beside
  `serverCertificateDER` and `serverCertificateSHA256` in the SSH-authenticated
  bootstrap.
- In the TLS verify block the client requires the SPKI hash to match and the
  leaf to equal the delivered certificate byte for byte. `Attach` with the
  resume token follows the handshake, so a changed pin fails closed
  (`pinMismatch`) before the token leaves the client. Any rotation needs a fresh
  grant over SSH.
- A present pin must be 64 lowercase hex digits matching the delivered
  certificate's key, or the grant is refused before connecting. Without one
  (older hosts) only the exact certificate is checked.
- The host checks hourly and renews within 3 days of a 30-day certificate's
  expiry, restarting the listener on the same port. New grants pin the new key;
  attached clients are disconnected once.

## 2. Leases, takeover and input (SMX additions)

New error codes: `leaseHeld`, `staleRevision`, `inputGap`.

### 2.1 Per-workspace lease

- A workspace has at most one lease, a client at most one. Attaching a held
  workspace fails `leaseHeld`.
- Each grant increments the lease generation. `WorkspaceSummary` carries
  `leaseGeneration` and `leaseHolder{transport, frontend, since}`.
- `takeover(selector, expectedLease:)` needs the current generation, else
  `staleRevision`. The old holder is fenced first: its pastes close, its
  attachment ID admits no input and it receives `detached`.
- `switchWorkspace` moves a lease only to an unheld workspace.
- `detachActive` releases every lease and notifies the holders.

### 2.2 Metadata without a lease

`observeWorkspaces(Bool)` returns the workspace list, then pushes `workspaces`
events on every change, lease changes included, and never resizes panes. The
inbox commands (§3.4) need no lease either.

### 2.3 Input ledger

- **Sequences:** `InputRecord.sequence` is per attachment, from 1, rising by
  one, reset on each `attached` reply. An in-order record consumes its sequence
  whatever the outcome; a lower one is acknowledged again, not rewritten; a gap
  fails `inputGap` and consumes nothing.
- **Selectors:** an empty name never matches; an exact name wins; else 8 or more
  hex digits are an ID prefix that must match exactly one workspace. Rename
  refuses a name in use.
- **Paste:** `MuxInput.paste` is at most `maxPasteChunkBytes`, admitted or
  refused whole. A `pasteEnd` naming another pane fails `invalidRequest`.
  `pasteCancel(id:)` closes the bracket and frees input credit; the outcome is
  `partial` if any byte reached the pane, else `aborted`.
- **Frames:** unacknowledged frames plus reserved captures (each at most
  `maxFrameBytes`) stay under `pendingFrameBudget`. Leases take turns. A capture
  for a resubscribed pane is dropped.
- **Other:** a launch completing during quiesce fails `quiescing`; a scroll
  beyond the history plus the maximum grid is refused.

## 3. OSC 7501 attention inbox

The inbox consumes the program status of [§6](#6-osc-7501-program-status):
status only, never an approval channel, its text untrusted.

### 3.1 Engine

Every pane has program status enabled with `programStatusCapacity` 64 (clamped
to 64–256). A pane publishes once per read turn, so the store keeps a bounded
journal of the turn's transitions: `.report(record)`, `.removed([ids])` and
`.reset` (RIS), with a `truncated` flag. An overflowed journal keeps only a
`.reset`, if one happened. A pane gets a new `TerminalEpochID` at creation and
at every RIS; a batch containing a reset is split there. The final status is
published before `.finished`.

### 3.2 Reducer (`MuxAttention.AttentionInbox`)

`AttentionInbox` tracks, per occurrence, seen, snoozed and a resolution (`open`,
`resolved`, `superseded`, `reviewed`, `paneExited`), and keeps at most one open
failure and one open result per source.

An item is identified by `AttentionSource` (`serviceEpoch`, `pane`,
`terminalEpoch`, `recordPath`, `recordIncarnation`) plus an `OccurrenceID`,
never by program name or message. Recreating a removed path makes a new source.
A new terminal epoch resolves the old epoch's records.

| Transition | Result |
|---|---|
| `blocked` (permission/question/auth) | New `needsYou` occurrence |
| `blocked` again, or progress | Same occurrence updated; no duplicate |
| `blocked → working` | Occurrence resolved |
| `blocked → working → blocked` | Second, distinct occurrence |
| `error` | Unreviewed failure retained |
| `done → working` | Current status is working; the latest result stays open |
| Prompt, exit, clear, RIS | Protocol lifecycle applied (§6.2); silence alone resolves nothing |
| Pane exit | Final status reduced first, then open items become `paneExited` |

- Every transition is reduced before coalescing.
- `markSeen` never resolves. `markReviewed` applies to failures and results only
  and throws for a request. An acknowledgement must match every field of the
  `AttentionReference`.
- `snooze` runs until a wall-clock date. A superseded expiry timer must not
  expire a later snooze. Expiry publishes an inbox update.
- `needsYou` counts distinct sources with a current unsnoozed request or an
  unreviewed failure; `results` counts open results.
- Pages hold at most 100 rows, with an opaque cursor; sections are `needsYou`,
  `results` and `all`. A page capacity of zero fails page requests with
  `resourceLimit`; counts and exact-reference commands still work.
- Caps: 64 records per pane; 16 MiB of decoded status text, each item charged
  its text plus 256 bytes. Eviction takes resolved history, then the oldest
  results, then the oldest failures. Up to 256 resolved occurrences are kept, so
  a stale reference answers `stale`, not `missing`.

### 3.3 Service (`InboxHub`)

- The reducer is fed from every pane event, with or without clients;
  `paneExited` runs before a pane is cleaned up.
- Updates are flushed 16 ms after a change as
  `MuxEvent.inbox(InboxUpdate{revision, counts, changed, removed, resync})`.
- At most 16 subscribers, each acknowledging with `inboxAck(revision:)`. One
  with 64 unacknowledged updates is skipped; once caught up it gets one update
  with `resync: true`.
- Inbox subscriptions are independent of frame subscriptions and leases.

### 3.4 Commands (no lease)

| Command | Reply |
|---|---|
| `subscribeInbox(Bool)` | initial `inbox(InboxPage)` when enabled; `ok` when disabled |
| `inbox(InboxQuery)` | `inbox(InboxPage)` |
| `locateAttention(ref)` | `attention(AttentionLocation)`: availability, item, workspace, tab, pane, `leaseHeldElsewhere` |
| `markSeen(ref)` | `ok` |
| `snooze(ref, until:)` | `ok` (nil `until` clears the snooze) |
| `markReviewed(ref)` | `ok` (refused for a request) |

`AttentionLocation.availability` is `available`, `stale`, `paneExited` or
`missing`. Enabling a subscription commits only after its initial page succeeds.
Disabling is idempotent.

### 3.5 Native macOS UI: one inbox

The native app has one inbox, shared with the roaming clients (§3.6), listing
this Mac beside every saved remote host, keyed by
`(host, service epoch, occurrence)`:

- This Mac is read through the gateway (§3.7) and never prompts. Remote hosts
  are reread on display only when last read that way over 60 s ago, never
  prompting for a password; an explicit refresh rereads every host.
- Before the inbox or Remote Hosts window is first used, the app touches neither
  the Keychain nor CloudKit.
- Every window shows the same view and badge; a worker's inbox update triggers a
  coalesced (100 ms) reread of this Mac.
- Untrusted text is shown as plain text, never markup or links. Showing an item
  marks it seen once, never resolving it. Actions go to the entry's own host. A
  failing host shows its own reason; the others still list.
- Opening follows the entry's link (§4.3) and never types into the pane.

### 3.6 Remote inbox (SSH bootstrap)

Remote clients read the inbox over the SSH bootstrap channel, not RST/1, with no
attachment or lease.

- `BootstrapRequest(operation: .attention, attention:)` carries one
  `AttentionRequest`: `workspaces`, `inbox(InboxQuery)`, `locate(ref)`,
  `markSeen(ref)`, `snooze(ref, until:)` or `markReviewed(ref)`. A missing
  payload is refused as `malformed`.
- `BootstrapResponse.metadata(HostMetadata)` carries `serviceEpoch` plus the
  workspaces (with lease generation and holder), an inbox page or a location.
  `leaseHeldElsewhere` reports any holder.
- On a durable host `serviceEpoch` is the guardian incarnation; items name their
  worker's epoch and are routed as in §3.7. Host and client declare this with
  the optional `referenceEpochs = true`. A durable host refuses `inbox` and
  `locate` from a client without it as `unsupportedVersion`. Against a host
  without it the client keeps the host-wide epoch check, and a link to an item
  of another epoch stays `missing(serviceRestarted)`.
- An inbox page is re-queried with half the row limit until the response fits
  the 64 KiB bootstrap envelope.
- `resume` accepts `target: ResumeTarget{pane, expectedLease}` (§1.5). Replacing
  the device's own attachment is not a takeover.
- Background refresh never prompts. There is no push delivery.

### 3.7 Gateway attention requests (native control)

The durable gateway answers
`GatewayControlCommand.attention(GatewayAttentionRequest)` without a lease,
across every workspace's worker:

| Request | Reply |
|---|---|
| `inbox(InboxQuery)` | `inbox(InboxPage)`: one page merged across workers, newest first, with a next cursor |
| `locate(ref)` | `location(AttentionLocation)`; `missing` when no worker holds the reference's epoch |
| `markSeen(ref)`, `snooze(ref, until:)`, `markReviewed(ref)` | `acknowledged`; `notFound` when no worker holds the epoch |

- **Routing:** each worker has its own service epoch, kept across live
  migration. A reference goes only to the worker of its epoch, over a lease-free
  observer client reused only while its worker is the workspace's current
  authority.
- **Slow workers:** each worker gets at most 5 seconds. One that is late or
  cannot answer counts as not holding the reference and is left out of a merged
  page.
- **Merged paging:** a merged page takes the newest head (`createdAt`) across
  workers; leftovers stay in a gateway-held position named by the opaque next
  cursor. Re-reading a cursor, even with a smaller limit, gives the same
  continuation. At most 64 positions are held, each for 5 minutes. An unknown
  cursor, or one of another section, is `invalidRequest`. Counts sum across
  workers.
- **Revision:** the gateway's own counter, advancing when the (worker authority,
  worker inbox revision) vector read for a first page changes. Every page of a
  listing carries its first page's revision and counts.
- **Live upgrade:** a client sends `attention` only to a gateway advertising
  `.attention` in its welcome features; otherwise it sends nothing and fails
  `incompatibleVersion`, shown as `unavailable`.

## 4. Deep links and navigation

### 4.1 Typed destination (`MuxNavigation`)

`AttentionDestination` holds `localHostProfileID`, `serviceEpoch`,
`workspaceID`, `tabID?`, `paneID`, `terminalEpoch`, `recordPath`,
`recordIncarnation`, `occurrenceID` and `intent` (`review`, `result` or
`reveal`). `recordPath` follows the OSC 7501 ID grammar and limits
([§6.1](#61-framing-and-fields)); the empty string is the root record.

`AttentionLocator` is an opaque, non-secret encoding of a destination: a
versioned binary record of IDs only, as base64url, at most 336 characters.
Decoding rejects unknown versions, intents or flag bits; wrong lengths; trailing
bytes; padding; non-canonical spellings; and invalid paths. It is not a
credential: it holds no endpoint, hostname, username, password, key, token,
terminal output, message text or command.

### 4.2 URLs (`AttentionLink`)

Two forms are accepted: `swiftty://attention/open?ref=<locator>`, and
`https://<domain>/a/<locator>` where `<domain>` is in the app's
`SwifttyAssociatedDomains` (empty by default).

Everything else is rejected, including any other scheme or domain; links over 2
KiB; non-printable characters; user info, a port (even an empty one) or a
fragment; an extra or repeated query parameter; and an extra path component. A
link never supplies an endpoint to connect to.

### 4.3 Navigator (`AttentionNavigator`)

A main-actor state machine with states `idle`, `rejected`, `needsHostSelection`,
`connecting`, `unavailable` (with retry), `ready`, `stale`,
`missing(serviceRestarted | notFound)`, `paneExited`, `confirmTakeover`,
`opening` and `opened`. In order:

1. Validate the link (§4.2).
2. Resolve the host only from the recipient's configured hosts, or ask the user
   to choose one of them.
3. Connect, then check the service epoch before any lookup. A different epoch is
   `missing(serviceRestarted)` and never redirects to another item.
4. Locate without a lease. Any reply that is not the exact occurrence and pane
   is refused.
5. Open with a plain attach first. If the lease is held elsewhere, offer a
   takeover tied to the lease generation the user saw, and offer again if it
   moved. Never take over silently.
6. Otherwise show the outcome: `paneExited` shows the retained result; offline
   is `unavailable` and retryable.
7. Mark only the linked occurrence seen, at most once, after the user views it.
   A newer link cancels an older one.

### 4.4 Platform routing

Setup steps: [../swiftmux.md](../swiftmux.md). Rules:

- Universal Links are off unless `SWIFTTY_LINK_DOMAINS` is set: without it
  `SwifttyAssociatedDomains` is empty and only `swiftty://` links are accepted.
- The `apple-app-site-association` file's `components` exclude `/a/*/*`, any
  query and any fragment before including only `/a/?*`. The file only selects
  which URLs reach the app; every app validates each link itself (§4.2).
- A link naming this Mac's per-install host ID resolves through the gateway
  (§3.7); one naming another host resolves through the saved remote hosts, or
  asks for one. An invalid link is rejected without contacting anything.
- Roaming clients resolve links over the bootstrap channel (§3.6). tvOS accepts
  only `swiftty://` and Handoff.
- watchOS shows redacted summaries, with message text hidden by default. A
  handoff (activity `dev.swiftty.attention.open`) carries only a locator and
  never grants a lease or sends input. A summary batch holds at most 20
  summaries and 32 KiB; the watch re-applies the redaction limits and drops
  locators that do not decode.
- Companion wire version 3 requires a publisher UUID and a UInt64 publication
  revision on contexts and replies. Versions 1 and 2 are rejected, as are
  publications older than the watch's retained watermark.

## 5. Verification

Verified with `mise exec -- swift test`, 2026-10-10:

| Scenario | Criterion |
|---|---|
| 12, 13, 15 | Reducer transitions give the occurrences of §3.2 |
| 14 | Status reported with no client connected is listed after reconnect |

Open: no simulator or device has run link routing, and no real domain has served
an association file.

## 6. OSC 7501 program status

The terminal core owns validation, state, lifecycle and support replies;
embedders own presentation, acknowledgment, permission UX, aggregation and
transport routing (SwiftMux: §3). Status is distinct from OSC 9;4 progress, is
never persisted into a new process and is never approval. Terminal output is
untrusted: it cannot draw approval state, open URLs, set the clipboard or
trigger UI actions. Scope, backend, expiry and cleanup state come from service
state, in UI that terminal output cannot imitate
([shell.md §11.3, §11.5](shell.md)).

### 6.1 Framing and fields

```text
ESC ] 7501 ; ? ST
ESC ] 7501 ; key=value:key=value... ST
```

Accept BEL or ST across arbitrary input chunk boundaries. Apply only complete,
validated commands from a dedicated bounded capture path. An over-limit report
is discarded in full, never applied as a truncated prefix.

| Limit | Bytes/count |
|---|---:|
| Whole sequence, including framing/terminator | 4096 bytes |
| Key | 16 bytes |
| ID / segment / depth | 128 bytes / 32 bytes / 8 segments |
| `app` | 32 bytes |
| `title`, encoded / decoded | 256 / 192 bytes |
| `msg`, encoded / decoded | 2732 / 2048 bytes |

- `state` is required and case-sensitive: `idle`, `working`, `done`, `blocked`,
  `error` or `clear`. A missing or unknown state rejects the report. `clear` is
  a mutation, never a retained state.
- An omitted `id` addresses the root (`""` in the API). Non-root IDs are
  slash-separated nonempty `[A-Za-z0-9_.+-]` segments. An invalid ID rejects the
  whole report, clears included, and never falls back to root.
- Whitespace around keys and values is trimmed before validation; a spaced `id`
  keeps its scope and never becomes an omitted ID.
- `progress` is decimal 0–100 for `working`/`blocked`; invalid values are
  absent. `kind` applies only to `blocked`: `permission`, `question` or `auth`;
  unknown values are absent. `app` uses the segment character set.
- `title`/`msg` are standard-alphabet Base64, padded or unpadded, decoding to
  bounded valid UTF-8. Empty values are absent. Invalid decoded text, C0/DEL/C1
  controls and field-limit violations reject the report before any mutation.
- Keys use lowercase ASCII letters; value bytes use `[A-Za-z0-9_.,+/=-]`.
  Unknown keys and individually malformed pairs may be ignored; applicable
  repeated keys use the last value, subject to whole-report validation.

Decoded text stays untrusted: never execute it or interpret it as markup. Other
format characters survive decoding; trusted UI must strip or isolate
bidirectional controls (U+200E/F, U+202A–202E, U+2066–2069).

### 6.2 Store and lifecycle

The authoritative `ProgramStatusStore` lives in `TerminalState`, independent of
rendering-surface lifetime. Commands and lifecycle operations apply in session
stream order.

- **Records:** one per ID, root included, ordered least recently updated first.
  A report replaces the whole record; omitted fields disappear. A child needs no
  stored parent; `app(for:)` resolves its nearest ancestor's app, then root.
- **Clear:** root clear removes all records. Child clear removes its exact ID
  and descendants whose prefix is followed by `/`: clearing `build` removes
  `build/test`, never `builder` or `other/build`.
- **Capacity:** 256 records; insertion evicts the least recently updated, and
  updating an ID moves it to newest.
- **Revision:** observable mutations increment the store revision; invalid and
  no-op commands do not. It saturates at `UInt64.max`; consumers then compare
  records or use change notifications.

| Event | Required effect |
|---|---|
| Genuine new prompt (OSC 133 A or equivalent) | Remove `idle`, `working`, `blocked`; retain `done`/`error`. Continuation/redraw markers are not command boundaries. |
| RIS/full reset | Clear all records before publishing reset completion. Soft reset preserves them. |
| Process/session exit | Remove transient records; retain existing `done`/`error`, never infer either from the exit code. PTY sessions do this automatically; external transports call `programExited()`. |
| Disable consumption | Ignore reports/queries, send no support reply and clear retained records. |
| Capture reconstruction | Explicit `resetForCapture()` preserves records; `continueStream(from:)` restores parser/status state in order. Ordinary RIS still clears status. |

### 6.3 Consumer and reply contract

`ProgramStatusRecord` and `ProgramStatusSnapshot` (ordered `records`,
`revision`) are immutable, `Sendable` and `Equatable`.

- Consumption is enabled explicitly, with
  `SessionConfiguration.programStatusEnabled` or `setProgramStatusEnabled(_:)`.
- A new consumer can read `TerminalSession.programStatusSnapshot` at once.
  `onProgramStatusChange` publishes after mutation, including status-only
  updates without cell damage. Presentation may coalesce, but mutations must not
  be skipped or reordered.
- An enabled support query receives `OSC 7501 ; ?` with its matching BEL/ST
  terminator; reports generate no reply. Replies go through `onTerminalReply`,
  distinct from keyboard and paste input; without it they fall back to
  `onWrite`, and a PTY replies directly to its child. Embedders needing
  provenance must install the callback and route replies to the originating
  pane, including tmux control-mode topologies.
- Replies and snapshots must work without a surface.

### 6.4 Required coverage

Tests cover every field and ID rule, each limit boundary (whole sequence ±1
included), all split boundaries, every rejection, disabled consumption, the
store and lifecycle rules in stream order, publication without a surface, and
BEL/ST reply provenance.

## 7. OSC 7577 program resume

A pane that is still running is reattached. This sequence is only the command a
program asks SwiftMux to start after that process is gone (reboot, logout or
guardian death), through a saved layout ([durability.md §12.2](durability.md)).
It never execs in a live pane or restores terminal modes, shell state or the
earlier process.

The report format is the Program Resume Protocol, draft 0.5
(<https://www.superlogical.com/rex/docs/build/program-resume>): `OSC 7577`
key=value pairs ending in `mac`, terminated by BEL or ST. Swiftty's choices
follow.

### 7.1 Token

- Each pane launch creates a new token and sets `OSC7577_TOKEN` in the first
  process's environment: 43 characters from `SecRandomCopyBytes`, base64url
  without padding (`[A-Za-z0-9_-]`).
- A token already in the launch or service environment is removed and not
  reused. Two panes never share one.
- Worker replacement keeps the token: it is checkpoint section 16 with the
  accepted records, omitted when the pane has none. The saved layout never holds
  it.
- No token means every report is ignored. There is no query and no reply.
  Support is not a promise that a command will run.

### 7.2 Reports

- **MAC and time first.** Verify both before any other field. The MAC is the
  lowercase hex SHA-256 of the bytes before the final `:mac=`, one `:`, and the
  token. A report is ignored when it fails the MAC, has no parsable time, is
  outside a 60-second window of the terminal clock, or is earlier than the last
  report accepted for that pid. An ignored report changes nothing; neither does
  one the parser did not receive whole.
- **Limits.** An accepted sequence is at most 8192 bytes including `ESC ]`,
  `7577` and the terminator, with at most 64 `argv` elements. A longer sequence
  is ignored and the earlier record stays. An `argv` whose UTF-8, counted as
  saved launch commands are counted, exceeds 4 KiB is rejected.
- **Strict parsing.** After the MAC and time pass, a report is rejected for a
  malformed pair, a repeated key, a value that does not fit its key, a missing
  required key, a bad base64 element, or decoded text that is not UTF-8 or
  contains a control character. `?` is ignored.
- **Keys.** Swiftty implements `pid`, `time`, `argv`, `cwd`, `clear`, `need` and
  `mac`. Unknown keys are ignored unless `need` names one Swiftty does not
  implement, which rejects the report. Exactly one of `argv` and `clear` is
  present. The first `argv` element is a bare name not starting with `-`, or an
  absolute path. `cwd`, when present, is an absolute path.
- **Rejection** removes that pid's record. A pid that does not fit `pid_t`
  removes nothing.
- **Records** are keyed by pid, at most 64 live per pane. RIS, DECSTR and every
  other terminal sequence leave them in place. `clear` removes that pid only. A
  program must not send `clear` because the terminal is going away; Swiftty
  still honors a `clear` it receives.

### 7.3 Which record a pane keeps

A record is usable when its pid is alive, runs as the service's user, has the
start time captured when the record was accepted, and is the pane's root process
or a descendant of it. The record closest to the root wins. Records that are not
ancestors of one another produce no resume command.

Two clocks stay separate:

- **Record hold.** A pid that exits without `clear` keeps its command for 2
  seconds while the pane's root process is alive, even if a descendant is still
  alive; then the command is dropped. Once the pane's root has itself exited,
  the last command stays, with no 2-second limit.
- **Layout exit hold.** The saved layout's exit hold
  ([durability.md §12.2.5](durability.md)) decides whether logout may shrink the
  layout; it never chooses this command.

### 7.4 Reopen command

- The worker publishes one reopen command: the chosen argv and, when the program
  sent `cwd`, that directory, marked required.
- The saved layout stores that command, plus the launch argv and the resume argv
  for older readers. It stores no pid, token or environment.
- The gateway copies the reopen command for a slot the user chose and does not
  choose again. A record written before reopen commands existed uses the resume
  command when it is runnable, otherwise the launch argv.
- Leaving the slot unchosen starts a login shell, as does automatic reopen.
- When the named directory does not exist at launch, the slot starts a login
  shell and the pane is labelled with the saved-directory fallback. The command
  is not started in home.
