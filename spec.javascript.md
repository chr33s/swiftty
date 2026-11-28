# Swiftty JavaScript automation

**Scope:** embedded JavaScriptCore automation and TypeScript editor support for the macOS terminal.  
**Builds on:** [spec.multiplexer.md](spec.multiplexer.md) (service and pane ownership) and [spec.inbox.md](spec.inbox.md) (OSC 7501 program status).  
**Language:** Swift 6.4 (Swift 6 mode); user configuration is JavaScript.

This document specifies the service-owned automation runtime, its public API,
and native presentation. The workspace, PTY ownership, and client lease rules
remain authoritative in the multiplexer specification. OSC 7501 parsing,
validation, limits, and attention semantics remain authoritative in the inbox
specification.

## 1. Runtime ownership

A SwiftMux service (`MuxService`) given a JavaScript directory owns one
JavaScriptCore runtime. In the durable topology each workspace worker hosts one
service for its workspace and is given the settings directory
(`$SWIFTTY_CONFIG`'s, else `${XDG_CONFIG_HOME:-~/.config}/swiftty`), so the
script it runs is the one whose `swiftty.configure` supplies the settings
(§2.3), and every
workspace runs its own copy of `config.js` and its scripts see that
workspace's tabs, panes and clients. A worker build carries the SwifttyJS
resources (`Worker.app/Contents/Resources`); a build without them runs its
workspace without automation and logs that `config.js` was not loaded. The
runtime loads `config.js` before its first pane starts, and supplies automation
filters and events to its pane runtimes. Closing or reopening a native window
does not reload the script.

One virtual machine and context run on a private serial queue. JavaScript values
and callbacks stay on that queue; host boundaries carry owned Swift values.
Native UI actions are delivered asynchronously to the macOS client and execute
on the main actor. Neither Node.js nor a package manager is required.

The service and every pane's output path block on that queue, so each entry
into the virtual machine (loading `config.js`, a filter, an event, a key
binding or a status refresh) is limited to two seconds. An entry that exceeds
the limit is terminated: a filter passes its input through unchanged, a key
binding reports unhandled, loading fails, one error is logged, and the focused
pane is restored. Later entries run normally. Termination cannot be caught by
script code and `finally` blocks do not run. The limit uses JavaScriptCore's
`JSContextGroupSetExecutionTimeLimit`, which is not public API; it is resolved
at run time and `JavaScriptRuntimeTests.runawayScriptsAreTerminated` fails if
an OS release removes it. `SwifttyJS` is linked only by the native macOS app and
the SwiftMux worker, which are distributed with Developer ID and notarized, not
through the App Store; the App Store clients (`RoamingApp`) must not link it.

The native client provisions editor assets at launch and subscribes to automation
presentation actions. The service also provisions the assets before loading the
script. Automation protocol operations are feature-gated and preserve existing
ownership and lease checks. Remote clients and observers cannot invoke native
automation key or focus writes; the local native observer can subscribe to UI
updates. For confined execution ([spec.shell.md §11.5](spec.shell.md#115-swiftty)),
the JavaScript runtime is a client of the execution service and gains no path
around it: an agent identity is never given the JavaScript bridge, pane writes
into a host pane or `swiftty.env` (the service environment), and configuration
does not run on behalf of an agent outside a context.

### 1.1 Reload

The service polls `config.js` every second and reloads it when its contents
change (editors save by replacing the file, so its contents are compared, not
its vnode). A reload evaluates the new script in a fresh context, under the
same time limit as any other entry. Only when it completes without an
uncaught exception does that context replace the running one, taking over
every filter, listener, key-binding handler and status item; the focused pane
carries over. Actions the new script raises while loading (writes, badges,
status renders) are held until then, and dropped with its context if it fails.
A failed reload logs its error and leaves the running script in place; saving
again retries. A script that failed its first load reloads once it is fixed.

After a reload the service drops the old script's status items and sends
subscribers a `statusReset` action, so only the new script's items remain.
Badges, tab icons and pane icons stay until a script changes them. Lifecycle
listeners see the existing workspaces, tabs, panes and clients reported as
created, as on the first load. Script state (variables, timers) does not carry
over. A reload waits while a planned replacement is frozen or the service is
exiting. Changes to `config.jsonc` do not reload the script; they reach it as
`onConfigurationChanged`.

## 2. Configuration and editor support

### 2.1 File layout and ownership

```text
~/.config/swiftty/
├── config.js         # User configuration and automation script
├── jsconfig.json     # Editor language-service configuration
└── swiftty.d.ts       # Host-maintained API declarations
```

Provisioning creates the directory and missing files. Existing `config.js` and
`jsconfig.json` are preserved. The host atomically refreshes `swiftty.d.ts` so
editor declarations match the installed API.

The bundled [starter script](Sources/SwifttyJS/Resources/config.js) demonstrates
stdout filtering, a clock status item, command completion notifications, a split
shortcut, and an optional OSC 7501 listener.

### 2.2 Language-service discovery

The default [jsconfig.json](Sources/SwifttyJS/Resources/jsconfig.json) is:

```json
{
  "compilerOptions": {
    "target": "ES2020",
    "module": "commonjs",
    "allowJs": true,
    "checkJs": true,
    "strict": false
  },
  "include": ["config.js", "swiftty.d.ts"]
}
```

The starter script also begins with an explicit reference, allowing editors to
discover the declarations when opening the file directly:

```js
/// <reference path="./swiftty.d.ts" />
```

The declarations export their interfaces and declare `swiftty` globally.
TypeScript language services provide completion, signature help, JSDoc hover,
and diagnostics in JavaScript without requiring a compilation step.

### 2.3 Settings from config.js

`swiftty.configure(settings)` supplies the terminal's settings from the
script instead of `config.jsonc`. `settings` is an object with
`config.jsonc`'s keys; the declarations type it as `Settings`, which
[Scripts/generate-settings-types.py](Scripts/generate-settings-types.py)
generates from [schema.json](schema.json) (a script test fails when it is
stale). The last call wins.

```js
// Every key config.jsonc accepts, checked the same way.
swiftty.configure({
  font: {family: "JetBrains Mono", size: 14},
  window: {tabs: "left"},
  keybindings: [{trigger: "cmd+shift+e", action: "js:split-below"}],
});

// Or layer over the JSONC file, which Settings still writes when the script
// reads it this way:
const base = swiftty.jsonc.read("config.jsonc");
swiftty.configure({...base, font: {...base.font, size: 14}});
```

The script is the `config.js` beside the selected settings file
([spec.md](spec.md#jsonc-format-and-discovery)): with no `--config` or
`$SWIFTTY_CONFIG`, `${XDG_CONFIG_HOME:-~/.config}/swiftty/config.js`, which
needs no `config.jsonc` beside it. Every reader of the settings (the app,
each workspace worker, the gateway, `swifttyd` and `swmux`) evaluates it
in a context of its own (`ScriptedSettings` in SwifttyJS), under the
execution time limit, and keeps only what it configures; pane, event and UI
calls do nothing there. Settings should therefore be computed at the top
level and not depend on `swiftty.env`, whose values differ between those
processes. `swiftty.configure` does nothing in the workspace runtime.
Readers on hot paths (each new pane's preferred shell) reuse the last
result while `config.js` and the JSONC file are unchanged, so other files
the script reads count once either changes.

The script's settings replace the JSONC file's entirely. The file is used
instead when the script does not call `swiftty.configure`, throws, exceeds
the time limit, or configures settings the schema rejects; the script's
error is then reported (the app lists it among the configuration's
problems, naming the script and the setting's path, such as
`[font.size]`, without a line) and the JSONC file's own errors follow. Background readers ignore unknown keys from either source,
as they do for the file.

While the script supplies the settings the Settings window shows them
read-only, Edit Configuration File opens `config.js`, and edits that would
write `config.jsonc` (Settings, tab position, `swiftty roaming-setup`) are
refused, naming the script. Settings changes apply as the file's do: the
app on Reload Configuration, workers to new sessions. The automation reload
(§1.1) does not reload settings, and `onConfigurationChanged` still
reports `config.jsonc` only.

`runtime.js` is compiled into SwifttyJS rather than read from its resource
bundle, so processes that ship without the bundle still evaluate settings.

## 3. Public API

The bundled [swiftty.d.ts](Sources/SwifttyJS/Resources/swiftty.d.ts) defines the
complete public signatures. The root `swiftty` object exposes:

| Member | Purpose |
| --- | --- |
| `configure(settings)` | Supply the terminal's settings instead of `config.jsonc` (§2.3). |
| `filter` | Register stdin and stdout filters. |
| `ui` | Update native badges, tab icons, notifications, and status items. |
| `currentPane` | Obtain a pane handle for the current callback or focused pane. |
| `events` | Register shell, terminal, workspace, client, program-status, and keyboard callbacks. |
| `env(key, defaultValue?)` | Read the runtime environment, with an optional fallback. |
| `jsonc.parse(text)` / `jsonc.read(path)` | Parse JSONC data with the shared configuration parser. |

### JSONC data for automation

`config.js` can read separate JSONC data through `swiftty.jsonc.read(path)` or
parse a string through `swiftty.jsonc.parse(text)`. Both reuse `SwifttyConfig`'s
[syntax parser](spec.md#parsing-and-diagnostics), including comments, trailing commas, duplicate-key rejection,
and source-accurate diagnostics. They do not apply the terminal settings schema.
Objects, arrays, and scalar JSON values are supported; JavaScript number
precision applies. Data is passed to `JSON.parse`, never evaluated as code.

Relative paths resolve against the service's configured JavaScript directory
(the directory containing `config.js`), not the shell's current directory.
Absolute paths and `~` are also supported. Reads require regular UTF-8 files and
are bounded to 1 MiB; string input has the same limit. Reads are synchronous, so
load settings during initialization rather than inside stream filters.

Parse failures throw catchable `SyntaxError` values with the original source
path, line and one-based UTF-8 byte column; `line` and `column` are also available
as error properties. File-system errors throw `Error`; non-string arguments
throw `TypeError`. Catching an error does not mark the entire script as failed.

```js
const settings = swiftty.jsonc.read("automation.jsonc");
if (!settings || typeof settings !== "object" || Array.isArray(settings)
    || typeof settings.prefix !== "string") {
  throw new Error("automation.jsonc must contain a string prefix");
}
const prefix = settings.prefix;
swiftty.filter.onStdout(text => prefix + text);
```

For this example, `automation.jsonc` can contain:

```jsonc
{
  // Settings consumed by config.js, not terminal configuration.
  "prefix": "[output] ",
}
```

Automation callbacks remain JavaScript in `config.js`. JSONC does not define a
new declarative automation language or change the service's reload lifecycle.

### 3.1 Stream filters

`filter.onStdout(callback)` and `filter.onStdin(callback)` receive string chunks.
Returning a string replaces the chunk; returning `null` or `undefined` passes it
through unchanged.

Stdout filtering occurs before terminal parsing, including parsing of OSC events.
Stdin filtering occurs after input encoding. Streamed paste filters the payload
while preserving framing and sanitization. Exceptions, invalid return values,
invalid or partial UTF-8, and replacements exceeding host capacity preserve the
original bytes; stream filters are therefore a convenience and not a redaction
or security boundary ([spec.shell.md §11.3](spec.shell.md#113-the-service)). Raw
output, display transformations, and audit records remain separate.

Chunks are transport boundaries, not lines or complete tokens. A regular
expression applied to one chunk does not guarantee matching text split across
multiple chunks.

### 3.2 Pane handles

| Member | Behavior |
| --- | --- |
| `id` | Read-only service pane identity. |
| `write(text)` | Submit text or ANSI sequences through the managed pane write path. |
| `action(name, options?)` | Perform a [workspace action](README.md#workspace-actions) on this pane: the same names key bindings use (`split_right`, `close_pane`, `next_tab`, …). `split_right` and `split_down` return the new pane's handle. `float_pane` takes `{bounds: {x, y, w, h}}` (fractions of the tab; omitted bounds use `x: 0.2`, `y: 0.15`, `w: 0.6`, `h: 0.55`). `dock_pane` takes `{beside?, direction?}`: an omitted neighbor docks beside the first tiled pane, or becomes the whole tree when the tile is empty; `direction` is `"right"` (the default) or `"down"`. An unknown name throws `TypeError`. |

`swiftty.action(name, options?)` is `currentPane.action(name, options?)`.

`currentPane` is bound to the source pane during stream, event, and shortcut
callbacks, and otherwise resolves to the focused pane. A retained handle keeps
its identity when focus changes.

A split reserves a real service pane identity before asynchronous launch. Actions
for the new pane queue until launch completes. Failed launches discard pending
actions and log an error. Pane operations use service admission and write queues;
they do not expose or bypass PTY descriptor ownership.

```js
// Bound in config.jsonc: {"trigger": "cmd+shift+e", "action": "js:split-below"}
swiftty.events.registerKeybinding("split-below", () => {
  const pane = swiftty.action("split_down");
  pane.write("below\n");
});
```

### 3.3 Native presentation

| Method | Behavior |
| --- | --- |
| `ui.setBadge(text)` | Set dock badge text; an empty string clears it. |
| `ui.setTabIcon(text)` | Replace the source tab's title icon or text; an empty string clears it. |
| `ui.setPaneIcon(name)` | Pick the source pane's program icon by name from the built-in table (`"git"`, `"claude"`, `"terminal"`, ...); an empty or unknown name returns it to automatic detection. |
| `ui.notify(title, message)` | Request a native macOS notification. |
| `ui.registerStatusItem(id, options)` | Register or replace a status item by identity. |
| `ui.refreshStatusItem(id)` | Request a render of an existing status item. |

A tab icon belongs to the tab and persists across pane splits and focus changes.
A pane icon belongs to the pane and outranks its detected program and title.
It names an entry of the local table, never a file or image.
Updating it replaces the previous icon rather than accumulating title prefixes.
Packaged applications use UserNotifications authorization and foreground banners;
command-line development hosts log notifications.

Status items specify `align: "left" | "right"`, a `render` callback, and an optional
positive finite `refreshInterval` in seconds. Each item renders initially. Without
an interval, subsequent rendering requires manual refresh. An interval requests
polling, not an exact delivery deadline. Registering an existing identity replaces
its callback, alignment, and polling options without accumulating timers.

The renderer returns either a string or `{ text, color?, backgroundColor? }`.
Colors accept supported basic names, hexadecimal strings, or an object with
`red`, `green`, `blue`, and optional `alpha` channels in the range 0–1. Alpha
defaults to 1. Native status items appear on the requested side of the status bar.

## 4. Lifecycle events and shortcuts

### 4.1 Shell events

`events.onCommandFinished(callback)` observes OSC 133 D and supplies
`(command, exitCode)`. Command text is captured from the OSC 133 B/C input region,
or is empty when unavailable. An absent or invalid exit status is `-1`, never an
assumed successful exit.

`events.onDirectoryChanged(callback)` supplies the path from validated OSC 7
file URLs.

### 4.2 Terminal events

These run with `currentPane` bound to the source pane, after stdout filtering
and terminal parsing. Program-supplied text is sanitized for display and is
plain data.

| Hook | Source | Arguments |
| --- | --- | --- |
| `onTitleChanged` | OSC 0/2 | `(title)` |
| `onBell` | BEL | none |
| `onNotification` | OSC 9, OSC 777;notify | `(title, body)` |
| `onProgressChanged` | OSC 9;4 | `({state, percent?})`; `state` is `removed`, `set`, `error`, `indeterminate` or `paused` |
| `onProcessExited` | pane program exit | `(exitCode)`; a signal reports `128 + signal`, an uncollected status `-1` |
| `onForegroundProcessChanged` | kernel foreground process group | `({generation, foreground, ancestors})` |
| `onClipboardWritten` | kitty OSC 5522 write the frontend completed | `(text)`, the `text/plain` content |

`onProcessExited` concerns the program the pane started (usually the shell),
not each command; `onCommandFinished` reports commands.

The foreground group is read from the pane program's `e_tpgid` with
`proc_pidinfo`, so no descriptor is opened and nothing is signalled. Reads
happen only while a listener exists, at most every 250 ms, after output plus
one trailing read, so a command forked after its echo is still seen. A change is
a different foreground pid or name (an `exec` keeps the pid) or ancestor chain; `foreground` carries `pid`,
`name` and `cwd`, and `ancestors` run from its parent up to the pane's
program (empty at a prompt or for a group outside that tree). OSC 52 writes are
refused inside the mux, so only completed kitty clipboard writes are reported.

### 4.3 Workspace and client events

The service diffs its workspace graph once per turn, so a mutation made in
several steps reports only its final state. Within one diff, events are ordered:
admission; clients connected; then for each workspace, created or renamed, tabs created or
renamed, panes created, active tab, layout revision, and clients attached; then
detachments, panes closed, tabs closed and workspaces closed; then clients
changed and clients disconnected. Workspaces that exist when `config.js` loads are reported as
created once.

| Hook | Payload |
| --- | --- |
| `onWorkspaceCreated` / `onWorkspaceRenamed` | `{workspaceId, name}` |
| `onWorkspaceClosed` | `{workspaceId}` |
| `onLayoutChanged` | `{workspaceId, revision}`; `revision` is a decimal UInt64 string |
| `onTabCreated` / `onTabRenamed` | `{workspaceId, tabId, name}` |
| `onTabClosed` / `onActiveTabChanged` | `{workspaceId, tabId}` |
| `onPaneCreated` / `onPaneClosed` | `{workspaceId, tabId, paneId}` |
| `onClientAttached` | `{workspaceId, clientId, role, frontend}`; `role` is `controller` (the lease holder) or `observer` |
| `onClientDetached` | `{workspaceId, clientId, role}` |
| `onClientConnected` | `{clientId, frontend, build, remote}`, after the handshake |
| `onClientDisconnected` | `{clientId}` |
| `onClientChanged` | `{clientId, frontend, build, remote, workspaceId, role}`, when a connected client's attachment changes; `null` fields when it holds none |
| `onClientConnectionChanged` | `{sessionId, workspaceId, state}`, a roaming session's state: `detached` is a lost device connection, `attached` a restored one |
| `onAdmissionChanged` | `{accepting, reason}`; `reason` is `update` or `migration` while new workspaces and panes are refused |

### 4.4 Environment events

These start their monitor only once a script registers a listener (checked at
each workspace diff), and report through the same service runtime.

| Hook | Source | Payload |
| --- | --- | --- |
| `onConfigurationChanged` | the settings file (`ConfigDiscovery`), polled every 2 s | `{generation, hash, path}`; `hash` is SHA-256 hex, empty when the file is missing or over 1 MiB |
| `onHostsChanged` | Bonjour browse of `_swiftty._tcp` | `{hosts: [{name}], hash}`, sorted and sanitized names |
| `onTailscaleStatusChanged` | `NWPathMonitor` updates, then `utun` interfaces with a 100.64.0.0/10 or fd7a:115c:a1e0::/48 address | `{running, addresses}` |

Hosts and Tailscale report their first observed state; configuration reports
only changes after the first read. Browsing for hosts may prompt for local
network access the first time.

`onPaneCreated` binds `currentPane` to the new pane; actions for a pane that is
still launching are queued until it starts. Every other workspace and client
hook leaves `currentPane` as the focused pane.

### 4.5 Key-binding handlers

Keys are bound only in config.jsonc `keybindings`
([spec.md](spec.md#typed-model-and-editor-schema)). A script supplies what a
binding does: `events.registerKeybinding(name, callback)` registers the handler
for the action `js:<name>`. Names are 1–128 letters, digits, `_`, `-` or `.`;
registering a name again replaces its handler. When a SwiftMux pane that holds
control receives a bound key, the native client sends `automationAction(pane,
name)` and the service runs the handler with `currentPane` scoped to that
pane. A name with no handler does nothing. Remote clients and surfaces without
JavaScript pass the key on, as for any action their host cannot perform.

### 4.6 Callback failures

Evaluation and callback errors are logged. One throwing event listener does not
prevent other listeners from receiving the event. Filter failures preserve the
original input as specified in §3.1.

## 5. OSC 7501 program-status events

### 5.1 Event source

`events.onStatusChanged(callback)` observes the same validated OSC 7501
program-status journal used by the attention inbox, after stdout filtering and
terminal parsing. It does not parse status independently or mutate the inbox.
OSC 7501 remains status data, not an executable command protocol.

Every change includes the source `paneId` and `terminalEpoch`. Within the
callback, `swiftty.currentPane` is the source pane even if another pane has
keyboard focus. Retaining that handle retains its identity.

### 5.2 Payload types

```ts
interface ProgramStatus {
  id: string;
  state: "idle" | "working" | "done" | "blocked" | "error";
  kind?: "permission" | "question" | "auth";
  progress?: number;
  app?: string;
  title?: string;
  message?: string;
  revision: string;
}

interface StatusChangeSource {
  paneId: string;
  terminalEpoch: string;
}

type ProgramStatusChange = StatusChangeSource & (
  | { type: "report"; record: ProgramStatus }
  | { type: "removed"; ids: string[] }
  | { type: "reset" }
  | { type: "sync"; records: ProgramStatus[] }
);
```

The empty record id identifies the pane's root record. `revision` is a decimal
UInt64 string, preserving precision in JavaScript. Program-supplied strings are
plain data and must never be evaluated as JavaScript or interpreted as markup.

### 5.3 Change semantics and ordering

| Change | Required consumer behavior |
| --- | --- |
| `report` | Replace the whole record. Omitted optional fields do not inherit previous values. |
| `removed` | Remove the exact listed ids. Hierarchical clears include each removed descendant. |
| `reset` | Discard every cached record for the pane. The epoch is the new identity created by terminal reset (RIS). |
| `sync` | Replace the entire cached set for the pane/epoch with `records`, which may be empty. |

Removals cover clear, eviction, prompt cleanup, and process exit. Clearing a
nonexistent id emits no change. A `sync` recovers from bounded journal overflow;
intermediate changes are not guaranteed after overflow. A retained reset precedes
its sync.

Changes arrive in journal order per pane. Status batches publish at the terminal
read/publish boundary. No global ordering with keyboard events, other panes, or
OSC 133 callbacks is promised. Registering a callback observes future changes;
it does not replay historical attention occurrences. Support queries and
malformed or rejected OSC reports emit no status callbacks.

### 5.4 Consumer example

This listener maintains the observed status set and requests attention for a
blocked report:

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

| Location | Responsibility |
| --- | --- |
| [Sources/SwifttyJS](Sources/SwifttyJS) | Serialized JavaScriptCore runtime, host values, configuration provisioning, and bundled editor assets. |
| [MuxService+JavaScript.swift](Sources/SwiftMuxService/MuxService+JavaScript.swift) | Service lifecycle, pane operations, event delivery, and presentation routing. |
| [MuxWorkspaceController+JavaScript.swift](Sources/Swiftty/MuxWorkspaceController+JavaScript.swift) | Native client integration and UI actions. |
| [JavaScriptStatusBar.swift](Sources/Swiftty/JavaScriptStatusBar.swift) | Native status-item presentation. |
| [package-swiftmux.sh](Scripts/package-swiftmux.sh) | Include `swiftty_SwifttyJS.bundle` in the packaged application. |

The packaged service must resolve the same runtime and editor resources used by
development builds. No external JavaScript toolchain is required at runtime.

## 7. Acceptance criteria

### 7.1 Provisioning and editor support

- Launch creates all three configuration files and preserves existing user edits
  to `config.js` and `jsconfig.json` while refreshing declarations.
- TypeScript language services complete `swiftty` members, show API signatures
  and JSDoc, and reject nonexistent members.
- `onStatusChanged` completion and discriminated-union narrowing work for every
  change type; nonexistent status fields produce diagnostics.

### 7.2 Runtime and native integration

- Configuration evaluates once before the service's first pane starts. Reopening
  the native client does not duplicate registrations.
- Settings passed to `swiftty.configure` reach every reader; a script that
  does not configure, throws, times out or configures invalid settings
  leaves `config.jsonc` in effect and reports why.
- Saving `config.js` replaces every registration; status items not
  registered again disappear. A save that throws or exceeds the time limit
  keeps the running script, and nothing it raised before failing is delivered.
- Filters transform stdin/stdout and preserve bytes on invalid input or failure.
- A custom shortcut invokes its callback without locking the native UI or
  crashing the PTY read loop.
- Split handles identify real panes, queued writes reach the child after launch,
  and failed launches discard pending work.
- Badges, tab icons, notifications, and status items reach native presentation;
  tab icons persist through splitting and focus changes.
- Packaged builds include the resource bundle and can provision and evaluate the
  starter script from an isolated configuration directory.

### 7.3 OSC 7501 integration

- Send working → blocked → done reports through a real PTY. Verify callback
  payloads, whole-record replacement, exact revision strings, and source pane
  identity.
- Send hierarchical clear, prompt cleanup, capacity eviction, process exit, and
  RIS. Verify removal sets, epoch changes, and reset behavior without changing
  inbox results.
- Overflow the journal and verify authoritative `sync` delivery, including an
  empty snapshot, so consumers discard stale records.
- Send support queries and malformed or oversized reports; verify no callbacks.
- Register multiple listeners, including one that throws; verify later listeners
  still receive the changes.
