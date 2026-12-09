# SwiftMux

Using and installing the persistent session service. The design is in
[specs/swiftmux.md](specs/swiftmux.md) (workspace model, limits under
"Execution and budgets", enforced in `MuxLimits`) and
[specs/durability.md](specs/durability.md) (guardian, gateway, workers).

Sessions survive app and gateway updates and restarts; a guardian restart
(logout, reboot) ends them, and saved layouts
([specs/durability.md §12.2](specs/durability.md)) can then be reopened with
fresh shells. Exact worker-crash recovery is a deferred extension.

## Install and uninstall

```sh
swift build
mise run package-swiftmux [identity]     # Swiftty.app with the durable helpers
mise run install [--roaming]             # package, install to /Applications, install the helpers (+ swifttyd)
mise run install-ios --team TEAM         # iOS/iPadOS app on iPhones and iPads by USB, then Wi-Fi
mise run uninstall [--purge] [-y]        # remove the app, the helpers and swifttyd
mise run restart                         # restart the gateway; sessions keep running
```

The signed app carries the helpers in `Contents/Library/Helpers`.
`swiftty --durable-sessions install|maintain|uninstall|status|update [--confirm]`
copies them into `~/Library/Application Support/SwiftMux`, registers each
helper's own LaunchAgent and maintains them; `Scripts/install.sh` runs it. The
guardian and gateway authenticate each other by signing team, so SwiftMux needs a
Developer ID build; `swift run swiftty` and ad-hoc builds have no session
service (see [development.md](development.md#running-a-development-build)).

`Scripts/install.sh` documents its signing identity and device options in its
header. It also installs the iOS/iPadOS app (`swiftty`) on every paired,
unlocked iPhone and iPad in Developer Mode, connected by USB first and then
over Wi-Fi (`--no-devices` skips this).

Installation uses Python 3 to copy and verify the new app before an atomic
exchange publishes it ([specs/roaming.md §4](specs/roaming.md));
filesystems that refuse the atomic operation stop installation. Before
replacement, the installer checks the destination bundle's running application
through `swiftty --running-app APP_PATH`. A running copy there is left alone;
otherwise the installer opens the selected installation as a new instance,
even when another copy with the same name or bundle identifier is running
elsewhere.

`uninstall.sh` removes the helpers through `swiftty --durable-sessions
uninstall`, which ends the sessions it asked about. It requires Python 3 to
limit each other shutdown command to ten seconds.
Failed or timed-out shutdown checks preserve installation files and state.
Repeated signals cannot replace an interruption result or abandon command
collection. Captured command output is limited to 64 KiB and is published only
after the command exits within its budget.

## Clients

- `swmux` is the terminal client. With no command it attaches to the newest
  workspace or creates one. Commands: `new [-s NAME] [-c DIR] [-d] [-- CMD]`,
  `attach [-t NAME|ID]`, `open [--key KEY] [-c DIR] [-s NAME] [-- CMD]`,
  `list` (`ls`, `--json`), `end -t NAME|ID`, `status`,
  `restore [-t NAME|ID] [-d] [--run-saved-commands]` and `saved`
  (`list`, `policy`, `delete`). `--gateway-service NAME` selects another
  gateway than the installed one. Listings include retained unavailable
  workspaces and their IDs; use an ID with `end -t ID` when name metadata is
  unavailable. Attaching runs only inside Swiftty, VS Code or Zed
  (`TERM_PROGRAM`), or with `--allow-host`. The prefix is `C-b`; press `C-b ?` for the bindings
  (the [workspace actions](configuration.md#workspace-actions) use their
  table's prefix keys), and prefix then `d` detaches. An attached terminal
  reconnects after gateway transport loss when its retained worker is
  available and its lease is free; input typed during recovery is discarded.
  Its settings are the `multiplexer` section of the
  [configuration](configuration.md) file: `prefix` (`C-<letter>`),
  `escape_delay_ms` and `remain_on_exit`.
- **Editor terminals.** VS Code's and Zed's terminals can run `swmux open`
  instead of a shell, so their shells survive the editor quitting and show up
  in Open Workspace… and on your other devices
  ([specs/swiftmux.md §14](specs/swiftmux.md)):

  ```jsonc
  // VS Code settings.json
  "terminal.integrated.profiles.osx": {
    "Swiftty": { "path": "/Applications/Swiftty.app/Contents/MacOS/swmux",
                 "args": ["open"] }
  },
  "terminal.integrated.defaultProfile.osx": "Swiftty"

  // Zed settings.json
  "terminal": { "shell": { "with_arguments": {
    "program": "/Applications/Swiftty.app/Contents/MacOS/swmux",
    "args": ["open"] } } }
  ```

  `open` resumes the oldest free workspace opened from the same editor and
  directory, or creates one; closing an editor terminal detaches it and
  `exit` ends it. The editor keeps its own tabs, scrollback, find and links:
  `swmux` shows one pane with no prefix key, writes output into the editor's
  scrollback, and sends shell-integration marks (OSC 633 to VS Code, OSC 133
  to Zed) for command decorations and agent tools. VS Code's agent terminals
  get a fresh workspace that ends when they close. Typing in a terminal whose
  workspace another client controls takes control; losing control leaves it
  showing the shell as an observer. `multiplexer.guest_scrollback_rows` and
  `multiplexer.guest_detached_ttl_hours` tune it. The VS Code extension in
  `Integrations/vscode` adds exact reattachment per terminal, ending a
  workspace when you close its terminal, a SwiftMux Workspaces view and inbox
  notifications.
- Every Swiftty app window is a SwiftMux workspace routed through the gateway;
  its commands, shortcuts and startup are in
  [specs/swiftmux.md §13](specs/swiftmux.md). Quit detaches windows without
  ending sessions. Attached windows seek a fresh attachment after gateway
  transport loss, preserving retained terminal state; recovery never replays
  input or creates a replacement shell. `swiftty --gateway-service NAME`
  selects another gateway (tests, qualification fixtures).
  swiftty › Check for Updates… installs a new app and hands its helpers to the
  gateway updater ([specs/apple.md](specs/apple.md), updates); sessions keep
  running.
  Panes match the direct terminal, including `copy-on-select`, `link-url`,
  `cursor-click-to-move`, `mouse-hide-while-typing`, `custom-shader`, prompt
  jumps, Select Command Output, Clear Screen and Reset Terminal. A worker
  started by an older build lacks the emulator-side ones, so their menu items
  stay disabled until it is replaced.
- **Window › Remote Hosts** (⌘⇧R) is the Mac's client for other machines:
  the shared `RoamingApp` client (saved hosts, QUIC roaming to other Macs,
  ordinary SSH, SSH keys including Secure Enclave identities, SFTP, optional
  CloudKit sync, pairing through Nearby Macs or a pasted connection code, the
  app's one attention inbox and its own Settings) on the AppKit terminal
  surface. It needs no local gateway, and its state lives in
  `~/Library/Application Support/Swiftty`. Closing the window or quitting
  detaches the active remote terminal; losing window focus never does, and
  system sleep detaches until wake. See [roaming.md](roaming.md).
- Panes start through `swmux-launcher`, which calls `login_tty` and then execs
  the shell. They run with `TERM=xterm-256color`, whose terminfo entry each
  worker build carries.

Acceptance evidence and measurements (`mise run bench-swiftmux`) are recorded
in [specs/swiftmux.md §11](specs/swiftmux.md).

## Attention inbox and deep links

Every SwiftMux pane parses OSC 7501 program status into an attention inbox
([specs/attention.md §3](specs/attention.md): reducer, service hub, lease-free
commands, native toolbar UI). The toolbar inbox is the app's one inbox: this
Mac's workspaces and every saved remote host (§3.5). `swmux inbox` lists this
Mac's items.

Items open from `swiftty://attention/open?ref=<locator>` or
`https://<configured domain>/a/<locator>` links;
[specs/attention.md §4](specs/attention.md) defines the destination, the
locator, link validation and per-platform routing. Links naming this Mac
resolve through the gateway (§3.7); other links open in the Remote Hosts
window. The locator is not an authentication credential, and the app never
connects to anything named in a link.

Universal Links are off unless `SWIFTTY_LINK_DOMAINS` is set
(`Scripts/link-domains.sh` validates it; an invalid name fails the build).
`links.example.invalid` is a placeholder only. Setup:

```sh
# 1. The association file each domain serves, with no redirects, as
#    application/json at /.well-known/apple-app-site-association.
#    It claims only /a/<locator> (one component, no query or fragment).
Scripts/make-aasa.sh -o apple-app-site-association TEAMID1234 \
  com.chr33s.swiftty dev.chr33s.swiftty
Scripts/make-aasa.sh --check apple-app-site-association   # re-validate rule order

# 2. Native macOS app: Info.plist SwifttyAssociatedDomains plus the
#    signed com.apple.developer.associated-domains entitlement.
SWIFTTY_LINK_DOMAINS=links.example.com \
  SWIFTTY_PROVISIONING_PROFILE=Swiftty.provisionprofile \
  Scripts/package-swiftmux.sh "Developer ID Application: …"

# 3. Roaming clients: XcodeGen's preGenCommand (Scripts/configure-links.sh)
#    writes Apps/Config/Generated/ with the domain list and per-target
#    entitlements for swiftty and VisionClient. tvOS stays
#    swiftty:// only.
SWIFTTY_LINK_DOMAINS=links.example.com Scripts/build-platforms.sh
```

`SWIFTTY_LINK_MODE=developer` signs `applinks:<domain>?mode=developer` so
development builds fetch the association file directly instead of through
Apple's CDN. The macOS entitlement is honoured only with a provisioning
profile that has the Associated Domains capability; without
`SWIFTTY_PROVISIONING_PROFILE` the script warns.

The watch shows redacted attention summaries and can hand off to a paired
device, but never takes a lease or sends input. Its preview text is bound to
an opaque selection id (not a host or session token) and is dropped when the
id changes, preview is disabled, or a status reply says no preview can be
served. A NaN or infinite refresh timeout uses the finite 15-second default.
