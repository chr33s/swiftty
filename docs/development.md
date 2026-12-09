# Development

Building, testing and the device, simulator and signed harnesses.

## Build and test

Requires Xcode 27 and the tools pinned in `mise.toml`:

```sh
mise install
mise run build      # debug build; `mise run release` for release
mise run test       # full unit suite and real PTY sessions: sh, vim, less, tmux, top
mise run test-internal # the same, with storage and terminal invariant checks
mise run test-scripts  # Python tests for Scripts/
mise run app        # launch the macOS terminal (needs an installed SwiftMux)
mise run dev        # debug app against a private signed SwiftMux; see below
mise run bench      # Release microbenchmarks; `mise run bench -- --only storage` for storage scaling
mise run lint       # formatting and documentation comments
mise run format
```

`mise tasks ls` lists every task, including the device, simulator and signed
harnesses below; each script's header lists its options. Packaging and
installation are in [swiftmux.md](swiftmux.md#install-and-uninstall); the
Ghostty comparison is in [benchmarks.md](benchmarks.md).

The native host runs tests serially because suites share AppKit state and use
blocking dispatch handoffs. Each manifest test bundle must exist and report a
complete run. A missing or failing bundle fails the command; later bundles still
run so their diagnostics are available. Allocation budgets run only with
optimized code; `mise run test -c release` checks them alongside the
rest of the suite. Run a subset with `mise run test --filter PATTERN`
(repeatable; the same regular expressions as `swift test --filter`); a filter
that matches no test fails. Use it rather than plain `swift test` for AppKit
tests: SwiftPM's runner can end those bundles early with a zero exit.

Use Xcode's Swift 6.4 toolchain, as CI does; `mise.toml` pins the other
tools but not Swift, because swift.org toolchains bundle a Swift Testing runtime
that conflicts with Xcode 27.2's and stops `Scripts/test-native.sh` from
finding tests. CI and release builds use the GitHub-hosted `xcode-27` runner
and enforce `Package.resolved`; see
[setup-macos](../.github/actions/setup-macos/action.yml) for toolchain selection.
Formatting follows the pinned Swift Collections configuration: two-space
indentation, 80-column wrapping and unindented conditional-compilation bodies;
generated Unicode tables retain their generator's layout.

`SWIFTTY_INTERNAL_CHECKS` (`mise run test-internal`) validates row ownership,
ring bounds, blank extents, grapheme references, and wide-cell structure at
completed parser batches and storage bounds after mutations. Checks and their
scratch storage are absent from normal builds. Storage benchmarks vary size and
ring layout, exclude setup from timing, and report consumed results alongside
nanoseconds per operation; run them in Release without internal checks.

## Running a development build

Terminal sessions come only from the durable SwiftMux gateway, which admits
only clients signed by its own team, so an ad-hoc `swift run swiftty` has no
session service. `mise run dev [--identity ID]` (`Scripts/dev.sh`) builds
debug products, signs them with a Developer ID identity (default: the first
in the keychain), registers a private guardian, gateway and worker build
under fixture-unique labels (`Scripts/durable-fixture.py`, logs and state in
the printed `/tmp/swiftty-dev.*` directory) and runs the debug app with
`--gateway-service` pointed at that gateway. Quitting the app unregisters the
helpers and ends their sessions; an installed SwiftMux is never touched.

## UIKit frontend and mobile tests

Build the UIKit frontend with Xcode; the package's AppKit executable scheme is
macOS-only:

```sh
xcodebuild -scheme SwifttyMobile -destination 'generic/platform=iOS Simulator' build
xcodebuild -scheme SwifttyMobile -configuration Release -destination 'generic/platform=visionOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -scheme SwifttyMobile -configuration Release -destination 'generic/platform=tvOS' CODE_SIGNING_ALLOWED=NO build
```

`RST_UI_HOLD_LEASE=1 Scripts/test-app-ui.sh <destination>` adds a terminal on
the Mac (`Scripts/ui-lease-holder.py`) that takes the first workspace the app
detaches, for the roaming observer UI test. Guest-view transcripts replay into
the editors' terminal engines with `Integrations/hosts` (see its README).

Hosted mobile tests need XcodeGen and Python 3:

```sh
mise run test-ios <simulator-udid>
mise run test-ipad-frame-time <device-udid> <development-team>
```

Both scripts retain results in a temporary workspace and print its path. Physical
tests use existing signing profiles. Simulator GPU timings are indicative only.
Recorded `sh`, `vim`, `less`, `tmux` and `top` sessions live in
`Tests/SwifttyMobileTests/Fixtures`; regenerate with
`SWIFTTY_RECORD=1 swift test --filter SessionRecorder`.

## Roaming clients and fixtures

The roaming apps are generated with XcodeGen:

```sh
mise run build-platforms   # iOS, visionOS, tvOS, watchOS, swifttyd
mise exec -- swift test --filter "ProtocolTests|IntegrationTests"
```

`IntegrationTests/EndToEnd` runs the real registry, PTY, QUIC listener, pinned
client and a presentation-mode display, with and without an in-process SSH
server. Simulator, device and fixture runs (each script's header lists its
options):

```sh
mise run test-roaming-simulator <ios-or-ipad-udid> [iOS|tvOS|visionOS] --identity ID  # client in the simulator vs a signed durable SwiftMux topology
mise run test-watch <watch-udid>                                        # companion tests hosted by the watch app
mise run test-real-ssh                                                  # real OpenSSH (apple/container Linux VM) + real swifttyd
mise run test-app-ui '<xcodebuild destination>' [xcodebuild args]       # XCUITest of a client app vs real OpenSSH + swifttyd (none yet for the native Mac app)
mise run test-keychain '<destination>' [team-id]                        # signed, app-hosted Keychain test ('platform=macOS' for the native app)
mise run test-cloud '<destination>' <team-id> writer|reader <run-id>    # two-device CloudKit identity sync (also 'platform=macOS')
mise run test-handover <iphone-udid> [switches] [team-id]               # A2: one session kept open across Wi-Fi toggles
mise run test-shaped-quic [--port N]                                    # ShapedQUICTests; `sudo Scripts/quic-shaper.sh up` first
```

`test-roaming-simulator` and the `Scripts/real-ssh-env.sh` fixture
(`test-real-ssh`, `test-app-ui`, `test-handover`) host the durable SwiftMux
topology from this checkout through `Scripts/durable-fixture.py`: a guardian,
a gateway with roaming and a worker build, signed with a Developer ID identity
(`--identity`, or `RST_REAL_SSH_SIGN_IDENTITY` for the fixture; the helpers admit only
team-signed peers) and registered under fixture-unique labels, never the
installed ones. `test-real-ssh` needs `container`. `swifttyd` is macOS-only, so
the Linux VM's `/usr/local/libexec/swifttyd` relays `bootstrap --stdio` to the
gateway on this Mac. macOS Local Network privacy can deny test runners a route
to the VM subnet, so the script reaches sshd through `container exec`.
Set `RST_REAL_SSH_CONFIGURATION=release` to build and run the host, launcher,
bootstrap helper and test bundle in Release; the default is `debug`.
The wrapper compiles tests before starting the fixture and runs them without
rebuilding while the host is live.

The fixture keeps a private process owner for each host/bridge/relay, the UI-test
build (`xcodebuild.log`) and optional Bonjour advertiser (`advertiser.log`). `stop`
authenticates those owners and waits for child exit, escalating after six seconds
while allowing the proxies to reap their own children. PID files alone never
authorize signals. Missing owners, legacy PID-only records and failed cleanup
retain their markers and return an error. A `start.lock` prevents concurrent
startup/stop; if startup was forcibly killed, verify it has ended before removing
that lock and retrying cleanup.
The UI wrapper polls the collected build status so cancellation can stop an
active build before retiring the rest of the fixture. A build that ignores TERM
is killed and reaped after the same six-second grace period.
Container deletion and listing each have a ten-second deadline and capped output.
The container marker clears after successful deletion, or after a successful,
validated listing confirms the recorded VM is already absent; failed commands
and malformed listings alone never establish absence.

## Xcode Cloud, TestFlight and releases

The roaming clients are one universal-purchase app, `dev.chr33s.swiftty`
([Apps/project.yml](../Apps/project.yml)). Swiftty.app is the Mac terminal and
host; Mac users reach remote sessions through its **Window › Remote Hosts**
(⌘⇧R) window, so the universal purchase covers iOS, visionOS and tvOS (with
the watch companion).
[`Apps/ci_scripts/ci_post_clone.sh`](../Apps/ci_scripts/ci_post_clone.sh) prepares
Xcode Cloud and lists the workflow environment. Create one Xcode Cloud product
pointed at `Apps/Swiftty.xcodeproj` and one workflow with an archive action per
platform, each with a TestFlight post-action:

| Scheme | Archive platform |
|---|---|
| `swiftty` | iOS |
| `VisionClient` | visionOS |
| `TVClient` | tvOS |

tvOS and visionOS layered icons are regenerated from `icon.svg` with
`mise run platform-icons`.

Swiftty.app is unsandboxed (it owns local PTYs) and is distributed with
Developer ID through [`.github/workflows/release.yml`](../.github/workflows/release.yml),
whose header lists its triggers, variables and secrets.

The Remote Hosts window's Keychain and iCloud features depend on how the app
is packaged ([specs/ssh-identity.md §10](specs/ssh-identity.md)).
`SWIFTTY_PROVISIONING_PROFILE` names a Developer ID provisioning profile for
`com.chr33s.swiftty` with the Keychain Sharing capability; the package then
signs `keychain-access-groups` = `<TEAM>.dev.chr33s.swiftty` (the group the
iOS app uses; `SWIFTTY_TEAM_ID`, default the profile's `TeamIdentifier`) and
the app uses the data-protection Keychain as on iOS. Adding
`SWIFTTY_CLOUDKIT_CONTAINER` (for example `iCloud.dev.chr33s.swiftty`, the
iOS container, which the profile's iCloud capability must include) signs the
CloudKit entitlements (Production environment) and enables
**Settings › iCloud Sync**:

```sh
SWIFTTY_PROVISIONING_PROFILE=Swiftty.provisionprofile \
  SWIFTTY_CLOUDKIT_CONTAINER=iCloud.dev.chr33s.swiftty \
  Scripts/package-swiftmux.sh "Developer ID Application: …"
```

Without a profile the app still runs: device-only SSH keys, Secure Enclave
key handles and saved passwords go to the login Keychain, iCloud Keychain
storage is unavailable and nothing syncs. Data from the removed sandboxed Mac
Catalyst client (`~/Library/Containers/dev.chr33s.swiftty`) is not migrated;
with CloudKit sync configured, synced hosts and identities return.

## Generated Unicode data

```sh
mise run unicode [EastAsianWidth.txt]
mise run graphemes <ucd-dir>
```

The width generator needs matching `PropList.txt`,
`extracted/DerivedGeneralCategory.txt` and `emoji/emoji-data.txt`; without a path,
it downloads companion files from the same release. Grapheme data must match the
Ghostty comparison build. Both commands stage replacements and reject truncated
inputs missing their final `# EOF` or `#EOF` marker.
