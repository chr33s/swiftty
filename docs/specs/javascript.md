# Swiftty JavaScript automation

The service-owned JavaScriptCore runtime that runs `config.js` on macOS.
[swiftty.d.ts](../../Sources/SwifttyJS/Resources/swiftty.d.ts) ("the
declarations") defines every signature, type and hook; this document adds what
types cannot express.

Status: current, last revised 2026-11-28.

## 1. Runtime ownership

A SwiftMux service (`MuxService`) given a JavaScript directory owns one
JavaScriptCore runtime. Each durable workspace worker hosts one service and is
given the settings directory (`$SWIFTTY_CONFIG`'s, else
`${XDG_CONFIG_HOME:-~/.config}/swiftty`), so each workspace runs its own copy of
the `config.js` that supplies the settings ([§2.3](#23-settings-from-configjs))
and sees its own tabs, panes and clients. A worker build without the SwifttyJS
resources runs without automation and logs that `config.js` was not loaded.
`config.js` loads before the first pane starts; reopening a native window does
not reload it.

One virtual machine and context run on a private serial queue. JavaScript values
and callbacks stay on it; host boundaries carry owned Swift values. Native UI
actions reach the macOS client asynchronously, on the main actor.

The service and every pane's output path block on that queue, so each entry into
the virtual machine (loading, filter, event, key binding, status refresh) is
limited to two seconds. An entry over the limit is terminated: a filter passes
its input through, a key binding reports unhandled, loading fails, one error is
logged and the focused pane is restored. Later entries run normally. Scripts
cannot catch the termination; `finally` blocks do not run. The limit uses the
non-public `JSContextGroupSetExecutionTimeLimit`, resolved at run time and
guarded by a test. Only the Developer ID macOS app and SwiftMux worker link
`SwifttyJS`; App Store clients (`RoamingApp`) must not.

Automation protocol operations are feature-gated and keep ownership and lease
checks ([swiftmux.md](swiftmux.md)). Remote clients and observers cannot invoke
native automation key or focus writes; the local native observer can subscribe
to UI updates. Under confined execution ([shell.md §11.5](shell.md)) an agent
identity never gets the JavaScript bridge, pane writes into a host pane or
`swiftty.env`, and configuration does not run for an agent outside a context.

### 1.1 Reload

The service polls `config.js` every second and reloads it when its contents
change, waiting while a planned replacement is frozen or the service is exiting.

The new script runs in a fresh context under the same time limit. Only if it
completes without an uncaught exception does that context replace the running
one, taking over every filter, listener, key-binding handler and status item;
the focused pane carries over. Actions raised while loading are held until then
and dropped on failure. A failed reload logs its error and keeps the running
script; saving again retries, also after a failed first load.

Afterwards the old script's status items are dropped and subscribers get
`statusReset`; badges and icons stay. Existing workspaces, tabs, panes and
clients are reported as created again. Script state is lost. `config.jsonc`
changes do not reload the script; they arrive as `onConfigurationChanged`.

## 2. Configuration and editor support

### 2.1 File layout and ownership

The settings directory holds `config.js`, `jsconfig.json` and `swiftty.d.ts`.
The native client at launch, and the service before loading the script, create
missing files. Existing `config.js` and `jsconfig.json` are preserved;
`swiftty.d.ts` is refreshed atomically to match the installed API.

### 2.2 Language-service discovery

The default `jsconfig.json` enables `checkJs`; the starter script also
references `./swiftty.d.ts`.

### 2.3 Settings from config.js

`swiftty.configure(settings)` supplies the terminal's settings instead of
`config.jsonc`, with the same keys and checks. The last call wins.

- **Script.** The `config.js` beside the selected settings file
  ([terminal.md](terminal.md), configuration discovery); it needs no
  `config.jsonc` beside it.
- **Readers.** The app, each workspace worker, the gateway, `swifttyd` and
  `swmux` each evaluate the script in their own context, under the time limit,
  and keep only what it configures. Pane, event and UI calls do nothing there;
  `swiftty.configure` does nothing in the workspace runtime. Settings should not
  depend on `swiftty.env`, which differs between processes. Hot-path readers
  reuse the last result while `config.js` and the JSONC file are unchanged, so
  changes to other files the script reads wait for one of those. Processes
  without the resource bundle still evaluate settings.
- **Precedence.** The script's settings replace the file's entirely. The file is
  used instead when the script does not call `swiftty.configure`, throws,
  exceeds the time limit, or configures settings the schema rejects. The
  script's error is then reported, naming the script and the setting's path
  (such as `[font.size]`) without a line, and the file's own errors follow.
  Background readers ignore unknown keys from either source.
- **Editing.** While the script supplies the settings, the Settings window is
  read-only, Edit Configuration File opens `config.js`, and writes to
  `config.jsonc` (Settings, tab position, `swiftty roaming-setup`) are refused,
  naming the script. Settings still writes the file when the script layers over
  it with `swiftty.jsonc.read("config.jsonc")`.
- **Applying.** As the file's changes do: the app on Reload Configuration,
  workers to new sessions. The automation reload ([§1.1](#11-reload)) does not
  reload settings, and `onConfigurationChanged` still reports `config.jsonc`
  only.

## 3. Public API

The declarations define the global `swiftty`: `configure`, `filter`, `ui`,
`currentPane`, `action`, `events`, `env` and `jsonc`.

### JSONC data for automation

`swiftty.jsonc.read(path)` and `.parse(text)` use the configuration syntax
parser, rejecting duplicate keys and applying no settings schema. Relative paths
resolve beside `config.js`. Input is limited to 1 MiB of regular UTF-8. Parse
failures throw `SyntaxError` with `line` and a one-based UTF-8 byte `column`;
file errors throw `Error`, non-string arguments `TypeError`. Catching one does
not fail the script.

### 3.1 Stream filters

A returned string replaces the chunk; `null` or `undefined` passes it through.
Stdout is filtered before terminal parsing (including OSC events), stdin after
input encoding; streamed paste keeps its framing and sanitization. Exceptions,
invalid returns, invalid or partial UTF-8 and replacements over host capacity
preserve the original bytes, so filters are not a redaction or security boundary
([shell.md §11.3](shell.md)). Chunks are transport boundaries, not lines or
tokens.

### 3.2 Pane handles

`currentPane` is the source pane during stream, event and shortcut callbacks,
otherwise the focused pane; a retained handle keeps its identity. Actions use
key-binding names ([configuration.md](../configuration.md)); an unknown name
throws `TypeError`. `float_pane` defaults to bounds `x: 0.2`, `y: 0.15`,
`w: 0.6`, `h: 0.55`. `dock_pane` with no neighbor and an empty tile becomes the
whole tree.

A split reserves a real pane identity before its asynchronous launch. Actions on
the new pane queue until launch completes; a failed launch discards them and
logs an error. Writes use service admission and write queues and never bypass
PTY descriptor ownership.

### 3.3 Native presentation

A tab icon belongs to the tab, survives splits and focus changes, and replaces
the previous icon. A pane icon names an entry of the built-in table (never a
file or image) and outranks the detected program and title. Command-line hosts
log notifications.

A status item renders once when registered, then on `refreshStatusItem` or at
its `refreshInterval` (positive, finite; polling, not a deadline). Registering
an id again replaces it without accumulating timers.

## 4. Lifecycle events and shortcuts

### 4.1 Shell events

`onCommandFinished` observes OSC 133 D. Command text comes from the OSC 133 B/C
input region, else is empty; an absent or invalid exit status is `-1`, never
assumed success. `onDirectoryChanged` reports validated OSC 7 file URLs.

### 4.2 Terminal events

Terminal hooks run with `currentPane` bound to the source pane, after stdout
filtering and terminal parsing. Program-supplied text is sanitized, plain data.
`onProcessExited` reports the pane's own program, not each command.
`onClipboardWritten` reports only completed kitty OSC 5522 writes; OSC 52 is
refused inside the mux.

The foreground group is read from the pane program's `e_tpgid` with
`proc_pidinfo` (nothing is opened or signalled), only while a listener exists,
at most every 250 ms, after output plus one trailing read. A change is a
different foreground pid, name or ancestor chain.

### 4.3 Workspace and client events

The service diffs its workspace graph once per turn, so a multi-step mutation
reports only its final state. Within one diff the order is: admission; clients
connected; per workspace, created or renamed, tabs created or renamed, panes
created, active tab, layout revision, clients attached; then detachments, panes
closed, tabs closed, workspaces closed; then clients changed and clients
disconnected. Workspaces existing when `config.js` loads are reported as
created once.

`onPaneCreated` binds `currentPane` to the new pane; other workspace and client
hooks leave it as the focused pane.

### 4.4 Environment events

A monitor starts only once a listener is registered. `onConfigurationChanged`
polls the settings file every 2 s and reports changes after the first read;
`hash` is SHA-256 hex, empty when the file is missing or over 1 MiB.
`onHostsChanged` browses Bonjour `_swiftty._tcp` and may prompt for local
network access. `onTailscaleStatusChanged` watches `utun` interfaces with a
100.64.0.0/10 or fd7a:115c:a1e0::/48 address. Both report their first observed
state.

### 4.5 Key-binding handlers

Keys are bound only in `keybindings` ([terminal.md](terminal.md),
configuration). `registerKeybinding(name, callback)` handles the action
`js:<name>`; names are 1–128 letters, digits, `_`, `-` or `.`. When a SwiftMux
pane holding control receives the key, the service runs the handler with
`currentPane` set to that pane. An unhandled name does nothing. Remote clients
and surfaces without JavaScript pass the key on.

### 4.6 Callback failures

Evaluation and callback errors are logged. A throwing listener does not stop
other listeners. Filter failures preserve the input
([§3.1](#31-stream-filters)).

## 5. OSC 7501 program-status events

### 5.1 Event source

`onStatusChanged` observes the validated OSC 7501 journal the attention inbox
uses ([attention.md §6](attention.md)), after stdout filtering and parsing,
without mutating the inbox. `currentPane` is the source pane, whichever pane has
focus.

### 5.2 Payload types

`ProgramStatusChange` in the declarations carries `paneId`, `terminalEpoch` and
one of four change types. Program-supplied strings are plain data: never
evaluate them or interpret them as markup.

### 5.3 Change semantics and ordering

- `report`: replace the whole record; omitted optional fields do not inherit.
- `removed`: remove exactly the listed ids, which include every descendant of a
  hierarchical clear. Removals cover clear, eviction, prompt cleanup and process
  exit; clearing a nonexistent id emits nothing.
- `reset`: discard every cached record for the pane; the epoch is the new
  identity created by terminal reset (RIS).
- `sync`: replace the cached set for the pane and epoch with `records`, possibly
  empty. It recovers from bounded journal overflow, after which intermediate
  changes are not guaranteed. A retained reset precedes its sync.

Changes arrive in journal order per pane, published at the terminal read/publish
boundary, with no ordering against keyboard events, other panes or OSC 133
callbacks. History is not replayed. Support queries and malformed or rejected
reports emit nothing.

### 5.4 Consumer example

```js
const statuses = new Map();
swiftty.events.onStatusChanged(change => {
  const key = change.paneId;
  let records = statuses.get(key) || new Map();
  if (change.type === "reset") records = new Map();
  if (change.type === "sync") {
    records = new Map(change.records.map(record => [record.id, record]));
  }
  if (change.type === "report") {
    records.set(change.record.id, change.record);
    if (change.record.state === "blocked") {
      swiftty.ui.setTabIcon("⏳");
      swiftty.ui.notify(change.record.title || "Program needs attention",
        change.record.message || change.record.kind || "Waiting for input");
    }
  }
  if (change.type === "removed") {
    for (const id of change.ids) records.delete(id);
  }
  statuses.set(key, records);
});
```

## 6. Source layout and packaging

The runtime is [Sources/SwifttyJS](../../Sources/SwifttyJS). Packaged builds
include `swiftty_SwifttyJS.bundle`.

## 7. Acceptance criteria

### 7.1 Provisioning and editor support

- Launch creates the three files, keeps user edits, refreshes declarations.
- Editors complete `swiftty` members and reject nonexistent ones.
- `onStatusChanged` narrows by change type.

### 7.2 Runtime and native integration

- Configuration evaluates once; reopening the client adds no registrations.
- `swiftty.configure` reaches every reader; a failing script falls back.
- A save replaces every registration; a failing save keeps the running script.
- Filters transform both streams and preserve bytes on failure.
- A shortcut runs without locking the native UI or the PTY read loop.
- Split handles are real panes; queued writes arrive after launch.
- Badges, icons, notifications and status items reach the native UI.
- Packaged builds provision and evaluate the starter script.

### 7.3 OSC 7501 integration

- Reports through a real PTY yield exact payloads, revisions and pane identity.
- Clears, cleanup, eviction, exit and RIS yield exact removals and resets.
- Journal overflow delivers an authoritative `sync`, including an empty one.
- Support queries and malformed or oversized reports yield no callbacks.
- A throwing listener does not stop later listeners.
