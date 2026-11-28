# Durable SwiftMux sessions

The SwiftMux host is split into a stable per-user guardian (processes and
ordered PTY I/O), one worker per workspace (workspace semantics and terminal
state) and a restartable gateway. This spec defines that split and three
independently releasable capabilities: update durability (A), planned worker
replacement (B) and saved layouts (C). It builds on [swiftmux.md](swiftmux.md),
[roaming.md](roaming.md) and [attention.md](attention.md).

Status: implementation in progress as of 2026-11-21; signed helper feasibility
verified; production durability capabilities not yet enabled.

## 1. Decision and intended outcome

1. **Update durability (A).** App and gateway updates or restarts preserve
   running sessions. Existing workers keep their pinned build; new workspaces
   may use the new one. No checkpoint or replay journal.
2. **Planned worker replacement (B).** A compatible worker hands complete
   terminal state to its successor during a bounded pause, preserving shells and
   jobs. It uses an on-demand in-memory checkpoint and a fenced activation
   transaction, and is not crash replay.
3. **Saved layouts (C, [§12.2](#122-saved-layouts)).** A workspace lost to
   guardian death, logout or reboot can be reopened as a new workspace with the
   same layout and fresh shells.

A and B add no journal, periodic checkpoint, session database, synchronous disk
commit or pre-copy. C's store is written asynchronously by the gateway, off the
PTY I/O, command-admission and migration paths.

### 1.1 Scope and guarantees

| Event | Guarantee |
| --- | --- |
| Client disconnect, frontend update | Shells and workers continue; reattach |
| Gateway restart, crash or update | Surviving workers are discovered; the same sessions resume |
| New worker build installed | Existing workers keep their build; new workspaces use the new one. With B, compatible live workspaces may migrate |
| Candidate fails before release (B) | The unchanged old worker resumes under fresh authority |
| Active-worker crash, or candidate crash after release | Guardian retains processes; workspace unavailable; no terminal recovery |
| Guardian death, logout, reboot | Sessions are lost and marked so. With C, saved layouts reopen with fresh shells |
| Explicit End | Terminates only the authorized target, also during migration |
| Sleep/wake | Sessions survive if the OS retains their processes |

Never claim exactly-once command execution, zero interruption or recovery of a
shell whose terminal state is gone, and never replay uncertain input
automatically.

### 1.2 Implementation boundaries

- Gates are independent ([§11](#11-delivery-and-acceptance-gates)): A0 → A1 →
  A2, then B0 → B1; C follows A2 and needs neither B nor
  [§12.1](#121-exact-worker-crash-recovery). A works with checkpoint and
  migration code absent.
- B is one sequential operation over the guardian's single transaction record
  ([§7.1](#71-state-machine)). Add no transaction framework, migration service,
  persistent decision log or coordinator-owned ownership state.
- Migration is deferred when either worker cannot participate.

## 2. Changes to existing contracts

Workers own each workspace's graph and terminal semantics; the guardian process
owns PTYs, the complete byte writer and shell launch; the gateway hosts roaming
over SMX with remote trust. Gateway caches are disposable.

Older documents remain the implemented contract until each gate passes. Then A
supersedes the service-loss and ordinary-update requirements of [swiftmux.md
§8](swiftmux.md) and the single-process assumption of [attention.md
§1](attention.md); B supersedes the exclusion of live engine migration; C amends
the lifetime and startup rules of [swiftmux.md §13](swiftmux.md).

Observer limits, takeover consent, reply provenance, input cancellation,
retained exit screens and screen-only roaming scope are preserved. Changed
protocol semantics are negotiated explicitly; an existing epoch field is never
silently redefined.

## 3. Processes and ownership

| Owner | Responsibilities |
| --- | --- |
| Guardian | Spawn/reap/terminate, PTY descriptors, reads/resizes, byte writers, transport queues, worker supervision, process inventory, owner generations, migration release gate |
| Worker | Workspace graph, launch settings, panes, parsers, terminal/history, input encoding, writer-lease policy, frames/search, attention records |
| Gateway | Authentication, endpoints, attachment routing, discovery, update orchestration, automation, aggregate inbox |
| Frontend | Rendering and interaction only |

The guardian has no parser, history, layout model, automation, database or
replay engine. Its registry is an in-memory inventory of worker, workspace, pane
and process IDs, owner generations, child status and pinned builds; unavailable
workers stay in it. Workers and shell launchers are guardian children, and the
guardian runs independently of the gateway's launchd job.

- **Only End ends.** Gateway disconnect, worker teardown and closing any client,
  listener, relay, transport or runtime never close a live pane's PTY, signal
  its shell or issue End.
- **No blind replay.** A mutation with an uncertain outcome (lost reply,
  timeout, cancellation, connection loss) is never replayed automatically; its
  retained outcome is inspected by ID. Only read-only requests are retried.

### 3.1 Commands and graph consistency

The worker serializes graph mutations. Spawn requests carry idempotency keys;
the guardian returns the prior result on retry. Deduplication entries retire
only through an acknowledged bounded sequence window; older requests are
rejected, and a full table applies backpressure. Termination targets are IDs and
incarnations, never saved PIDs alone.

Explicit gateway creation takes a caller-supplied workspace ID before any side
effect. Retained creation work is bounded to four jobs and 4 MiB of launch
payload in total. An ID already in inventory is refused; worker admission, then
the workspace launch, are each submitted once. One deadline covers admission,
endpoint readiness and the launch reply: 15 seconds by default, at most 30. A
new child stays in starting state until its authenticated hello, failure or End.

A spawn in progress blocks a migration cut until its result and graph
publication settle. A pane spawned but unpublished when its worker crashes stays
in inventory as unavailable; no replacement shell repairs the graph.

## 4. Identity, leases and ordered I/O

**Identity.** Each guardian start creates a fresh unpredictable incarnation.
Workspace, tab and pane IDs survive gateway restart and migration; each shell
spawn has its own process incarnation. Each worker ownership change advances a
guardian-controlled owner generation, monotonic within the incarnation even when
a workspace ID is reused; exhaustion refuses allocation rather than wrapping.
Gateway and client attachments get fresh authority. Terminal epochs survive
migration; a reset or new shell starts a new one.

**Fencing.** Every process/I/O request names incarnation, workspace, worker
generation and pane/process identity, carries a bounded operation sequence and
is bound to an authenticated connection. Stale generations are rejected before
side effects. Workers never receive raw PTY descriptors.

**Gateway binding.** The guardian admits one authenticated gateway as current.
Replacing it fences the old gateway and revokes its capabilities before new
attachments are admitted; workers check the gateway incarnation on every
mutation and input. A workspace is ready for the new gateway only after its
worker acknowledges, by monotonic binding revision, that old connections are
closed and their leases cleared; superseded acknowledgements do not count. At
most one binding is in flight plus the latest desired one, under a bounded
deadline; failure leaves the workspace unavailable.

**Forwarded trust.** A gateway sets `Hello.forwardedTransport` from its
authenticated ingress, never from a frontend's claim. Only a workspace-scoped
worker bound to that gateway PID accepts it, applies remote restrictions before
commands and echoes it in `Welcome.forwardedTransport`. The gateway refuses a
missing or mismatched echo.

**Writer authority.** Workers own single-controller policy and takeover. The
guardian enforces opaque writer capabilities on queued user input, each bound to
gateway connection, attachment and owner. On gateway loss it revokes them and
cancels unwritten user input; workers clear the matching leases before admitting
new writers. Terminal replies keep distinct provenance and budgets. Controller
routing uses negotiated `ensureWriter(authority:)`: the guardian validates the
full authority and current gateway atomically and returns the existing grant or
one new grant; repeats never cancel input or displace a controller. A guardian
without `supportsEnsureWriter` is refused. Observers request no grant.

**Byte writer.** The guardian's writer owns input/reply ordering, partial-write
offsets, paste state, closing-marker reservations, deferred segments and
cancellation. Workers submit ordered typed operations: encoded input, reply,
begin/append/end paste, resize. The writer stays in place during migration;
queued bytes are never serialized or resubmitted.

**Transport.** Channels are sequenced and credit-bounded, with per-pane
read/command watermarks. Capacity is reserved before reading; backpressure stops
PTY reads and never discards output. Control capacity for cancellation, barriers
and End is reserved separately.

**Pane ordering.** Each pane queue serializes output parsing, semantic input and
configuration changes. A resize is an ordered request/acknowledgement: the
syscall result and engine geometry settle before later geometry-dependent
operations or a migration cut, and a failed resize advances neither. A wait is a
bounded pane barrier: apply earlier output at the old geometry, commit the new
geometry, then admit dependent work. Reply admission, paste completion or
cancellation, capability revocation and End must progress while dependent work
waits. Cancellation refunds reservations exactly once.

## 5. Capability A: update durability

### 5.1 Discovery and reconnect

**Startup.** The gateway authenticates to the guardian, enumerates surviving
workers and builds, fetches each worker's graph and subscribes from its
revision. A workspace is ready only once that subscription is consistent. No
default shell is created while discovery is pending or a worker is unavailable.

**Inventory.** One task polls inventory serially for the gateway lifetime
(one-second default, no overlap, no catch-up after sleep). Discovery failure
clears readiness and keeps known inventory for explicit End. The runtime is
exposed only after a successful initial inventory.

**Graph subscription.** `observeWorkspaceGraph(true)` (worker feature
`workspaceGraph`) atomically returns the current graph, or nil, and rearms one
graph-event credit. Changes coalesce while an event is outstanding. Only the
current authenticated local gateway may subscribe. Graph metadata establishes no
PTY geometry, lease or frame readiness.

**Selectors** resolve against one inventory snapshot. Explicit IDs may name
unavailable workers for End; routing also requires current graph readiness.
Exact names beat ID prefixes of at least eight hex digits. Duplicate names,
ambiguous prefixes and tied newest creation timestamps are rejected. An entry
with unknown name or creation metadata requires an explicit ID, and an
unavailable newest workspace never makes latest select an older one.

**Reattach.** Clients obtain fresh attachment authority and full frames and
discard old delta baselines, frame acknowledgements and resize requests.
Reconnect never steals a controller's lease; takeover is explicit and names the
expected lease generation. Old grants and uncertain input are never reused.

**Native control.** Bootstrap uses a separately versioned gateway control
endpoint for inventory, route selection, explicit creation and targeted End. It
authenticates same-user and signing identity before commands; a fresh
control-server identity fences a replaced listener. A connection has one
outstanding command until its result is acknowledged, and at most one cached
retransmission. Identical duplicates never rerun mutations or extend deadlines;
conflicting sequences close the connection. The client bounds pending work to 64
commands and 4 MiB of payload.

**Routes.** A listener pins the full guardian authority, authenticates each
frontend before requesting its worker endpoint and rejects a changed authority.
The terminal connection is bound to the authenticated gateway PID. Defaults: 64
pending admissions plus live relays per listener, 32 listeners, 64 connections
shared across them. Capacity exhaustion is refused, never resolved by evicting
an active route.

**Switching.** A frontend attaches the destination before retiring its previous
transport, so a refused destination keeps the existing lease. Old callbacks are
fenced by a fresh selection identity; the new connection gets fresh geometry,
subscriptions and full frames.

**Relay credit.** A relay returns worker frame or inbox credit only when the
downstream consumer acknowledges, in delivery order; stale, duplicate or
out-of-order acknowledgements are rejected. Relay inbox subscriptions require
negotiated `inboxAcknowledgementTokens` on both ends: each update carries a
fresh opaque token, acknowledged once with its revision and bounded by the
worker's inbox credit limit.

**Attention and automation.** Worker-owned attention records and delivery
acknowledgements survive gateway restart; acknowledged notifications are not
redisplayed. Service-scoped JavaScript stays in the gateway: a restart reloads
scripts once, resets volatile script variables and replays no events or external
effects.

### 5.2 Ordinary update

1. Verify and stage immutable gateway/app and worker builds without changing the
   selected versions.
2. Pause new worker admission at the guardian and serialize changes to the
   selected worker build. Admitted launches settle within a bounded wait;
   unresolved admissions defer the update.
3. Recheck the candidate against fresh guardian inventory and required
   capabilities, including unavailable workers. Both the candidate and the
   retained rollback gateway must support the proposed worker selection. On
   incompatibility, keep the current selections and resume admission.
4. Replace and re-register only the gateway/app; reconnect to surviving workers.
   Admission stays paused.
5. Verify readiness, select the new worker for future workspaces and resume
   admission. On failure, restore the compatible gateway and prior worker
   selection first.
6. Collect only artifacts that are neither pinned nor retained as selected or
   rollback builds.

An update succeeds without migrating any live worker. Worker protocol metadata
comes from the validated build manifest; missing metadata defers the update. App
rollback does not reverse live worker state.

**Admission barrier.** The sequence uses one guardian-owned barrier.

- A pause blocks new worker admission only, not terminal I/O, discovery or End,
  and grants no installation authority.
- Changes are authenticated against the current gateway and a monotonic barrier
  revision that every accepted change advances, so a delayed resume cannot undo
  a newer pause.
- The phase is `settling` until the updater begins step 4, then `replacing`.
  Only the current gateway advances it.
- `settling` has a 30-second guardian-enforced deadline. At expiry, or when a
  new gateway binds, the guardian resumes admission with unchanged selections
  and advances the revision.
- `replacing` survives gateway disconnect. Admission stays paused until the
  updater's successor verifies the installed gateway and worker selection and
  resumes, or restores the rollback gateway and prior selection. No timeout or
  reconnect clears it.

## 6. Capability B: on-demand checkpoints

A checkpoint is taken only at a planned frozen cut. The guardian holds it,
opaque, in bounded memory until migration finishes. It is never written to disk,
replayed or used as a recovery base.

The format is versioned, sectioned and checksummed, with build/schema
identifiers, required features, identities, graph revision, pane watermarks and
a canonical logical-state digest. Values are fixed-width with explicit byte
order; pointers and object layouts are never dumped.

| Section | Required content |
| --- | --- |
| Engine | Main/alternate grids, history/order/addressing, cursor, modes, margins, tabs, rendition, palettes, character sets, titles/directories, geometry and input modes |
| Parser | Partial UTF-8 and escape/control sequences, parse state and bounded accumulators |
| Tables | Graphemes, hyperlinks, prompt/command markers and all references needed by retained rows |
| Kitty graphics | Section 15, only when images exist: each screen's images, pixels, animation frames and placements ([graphics.md §18](graphics.md)) |
| Workspace | IDs, graph/layout revision, active pane/tab, zoom, launch settings, retained exit states and attention/snooze state |
| Continuity | Terminal/frame/geometry revisions, operation watermarks, live controller/observer records and resolved external-operation state |

- Guardian writer state is referenced by a frozen writer revision, not copied.
  Import has no effects: no input, query reply, shell spawn, notification or
  lease.
- Attachment records are provisional until activation validates their gateway
  and capabilities; import revives no revoked lease. Frame queues are rebuilt
  and full frames required.
- Before export, a barrier settles pending frontend clipboard/query operations
  and pauses automation mutations and timers. Completed notifications are not
  reissued.
- Validate counts, references, overflow, decompression bounds and budgets before
  allocation or import. Unsupported or corrupt state never partially activates a
  worker.
- Builds need an explicit supported schema/semantic migration pair; a shared
  protocol version is not enough. Otherwise reject migration and keep the old
  worker.

## 7. Planned replacement

### 7.1 State machine

```text
running(old, g)
  -> preparing(candidate)
  -> frozen(old; establish cut, import and activate with gates closed)
  -> released(candidate, fresh generation > g)
  -> finished(old retired)

Before release: abort -> finished(old resumed under fresh authority)
After release: old state is stale; no automatic rollback
```

The guardian owns one bounded in-memory transaction record: transaction ID,
workspace, old and candidate identities, owner generation, phase, cut/digest,
handshake acknowledgements, deadline and terminal outcome. It is the sole
authority for ownership and failure disposition. At most one migration runs per
host.

| Phase | Allowed progress | Failure or cancellation |
| --- | --- | --- |
| Preparing | Validate candidate and resources; close mutation admission and enter frozen | Dispose candidate; old worker keeps running |
| Frozen | Establish cut → import → assign generation → activate → release | Fence candidate; resume the unchanged old worker under fresh authority, otherwise mark unavailable |
| Released | Retire old worker and finish | Candidate stays owner; its failure makes the workspace unavailable. The old worker is never resumed |
| Finished | Return the recorded outcome until acknowledged retirement | None |

An abort from frozen is reported as `aborting` until the old worker acknowledges
that admission reopened, or for at most 500 ms before the outcome becomes
unavailable. After release, cleanup failure leaves retirement pending and cannot
become abort; the old build stays pinned until nothing references it.

**Handshakes.** Import, generation assignment and activation are ordered
handshakes within frozen, not ownership commits. Each names the transaction,
operation and candidate generation. Import must match the settled cut/digest,
valid only once all settlement watermarks agree; activation requires matching
import readiness. Assignment fences the old generation but grants the candidate
no effects while the gates are closed.

**Release boundary.** Release is one serialized guardian decision. It rechecks
the absolute deadline, the matching cut/import/activation acknowledgements and
old-worker availability, and is recorded before candidate gates open. Routing,
full-frame delivery and retirement are consequences, never further commits.

**Transitions.** A transition names the transaction and expected phase.
Duplicates return the recorded result; conflicts, stale generations and
out-of-order handshakes have no effect. Terminal outcomes are retained until
acknowledged through a bounded retirement window; a full window refuses new
migration. The guardian enforces abort and deadlines with no gateway connected.
There is no durable log.

### 7.2 Procedure

1. **Prepare.** Validate signatures, versions, candidate health and peak memory
   admission while the old worker continues. Start the candidate dormant. Wait
   until the workspace has no outstanding spawn, creation or launch.
2. **Freeze admission.** Reject new input, graph mutations and resize requests
   with a retryable status. Close admission atomically with a check, on the
   worker's command queue, that no launch is outstanding; otherwise return to
   preparation. Settle external operations and timers.
3. **Establish cut.** Pause PTY reads/writes after in-progress syscalls settle.
   Deliver already-read output and drain admitted worker operations through
   explicit watermarks, without requiring queued writer bytes to reach the PTY.
   If reply pressure prevents a cut, abort. The old worker confirms its queues
   and graph are frozen.
4. **Export/import.** Export a complete checkpoint and writer revision. The
   candidate imports without effects and reports ready with the exact
   cut/digest. Invalid state aborts.
5. **Assign and activate.** The guardian fences the old generation and assigns a
   new one, keeping I/O and mutation gates closed. The candidate acknowledges
   activation.
6. **Release.** The guardian records the irreversible release decision, then
   opens the candidate's gates and resumes the existing byte writers and output
   transport. The gateway routes attachments to the candidate and publishes full
   frames. No queued write is resubmitted.
7. **Retire.** The old worker exits through a migration-only path with no
   authority to terminate shells. Checkpoint memory and obsolete build pins are
   released.

Until release, only barrier and activation messages reach the candidate. The
guardian holds an observed child exit for the owner chosen by release or abort.
A queued graph mutation is never replayed into both workers.

- A gateway disconnect or cancellation during the freeze aborts: apply
  capability revocation and paste cleanup, then resume the old worker.
- End is serialized against release. Before release it fences the candidate and
  terminates directly, without resuming old-worker input or waiting for a
  rollback. After release it targets the new owner.

### 7.3 Deadlines and failures

The guardian owns the deadlines, on a monotonic clock.

- **Preparation:** 30 seconds. Expiry disposes the candidate and leaves the old
  owner unchanged.
- **Frozen interval:** one 2-second watchdog from the moment mutation admission
  first closes through settlement, export, import and activation. No handshake,
  retry or reconnect restarts or extends it.
- **Release check:** expiry is checked on the serialized release path before the
  gates open, so a delayed timer cannot authorize a late release.
- **Expiry before release:** fence the candidate and resume the old worker under
  a fresh generation, allowing 500 ms more for its acknowledgement. Without it,
  mark the workspace unavailable.

| Failure | Required action |
| --- | --- |
| Import mismatch, lost activation reply or candidate hang before release | Query transaction; if unreleased, abort and resume old |
| Coordinator disappears before release | Abort; revoke its attachments before reopening admission |
| Coordinator disappears after release | Candidate continues; replacement gateway discovers it |
| Old worker dies before release | Abort and mark unavailable, even if import is complete |
| Candidate crashes or hangs after release | Fence it and mark workspace unavailable |
| Late old-worker input, resize, End or frame | Reject by generation before effect or presentation |

**Rollback.** Keep the same guardian writer queues and offsets; never restore a
saved writer copy. Rebind ownership to the fresh generation only after fencing
the candidate. Discard candidate frames and reset display baselines on every
ownership switch.

**Worker-health watchdog.** Separately, the guardian detects worker nonresponse
within 5 seconds over a control path independent of bulk output. The
acknowledgement must establish pane-queue progress; idle panes, backpressure and
expected frozen I/O are healthy. On expiry, fence the worker, stop PTY I/O and
report unavailable.

## 8. Failures and resource bounds

**Worker death.** On active-worker death or watchdog expiry, the guardian keeps
its processes and descriptors, stops reads and writes, revokes user-input
capabilities and discards output buffered for that worker. The workspace is
unavailable with processes retained, and explicit End is offered. Never attach a
fresh emulator, replay input or restart a shell automatically. Retained panes
stay addressable for termination and count toward resource limits.

**End and Forget.** End accepts termination. Forget releases the inventory
entry, capacity and build pin, only after End and after all owned workers, panes
and pending launches have finished. Both validate the current gateway and exact
workspace authority on the guardian queue. A premature Forget returns a
retryable quiescing result; stale authority has no effect.

**Guardian death.** A restarted guardian has a new incarnation. Old attachments
fail, matching PIDs do not establish ownership, old sessions are marked lost and
orphaned shells are not adopted.

| Resource | Initial policy |
| --- | --- |
| IPC | Maximum 1 MiB payload chunk; credit-bounded queues and reserved control capacity |
| Buffered PTY output | 1 MiB per pane, 16 MiB per workspace, 64 MiB host aggregate; stop reads before capacity is exhausted |
| Worker command admission | Per workspace, at most 128 outstanding records each for input, replies and controls; encoded-byte limits 8 MiB, 1 MiB and 1 MiB respectively, including the in-flight record |
| Migration | One candidate/checkpoint per host; reserve old worker + candidate + export/import peak before freezing |
| History | Current logical pane/global budgets; compression creates no admission capacity |
| Checkpoints | Memory only; declared sizes bounded by admitted terminal/history plus accounted metadata |

These are starting limits, not measured guarantees. Memory pressure rejects
migration while the old worker keeps running. A full disk never stops PTY I/O.

## 9. Packaging and guardian maintenance

- **Guardian helper.** The guardian is a separately signed helper bundle outside
  the replaceable app, with its own LaunchAgent identity. App or gateway
  replacement never unregisters it, because unregistering a running LaunchAgent
  terminates it.
- **Immutable builds.** Worker bundles live in signed, owner-only, immutable
  version directories, validated for signatures, paths and symlinks before
  launch. A sealed manifest names the schema, build ID and supported
  guardian/worker protocol versions.
- **Pins.** Builds are pinned for live processes, pending migrations and the
  selected and rollback choices. Only the live guardian decides collection.
- **Publication.** A version is validated in a private staging directory and
  renamed atomically with replacement forbidden. Selection affects future
  launches only.
- **Gateway bundle.** Signing requirements come from installation policy, never
  from the bundle. A candidate must contain exactly the expected LaunchAgent, no
  LaunchDaemon and no extra launchd keys, service names or jobs. Its sealed
  `gateway-build.json` (schema 1) declares a bounded build identifier, guardian
  protocol, unique supported worker protocols and native control protocol. The
  gateway authenticates the guardian by identifier and team requirement, and
  requires team signing before connecting or listening.
- **Guardian maintenance.** Guardian upgrade and uninstall require an empty
  state: every workspace, launch and teardown settled. Ending live sessions
  requires confirmation.
- **First install.** Register the guardian, then the gateway, and verify an
  empty guardian. Never fall back to a nonpersistent local shell.

## 10. Security, compatibility and diagnostics

- Same-user IPC peers are authenticated with the signing policy, extended to the
  helper and pinned workers. Capabilities are bound to connection, incarnation
  and generation.
- No remote peer can submit a checkpoint or build path or launch processes
  directly.
- Counts, lengths, sequence windows and decompression bounds are validated
  before allocation or mutation.
- Diagnostics carry no terminal, input or clipboard payloads, and status
  inspection never acquires a writer lease.

## 11. Delivery and acceptance gates

| Stage | Deliverable | Release gate |
| --- | --- | --- |
| A0 | Signed independent guardian lifecycle | Gateway unregister/replace leaves guardian, shell PID and job control intact |
| A1 | Guardian I/O, worker-owned workspace, restartable gateway | Existing terminal, cancellation and termination behavior holds |
| A2 | Versioned builds, discovery, compatible updates | UA1–UA8; ships without checkpoint code |
| B0 | Field inventory and checkpoint codecs | Canonical state round trips across versions |
| B1 | Frozen cut, release gate, rollback, deadlines | MR1–MR8 |
| C0 | Saved layouts, sealed store, dispositions, reopening | RS1–RS11; requires A2, not B |
| C1 | Opt-in saved output and read-only viewer | RS12–RS14 |

### 11.1 Update durability acceptance

| ID | Criterion |
| --- | --- |
| UA1 | Gateway exit, SIGKILL or app update keeps the same guardian, worker, shell and job PIDs, layout and foreground programs |
| UA2 | Reconnect gives full frames, fresh authority and one writer, despite stale grants and simultaneous takeover |
| UA3 | Gateway loss during a partial write, open paste or deferred reply keeps byte ordering and duplicates no input |
| UA4 | Under the admission barrier a stale resume is rejected, `replacing` survives gateway loss, `settling` resumes and incompatible updates defer |
| UA5 | Worker crash or hang and guardian loss show unavailable or lost states; nothing is replaced automatically |
| UA6 | A spawn result lost across gateway restart causes no duplicate launch, stray signal or resurrected pane |
| UA7 | Spoofed peers, stale generations and full buffers are rejected before side effects; other workspaces stay usable |
| UA8 | Install, guardian maintenance and uninstall follow empty-state ordering, with no false restoration claim |

### 11.2 Planned replacement acceptance

| ID | Criterion |
| --- | --- |
| MR1 | Replacement under load keeps the same processes, equivalent terminal/history and exact byte-write ordering |
| MR2 | Split UTF-8/escape strings, alternate screen, reflow and compressed history behave as in uninterrupted execution |
| MR3 | With partial writes, an open paste or reply pressure, nothing is resubmitted and the cut succeeds or aborts by deadline |
| MR4 | Candidate failure at any phase rolls back under a fresh generation before release and reports unavailable after it |
| MR5 | Lost acknowledgements, duplicate transitions and gateway loss never extend the frozen deadline or release twice |
| MR6 | End, child exit, clipboard, timer and automation races get one ordered disposition |
| MR7 | Incompatible, corrupt or oversized checkpoints and insufficient memory are refused; the old worker stays usable |
| MR8 | Old-worker death makes no recovery claim; mixed-version migration preserves state and build pins |

Initial target: p95 frozen interval below 250 ms for a workspace with 16 MiB of
history.

## 12. Extensions

### 12.1 Exact worker-crash recovery

Not designed; it needs its own specification, with an event/effect journal that
distinguishes absent, accepted, partially written, completed and cancelled
effects. Guardian survival remains the boundary, and this extension cannot
retroactively strengthen B.

### 12.2 Saved layouts

Capability C reopens a lost workspace as a **new** workspace with the same tabs,
splits, names and working directories and fresh shells, optionally showing
earlier main-screen output read-only. It never replays input, commands or
external effects. C0 (layout) follows A2; C1 (output) follows C0.

#### 12.2.1 Decisions

- Only the gateway reads, writes and deletes records. The guardian knows nothing
  of the store; workers never touch the disk.
- Layout is saved by default; output only by opt-in. Every record is sealed.

#### 12.2.2 Policy

The policy is service-scoped state owned by the gateway.

| Setting | Values | Default |
| --- | --- | --- |
| Save layout | on, off | on |
| Save output (C1; requires Save layout) | on, off | off |
| Reopen at launch | ask, automatic, never | ask |
| Retention after first offer | 1–365 days | 30 |

- The policy is stored with a monotonic revision in `~/Library/Application
  Support/SwiftMux/saved-policy.json` (mode 0600), outside the record store. A
  missing file means the defaults. An unreadable file disables writing and
  deletion until the policy is set again.
- Only `setSavedPolicy(expectedRevision:)` on the gateway control endpoint
  changes it; a stale revision is refused.
- A store operation records the policy revision at start, rechecks it before
  publishing and drops its result if no longer permitted.
- Turning Save output off cancels exports and rewrites every record without
  output under a new key; turning Save layout off deletes all records and the
  key. Both complete before acknowledgement.
- A workspace can opt out of output saving; the flag carries into a reopened
  workspace.
- Remote and forwarded clients cannot list, read, change or reopen records.

#### 12.2.3 Metadata and record contents

C0 adds a negotiated `savedLayoutMetadata` feature to the gateway-only graph
subscription.

| Field | Meaning |
| --- | --- |
| Pane launch | `loginShell`, or `command` with its argv (at most 4 KiB encoded); a longer command is recorded as `commandTooLong` and reopens as a login shell |
| Reopen command | The one command a chosen slot would run, decided by the worker ([attention.md §7](attention.md)): a runnable program resume, otherwise the launch argv. `directoryRequired` is set only when the program sent `cwd`. `origin` is `resume` or `launch`. Absent for a login shell |
| Program resume | The accepted OSC 7577 argv and `cwd`; ignored when a reopen command is present |
| Local directory | The last reported directory when local; otherwise absent |
| Change causes | `command`, `exit` (process exit or launch failure) and `metadata` (names and directories) |
| Output revision | Per pane, advanced when applied main-screen content changes (C1) |

An OSC 7 directory is local only when the URL host is empty, `localhost` or the
Mac's own host name (case-insensitive, with or without `.local`).

| Record section | Content |
| --- | --- |
| Header | Format and schema versions, writing build, record ID (the source workspace ID), generation, store sequence, guardian incarnation, layout revision, `savedAt`, `firstOfferedAt`, `reopeningAs`, disposition |
| Workspace | Name, tab order and names, split trees (axis, ratio), active tab and pane, zoomed pane, output opt-out |
| Panes | Slot index, local directory, launch, optional program resume, optional reopen command |
| Output (C1) | Per pane, the newest main-screen rows, plus previous output carried over from the source record |

Never save: environment values; titles; alternate-screen content; cursor, mode
or parser state; input, paste or clipboard data; hyperlink targets; attention
records; PIDs, leases or capabilities; kitty graphics.

#### 12.2.4 Storage and protection

Record generations are `saved/workspaces/<workspace-id>.<generation>.smxs` under
`~/Library/Application Support/SwiftMux/`; `saved/quarantine/` holds at most 8
unreadable files and 64 MiB, oldest dropped first. `saved/` has mode 0700 and
its files 0600, and it is excluded from backups.

**Sealing.** A file holds the magic `SMXS`, a format version (UInt16,
big-endian), flags, a 12-byte random nonce and an AES-256-GCM ciphertext and
tag. The additional authenticated data is the magic, format version, flags, and
the workspace ID and generation from the file name. The plaintext is a
length-prefixed sectioned body: header, workspace and pane sections as canonical
JSON, then output sections. Every declared length, count and reference is
validated before allocation.

**At-rest row format.** Output uses its own versioned binary encoding, with
fixed-width big-endian integers:

- a palette of 256 RGB entries;
- a style table: per style, foreground, background and underline colors (each
  default, a palette index or RGB) plus attribute bits;
- a grapheme table of UTF-8 strings, each at most `maxGraphemeScalars` scalars;
- rows: a wrap flag and cell count, then per cell a grapheme index, width and
  style index.

**Publication.** Write each generation to a temporary file in the same
directory, flush it with `F_BARRIERFSYNC` and rename it. Generation numbers
increase monotonically; all but the newest two are deleted. Readers use the
newest generation that authenticates and validates and quarantine any newer one
that fails.

**Key.** One 256-bit key lives in the login keychain as a generic password, with
its partition list limited to the gateway's team, accessed without
authentication UI. Only `errSecItemNotFound` while records exist means the key
is lost: delete those records and create a new key. Any other failure makes the
store unavailable: do not read, write or delete. Never fall back to plaintext.

#### 12.2.5 Writing

- A graph event marks a workspace dirty only when a saved field changed; a title
  change never causes a write.
- **Command-caused changes:** at most one write every 5 seconds per workspace
  and two per second across the store, one in flight per workspace. Writes never
  block graph consumption or terminal I/O.
- **Exit-caused changes** are held for 10 seconds, with any changes coalesced
  into the same event. If during the hold the gateway receives SIGTERM, loses
  its guardian connection or loses the worker, they are discarded and the last
  written record kept.
- **Output (C1):** every 60 seconds, request `exportSavedOutput(pane,
  ifChangedSince: outputRevision)` per pane; an unchanged pane returns
  `notModified`. The worker copies up to 2,000 main-screen rows or 2 MiB into
  one export buffer per workspace, serves it in pages of at most 192 KiB and
  releases it after the last page, on cancellation or after 10 idle seconds.
  Exports are refused while the workspace is frozen for replacement or the pane
  shows the alternate screen.
- **Shutdown:** on SIGTERM, one best-effort 2-second pass writes pending
  command-caused changes only.
- **Failure:** a failed write keeps the newest good generation and retries with
  exponential backoff capped at 5 minutes. A storage failure never stops PTY
  I/O, refuses commands or delays migration.

#### 12.2.6 Ending and discovery

End commands carry a disposition. The worker reports it until the gateway
retires the empty worker; the gateway applies it to the record first, then
issues End and Forget. Reapplying after a crash is idempotent.

| Disposition | Issued by | Effect on the record |
| --- | --- | --- |
| `ended` | End from a user, CLI or automation command | Delete |
| `retained` | Guardian maintenance, uninstall without purge, worker shutdown | Keep as Saved |
| `exited` | The worker, when the last pane exits | Delete after the exit hold |
| — | Worker lost | Keep |

After initial inventory, each readable record is classified:

| State | Condition |
| --- | --- |
| Live | Same guardian incarnation; workspace in inventory and available |
| Unavailable | Same incarnation; workspace retained but unavailable |
| Saved | A different incarnation, or a `retained` disposition |
| Orphaned | Same incarnation, absent from inventory, no disposition; treated as Saved |
| Newer | No readable generation and an unsupported newest schema; not reopenable |

A record whose `reopeningAs` equals another record's ID is superseded and
deleted.

#### 12.2.7 Reopening

The gateway runs at most one reopen per record and refuses a duplicate while one
is in flight. Automatic reopening at launch never runs saved commands.

1. **Request.** The frontend supplies launch settings as for New Workspace and
   names the slots whose saved commands the user chose to run.
2. **Template.** A chosen slot with a reopen command gets that argv; every other
   pane gets a login shell. Each pane uses its saved local directory, except
   that a command's required directory replaces it. The workspace takes the
   record's name, with the lowest free ` (n)` suffix on collision.
3. **Mark.** Write a new generation with `reopeningAs` set to a fresh workspace
   ID. If the write fails, refuse the reopen.
4. **Create.** Create the workspace through explicit gateway creation
   ([§3.1](#31-commands-and-graph-consistency)) with the negotiated worker
   command `newWorkspaceFromTemplate`, within the 4 MiB creation budget. The
   graph is published only after the whole template is applied. A missing
   directory falls back to home, or to a login shell when the command required
   it. Creation fails only if every pane fails.
5. **Settle.** After a definitive success, delete the source record; after a
   definitive failure, clear `reopeningAs`. An uncertain creation is not
   retried. A restarted gateway looks up the `reopeningAs` ID in inventory:
   - non-nil graph: delete the source record;
   - definitively empty: End and Forget the empty worker and clear
     `reopeningAs`;
   - unavailable: keep the record Saved;
   - starting: wait for the next inventory refresh.

Listing Saved records to a frontend sets `firstOfferedAt` where absent.

#### 12.2.8 Viewing saved output (C1)

The frontend requests previous output from the gateway in pages of at most 192
KiB and renders it read-only, with no links. Nothing in the viewer reaches the
pane's PTY, parser, history, search index, script filters, OSC handling or
inbox.

#### 12.2.9 Limits, retention and migration

| Resource | Limit |
| --- | --- |
| Saved records | 32, excluding Live and Unavailable records; at the limit, discard the Saved record with the lowest store sequence |
| Layout plaintext | 256 KiB per record |
| Output per pane | The newest 2,000 rows or 2 MiB encoded, whichever is smaller |
| Store total | 64 MiB; over it, drop output from Saved records first, oldest store sequence first, then previous output and output of live records. Never drop layout |
| Retention | A Saved record expires Retention days after `firstOfferedAt`; a never-offered record does not expire, and a future `savedAt` is treated as now |

- The store sequence is a store-wide counter, recovered at startup as one more
  than the largest readable value. It, not wall-clock time, orders eviction.
- A reader supports its own schema version and the previous one, and rewrites
  previous-version records at startup. Newer generations are left untouched.
- A record is never partially reopened.
- Deleting all saved workspaces, and uninstall with purge, also delete the key.

#### 12.2.10 Acceptance

| ID | Criterion | Gate |
| --- | --- | --- |
| RS1 | After reboot, logout or guardian SIGKILL the workspace reopens with the same tabs, splits, ratios, names and directories | C0 |
| RS2 | Gateway SIGKILL or update keeps records Live, with no Saved duplicate | C0 |
| RS3 | Shutdown, logout and guardian loss never shrink a saved layout | C0 |
| RS4 | `ended` deletes and `retained` keeps the record; reapplying is idempotent | C0 |
| RS5 | Torn, renamed or wrong-key files fall back or are quarantined; no partial reopen, no plaintext | C0 |
| RS6 | Only a missing keychain item deletes records | C0 |
| RS7 | Crashes around mark and create leave no duplicate or lost workspace | C0 |
| RS8 | Saved commands run only by explicit choice; remote directories are never saved | C0 |
| RS9 | Policy revisions serialize; data and key are removed before acknowledgement | C0 |
| RS10 | Schema N−1, N and N+1, 32 records and 64 MiB follow the rewriting and eviction rules | C0 |
| RS11 | Remote and forwarded clients are refused | C0 |
| RS12 | The viewer shows cells only: no PTY write, reply, clipboard write, link or inbox item | C1 |
| RS13 | Turning Save output off cancels exports and rotates the key before acknowledgement | C1 |
| RS14 | Exports are paged and bounded; frozen or alternate-screen panes refuse | C1 |

## 13. Qualification

In-process tests share one PID, so paths that check peer PIDs or own worker
processes are exercised only by the signed separate-process qualification (`mise
run qualify-guardian`). Run it after changing guardian admission, PID checks or
worker process ownership.
