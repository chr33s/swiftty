# Spec: Durable SwiftMux sessions and planned worker replacement

**Repository:** [chr33s/swiftty](https://github.com/chr33s/swiftty)  
**Status:** Implementation in progress; signed helper feasibility verified; production durability capabilities not yet enabled  
**Version:** 0.9 — saved layout and output after reboot (§12.2)\
**Date:** 2026-11-21\
**Baseline:** `7d3aa5bc4c3844ab9dc0987c25a630b08adf7018`, inspected working tree  
**Builds on:** [SwiftMux](spec.multiplexer.md), [roaming](spec.roaming.md), [unified service and inbox](spec.inbox.md), [scrollback](spec.scrollback.md), and [JavaScript](spec.javascript.md)  
**Platform:** Native macOS host; existing supported clients; Swift 6.4 in Swift 6 language mode and deployment minimums from [spec.apple.md](spec.apple.md)

## 1. Decision and intended outcome

Deliver three independently releasable capabilities:

1. **Update durability:** app and gateway updates/restarts preserve running sessions. Existing workspace workers continue using their pinned build; new workspaces may use the new build. This requires no terminal checkpoint or replay journal.
2. **Planned worker replacement:** compatible workers transfer complete terminal state during a bounded pause, preserving shells and jobs. This adds an on-demand in-memory checkpoint and a fenced activation transaction, not general crash replay.
3. **Saved layouts (§12.2):** a workspace lost to guardian death, logout or reboot can be reopened as a new workspace with the same layout and fresh shells. This restores no process or terminal state.

Use a stable per-user process guardian, one terminal worker per workspace, and a restartable gateway/coordinator. The guardian owns processes and ordered PTY I/O; workers own workspace semantics and terminal state. Keep the guardian small enough to change infrequently. Its update requires an empty-state barrier.

Exact recovery after an unexpected worker crash remains a future extension (§12.1). Capability C (§12.2) ships after A2 and does not depend on B; neither C nor §12.1 blocks shipping A or B. Do not introduce continuous journals, periodic checkpoints, a session database, synchronous disk commits or speculative pre-copy for Capabilities A and B. Capability C's store is written asynchronously by the gateway and is never on the PTY I/O, command-admission or migration path.

### 1.1 Scope and guarantees

| Event | Update durability | Planned replacement adds |
| --- | --- | --- |
| Client disconnect or frontend update | Shells and workers continue; reattach | Same |
| Gateway/coordinator restart, crash or update | Discover surviving workers and resume the same sessions | Same |
| New worker build installed | Existing workers keep their build; new workspaces use the new build | Compatible live workspaces may migrate |
| Candidate fails before release of the new owner | No migration capability | Resume the unchanged old worker under fresh authority |
| Unexpected active-worker crash | Guardian retains processes; workspace becomes unavailable; exact terminal recovery is not promised | Same, including candidate crash after release |
| Guardian death, logout or reboot | No live-session guarantee; mark old sessions lost | Same |
| Explicit End | Terminate only the authorized target | Same, including during migration |
| Sleep/wake | Preserve sessions if the OS retains their processes; no progress guarantee during sleep | Same |

Capability C changes only the guardian death, logout and reboot row: sessions are still lost, but their saved layouts can be reopened with fresh shells (§12.2).

“Seamless replacement” means preserved process and terminal semantics with a bounded pause on the successful path. It does not mean zero interruption or crash recovery after the new worker starts changing state. A live shell without its terminal state is not a recovered session. Do not claim exactly-once shell-command execution or automatically replay uncertain input.

### 1.2 Simplifications and implementation boundaries

| Decision | Implementation consequence |
| --- | --- |
| Ship update durability before planned replacement | A0–A2 must work with checkpoint and migration support absent; upgrading the app never requires migrating an existing worker |
| Keep the guardian limited to process ownership and I/O | Keep terminal state, history and workspace policy in workers; installation manifests are not a session database |
| Checkpoint only for a requested replacement | Use one bounded in-memory transfer at a frozen cut; omit periodic snapshots, continuous journals and speculative pre-copy |
| Use one irreversible release boundary | Before release, resume the unchanged old worker with fresh authority; after release, report failure as unavailable rather than attempting stale-state rollback |
| Keep one authoritative migration record | Guardian owns the phase and decision; gateway and workers acknowledge transitions rather than maintaining competing ownership state machines |
| Keep preparation handshakes out of the ownership state machine | Import readiness, generation assignment and activation are prerequisites within the frozen phase; only release changes the runnable owner |
| Defer migration when either worker cannot participate | Keep a healthy old worker running; do not add a special old-worker-crash recovery path to planned replacement |
| Treat crash recovery and reboot restoration separately | Retain processes after worker failure and offer targeted End; add recovery or saved presentation only under the separate specifications in §12 |

The required solution includes both capabilities, but each has its own release gate. Implement A0 → A1 → A2, then B0 → B1. Do not add B-only checkpoint formats or migration states to A's readiness criteria. Retain generation fencing, bounded transport, input cancellation and independent helper qualification in A: those establish session ownership and safe reconnect even without migration.

Implement planned replacement as one sequential operation over the guardian's transaction record (§7.1). Reuse the authenticated control channels, operation sequencing, backpressure and build pins from A. Do not introduce a generic transaction framework, separate migration service, persistent decision log or independently authoritative coordinator state. Import readiness and activation remain explicit acknowledgements because they prove different prerequisites; they do not require separate phase machines or watchdogs. The gateway drives the sequential operation, but the guardian enforces its deadlines and decides release or abort even when the gateway disappears. A disconnected coordinator is not required to finish rollback.

## 2. Current implementation and changes to existing contracts

| Baseline | Required change |
| --- | --- |
| [`MuxService`](Sources/SwiftMuxService/MuxService.swift) holds graph, panes and leases in one service | Move each workspace's authoritative graph and terminal semantics into its worker; gateway caches become disposable |
| At baseline, [`PaneRuntime`](Sources/SwiftMuxService/PaneRuntime.swift) owns engine, PTY and child observation | Process/I/O ownership is extracted into [`GuardianPTY`](Sources/SwiftMuxGuardian/GuardianPTY.swift), with a guardian-backed runtime adapter |
| `PaneWriter` owns partial writes, paste envelopes and deferred replies (now extracted to [`SwiftMuxGuardian`](Sources/SwiftMuxGuardian/PaneWriter.swift)) | Move the complete byte-writer state machine into the guardian process; do not split its mutable state between processes |
| [`PaneLauncher`](Sources/SwiftMuxGuardian/PaneLauncher.swift) launches shells (now extracted to the guardian module) | Guardian process becomes the parent/reaper and termination authority |
| [`RoamingHost`](Sources/TerminalHost/RoamingHost.swift) uses an in-process mux adapter | Done: the gateway hosts roaming; sessions drive workers over SMX (`SMXRoamingMux`) with remote trust |
| [`UpdateCoordinator`](Sources/SwiftMuxClient/UpdateCoordinator.swift) waits for an empty service | Preserve that path for initial adoption and guardian maintenance; add gateway-only updates |
| [`Parser`](Sources/SwifttyEngine/Terminal/Parser.swift) and [`TerminalState`](Sources/SwifttyEngine/Terminal/TerminalState.swift) are noncopyable | Planned replacement needs explicit export/import, never raw memory serialization |

When update durability is implemented, it supersedes the service-loss and ordinary-update requirements in spec.multiplexer.md §8 and the single-process ownership assumption in spec.inbox.md §1. When planned replacement is implemented, it additionally supersedes the exclusion of live engine migration. When saved layouts are implemented, they amend spec.md *Lifetime* ("a service crash, logout or reboot is not restored transparently") and *Startup and discovery* as §12.2 describes. Until each gate passes, existing documents remain the implemented contract.

Preserve observer limits, takeover consent, reply provenance, input cancellation, retained exit screens and screen-only roaming scope. History remains in memory as specified by spec.scrollback.md; the only exception is Capability C's opt-in, bounded saved output (§12.2). Negotiate changed protocol semantics explicitly; do not silently redefine an existing epoch field.

## 3. Processes and ownership

```mermaid
flowchart TD
    C[Native and remote clients] <--> G[Restartable gateway and coordinator]
    G <--> W[Workspace workers: layout and terminal state]
    G <--> P[Stable guardian: inventory and lifecycle]
    W <--> P
    P <--> S[PTYs, shells and jobs]
```

| Owner | Responsibilities |
| --- | --- |
| Guardian | Spawn/reap/terminate, PTY descriptors, reads/resizes, complete byte writers, bounded transport queues, worker supervision, process inventory, owner generations and migration release gate |
| Workspace worker | Workspace graph/revision, launch settings, panes, parsers, terminal/history, semantic input encoding, writer-lease policy, frames/search, workspace attention records |
| Gateway/coordinator | Authentication and endpoints, attachment routing, discovery, update orchestration, service-scoped automation and aggregate inbox presentation |
| Frontend | Rendering and interaction; never authoritative process state |

The guardian has no split-tree model, terminal parser, history store, automation runtime, notification policy, SQLite database or replay engine. Its registry is an in-memory inventory of worker/workspace IDs, pane/process IDs, owner generations, child status and pinned builds. Workers provide names, layout and graph revisions during discovery. Unavailable workers do not disappear from the inventory.

Workers are guardian-supervised children; shell launchers are also spawned by the guardian so worker replacement never transfers child parenthood. The guardian runs independently of the gateway's launchd job. Neither gateway disconnect nor worker teardown closes a live pane's PTY or signals its shell.

Keep process/I/O code in a `SwiftMuxGuardian` target. Share bounded IPC records and ownership-state values in a small protocol module. Reuse `SwiftMuxService` logic for worker commands and the gateway facade. Engine checkpoint codecs belong in `SwifttyEngine` and are introduced only for planned replacement.

### 3.1 Commands and graph consistency

The worker serializes graph mutations. Spawn requests carry idempotency keys; the guardian returns the prior result on retry while the operation remains outstanding. Retire deduplication entries only through an acknowledged bounded sequence window; reject requests older than that window. A full table applies admission backpressure rather than forgetting a request that may be retried. IDs/incarnations, never saved PIDs alone, identify termination targets.

Explicit gateway creation takes a caller-supplied workspace ID before any side effect. Bound retained creation work to four jobs and 4 MiB of launch payload in total. Check current guardian inventory and refuse an already retained ID; submit worker admission once, wait for its authenticated endpoint, then submit the workspace launch once. Retry only definitive read-only not-ready responses while inventory still reports starting or available. One creation deadline covers admission, endpoint readiness and the launch reply (15 seconds by default, at most 30 seconds). Cancellation, timeout or connection loss cancels the wait and closes its client, but neither replays the launch nor issues End; use the known ID to inspect the retained outcome. Guardian inventory keeps a newly adopted child in starting state until its authenticated hello, or until failure/End makes it unavailable.

A spawn in progress prevents a migration cut until its success/failure and graph publication settle. A gateway restart asks the worker for command results and current graph; it never retries an uncertain spawn as a new operation. If a worker crashes with a spawned but unpublished pane, guardian inventory retains it as unavailable and permits explicit termination. It must not start a replacement shell to repair the graph.

## 4. Identity, leases and ordered I/O

Keep host identity independent of process restarts. Guardian start creates a fresh unpredictable incarnation. Workspace/tab/pane IDs survive gateway restart and planned migration; each shell spawn has its own process incarnation. Each worker ownership change advances a guardian-controlled generation. Each gateway and client attachment has fresh authority. Preserve terminal epochs across successful migration; reset/new shell creates a new epoch.

Allocate owner generations monotonically within a guardian incarnation, including when a previously forgotten workspace ID is created again. Refuse allocation on exhaustion rather than wrapping. Retiring a workspace must not make its former authority valid for a later workspace.

All process/I/O requests name guardian incarnation, workspace, worker generation and relevant pane/process identity, with bounded operation sequences. Bind them to authenticated connections. Reject stale generations before side effects. Workers never receive raw PTY descriptors, which would allow them to bypass fencing.

The guardian admits one authenticated gateway connection as current. Replacing it fences the previous gateway and revokes its capabilities before new attachments are admitted. Workers validate that gateway incarnation for graph and terminal mutations as well as input; a stale gateway cannot bypass the guardian by addressing a worker directly.

Forwarding preserves the original transport's trust classification. A gateway sets `Hello.forwardedTransport` from its authenticated ingress, never from a frontend-supplied declaration. Only a workspace-scoped worker bound to that gateway PID accepts it. The worker applies remote restrictions before commands and echoes the accepted value in `Welcome.forwardedTransport`; the gateway refuses missing or mismatched acknowledgement before sending commands. Older workers that ignore the field are therefore incompatible with forwarded remote access, rather than silently treating it as local. The roaming facade must still enforce its screen-only command surface.

Deliver gateway binding changes on the existing authenticated guardian–worker control channel. Revoke old input authority immediately, then wait for each worker to acknowledge closing old gateway connections and clearing their leases before advertising that workspace as ready for the replacement. Acknowledgements name a monotonic binding revision; a superseded acknowledgement cannot establish readiness. Keep at most one binding in flight and the latest desired binding, with a bounded application deadline. Failure leaves that workspace unavailable. Rotating only a writer capability under the same gateway incarnation and PID cancels affected input without disconnecting unrelated gateway connections; it does not constitute gateway replacement.

Workers own the single-controller policy and takeover decisions. The guardian enforces opaque writer capabilities on queued user-input segments so cancellation does not depend on the worker processing a later message. Bind each capability to its gateway connection, attachment and owner. On gateway loss, guardian revokes those capabilities and cancels unwritten user input using the existing paste-cleanup policy; workers clear corresponding leases before admitting new writers. Automatic terminal replies retain distinct provenance and budgets.

Native controller routing establishes gateway input authority with negotiated `ensureWriter(authority:)` support. The guardian validates the full authority and current gateway atomically, returns an existing grant unchanged, or publishes one new grant. Repeated requests do not advance the binding revision, cancel input or displace a controller. The gateway waits for the worker's binding acknowledgement before returning the selected endpoint and verifies that selection still names the same authority. Observer/status routing does not request a grant; attachment and takeover consent remain worker decisions. Keep explicit grant renewal separate. Guardians that omit `supportsEnsureWriter` are refused before this command is sent; do not substitute renewal as a compatibility fallback.

The guardian's byte writer owns input/reply ordering, partial-write offsets, paste state, closing-marker reservations, deferred segments and cancellation. Workers submit ordered typed operations: encoded input, reply, begin/append/end paste, and resize. Preserve `PaneWriter` sanitization/ordering semantics. The writer stays in place during migration; its queued bytes and offsets are not serialized and resubmitted by the candidate.

Use sequenced bounded channels with credits and per-pane read/command watermarks. Output acknowledged as applied by the worker may be released immediately; these queues are transport buffers, not crash journals. Reserve capacity before reading. Backpressure stops PTY reads when the worker cannot consume; it never discards output silently. Reserve separate control capacity for cancellation, barriers and End.

The worker serializes output parsing, semantic input and configuration changes on each pane queue. Resizes use an ordered request/acknowledgement: settle the syscall result and corresponding engine geometry before later geometry-dependent pane operations or a migration cut. Failed resizes do not advance engine geometry or advertise the requested generation as ready.

Represent an asynchronous wait as a bounded pane barrier, never a blocked Dispatch queue. Apply earlier output through the acknowledged cut using the old geometry, commit the successful geometry change, then admit later dependent work. Reserve operation slots as well as bytes before queuing deferred input; zero-byte requests also consume metadata capacity. Coalesce pending resizes using the existing geometry-generation contract.

Reply admission, completion/cancellation of an already-open paste, capability revocation and End must remain able to progress while dependent work waits. Otherwise an open paste can defer a reply needed to finish parsing the very output on which the barrier waits. Cancellation removes affected deferred work and refunds its reservations exactly once. Test this ordering with delayed acknowledgements and reply pressure; do not treat a synchronous local adapter as proof of cross-process behavior.

## 5. Capability A: update durability

### 5.1 Discovery and reconnect

On startup the gateway authenticates to the guardian, enumerates surviving worker IDs/builds, then fetches each worker's graph and subscribes from its revision. Publish a workspace as ready only after that subscription is consistent. Do not create a default shell while discovery is pending or a worker is unavailable.

Keep inventory discovery active for the gateway lifetime using one caller-owned monitoring task. Poll serially (one-second default), with no overlapping requests or catch-up queue after sleep. Worker graph/summary subscriptions provide changes between inventory polls. Cancellation drains subscriptions without ending sessions; discovery failure clears readiness and retains known inventory for explicit End. Retry only read-only discovery on a healthy control connection, never an uncertain mutation.

The gateway runtime owns its guardian control connection, directory monitor and native route owner as one lifetime. Require successful initial inventory before exposing that runtime; per-worker graph discovery may still be pending. Reconcile routes after each completed inventory refresh without creating a second polling loop. Shutdown and monitor failure cancel listeners, drain observations and close the guardian connection without End. Preserve the discovery failure for callers. Explicit End resolves a concrete authority once and delegates to the existing End/Forget sequence; it does not retry an uncertain mutation.

Scoped workers advertise the internal `workspaceGraph` feature. `observeWorkspaceGraph(true)` atomically returns the current graph (or nil when none is published) and rearms one graph-event credit. While an event is outstanding, later changes coalesce; consuming it and rearming returns the latest complete graph at the worker's command-order boundary. Only the current authenticated local gateway may subscribe. Graph metadata does not establish applied PTY geometry, an attachment lease or terminal-frame readiness; those retain their existing acknowledgements.

Resolve workspace selectors against one inventory snapshot. Explicit IDs may identify unavailable workers for End; routing additionally requires current graph/summary readiness. Retain the last known summary only for the same guardian authority, and never use it as readiness evidence. Exact names take precedence over ID prefixes of at least eight hex digits. Reject duplicate names, ambiguous prefixes and tied newest creation timestamps. If an entry has unknown name/creation metadata, require an explicit ID rather than silently excluding it from name or latest selection. An unavailable newest workspace must not cause latest to select an older healthy one. A definitively empty worker has no published workspace to include in name/latest selection.

Clients obtain fresh attachment authority and full frames; discard old delta baselines, frame acknowledgements and resize requests. Stable workspace identity is separate from transport epochs. Preserve explicit takeover; reconnect does not steal another controller's lease. Old grants and uncertain input must not be reused. Add negotiated capability fields or a new protocol revision if existing SMX/RST validation cannot express the distinction.

Native bootstrap uses a separately versioned gateway control endpoint for inventory, route selection, explicit creation and targeted End. A fresh control-server identity fences commands from a replaced listener. Authenticate same-user/signing identity before accepting commands. Keep one outstanding command per connection until its result is acknowledged, with bounded command/result retention, operation and acknowledgement deadlines, and at most one cached retransmission. Identical duplicates never rerun mutations or extend deadlines; conflicting sequences close the connection. Closing this listener closes its transports without ending the runtime or its sessions.

The native control client validates version, OS peer identity, sequence, reply type and endpoint presence before acknowledging a result. A route returns workspace identity and the selected worker's server instance alongside a gateway-owned endpoint. Bind the terminal connection to the authenticated gateway PID and verify the worker server instance through its welcome. Preflight command payloads before encoding or submission. A lost or timed-out command has an uncertain outcome and is never automatically replayed; use the caller-supplied workspace ID to inspect creation. Keep terminal SMX and remote transport negotiation separate from this native bootstrap protocol. The async client owner bounds pending work to 64 commands and 4 MiB of logical payload, including its transmitted command. Cancelling a queued request removes it before submission; cancelling a transmitted request abandons only its caller until the result or connection failure releases the slot and reservation. A command refusal leaves a healthy connection usable. Closing control does not close terminal connections already returned to callers.

A selected-workspace native listener pins the full guardian authority, not just the workspace ID. Authenticate each frontend before requesting its worker endpoint, resolve the endpoint through the current guardian connection, and reject a changed authority. Bound pending admissions together with live relays (64 per listener by default). Closing the listener cancels admissions and channels without granting a writer lease, replaying a command or ending the workspace. The aggregate route owner bounds listeners (32 by default) and shares one connection allowance across them (64 by default), including pending guardian lookups and live relays. Reuse a listener only for the same full authority. Reconcile unavailable, retired or replaced entries before new selections and when processing inventory changes; close their transports without End. Refuse capacity exhaustion rather than evicting another active route. Releasing a failed admission or closing a listener returns its connection allowance exactly once.

Frontend workspace switching owns one selected worker transport and at most one
pending selection. Resolve and attach the destination before retiring the
previous transport; a refused destination must not release the existing lease.
Takeover requires the explicit expected lease generation. After successful
selection, close the old transport, discard its presentation work and establish
fresh geometry/subscriptions/full frames on the new connection. Tag frontend
work with a fresh selection identity so late old events cannot update the new
workspace. Terminal frontends must negotiate the supported terminal profile on each routed worker connection. Suspend input at switch submission, cancel and drain the old event reader, and fence old event, command, paste and input-rejection callbacks before replacing presentation state. Cancel a pending selection by closing its candidate transport, never
by replaying its attach or restoring a controller displaced by an already
accepted explicit takeover. Session closure drains owned transports without End
and leaves shared gateway control caller-owned.

A gateway relay must not return worker frame or inbox credit merely because it consumed an upstream event. Hold delivered frame identities per pane and inbox revisions in delivery order until the downstream consumer acknowledges them. Reject stale, duplicate or out-of-order acknowledgements before forwarding credit. Receiving or caching a frame in the gateway is not proof that the frontend installed it.

Relay inbox subscriptions require negotiated `inboxAcknowledgementTokens` support from both endpoints. Each delivered update carries a fresh opaque token; acknowledge the exact token and revision once, in delivery order. The worker bounds outstanding tokens by its existing inbox credit limit and discards them on unsubscribe. Serialize subscription changes and clear held relay credit after successful unsubscribe. Missing, stale or duplicate tokens cannot release a new subscription’s credit, even when revisions repeat. Legacy direct clients retain their existing protocol; a relay refuses an unsupported inbox subscription before forwarding it.

Worker-owned attention records survive gateway restart. Aggregate them again using workspace/process identities and revision cursors. Keep delivery acknowledgements with the worker so reconnect does not intentionally redisplay acknowledged notifications; an external notification with an uncertain delivery outcome is not automatically retried. The guardian knows nothing about inbox contents.

Service-scoped JavaScript remains in the gateway/coordinator. Gateway restart reloads scripts once and resets volatile script variables; disclose this limitation. It does not reset worker terminal state. Do not replay automation events or external effects merely because the gateway reconnects.

### 5.2 Ordinary update

1. Verify and stage immutable gateway/app and worker builds without changing the selected versions.
2. Pause new worker admission at the guardian and serialize changes to the selected worker build. Let already-admitted launches settle within a bounded wait; unresolved admissions defer the update.
3. Recheck the candidate against fresh guardian inventory and required capabilities, including retained unavailable workers. Verify that both the candidate and retained rollback gateway support the proposed worker selection. On incompatibility, preserve the current selections and resume admission.
4. Replace/re-register only the gateway/app; reconnect to surviving workers. Keep admission paused across gateway replacement.
5. Verify readiness, then select the new worker for future workspaces and resume admission. Existing workers keep running unchanged. On failure, restore the compatible gateway and prior worker selection before resuming admission.
6. Collect only artifacts that are neither pinned nor retained as selected or rollback builds.

An update succeeds without migrating a single live worker. Capability B may subsequently migrate compatible workspaces one at a time. Failure or incompatibility of migration is a deferred worker upgrade, not failure of the already installed app update.

Protocol preflight reads fresh guardian inventory, including unavailable workers
and pending admissions. Worker protocol metadata comes from the retained,
validated immutable build manifest, not from reopening installation paths or
assuming the gateway's current protocol. Missing metadata defers the update.
A compatible inventory snapshot is not an installation permit: the updater must
validate the candidate artifact and prevent admission/build-selection races before
its final compatibility check and replacement.

Rollback requires a gateway compatible with the currently running guardian/workers. Keep a compatible gateway build available; do not imply app rollback reverses live worker state.

Use one guardian-owned admission barrier for this sequence, not a second migration transaction. A `replacing` pause survives gateway disconnect and is inspectable by the replacement gateway. Authenticate changes against the current gateway and a monotonic barrier revision; every accepted change advances that revision so a delayed resume cannot undo a newer pause. Pausing blocks new worker admission, not existing terminal I/O, discovery or targeted End. It grants no installation authority by itself. Record a phase with the pause: `settling` until the updater begins step 4, then `replacing`. Only the current gateway advances it, using the barrier revision. Use a 30-second deadline for settling admitted launches. The guardian enforces it: if the phase is still `settling` at expiry, it resumes admission with the unchanged selections and advances the revision, so the update is deferred even if no updater survives. A gateway that binds while admission is paused in `settling` did not start that update and cannot finish it, so the guardian resumes admission the same way when it binds. If the updater disappears in `replacing`, leave admission paused until its successor verifies the installed gateway and worker selection and explicitly resumes, or restores the rollback gateway and prior selection first; neither timeout nor reconnect implies success, and the settlement deadline does not clear a `replacing` barrier. Updaters enter `replacing` with `GatewaySupervisor.beginGatewayReplacement`.

## 6. Capability B: on-demand checkpoints

Checkpoint only at a planned frozen cut. No periodic snapshots, event journal, disk flush or replay loop is required. The guardian retains the opaque checkpoint in bounded memory until migration finishes, then releases it. It is not a recovery base for later worker crashes.

Use a versioned, sectioned, checksummed format with build/schema identifiers, required features, identities, graph revision, pane watermarks and a canonical logical-state digest. Encode explicit fixed-width values and byte order; never dump pointers, Dispatch objects, spans or Swift object layouts.

| Section | Required content |
| --- | --- |
| Engine | Main/alternate grids, history/order/addressing, cursor, modes, margins, tabs, rendition, palettes, character sets, titles/directories, geometry and input modes |
| Parser | Partial UTF-8 and escape/control sequences, parse state and bounded accumulators |
| Tables | Graphemes, hyperlinks, prompt/command markers and all references needed by retained rows |
| Kitty graphics | Section 15, only when images exist: each screen's images, pixels, animation frames and placements ([spec.graphics.md §18](spec.graphics.md#18-durability-and-checkpoints)) |
| Workspace | IDs, graph/layout revision, active pane/tab, zoom, launch settings, retained exit states and workspace attention/snooze state |
| Continuity | Terminal/frame/geometry revisions, operation watermarks, live controller/observer records and resolved external-operation state |

The guardian writer state is referenced by a frozen writer revision, not copied into the engine checkpoint. Candidate import cannot enqueue input, emit query replies, spawn shells, send notifications or acquire leases. Derived caches may rebuild without changing terminal behavior.

Attachment records are provisional until activation validates their gateway and capabilities against the guardian. Importing them neither creates authority nor revives a revoked lease. Preserve viewer anchors when valid, but rebuild frame queues and require full frames after switching workers.

Before exporting, settle pending frontend clipboard/query operations using their existing completion/cancellation policy. Pause new automation mutations and timer-driven workspace changes. Completed notifications are not reissued. A barrier orders these settlements before the checkpoint; migration must not invent a second external-effect replay system.

Audit every stored field of parser, engine, pane runtime, graph and history types. Maintain a field inventory and round-trip fixtures with documented omissions. Preserve history limits and row addressing; compressed history exports logical content independently of process-local pointers. Validate counts, references, overflow, decompression bounds and budgets before allocation/import. Unsupported or corrupt state cannot partially activate a worker.

Require an explicit supported schema/semantic migration pair between builds. A shared protocol version alone does not establish checkpoint compatibility. Reject migration when the candidate cannot preserve the checkpoint's meaning and canonical state. Retain the old worker.

## 7. Planned replacement and the release boundary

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

The guardian owns one bounded in-memory transaction record containing the transaction ID, workspace, old/candidate identities, owner generation, phase, cut/digest, matching handshake acknowledgements, deadline and terminal outcome. Running is ordinary workspace state; only preparing, frozen, released and finished are transaction phases. At most one migration runs per host initially.

| Current phase | Allowed progress | Failure or cancellation before progress |
| --- | --- | --- |
| Preparing | Validate candidate and resources; close mutation admission and enter frozen | Fence/dispose candidate; leave old worker running |
| Frozen | Establish cut → import → assign generation → activate → release | Fence candidate; resume healthy old worker under fresh authority, otherwise mark unavailable |
| Released | Retire old worker and finish | Keep candidate as owner; failure of candidate makes workspace unavailable |
| Finished | Return the recorded outcome until acknowledged retirement | No further ownership transition |

An abort from frozen is reported as `aborting` until the old worker acknowledges that admission reopened under the fresh authority, or for at most 500 ms before the outcome becomes unavailable (§7.3). Cancellation during preparation finishes directly. `aborting` is a reporting phase of abort, not a further ownership transition.

Import, generation assignment and activation are ordered handshakes within frozen, not additional ownership commits. Each names the transaction, operation and candidate generation. Import must match the settled cut/digest; activation requires matching import readiness. Assignment fences the old generation but grants the candidate no effects while the gates remain closed.

Represent these prerequisites as fields in the transaction record. Derive routing eligibility and candidate effect admission from that record's release decision; do not maintain separately writable “committed”, “routable” or “I/O enabled” ownership flags. Acknowledgements establish prerequisites, not independent authority. Reuse the existing bounded command/result window for retries and outcome retirement rather than adding a migration-specific replay protocol.

The **release boundary** is one serialized guardian decision. Recheck the absolute deadline, matching cut/import/activation acknowledgements and old-worker availability; record release before opening candidate gates. From that decision onward, treat the candidate as changed even if no byte has moved. Routing, full-frame delivery and retirement are consequences of release, never additional commits.

Use this record as the sole authority for ownership and failure disposition:

- Before release, abort fences the candidate and resumes the unchanged, healthy old worker under fresh authority. The cut becomes valid only after all settlement watermarks agree.
- After release, never resume the stale old worker. Cleanup failure leaves retirement pending; it cannot convert release into abort. Keep the old build pinned until its process and resource references are gone.
- Finished retains whether release occurred and whether the old worker resumed or the workspace became unavailable. Cleanup must not erase that decision.

Transitions name the transaction and expected phase. Duplicate transitions or handshakes return the recorded result; conflicts, stale generations and out-of-order handshakes have no effects. Retain terminal outcomes until acknowledged through a bounded retirement window; refuse new migration when that window is full. After an uncertain reply, query the record rather than infer ownership from timeout. The guardian enforces abort and deadlines without a connected gateway (§7.3). No durable log is needed because guardian death already ends the preservation guarantee.

### 7.2 Procedure

1. **Prepare.** Validate signatures, versions, candidate health and peak memory admission while the old worker continues. Start the candidate dormant. Wait, within the preparation deadline, until the workspace has no outstanding spawn, creation or launch. Launches can take up to the 15-second creation deadline (§3.1), longer than the frozen interval allows.
2. **Freeze admission.** Reject new input, graph mutations and resize requests with explicit retryable status. Preserve the distinction between unsent client input and uncertain already-submitted input. Close admission atomically with a check, on the worker's command queue, that no launch is outstanding; if one was admitted since step 1, return to preparation. Settle external operations and timers.
3. **Establish cut.** Pause PTY reads/writes after in-progress syscalls settle. Deliver already-read output and drain already-admitted worker operations through explicit watermarks. Collect resulting writer submissions and acknowledgements without requiring their queued bytes to reach the PTY. If reply pressure prevents reaching a cut, abort; do not deadlock waiting for a write while writes are paused. Old worker confirms its queues and graph are frozen.
4. **Export/import.** Export a complete checkpoint and writer revision. Candidate imports without effects and reports ready with the exact cut/digest. Invalid state aborts migration.
5. **Assign and activate.** Guardian fences the old generation and assigns a new one, while keeping I/O and mutation gates closed. Candidate acknowledges activation and ability to serve. The old worker remains unchanged and available for rollback.
6. **Release.** Guardian validates and records the irreversible release decision on its serialized control path, then opens the candidate's gates and resumes its existing byte writers and output transport. Gateway routes attachments to the candidate and publishes full frames. No queued write is resubmitted.
7. **Retire.** Old worker exits through a migration-only path with no authority to terminate shells. Release checkpoint memory and obsolete build pins when no process/resource references them.

Until release, only barrier/activation protocol messages may reach the candidate; no direct gateway bypass may deliver mutations. Gateway traffic must honor the guardian's gate. Freeze worker timers too. The guardian may observe child exit but holds that status for the selected owner after release/abort. Shells can keep computing; a full PTY buffer may temporarily block their output.

A gateway disconnect or explicit cancellation during the freeze invalidates the cut: abort migration, apply capability revocation and paste cleanup, then resume the old worker. End is serialized against release: before release it aborts the migration; after release it targets the selected new owner without rollback. In either case it terminates only its authorized targets. Do not replay a queued graph mutation into both workers.

Distinguish abandoning replacement from ending the workspace. Cancellation during preparation disposes the dormant candidate without rotating the healthy old worker's authority. Cancellation after admission closes uses the fenced rollback path. An authorized End before release fences the candidate and proceeds directly to termination; it must not briefly resume old-worker input or require successful rollback before terminating retained processes. End/Forget retain their existing lifecycle acknowledgements (§8), with no additional migration teardown protocol.

### 7.3 Deadlines and failures

The guardian owns the migration deadlines. Preparation has a 30-second deadline; expiry disposes the candidate without freezing or changing the old owner. The entire frozen interval, including activation, has one 2-second watchdog. Every settlement, export, import and activation wait uses the remaining time from that same absolute deadline on a monotonic clock; no handshake, retry or coordinator reconnect restarts or extends it. Check expiry on the serialized release path before opening the gates; a delayed timer callback cannot authorize a late release. On expiry before release, fence the candidate and resume the old worker under a fresh generation. If the old worker cannot acknowledge resumption, mark the workspace unavailable; never claim a bounded successful rollback from an unresponsive process.

Start the frozen-interval clock when mutation admission first closes, including settlement and export time. Abort begins by its deadline; allow a further 500 ms for old-worker resumption before reporting unavailable. Report the measured total interruption, including rollback, separately from the successful-migration pause target.

| Failure | Required action |
| --- | --- |
| Candidate fails/hangs before freeze | Dispose candidate; old worker continues |
| Import mismatch, lost activation reply or candidate hang before release | Query transaction; if unreleased, abort and resume old with fresh authority |
| Coordinator disappears before release | Abort; revoke its attachments and apply cancellation before reopening admission |
| Coordinator disappears after release | Candidate continues; replacement gateway discovers it |
| Old worker dies at any point before release | Abort and mark unavailable, even if candidate import is complete; promotion after old-worker failure belongs to deferred crash recovery |
| Candidate crashes/hangs after release | Fence it and mark workspace unavailable; do not unfreeze the stale old worker |
| Late old-worker input, resize, End or frame | Reject by generation before effect or presentation |

On rollback, keep the same guardian writer queues/offsets; never restore a saved writer copy. Rebind internal ownership to the fresh generation only after fencing the candidate. Reuse valid client lease identities only if their gateway is still alive; otherwise cancel them. Discard candidate frames and reset display baselines on every ownership switch.

The migration deadline is independent of the normal worker-health watchdog: a responsive worker can still miss a migration deadline. Expected frozen I/O is not itself a health failure; control and barrier progress must remain observable. Neither watchdog can extend the migration deadline or reopen a released transaction. A worker watchdog must detect nonresponse within 5 seconds using a control path independent of bulk output. Its health acknowledgement must establish pane-queue progress, not just that an unrelated heartbeat thread is alive; ordinary idle panes and explicit transport backpressure remain healthy. Fence on expiry, stop PTY I/O and report unavailable. This bounds detection, not recovery: exact state restoration after release is outside the two capabilities.

## 8. Failure behavior and resource bounds

On active-worker death or watchdog expiry, preserve guardian-owned processes/descriptors, stop reads and writes, and revoke user-input capabilities. Discard output already buffered for that worker and release its budget: no emulator can apply it, and exact recovery is deferred (§12.1). Report “terminal worker unavailable; processes retained” and offer explicit End. Do not attach a fresh emulator, replay input or restart a shell automatically. A fresh workspace is a separate user action; it does not silently terminate retained processes. Retained unavailable panes remain addressable for termination and count toward resource limits.

Workspace teardown has two acknowledgements: End accepts termination; Forget releases the inventory entry, capacity and build pin only after End and all owned workers, panes and pending launches have finished. Both commands validate the current gateway and exact workspace authority on the guardian queue. Premature Forget returns a retryable quiescing result; stale authority has no effect. Retain duplicate results using the existing bounded command window. After a lost connection, inspect inventory before retrying cleanup; an absent entry is already retired, while a different generation is a different owner.

Guardian death creates a new incarnation on restart. Old attachments fail; matching PIDs do not establish ownership. Mark known old sessions lost. This edition does not adopt orphaned shells. Capability C (§12.2) can reopen saved layouts with fresh shells and show saved output read-only; that is not adoption or restoration of the old session.

| Resource | Initial policy |
| --- | --- |
| IPC | Maximum 1 MiB payload chunk; credit-bounded total queues and reserved control capacity |
| Buffered PTY output | 1 MiB per pane, 16 MiB per workspace, 64 MiB host aggregate; stop reads before capacity is exhausted |
| Input/replies | Preserve existing admission budgets, paste reservations and reply provenance |
| Worker command admission | Per workspace, at most 128 outstanding records each for input, replies and controls; encoded-byte limits 8 MiB, 1 MiB and 1 MiB respectively, including the in-flight record |
| Migration | One candidate/checkpoint per host; reserve old worker + candidate + export/import peak before freezing |
| History | Preserve current logical pane/global budgets; compression does not create admission capacity |
| Checkpoints | On demand, memory only; declared sizes bounded by admitted terminal/history plus explicitly accounted metadata |

Numerical budgets are proposed starting limits, not measured guarantees. Account for allocator overhead and frame copies as well as logical payload. A slow worker applies backpressure; memory pressure rejects migration while the old worker keeps running. Disk-full failure can prevent installation but cannot stop existing PTY I/O merely because no snapshot can be saved. Do not introduce a disk dependency into migration.

## 9. Packaging and guardian maintenance

Install a separately signed guardian helper bundle outside the replaceable app, with independent LaunchAgent identity and immutable resources. Qualify the supported Service Management registration mechanism for that layout before implementing the rest. App/gateway replacement must neither unregister that job nor invalidate worker resources. Detaching a child is not a substitute for independent lifecycle qualification.

Apple documents that unregistering a running LaunchAgent terminates it. The existing agent's unregister-and-replace sequence therefore cannot be reused for the guardian during ordinary updates. Verify registration, approvals, update/uninstall and child lifetime in a Developer ID signed build. [Apple: unregister](https://developer.apple.com/documentation/servicemanagement/smappservice/unregister%28%29?language=objc), [Apple: register](https://developer.apple.com/documentation/servicemanagement/smappservice/register%28%29?changes=_4).

If the proposed helper layout fails qualification, revise packaging before claiming durability. This is the first delivery gate. Keep workers, launchers, terminfo, libraries and shipped shell resources such as `swsh` in signed immutable version directories. Pin versions for live processes and pending migrations; collect only unpinned builds. Persist installation manifests as needed for installation integrity, not as live-session authority. Use owner-only directories and validate signatures, paths and symlinks before launch.

The worker registry layout is `<root>/<build>/Worker.app`, with `swiftmux-worker`, `swmux-launcher` and `swsh` in `Contents/MacOS`, and `terminfo` plus `build.json` in `Contents/Resources`. Keep additional libraries/resources inside the same signed bundle. The sealed manifest names its schema, build ID and supported guardian/worker protocol versions. Publish a complete version directory without replacing an existing version in place. The live guardian owns pins and collection decisions; an installer must not infer collectability from its own process-local registry or a stale inventory snapshot. Selected builds remain protected even when no workspace uses them.

A staged gateway bundle carries `Contents/Resources/gateway-build.json` in its
resource seal. Schema 1 declares a bounded build identifier, guardian protocol,
unique supported worker protocols and native control protocol. Validate the
bundle and `Contents/MacOS/swiftmux-gateway` against separate signing requirements
from installation policy; declarations cannot supply their own trust policy.
Reject unsafe paths, malformed/oversized metadata and unsupported declarations.
The candidate must contain exactly the expected LaunchAgent and no LaunchDaemon.
Match its bundle/job identities, gateway executable, guardian/control services,
signing-identity argument, bundle association, lifecycle flags and optional log
paths against installer-owned policy. Reject extra launchd keys, service names
or jobs; a valid signature does not authorize changing the installation topology.
Validation produces preflight metadata, not an immutable pin or install permit;
the updater must own the staged copy and revalidate it before publication.

Gateway candidates use a separate owner-private version root with layout
`<gateway-root>/<build>/Gateway.app`. Copy into a private temporary directory,
validate that copy under the installation policy, then atomically publish with
replacement forbidden. Reject recursive source/destination layouts and invalid
build IDs. Reloading a published candidate revalidates its signatures, metadata
and directory/build agreement. Staging neither registers the candidate nor
changes the selected gateway; collection requires a separate ownership decision.

Publish versions by copying into a private staging directory, validating the copy and atomically renaming it with replacement forbidden. Persist only the selected build and one rollback choice in an owner-only `.selection.json`; flush its temporary file before atomic publication. Changing that choice affects future worker launches, not existing workspace pins. Retain the previous selection until it is superseded or rollback retention is explicitly cleared. This installation metadata neither restores sessions nor permits collection of builds referenced by the live guardian.

Guardian upgrades retain the existing empty-state barrier: settle running, unavailable and retained-exit workspaces, launches and teardowns; unregister with completion ordering; replace/register; verify the new incarnation. Explicitly ending live sessions requires the existing confirmation. Uninstall follows the same rule. OS/user disabling of the background item remains authoritative.

The initial transition from today's monolithic agent also requires the empty-state barrier. Do not attempt live adoption of its shells or terminal state. After transition, never silently fall back to a nonpersistent local shell.

The separate `swiftmux-gateway` executable composes native control and the gateway
runtime. Its installation arguments explicitly name `--guardian-service`,
`--guardian-identifier` and `--control-service`; reject missing, duplicate or
unknown options, invalid identifiers and overlapping service roles. Authenticate
the guardian using both its configured literal identifier and the verified team
requirement. Require team signing before connecting or listening. Expose the
frontend listener only after initial inventory succeeds. SIGTERM/SIGINT close
control ingress, drain work and close the runtime without End. Discovery failure
also drains the runtime and exits for launchd supervision; it never launches a
fallback shell. Do not reuse the monolithic agent's endpoint for this distinct
bootstrap protocol before frontend and installer transition is implemented.

## 10. Security, compatibility and diagnostics

Authenticate same-user IPC peers using the existing signing policy extended to the helper and pinned workers. Bind capabilities to connection, incarnation and generation. No remote peer can submit a guardian checkpoint/build path or directly launch processes. Validate counts, lengths, sequence windows and decompression bounds before allocation or mutation.

Expose separate capabilities for update durability and planned replacement. Show active worker build, deferred migration reason, pause state and unavailable-process state. Do not conflate gateway timeout with shell loss. Preserve local observer restrictions and explicit takeover across local/remote clients.

Record transaction IDs, owner generations, phase/cut, buffered byte counts, pause/activation timings and rejection reasons without terminal/input/clipboard payloads. Status inspection must not acquire a writer lease. A full frame after reconnect proves display readiness, not that uncertain input was never written.

## 11. Independent delivery and acceptance gates

| Stage | Deliverable | Release gate |
| --- | --- | --- |
| A0 | Signed independent guardian lifecycle proof | Gateway unregister/replace leaves guardian, shell PID and job control intact |
| A1 | Guardian I/O + worker-owned workspace + restartable gateway | Existing terminal behavior, cancellation and termination regressions pass |
| A2 | Versioned builds, discovery and compatible updates | UA1–UA8 below pass; ship update durability without checkpoint code |
| B0 | Field inventory and on-demand checkpoint codecs | Canonical state round trips and mixed-version compatibility fixtures pass |
| B1 | Frozen cut, activation/release gate, rollback and deadlines | MR1–MR8 below pass; ship planned replacement independently of §12 |
| C0 | Saved-layout metadata, sealed store, End dispositions, discovery and template reopening (§12.2) | RS1–RS11 pass; requires A2, not B |
| C1 | Opt-in saved output, paged export and read-only viewer (§12.2.5, §12.2.8) | RS12–RS14 pass, with export and write cost measured |

### 11.1 Update durability acceptance

| ID | Scenario | Required evidence |
| --- | --- | --- |
| UA1 | Gateway normal exit, SIGKILL and signed app update, attached and detached | Same guardian/workers/shell/job PIDs, variables, layout and foreground programs |
| UA2 | Local/remote reconnect, stale grants and simultaneous takeover | Stable discovery, full frames, fresh authority and one writer |
| UA3 | Partial write, open paste, deferred reply and gateway loss | Existing cancellation and byte ordering; no duplicated uncertain input |
| UA4 | Mixed worker builds, concurrent admission/selection, updater loss, gateway rollback and artifact collection | Final compatibility check under admission barrier; stale resume rejected; a `replacing` pause survives gateway loss while a `settling` one resumes; compatible rollback; live resources pinned; incompatible update deferred |
| UA5 | Active-worker crash/hang and guardian loss | Honest unavailable/lost states, bounded queues, explicit targeted End, no automatic shell/emulator replacement |
| UA6 | Spawn result lost across gateway restart; natural exit and End races | No duplicate launch/reap, no unrelated PID signalling or resurrected pane |
| UA7 | Spoofed peer, stale generation, memory pressure and full output buffers | Rejection before side effect; bounded backpressure; other workspaces remain usable |
| UA8 | Initial adoption, guardian maintenance, uninstall and reboot | Empty-state ordering, required End confirmation, no false restoration claim |

### 11.2 Planned replacement acceptance

| ID | Scenario | Required evidence |
| --- | --- | --- |
| MR1 | Replacement under interactive input and output load | Same processes, equivalent terminal/history and exact accepted byte-write ordering |
| MR2 | Split UTF-8/escape strings, alternate screen, reflow, compressed history and search anchors | Canonical state and subsequent behavior equal uninterrupted execution |
| MR3 | Partial writes, open paste and reply-pressure stall at cut | Writer stays authoritative; no resubmission; cut succeeds or aborts by deadline |
| MR4 | Candidate crash/hang at every phase and frozen-phase handshake, especially after assignment before release | Fresh-generation rollback before release; unavailable state after release; stale owner fenced |
| MR5 | Lost activation/release acknowledgement, duplicate/conflicting transitions, repeated handshake delays and gateway disappearance | Retained guardian outcome queried; bounded result retirement; one frozen deadline never extended by retries or reconnect; release after expiry rejected even with delayed timer delivery; no guessed ownership or duplicate release |
| MR6 | End, child exit, clipboard completion, timer and automation races | One ordered disposition; End before release terminates without reopening input or waiting for rollback; no duplicate external effects, stale graph mutation or shell recreation |
| MR7 | Incompatible schema, corrupt checkpoint, oversized section and insufficient memory | Bounded refusal; old worker remains usable when healthy |
| MR8 | Old-worker death and rollback failure; signed mixed-version migration | No unsupported recovery claim; successful migration preserves state and resource pins |

Use deterministic protocol/state-machine tests, real-PTY integration tests and signed package lifecycle tests. Compare canonical engine state, history addressing and traced writer output against uninterrupted runs; randomize chunk boundaries and failure timing. Cover native SMX, `swmux`, roaming and supported observers. No passing connection test substitutes for same-process and terminal-semantic evidence.

Measure preparation, total frozen interval, activation/rollback latency, CPU, IPC volume and peak RSS for idle shells, full history, many panes and sustained output. Initial target: p95 frozen interval below 250 ms for a workspace with 16 MiB history on recorded Apple silicon hardware. The 2-second frozen-interval watchdog in §7.3 covers activation too; it is distinct from the 5-second normal worker-health watchdog. If workloads exceed it, defer migration and retain the old worker; pre-copy requires a separate measured design change, not silent deadline expansion.

## 12. Extensions: deferred crash recovery and saved layouts

### 12.1 Exact unexpected-worker-crash recovery

This requires its own specification before implementation. Transport buffers and an old migration checkpoint are insufficient once output has been consumed or terminal state has advanced. Define a complete event/effect journal, checkpoint retention, deterministic replay, budgets and failure behavior.

In particular, distinguish effects that are absent, accepted/unwritten, partially written, completed and cancelled. A reply generated after a crash must be emitted if it was never accepted, resumed only from its recorded offset if partially written, and suppressed if completed/cancelled. “Suppress replay effects” alone loses replies. Define stable effect identities and engine-version replay compatibility; checkpoint compatibility does not imply identical future replay behavior. Prove retirement of events cannot discard unresolved effects.

Guardian survival remains the boundary unless a further design solves guardian ownership and PTY-write ambiguity. A disk transaction and a PTY write are not atomic. Do not claim general exactly-once command execution. This extension needs dedicated crash injection at every event/effect acknowledgement boundary and cannot retroactively strengthen Capability B's current guarantees.

### 12.2 Saved layout and history after reboot

Capability C lets a workspace lost to guardian death, logout or reboot be reopened as a **new** workspace with the same shape: tabs, splits, names and working directories, with fresh shells. Optionally, the earlier main-screen output can be shown read-only. Saved presentation is not live process recovery. Fresh shells require explicit action, fresh process/terminal incarnations and validated launch settings; never replay historical input, commands or external effects.

Keep this storage independent of the guardian's live I/O and migration release gate. Capabilities A and B require no database or periodic disk checkpoint, and C adds none to them: the gateway writes its store asynchronously, off the PTY I/O, command-admission and migration paths. Deliver C0 (saved layout) after A2, and C1 (saved output) after C0. C does not depend on B.

#### 12.2.1 Decisions

| Decision | Consequence |
| --- | --- |
| The gateway owns the store | Only the gateway reads, writes and deletes records. The guardian has no knowledge of the store. Workers supply metadata and exports on request and never touch the disk |
| Follow the graph, but not exits | Layout writes follow `observeWorkspaceGraph` updates. Changes caused by commands are saved promptly. Changes caused by process exit wait out a hold, so shutdown cannot shrink a saved layout (§12.2.5) |
| End carries a disposition | End commands state why the workspace ends. The worker keeps it, with its now-empty graph, until End and Forget retire it; the gateway applies it to the record first (§12.2.6). The guardian learns nothing about saved layouts |
| Save layout by default; save output only by opt-in | Layout makes reboot recovery useful by default. Output can hold secrets, so it stays off until enabled |
| Seal every record | Paths, names and arguments are sensitive too. §12.2.4 states what sealing does and does not protect against |
| Ask before reopening by default | Automatic reopening is a standing user choice and only ever starts login shells |
| The requesting frontend supplies launch settings | Reopening resolves the shell, environment and launch policy exactly as New Workspace does. The record contributes only shape, names, directories and, on explicit request, the worker's reopen command |
| Keep saved output outside the terminal engine | A separate read-only viewer renders it. It never reaches a PTY, parser, `TerminalState`, link handler or automation |

#### 12.2.2 Policy

The policy is service-scoped state owned by the gateway, not frontend configuration. App instances with different configuration files, and `swmux`, therefore cannot disagree about it.

| Setting | Values | Default | Meaning |
| --- | --- | --- | --- |
| Save layout | on, off | on | Save layout records for live workspaces |
| Save output | on, off | off | Also save bounded main-screen output (C1). Requires Save layout |
| Reopen at launch | ask, automatic, never | ask | What the app does with Saved records when it launches |
| Retention | 1–365 days | 30 | How long a Saved record is kept after it was first offered (§12.2.9) |

The gateway stores the policy with a monotonic revision in `~/Library/Application Support/SwiftMux/saved-policy.json` (mode 0600). The file sits outside the record store, so deleting the store never resets the policy. A missing file means the defaults. An unreadable or invalid file disables writing and deletion until the user sets the policy again; report it.

Change the policy only with an explicit `setSavedPolicy(expectedRevision:)` gateway control command. The native Settings pane under the app menu's Terminal Service item sends it, as does `swmux saved policy`. Frontends never send the policy on attach or configuration reload. A stale expected revision is refused.

A store operation records the policy revision when it starts. It rechecks the revision on the store's serial queue immediately before publishing, and drops the result if the policy no longer permits its content.
- Turning Save output off cancels running exports and rewrites every record without output under a new key. It deletes the old generations and the old key before the command is acknowledged (§12.2.4).
- Turning Save layout off deletes all records and the key before acknowledgement. The policy file remains.

A workspace can opt out of output saving (**Workspace › Don't Save Output**). The worker keeps the flag as workspace metadata, reports it to the gateway, and carries it into a reopened workspace (§12.2.7).

Remote and forwarded clients cannot list, read, change or reopen saved records; the roaming facade remains screen-only. Saved records are reachable only through the authenticated local native control endpoint used by the app and `swmux`.

#### 12.2.3 Worker metadata and record contents

The graph already carries workspace and tab names, split trees with ratios, the active tab and pane, the zoomed pane and per-pane working directories (`WorkspaceSnapshot`, `TabSnapshot`, `PaneSummary` in `Messages.swift`). It has no per-pane launch command and no cause of change. C0 adds a negotiated `savedLayoutMetadata` feature to the gateway-only graph subscription (§5.1). Frontend snapshots do not change.

| Field | Meaning |
| --- | --- |
| Pane launch | `loginShell`, or `command` with its argv (at most 4 KiB encoded). A longer command is recorded as `commandTooLong` and reopens as a login shell |
| Reopen command | The one command a chosen slot would run, decided by the worker ([spec.md](spec.md#osc-7577-program-resume)). A runnable program resume wins; otherwise the pane's launch argv. `directoryRequired` is set only when the program sent `cwd`. `origin` is `resume` or `launch`, and the chooser uses it as the label. Absent when the slot would start a login shell. The gateway copies this command and does not choose again |
| Program resume | The accepted OSC 7577 argv and `cwd`, kept beside the launch argv so an older reader can still prefer the resume command. The gateway ignores it when a reopen command is present |
| Pane local directory | The last reported directory when it is local (see below); otherwise absent |
| Output opt-out | The workspace's Don't Save Output flag |
| Change causes | The set of causes coalesced into this graph event: `command` (any attachment, CLI or automation command), `exit` (process exit or launch failure) and `metadata` (names and directories) |
| Output revision | Per pane, a counter advanced when applied main-screen content changes (C1). It is read only by export requests and never causes a graph event |

The engine currently accepts any `file://` OSC 7 URL as the working directory (`TerminalState.swift:259-264`). Workers must record the URL's host. They report a local directory only when the host is empty, `localhost`, or the Mac's own host name (case-insensitive, with or without `.local`). Directories reported from SSH sessions are therefore never saved. Split directory inheritance should use the same check.

A record holds:

| Section | Content | Tier |
| --- | --- | --- |
| Header | Format and schema versions, writing build, record ID (the source workspace ID), generation, store sequence, guardian incarnation, layout revision, `savedAt` (UTC, for display only), `firstOfferedAt`, `reopeningAs` and disposition | C0 |
| Workspace | Name, tab order and names, split trees (axis, ratio), active tab and pane, zoomed pane, output opt-out | C0 |
| Panes | Stable slot index, local directory, launch (`loginShell`, `command` argv or `commandTooLong`), optional program resume argv and cwd, optional reopen command (argv, directory, whether that directory is required, origin) | C0 |
| Output | For each pane, the newest main-screen rows in the at-rest row format (§12.2.4) | C1 |
| Previous output | Output carried over from the record this workspace was reopened from, kept until viewed and dismissed (§12.2.8) | C1 |

Never save:
- environment values or program-reported titles;
- tab icons or alternate-screen content;
- cursor, mode or parser state;
- input, paste or clipboard data, including OSC 52 payloads;
- hyperlink targets or OSC 7501 attention records;
- PIDs, leases or capabilities;
- kitty graphics images or placements (a planned migration carries them in
  checkpoint section 15 only, [spec.graphics.md §18](spec.graphics.md#18-durability-and-checkpoints)).

#### 12.2.4 Storage format and protection

| Path (under `~/Library/Application Support/SwiftMux/`) | Purpose |
| --- | --- |
| `saved-policy.json` | Policy (§12.2.2); plaintext, with no terminal content |
| `saved/workspaces/<workspace-id>.<generation>.smxs` | Sealed record generations |
| `saved/quarantine/` | At most 8 unreadable files and 64 MiB, oldest dropped first |

`saved/` has mode 0700, its files mode 0600, and it is excluded from backups.

**Sealing.** A file holds the magic `SMXS`, a format version (UInt16, big-endian), flags, a 12-byte random nonce and an AES-256-GCM ciphertext and tag. The additional authenticated data is the magic, format version, flags, and the workspace ID and generation from the file name, so a file renamed to another record or generation fails authentication. The GCM tag is the integrity check; there is no separate checksum. The plaintext is a length-prefixed sectioned body: header, workspace and pane sections as canonical JSON, then any output sections. Validate every declared length, count and reference against §12.2.9 before allocation, as checkpoints do (§6).

**At-rest row format.** Output uses its own versioned binary encoding, not the SMX wire codec. SMX is a Codable JSON IPC codec, and its `PaneFrame` covers one viewport and carries title and cursor state. An output section holds:
- a palette of 256 RGB entries;
- a style table, where each style has foreground, background and underline colors (each default, a palette index or RGB) plus attribute bits;
- a grapheme table of UTF-8 strings, each at most `maxGraphemeScalars` scalars;
- rows, each a wrap flag and cell count followed by, for each cell, a grapheme index, width and style index.

All integers are fixed-width and big-endian. Keep fixtures for every format version and fuzz the decoder.

**Publication.** Write each new generation to a temporary file in the same directory, flush it with `F_BARRIERFSYNC`, and rename it to its final name. Generation numbers increase monotonically for each record. Then delete all but the newest two generations.

Readers use the newest generation that authenticates and validates, and quarantine any newer generation that fails. They ignore temporary files, which the gateway removes at startup. A write torn by power loss therefore falls back to the previous generation instead of losing the record. Routine writes do not use `F_FULLFSYNC`, which flushes the whole drive cache.

**Key.** Keep one 256-bit key in the user's login keychain, as a generic password the gateway creates, with its partition list limited to the gateway's team. Access it with authentication UI disabled, so the gateway never prompts.
- Only `errSecItemNotFound` while records exist means the key is lost. Delete those records, create a new key and report the loss.
- Any other failure (locked keychain, interaction not allowed, access denied, I/O error) makes the store unavailable. Do not read, write or delete records. Retry with backoff and again after the session unlocks, and report **Saved workspaces unavailable**.
- Never fall back to plaintext.

**Threat model.** Sealing keeps saved content unreadable in copied files, in other accounts and in backups. The store is excluded from backups, and the key stays in the keychain. Sealing is not a boundary against code running as the user. Other binaries signed by the same team can read the key without a prompt, and any process running as the user can request it through a visible keychain prompt. Deletion rotates or removes the key. However, APFS local snapshots can keep deleted files until they expire, and the login keychain is itself backed up. State both in Settings.

#### 12.2.5 Writing

- **Dirty tracking.** A graph event marks a workspace dirty only when a saved field changed: structure, ratios, names, active tab or pane, zoom, launch, local directory or output opt-out. A title change alone never causes a write.
- **Command-caused changes.** Write at most once every 5 seconds per workspace, and at most twice per second across the store, with one write in flight per workspace. Writes never block graph consumption, credit rearm or terminal I/O.
- **Exit-caused changes.** Hold a graph event whose causes include `exit` for 10 seconds before it can be written. Discard every held exit-caused change, and keep the last written record, if during the hold the gateway receives SIGTERM, loses its guardian connection or loses the workspace's worker. Command-caused changes coalesced with an exit share its hold. This keeps logout, shutdown and guardian loss from saving a layout that the processes dying around them have already shrunk. The hold decides whether an exit may change the saved layout. It does not choose the pane's reopen command; that choice is the worker's, including the 2-second grace in [spec.md](spec.md#osc-7577-program-resume).
- **Output (C1).** Every 60 seconds, for each live workspace with output saving enabled, request `exportSavedOutput(pane, ifChangedSince: outputRevision)` for its panes. An unchanged pane returns `notModified`. Otherwise the worker copies up to 2,000 main-screen rows or 2 MiB into one bounded export buffer per workspace. It serves the buffer in pages of at most 192 KiB, below `maxControlRecordBytes` and the client's 4 MiB bound, and releases it after the last page, on cancellation, or after 10 idle seconds. Workers refuse exports while the workspace is frozen for replacement (§7) or the pane shows the alternate screen; the previous output section is kept.
- **Shutdown.** On SIGTERM, the gateway gets one best-effort 2-second pass that writes pending command-caused changes only, never held exit-caused ones. Power loss or a crash can lose up to 5 seconds of layout changes and up to 60 seconds of output. Disclose this in Settings.
- **Failure.** A failed write (disk full, store unavailable, I/O error) keeps the newest good generation and shows **Not saved since <time>** for the workspace. It retries on its own timer, with exponential backoff capped at 5 minutes, whether or not the workspace changes again. Never stop PTY I/O, refuse commands or delay migration because of a storage failure (§8).

Measure CPU, write volume and export pauses for idle, busy and full-history workspaces before C1 ships.

#### 12.2.6 Ending and discovery

**Disposition.** End commands carry a disposition, set by whoever issues them. When a workspace ends, its worker reports the disposition in `savedLayoutState` (`SavedLayoutEnd`) and keeps reporting it until the gateway retires the empty worker with End and Forget:

| Disposition | Issued by | Effect on the record |
| --- | --- | --- |
| `ended` | End from a user, CLI or automation command, including `swmux end` and `end-all` | Delete |
| `retained` | End issued by an update with `endWorkspaces` (`UpdateCoordinator.install`), guardian maintenance, initial adoption, or uninstall without purge | Keep it as Saved |
| `exited` | Reported by the worker when the last pane exits | Delete after the exit hold; keep it if SIGTERM or guardian loss intervenes |
| — | Worker lost (unavailable) | Keep: the record stays Unavailable, then Saved under a new incarnation |

The gateway applies the disposition to the record and only then issues End and Forget for the empty worker (§8). A gateway that crashes in between finds the worker still in inventory, reads the same disposition and applies it again; deletion is idempotent. When the gateway itself ends a live workspace, it writes the `ended` disposition into the record before End, so a crash after End still deletes it. A worker shutting down (`prepareToExit`) reports `retained`. The guardian's own SIGTERM path (`GuardianServer.shutdown`) fences workers before terminating panes, so it produces no exit-caused graph changes. Records of the workspaces it stops remain Saved under the next incarnation.

**Classification.** After initial inventory (§5.1), classify each readable record:

| State | Condition | Shown as |
| --- | --- | --- |
| Live | Same guardian incarnation; the workspace is in inventory and available | The live workspace; the record keeps updating |
| Unavailable | Same incarnation; the workspace is retained but unavailable (§8) | The unavailable workspace, plus **Reopen Layout in New Workspace** |
| Saved | A different incarnation, or a `retained` disposition | **Saved**, with `savedAt` and the writing build when it differs |
| Orphaned | Same incarnation, absent from inventory, and no disposition applied | Saved, and logged. Every Forget follows a disposition, so this happens only after outside interference |
| Newer | No readable generation, and the newest is a schema this build does not support | **Saved by a newer version**: listed, left untouched and not reopenable |

A record whose `reopeningAs` equals another record's ID has been superseded by that record, so delete it. This removes the duplicate left when a reopened workspace is itself lost before its source record was deleted.

#### 12.2.7 Reopening

Reopening is a gateway operation. A local frontend requests it from the Open Workspace chooser, from the launch prompt, or with `swmux restore <name|id> [--run-saved-commands]`. When Reopen at launch is set to automatic, the app issues the same request at launch, once for each Saved record, and never runs saved commands. The gateway runs at most one reopen per record at a time and refuses a duplicate request while one is in flight.

1. **Request.** The frontend builds its base `LaunchSpec`, environment snapshot and grid exactly as for New Workspace (spec.md *Launch settings*). It also names the slots, if any, whose saved commands the user chose to run.
2. **Template.** The gateway combines the request with the record. A chosen slot whose record has a reopen command gets that argv. When the command requires its directory, that path replaces the saved local directory and the slot is listed in `directoryRequiredSlots`. If that path is not an existing directory when the worker launches, the slot starts a login shell and the pane is labelled with the existing `directoryFallback`. A record written before reopen commands were stored is decided by the same rule the worker uses now: a runnable resume command, otherwise the saved launch argv. Every other pane gets the base launch, a login shell. Each pane otherwise uses its saved local directory. Name the workspace after the record, adding the lowest free ` (n)` suffix if a workspace in inventory already has that name, because §5.1 rejects duplicate names in selection. Carry over the output opt-out and, in C1, the record's output as the new workspace's previous output. Automatic reopen passes no chosen slots, so it never runs a reopen command. The listing names each command as the program's resume command or as the command the pane was opened with.
3. **Mark.** Write a new generation with `reopeningAs` set to a freshly generated workspace ID. If that write fails, refuse the reopen.
4. **Create.** Create the workspace through explicit gateway creation (§3.1), using a new negotiated worker command, `newWorkspaceFromTemplate`, within the existing 4 MiB creation budget and `MuxLimits`. The worker builds every tab and split and launches each pane with fresh process and terminal incarnations.
   - The launcher changes to the requested directory. On failure it falls back to home and reports `directoryFallback`, and the pane header shows **Saved directory unavailable**. The gateway never checks directories itself, so a stale mount or privacy prompt cannot block it.
   - A pane that fails to launch is removed from its split, as an exited pane is today, and reported in the result. Creation fails only if every pane fails.
   - The worker publishes the graph only after the whole template is applied.
5. **Settle.** After a definitive successful result, which includes a non-nil graph, delete the source record; the new workspace saves its own records from then on. After a definitive failure, clear `reopeningAs`. A lost or timed-out creation is uncertain and is not retried. A gateway that restarts with `reopeningAs` set looks up that ID in inventory:
   - **non-nil graph:** the reopen happened. Delete the source record.
   - **definitively empty** (no published workspace): the template was never applied. End and Forget the empty worker, which owns no processes, and clear `reopeningAs`.
   - **unavailable:** keep the record Saved, and list the unavailable workspace for End.
   - **starting:** wait for the next inventory refresh.

Label a reopened workspace and its panes **Reopened from saved layout — earlier processes ended** until the first input. Reopening never sends input and never claims that the earlier session continues.

When Reopen at launch is set to ask, the launch flow in spec.md (*Startup and discovery*) gains one step. If live workspaces exist, behave as before. Otherwise, if Saved records exist, offer them before creating a new one-shell workspace. Listing Saved records to a frontend sets `firstOfferedAt` on any record that lacks it.

#### 12.2.8 Viewing saved output (C1)

For a reopened workspace, **Workspace › Show Previous Output** opens the active pane's previous output, and **Workspace › Discard Previous Output** removes it. The frontend requests the output by pane from the gateway in pages of at most 192 KiB. It renders the rows as read-only styled text (an AppKit text view with automatic link and data detection off), with literal Find and Copy. Saved rows carry no link targets, and the viewer opens no links. Nothing in the viewer reaches the pane's PTY, parser, history, search index, JavaScript filters, OSC handling or inbox.

The frontend releases the rows when the pane ends or the viewer is closed. The gateway removes the previous output from the record when the user chooses **Discard Previous Output**, when the pane ends, or when Save output is turned off.

#### 12.2.9 Limits, retention and migration

| Resource | Limit |
| --- | --- |
| Saved records | 32. Live and Unavailable records do not count and are never evicted. At the limit, discard the Saved record with the lowest store sequence, which is the least recently written |
| Layout plaintext | 256 KiB per record |
| Output per pane | The newest 2,000 rows or 2 MiB encoded, whichever is smaller |
| Store total | 64 MiB. Over the limit, drop output from Saved records first, oldest store sequence first, then previous output and output of live records. Never drop layout; if layout alone exceeds the limit, report **Not saved** for new writes |
| Retention | A Saved record expires Retention days after `firstOfferedAt`. A record that has never been offered does not expire, and a `savedAt` in the future is treated as now. A clock jump at boot therefore cannot expire records before anyone has seen them |
| Quarantine | 8 files and 64 MiB |

The store sequence is a store-wide counter. At startup it is recovered as one more than the largest value in any readable record. The store sequence, not wall-clock time, orders eviction.

A reader supports its own schema version and the previous one. At startup, the gateway rewrites readable records of the previous version at its own version, so later schema changes never strand them. Generations of a newer version are left untouched. After a gateway rollback, the older gateway keeps saving a Live workspace at its own version. The generation rule eventually removes the newer generation, so fields that only the newer version knew are lost. A record whose newest readable generation fails validation is reported as **Saved layout unreadable**. Never partially reopen a record.

**Delete Saved Workspaces**, in the same Settings pane or as `swmux saved delete (ID | --all)`, deletes the chosen records; `--all` also deletes the key. `uninstall.sh --purge` deletes the store, `saved-policy.json` and the keychain item (`security delete-generic-password`). A plain uninstall keeps them.

#### 12.2.10 Acceptance

| ID | Scenario | Required evidence | Gate |
| --- | --- | --- | --- |
| RS1 | Reboot, logout and guardian SIGKILL with a two-tab, three-pane workspace | Listed as Saved. Reopening reproduces tabs, splits, ratios, names, active pane and zoom, with new PIDs and local directories | C0 |
| RS2 | Gateway SIGKILL and update with live workers | Records stay Live; no Saved duplicates or reopen offer | C0 |
| RS3 | Shells killed around logout, shutdown and guardian loss; user `exit` in one pane, and in the last pane | The saved layout is not shrunk by shutdown. Ordinary exits shrink the record, or delete it, after the hold | C0 |
| RS4 | End, `swmux end-all`, update with `endWorkspaces`, guardian maintenance, gateway crash between disposition and Forget | `ended` deletes and `retained` keeps the record; reapplying is idempotent | C0 |
| RS5 | Crash at every publication step, torn files and power loss, renamed generation or record, wrong key | Falls back to the previous generation or quarantines; no partial reopen; no plaintext | C0 |
| RS6 | Keychain item missing, keychain locked, interaction not allowed, access denied | Only a missing item deletes records. Other failures leave the store untouched and report it unavailable | C0 |
| RS7 | Crash after mark, after create and after the new workspace's first record; reboot of a reopened workspace; concurrent automatic, chooser and `swmux` requests | No duplicate or silently lost workspace; outcome settled from inventory; no automatic retry | C0 |
| RS8 | Command slots chosen and not chosen, the worker's reopen command copied as published, an older record whose resume command is preferred over its launch argv, a resume `cwd` that is gone, `commandTooLong`, missing directory, remote OSC 7 directory, pane launch failure, name collision | Saved commands run only by explicit choice; the listing names a resume command and a launch command differently; a missing resume directory starts a login shell and is labelled; remote paths are never saved | C0 |
| RS9 | Concurrent `setSavedPolicy`, stale revision, unreadable policy file, Save layout off, deleting one record and all records, purge | Revisions serialize; an unreadable policy disables writes and deletion; data and key are removed before acknowledgement | C0 |
| RS10 | Schema N−1, N and N+1 records; gateway rollback; 32 Saved records; 64 MiB; clock jump; never-offered records | Rewriting, untouched newer records, eviction by store sequence and no premature expiry, as specified | C0 |
| RS11 | Remote and forwarded clients | Listing, policy changes and reopening are refused | C0 |
| RS12 | Saved output containing escape-like text, OSC 52, OSC 7501 and OSC 8 | The viewer shows cells only: no PTY write, reply, clipboard write, link, inbox item or JavaScript event | C1 |
| RS13 | Save output turned off during an export; per-workspace opt-out; opt-out carried through reopening | The export is cancelled; output is removed and the key rotated before acknowledgement; the opt-out is preserved | C1 |
| RS14 | Paged export, frozen workspace, alternate screen, `notModified`, idle export buffer | Exports are bounded, refused or released as specified | C1 |

Before C1 ships, measure layout write latency and volume under rapid renames and splits, and C1 export pauses and CPU on workspaces with 16 MiB of history.

## 13. Qualification

In-process `SwiftMuxTests` run the guardian, old worker and candidate worker in one process, so every peer is `getpid()` and no `GuardianWorkerProcess` exists. Paths that check peer PIDs or own worker processes are exercised only by the signed separate-process qualification: [`qualify-guardian-lifecycle.py`](Scripts/qualify-guardian-lifecycle.py) with the [`GuardianLifecycleProbe`](Tests/GuardianLifecycleProbe/Probe.swift) fixture, which registers uniquely named helper bundles and never touches the installed SwiftMux service. Run it after changing guardian admission, PID checks or worker process ownership:

```sh
mise run qualify-guardian --identity 'Developer ID Application: …' --worker-builds
```

`--worker-transport` and `--workspace-worker` qualify the supervised guardian/worker XPC and the real workspace worker; with no mode it proves independent signed registration and real-PTY lifetime (A0). Each run prints a temporary directory holding its artifacts and `evidence.json`. The dated evidence record that used to follow here (2026-11-02 to 2026-11-23) is in git history.
