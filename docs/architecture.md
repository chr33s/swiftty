# Architecture

How the pieces fit, the embedding API and its storage contracts. The
normative design is in [specs/terminal.md](specs/terminal.md); this page is
the map.

## Components

- **Terminal core.** `SwifttyEngine` holds the terminal model, parser,
  Unicode tables, input encoding, PTY processes and `SessionConfiguration`,
  and links no Metal, CoreText or AppKit. `SwifttyCore` re-exports it and adds
  the Metal renderer and configuration. Frontends are AppKit (macOS) and
  UIKit (`SwifttyMobile`: iOS and iPadOS, also built for visionOS and tvOS).
- **SwiftMux**, the persistent session service
  ([specs/swiftmux.md](specs/swiftmux.md),
  [specs/durability.md](specs/durability.md)). The guardian
  (`swiftmux-guardian`) owns every shell and PTY; per-workspace workers
  (`swiftmux-worker`) own terminal engines, history and layouts; the gateway
  (`swiftmux-gateway`) gives local clients one native control service, routes
  each window to its worker over `SMX/2` and, when configured, serves roaming
  clients. Sessions survive app and gateway updates and restarts; a guardian
  restart (logout, reboot) ends them, and saved layouts can then be reopened
  with fresh shells.
- **Roaming SSH (RST/1)** ([specs/roaming.md](specs/roaming.md)). The Mac
  owns the PTY and the authoritative terminal; clients bootstrap over SSH and
  receive complete current screens over QUIC instead of a byte log. There is
  no speculative echo.
- **swsh**, the native shell ([specs/shell.md](specs/shell.md)).
- **Attention inbox and deep links** ([specs/attention.md](specs/attention.md)):
  OSC 7501 program status from every pane, shown in one inbox and opened by
  link.
- **JavaScript automation** ([specs/javascript.md](specs/javascript.md)):
  `config.js` on macOS.

## Roaming targets

| Target | Role |
|---|---|
| `SessionCore` | IDs, limits, input ledger (client queue, host admission), lifecycle, backoff, transfer manifests |
| `ScreenProtocol` | RST/1 messages, framing, RFC 1950 snapshots, validation, snapshot scheduler, bootstrap envelope and attention metadata, `RSTConnection` |
| `SSHClient` | SwiftNIO SSH: host trust, password/Ed25519, exec, shell, SFTP v3 subset, resumable verified transfers |
| `SSHIdentity` | SSH identities ([specs/ssh-identity.md](specs/ssh-identity.md)): UUID metadata, Keychain storage policies including Secure Enclave, read-only resolution, bounded OpenSSH Ed25519/ECDSA and PEM ECDSA import, including passphrase-protected keys, and saved host passwords; client-only |
| `AppleTransport` | Network framework QUIC (ALPN `rst/1`, TLS 1.3, no 0-RTT), SPKI and exact-certificate pinning, host identity |
| `TerminalHost` | RST/1 host over the SwiftMux service (owns no PTYs): `RoamingHost` QUIC listener and grants, in-process SMX client, screen exporter, session registry, bootstrap/attention service, control socket, roaming configuration |
| `RoamingKit` | Headless client core: `RoamingClient`, semantic input, presentation frames and the bootstrap/connector/sink seams; links the engine only |
| `RoamingConnect` | `RoamingKit` seams bound to SSH (`SSHBootstrapper`, `SSHShellByteChannel`) and pinned QUIC (`QUICGrantConnector`); no renderer or UI |
| `TerminalSurface` | GUI client glue: frontend backends (roaming, ordinary SSH, local PTY) over `TerminalSession`; re-exports `RoamingKit` and `RoamingConnect` |
| `TTYKit` | Outer-terminal I/O shared by `swmux` and `swroam`: raw mode, input decoding, display-width text, cell diff renderer |
| `RoamingTerminal` | TTY frontend for `RoamingKit`: frames through `TTYKit`, decoded input as semantic operations, reconnect banner |
| `swroam` (`SwRoamCLI`) | mosh-style roaming client for any terminal |
| `CompanionModel` | Bounded watch/iPhone status DTOs; no Swiftty, SSH or QUIC |
| `HostConnection` | Pairing-code descriptor and `_swiftty._tcp` discovery contract ([specs/roaming.md §15](specs/roaming.md)); Foundation only |
| `RoamingStore` (`Apps/Store`) | Saved hosts, SSH identity lifecycle, CloudKit metadata sync and transfer manifests; no UI, terminal or renderer code |
| `RoamingApp` (`Apps/Shared`) | Shared app model and SwiftUI for the direct clients, including the Mac app's Remote Hosts window (the `Swiftty` executable depends on it) |
| `swifttyd` (`Apps/swifttyd`) | No-PTY SSH helper: `bootstrap --stdio`, `status` |

## Embedding

On macOS, `TerminalSession.start(_:)` can launch a PTY child. External
transports feed program output through `receive(_:)`, send encoded input from
`onWrite`, and forward resize events to the remote program. Connection setup,
authentication and reconnection belong to the embedding app.
[Shell](https://github.com/chr33s/shell) embeds the core through its
libghostty API.

For a local macOS view, call `TerminalView.start(_:)` with an explicit
`SessionConfiguration` to preserve exact executable arguments, environment, and
cwd while retaining the view's grid and display lifecycle. Its parameterless
`start()` still uses the view configuration. `onTerminalEvent` forwards passive
events on the main actor after built-in handling, alongside `onTitle` and
`onExit`. Metadata can be coalesced or forged by terminal programs; it is not an
authoritative command-completion API.

`TerminalUIView(session:configuration:fontSize:)` hosts a session.
`SwifttyMobile` includes no app delegate, app project or network client; the
roaming SSH clients under `Apps/` provide both. visionOS omits accessory
views, input clicks, haptics and screen-coordinate keyboard avoidance. tvOS
additionally omits the clipboard, edit menus, pointer, hover, pinch,
long-press and pan gestures: the focus engine can focus the view, the select
button makes it first responder, and hardware or system keyboards provide
input.

### Remote presentation and surface capabilities

`TerminalSession(presentationColumns:rows:configuration:)` creates a session
that displays frames produced by another, authoritative terminal (for example
a roaming host). It never parses program output or encodes input:
`installPresentation(_:)` validates a `PresentationFrame` and replaces the whole
screen atomically, keeping the frame's cell widths, graphemes and wraps without
reflow, and marks it fully damaged. `send` forwards committed text, key presses
and pastes to `semanticInputHandler` (never `onWrite`), `resize` proposes the
view's grid to `gridProposalHandler`, and its own history is disabled:
`scrollViewport(by:)` goes to `viewportScrollHandler`, which a roaming client
turns into an RST/1 `Viewport` request so the host presents that client's own
history window (hosts advertising `historyViewport`). Local selection and copy
work on the displayed frame.

Both frontends expose a settable `capabilities: SurfaceCapabilities` (default
`.full`; set `.roaming` for remote presentation). Program-initiated clipboard
writes (OSC 52) reach the pasteboard only with `remoteClipboardWrites`. Without
the matching capability, link opening, search, scrollback, mouse reporting,
paste, copy and text input are hidden or disabled rather than shown as
nonfunctional controls; presentation sessions also disable local resets and
raw-byte bindings. On UIKit, `hidesContentWhenInactive` covers the terminal
while its scene is inactive or in the background, so app-switcher snapshots
omit it. Shell input disables autocorrection, capitalization, spell checking,
smart quotes, dashes and insert/delete, and inline prediction.

### Program status and resume

OSC 7501 program status is opt-in through
`SessionConfiguration.programStatusEnabled` or `setProgramStatusEnabled(_:)`;
read `programStatusSnapshot`, subscribe through `onProgramStatusChange`, route
`onTerminalReply` to the originating transport, and call `programExited()`
when the program or connection ends.
[specs/attention.md §6](specs/attention.md) specifies validation, lifecycle
and reply provenance. OSC 7577 program resume
([specs/attention.md §7](specs/attention.md)) is the saved-layout fallback for
a program that names its own restart command. The worker records one reopen
command, and the chooser names it as the program's resume command or as the
command the pane was opened with. A live pane is reattached instead, and a
saved command runs only when that slot is chosen.

## API and storage contracts

The session, snapshot, input, configuration, and frontend APIs are the embedding
surface. This pre-1.0 package provides source compatibility within patch releases;
minor releases may change public APIs. Internal and `package` declarations have
no compatibility guarantee. Physical row ids, pointer access, storage pools, and
benchmark hooks are implementation details.

`Grid.cells(row:)`, `Grid.historyCells(at:)`, `TerminalState.viewportCells(row:)`,
and `TerminalState.scrollbackCells(at:)` return borrowed spans. End each borrow
before mutating its owner. Grid writes require exclusive access;
`withMutableCells(row:_:)` updates the row extent even when its closure throws.
Indices and allocation sizes are checked before accessing memory. Nonpositive
screen dimensions are clamped to one.

History storage is reclaimable and, on macOS and iOS/iPadOS, compressed when
idle; [specs/terminal.md](specs/terminal.md) (scrollback) defines the
representation, borrowing and scan contracts, scheduling, platform policy and
failure policy. `TerminalState.scrollbackStatistics` reports logical, resident,
compressed, metadata, workspace, protected, eligible and reclaimed bytes from
metadata alone; `scrollbackCompression` reports the requested and effective
policy with the fallback reason.

Snapshot spans borrow the snapshot. Retaining a snapshot preserves its cells
while later frames reuse other pool entries. Grapheme ids belong to the snapshot
that produced the cell; passing a cell from another snapshot to
`graphemeScalars(_:)` is invalid even when the numeric id happens to match.
