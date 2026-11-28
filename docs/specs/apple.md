# Apple platform requirements

Design requirements A01–A10 with acceptance and current implementation, the
iPhone and iPad terminal keyboard
([part K](#k-terminal-keyboard-iphone-and-ipad)), and Developer ID updates from
GitHub Releases ([part U](#u-updates-from-github-releases)).

Status: normative; A01–A10 from the 2026-10-30 design review; keyboard and
updater implemented; device evidence open where stated (2026-11-01).

"Implementation" and "Status" name code and tests in this tree, not device,
accessibility-session or App Review evidence. No requirement calls for a new
terminal engine, a SwiftUI rewrite or an actor around every operation.

## A01 — Native settings

Native macOS MUST provide an app-owned Settings window for common preferences
and configuration diagnostics, reached through App → Settings and ⌘,. Other
full-client platforms MUST expose common preferences through a native settings
interface. Advanced configuration stays available through an explicit Edit or
Import Configuration action where the platform supports it. Both interfaces
MUST use the same typed configuration model and documented precedence. A GUI
for every option is not required; the file stays authoritative.

Acceptance: menu and shortcut behavior, keyboard and VoiceOver operation,
invalid-config diagnostics, changes reflected through the same model, no
silent overwriting of unrelated advanced options.

Implementation: on the Mac, `SettingsWindowController` (⌘,) edits common
preferences and lists the configuration's problems; Edit Configuration File… is
⌥⌘,. When `config.js` supplies the settings
([javascript.md §2.3](javascript.md)) the controls are read-only.
`ConfigurationEditor` validates, then atomically writes canonical sorted JSON:
unrelated settings and keybindings survive, comments and formatting do not. It
writes only keys the file already named and non-default values, because an
older worker still running after an update would reject new default-valued
sections. Invalid input is reported, never overwritten. Direct clients store
the same model in `UserDefaults`.

## A02 — Scene lifecycle

Lifecycle decisions MUST distinguish scene inactivity, scene backgrounding and
application suspension.

- Inactivity (a permission alert, Control Center) pauses input and unnecessary
  presentation work. A system interruption alone never detaches.
- Backgrounding suspends or detaches resources owned exclusively by that
  scene, through the bounded cleanup path.
- A scene transition MUST NOT close a shared connection or release a session
  another eligible foreground scene still requires. App-level cleanup uses
  aggregate scene state.
- Mac window focus changes stay separate from sleep and termination.
- Recovery validates the current screen, attachment and authorization before
  admitting input.

Acceptance: system permission alert, Control Center, switching focus between
windows, closing one of two windows using shared state, last-scene
backgrounding, sleep and foreground recovery.

Implementation: `ScenePhases` combines the phases of all windows sharing an
owner; roaming terminals detach, and sync and SFTP suspend, only when it
reaches background. The Mac's Remote Hosts window ignores focus and detaches
with a bounded wait on close or quit.

## A03 — Keyboard context

Terminal key sequences and key-table state MUST be scoped to the focused
terminal and its attachment.

- Native text fields (Find, authentication prompts, connection fields,
  settings) keep their normal editing, focus and shortcut behavior.
- Input-method composition takes precedence over sequence matching.
  Provisional marked text MUST NOT reach the shell; committed text is admitted
  exactly once.
- Moving focus outside the originating terminal cancels its pending sequence
  without replaying buffered keys into another responder.
- Global shortcuts stay limited to explicitly global-safe actions. Standard
  app commands stay available by default.
- Sequences have no timeout while the terminal stays in its valid input
  context.

Acceptance: start a sequence, move to Find or an authentication prompt, then
type; repeat with IME marked text, a keyboard-layout switch and a revoked
attachment; no buffered bytes reach the wrong destination.

Implementation: sequences (`a>b`) and `global:` bindings are rejected at parse
time, so no pending sequence state exists. Bindings run only while the
terminal is first responder and not composing; in the iOS Find field only
search navigation remains.

## A04 — Isolation, transfer and suspension

- Each session MUST have one explicit isolation domain. UI state stays
  main-actor isolated.
- Values crossing isolation boundaries MUST use checked `Sendable`
  conformance, valid ownership transfer, or a documented, manually verified
  synchronization contract. Every unchecked `Sendable` conformance MUST
  identify its mutable state, its synchronization or immutability invariant,
  and its backing-storage lifetime.
- Parser and grid mutation occurs in synchronous batches. Input ordering MUST
  NOT depend on actor scheduling order.
- State and authorization assumptions are revalidated after suspension. After
  awaiting an action, validate the expected post-action target, attachment
  epoch and lease generation before dispatching the next. Target changes the
  chain itself causes are allowed; unrelated replacement, cancellation or lost
  authority stops the remaining chain.

Acceptance: lease revoked during an awaited action, target replaced while a
new window opens, concurrent snapshot use during pool maintenance,
cancellation between chained operations.

Implementation: every `@unchecked Sendable` in `Sources/` and `Apps/` carries
a `/// Sendable:` paragraph, enforced in CI by
`Scripts/check-unchecked-sendable.sh`. Action chains do not exist yet.

## A05 — Accessibility preferences

- App chrome and companion text MUST support applicable system text-size
  settings without clipping essential controls.
- Terminal content MUST provide usable text enlargement with defined grid,
  resize and reflow behavior. A custom mechanism is acceptable.
- The terminal accessibility representation MUST expose readable content,
  selection and navigable structure, not only a label for the canvas.
- Controls MUST remain usable with VoiceOver and Full Keyboard Access.
- Nonessential animation, including animated shaders, MUST offer a
  reduced-motion presentation. Custom translucent surfaces MUST provide a
  reduced-transparency treatment. Essential UI must stay legible with
  increased contrast.

Acceptance: largest applicable text sizes, VoiceOver reading and selection,
Full Keyboard Access, increased contrast, reduced motion and reduced
transparency, for app controls and the terminal surface.

Implementation: `DisplayAccommodations` is applied whenever a preference
changes and never written to the file. Reduce Motion freezes a custom shader's
`time` at zero and stops continuous frame driving. Reduce Transparency makes
the terminal background opaque and unblurred. Increase Contrast / Darken Colors
raises `minimum-contrast` to at least 4.5. Dynamic Type sizing and the
accessibility text model are unchanged.

## A06 — App Intents

- Each App Intent MUST declare its supported execution modes and
  authentication policy. Operations that expose protected session information
  or mutate session state MUST use the authenticated policy documented for
  that operation.
- UI actions MUST execute on the main actor in an available foreground
  context, or return a supported continuation or error without performing the
  action.
- Background actions MUST identify their target explicitly, not rely on an
  ambient focused window.
- Confirmation uses the platform's mechanism where applicable. Authentication
  and confirmation do not replace SSH trust, capability checks or writer-lease
  validation.
- Where an operation depends on locally protected credentials, choose a policy
  consistent with that protection; do not weaken Keychain accessibility to
  make background execution succeed.

Acceptance: invocation from Shortcuts while the app is backgrounded,
locked-device policy, missing or stale target, unavailable foreground
continuation, cancellation, takeover refusal.

Status: no App Intents ship; this requirement gates their addition.

## A07 — Distribution updates

Developer ID builds MAY implement the update discovery and staging flow of
[part U](#u-updates-from-github-releases). App Store builds MUST receive
application updates through the App Store (App Review guideline 2.4.5(vii))
and MUST NOT enable the custom updater. Packaging, entitlements and update
acceptance MUST be defined separately for each distribution profile. Not every
macOS build need use the App Sandbox.

Status: the native app ships with Developer ID only and includes the Mac's
roaming client; the App Store product covers iOS, visionOS and tvOS. An App
Store profile, without the updater, must be defined before one ships.

## A08 — Memory and performance

- Preserve the 16-byte cell stride on supported toolchains and targets, and
  verify the size, stride, alignment and field offsets optimized code uses.
  The native cell representation is an internal storage contract, not the
  SMX/RST wire format or an unversioned persistence format. Side-table
  references stay typed, generation-safe and bounded. A representation change
  requires measured total-memory, cache and latency evidence and an explicit
  contract update.
- Keep unsafe-pointer construction and lifetime overrides inside a small
  audited storage layer. Borrowed views MUST stay within their backing-storage
  lifetime and mutation/reuse contract. Snapshot storage stays immutable while
  referenced. Experimental compiler features and optimizer workarounds MUST
  stay tied to the pinned toolchain and covered by optimized-build regression
  tests.
- Zero-allocation gates apply only to named, prewarmed parser and ordinary
  cell-update paths at fixed capacity. Startup, resize, new metadata,
  connection setup and UI construction use separate bounded budgets. Normal
  Swift collections, reference types and concurrency abstractions remain
  appropriate outside measured hot paths. Optimize from observed latency,
  memory and energy results.

Implementation: `GridInvariantTests` asserts `Cell` size 16, stride 16,
alignment 4 and the offsets of `glyph` (0, relied on by
`TerminalState.storeASCII`), `attributes` (4) and `width` (15).

### Shared-surface device validation — 2026-11-01

Baseline `78ee561d` and the shared-surface change each passed 231 hosted tests
in 24 suites (drawable presentation, recovery from idle, hidden and background
states, render suppression) on a physical iPad Pro 12.9-inch (5th generation),
in 76.335 s and 75.937 s. Frame-time p95 against a 16.7 ms budget: full redraw
2.684 → 3.551 ms, dense search highlights 3.515 → 2.667 ms. The shipping
MobileClient Release build passed for physical iOS arm64 and arm64e. Desktop
results: [terminal.md](terminal.md) (shared-surface validation),
[swiftmux.md §11](swiftmux.md).

## A09 — Service authorization and pasteboard

- Preserve the bundled per-user `SMAppService` registration model and run the
  helper without root privileges. Explain why the helper persists, respect
  disabled, revoked and unregistered states, and provide the normal removal
  path.
- Reconnection MUST NOT start an unmanaged substitute to bypass authorization.
  Session retention applies while the service is authorized and available; it
  does not override explicit disablement, logout, shutdown or
  operating-system termination.
- Helper registration MUST NOT implicitly register the main UI app to open at
  login.
- Clipboard operations MUST satisfy both Swiftty's capability/consent policy
  and platform pasteboard privacy behavior. User paste UI SHOULD use system
  paste commands or controls. Availability checks MUST avoid reading clipboard
  contents merely to enable a control. Denied access MUST fail cleanly,
  without leaking contents or leaving a protocol request pending indefinitely.

Status: satisfied. Only `SMAppService.agent` is registered, paste validation
uses `UIPasteboard.hasStrings`, and contents are read only by a paste command
or a granted OSC/Kitty clipboard request.

## A10 — Testing framework

Use Swift Testing for new unit and component tests, including app-hosted and
main-actor tests where appropriate, and XCTest/XCUITest for UI automation and
platform performance-testing APIs. Preserve the existing native-host and
completion-audit requirements. Serialize suites that share application state;
independent engine fixtures may run separately when their runner isolation is
verified.

Status: tests added for A01–A08 use Swift Testing; XCTest remains in
`Tests/AppUITests` and the signed runtime suites.

## Retained choices

AppKit and UIKit terminal views; CoreText and Metal; damage-driven rendering
with idle suspension; one serial terminal owner; compact cells; a headless
engine; windowed visionOS, focus-oriented tvOS, a read-only watch companion;
kitty graphics without Sixel ([graphics.md](graphics.md)); the OS 27.0
baseline.

## Remaining verification

Not yet exercised: device and simulator sessions for the A02 acceptance list;
VoiceOver, Full Keyboard Access and largest-text passes for A05; iOS
Find-field shortcuts on hardware keyboards (A03); App Review for any future
App Store profile (A07).

## K. Terminal keyboard (iPhone and iPad)

`TerminalAccessoryBar`, the terminal's `inputAccessoryView`, puts terminal
controls above the system keyboard, with one circular directional pad in place
of four arrow buttons. Status: implemented 2026-10-30; physical-device
validation is pending ([K.10](#k10-completion-and-record)).

### K.1 Objective and governing decisions

1. Resting pad: **44 × 44 pt**, like the other accessory keys.
2. Active directional slide: **56 × 56 pt** artwork (about **1.273×**),
   presentation only.
3. Layout slot and initial touch target: **44 × 44 pt** throughout,
   untransformed.
4. Touch-down, a stationary hold, a tap, pointer hover and accessibility focus
   do not enlarge the pad.
5. An activated slide stays enlarged while its direction is held, even with
   the finger still.
6. Returning to neutral, leaving the tracking envelope, lifting or cancelling
   stops input and restores resting size.
7. Text entry, language selection, dictation and IME stay with the system
   keyboard and `UITextInput`.

A tap sends no arrow; one-step arrows come from accessibility actions and Keys
→ Navigate. The interaction is enabled only for the iPhone/iPad product. There
is no system-wide keyboard extension.

### K.2 Accessory layout

#### K.2.1 iPhone row

Order: Esc, Tab, Ctrl, Alt (sticky modifiers), Paste, pad, Keys. Glyphs
replace localized text that cannot fit; accessibility labels stay descriptive.
Keys offers Navigate, Symbols, F1–F12, Paste when collapsed, and Hide
Keyboard.

#### K.2.2 Default geometry

At the default content size keys are 44 pt high and 44 pt wide when compact
(the actual hit region). The accessory paints 56 pt high for the whole gesture.
Gaps are 4 pt between keys and 8 pt on each side of the pad (room for its 6 pt
expansion), with 8 pt leading and trailing insets inside the safe area. The
resting glyph is about 20 pt.

- The full row needs at least **356 pt**. Below that, Paste moves into Keys and
  the row needs **308 pt**.
- At larger accessibility sizes the key height grows, the pad's resting
  diameter equals it, the active artwork keeps the 56/44 ratio with its paint
  height reserved beforehand, and controls reflow into another row. Hit regions
  are never compressed.
- A geometry change during a gesture cancels the gesture before relayout.

#### K.2.3 iPad and hardware keyboards

Wide iPad layouts add slash, pipe, tilde, Symbols and Fn between the core
modifiers and the trailing Paste, pad and Keys, and collapse by measured width
toward the phone layout. The pad stays outside any horizontally scrolling key
container. Layout follows the actual accessory width and keyboard geometry
(floating, rotation, multitasking). With a hardware keyboard the accessory can
be kept or collapsed; physical arrows use the hardware path.

#### K.2.4 Key bindings and workspace actions

Hardware-keyboard shortcuts are the configuration's `keybindings`, as on the
Mac, and nothing else binds a key ([javascript.md §4.5](javascript.md) for
`js:NAME`). Each binding with a modifier becomes a `UIKeyCommand`. Workspace
actions go to the surface's host; a roaming client takes those RST/1 carries
(new, close, next and previous tab; split right and down; close pane). A
binding the host does not take is left out of the HUD and its key goes to the
terminal.

### K.3 Visual behavior and animation

- Only an active directional slide or hold scales the artwork (56/44). It
  highlights one 90-degree sector and its arrow around a neutral hub.
  Touch-down shows a neutral pressed tint and pointer hover a subtle preview,
  both at 1.0.
- A light selection haptic plays when a slide engages a direction or turns to a
  new one, as the terminal admits it, and at no other time.
- Expansion takes **120 ms**, collapse **100 ms**, ease-out without overshoot.
  Key delivery starts when the gesture activates, never after animation. Hard
  cancellation restores identity at once. No animation completion may trigger
  input or reactivate a gesture.
- With Reduce Motion, size changes apply without interpolation, also when the
  preference changes during a gesture.

### K.4 Touch geometry and state machine

#### K.4.1 Coordinate system

One initiating touch is tracked in the pad's fixed, untransformed coordinates,
centered on its 44 × 44 pt bounds, never against the animated artwork.
Distance thresholds scale with the resting key size.

Defaults: 6 pt minimum movement from the initial touch location; 12 pt
activation radius and 9 pt return-to-neutral radius from the fixed center; a
64 × 64 pt retention envelope and a 60 × 60 pt reentry envelope, both centered
on the pad; 8 degrees of angular hysteresis beyond a sector boundary.

#### K.4.2 Activation and boundaries

- Touch-down must begin inside the 44 × 44 pt hit region; it enters Armed and
  sends nothing. A touch that begins outside belongs to the neighbor.
- The first activation needs both 6 pt of movement from the starting location
  and a 12 pt radial distance from the fixed center.
- The nearest cardinal direction is selected; an exact diagonal with no
  previous direction selects the horizontal one. An active direction is kept
  until the touch crosses the nearest diagonal by more than 8 degrees; a jump
  to a distant sector selects it at once. Diagonal keys are never emitted.
- A radius of 9 pt or less pauses input. The 9–12 pt band keeps the previous
  active or neutral classification.
- Outside means **abs(dx) > 32 or abs(dy) > 32** and pauses input. Eligibility
  resumes after reentering **abs(dx) ≤ 30 and abs(dy) ≤ 30** and still needs
  the activation radius.

#### K.4.3 State transitions

| State + event | Next | Actions |
| --- | --- | --- |
| Idle + eligible touch-down | Armed | Capture touch and start position |
| Armed + movement below thresholds | Armed | None |
| Armed/Neutral + activation | Active(d) | Admit one press; capture chord; expand; schedule repeat |
| Active + movement in sector | Active(d) | Presentation only |
| Active + direction change | Active(new) | Invalidate repeat; release old key; admit new press; new delay |
| Active + center radius | Neutral | Stop repeat; release; collapse |
| Armed/Active/Neutral + outside envelope | Outside | Stop and release if needed; collapse; keep the touch |
| Outside + reentry | Neutral or Active | Fresh press and full delay if activated |
| Tracking + lift | Idle | Stop and release once; collapse |
| Tracking + cancellation or removal | Idle | Stop and release; restore 1×; invalidate generation |
| Tracking + input-source preemption, touch still down | Suppressed | Stop and release; restore 1×; ignore this touch |
| Suppressed + touch ends or is cancelled | Idle | Allow a new gesture |

A preempted or invalidated gesture needs a new touch. UIKit cancellation may
never be followed by an end event, so hard cancellation returns to Idle
immediately.

### K.5 Terminal event contract

#### K.5.1 Semantic keys

The pad emits terminal `KeyEvent` values through the existing encoder: one
`.press` when a direction is admitted, `.repeat` while it is held, and one
`.release` when it ends, where the original destination still admits cleanup.
It must not hardcode escape strings, synthesize hardware events or insert text.

Repeat starts after **350 ms** and runs at **12 per second**. Moving within a
sector does not restart the delay; changing direction, resuming from center
and reentering from outside do. A late callback produces at most one repeat.

#### K.5.2 Modifiers

- Modifier keys cycle off → latched → locked → off, shown as **Off**, **Next
  key** and **Locked** (with a lock indicator).
- A latched modifier is consumed only when a directional press is accepted.
- The accepted modifiers are stored with the held key. Every repeat and the
  release use that chord, even after the one-shot modifier shows Off. The chord
  (for example Ctrl + Left) shows during the run.
- A direction change is a new keypress: a consumed one-shot modifier does not
  carry into it, a locked one does. A modifier changed during a hold affects
  the next admitted key.

#### K.5.3 Repeat ownership and mixed input

Each terminal input context has one repeat owner, separate from hardware
held-key records.

1. A newly routed physical terminal keypress preempts a virtual run: the held
   virtual key is released before the physical press is delivered.
2. While a physical terminal key is held, every virtual key press (pad,
   accessory keys, Navigate buttons, accessibility arrow actions) is rejected
   before it consumes modifiers or emits a press. Modifier keys are not repeat
   owners.
3. A new accessory key preempts a pad run, and a new pad run stops accessory
   repeat. Preemption cancels the old pad gesture until lift.
4. Stopping a hardware repeat timer keeps that key's pending release record.
5. A stale callback or release from a previous owner must not stop the current
   owner.
6. Every virtual held-key path provides its matching release.

Pad repeats never re-enter the ordinary accessory handler, which would consume
sticky state.

### K.6 UIKit implementation structure

- Tracking uses `UIControl`'s tracking methods. `cancelTracking` is idempotent
  and accepts a nil event.
- The control keeps an identity transform. A noninteractive,
  accessibility-hidden child draws the artwork and takes the scale transform;
  hit testing never uses that child's `frame`.
- Starting a pad gesture does not change the first responder.
- Repeat runs on a cancellable main-actor task with a monotonic clock and an
  injectable scheduler, and keeps firing during touch tracking. Each callback
  validates the captured generation and input context; eligibility is rechecked
  after callbacks that can detach the view, change focus or cancel the gesture.
  A cancellation during the first press callback must not be undone by
  scheduling repeat.

### K.7 Input eligibility, lifecycle and native behavior

- A pad press is admitted only when the terminal is the active input
  destination, text input capability is present, the attachment permits input
  and no IME marked text is active.
- While marked text exists the pad is disabled and rejects events, without
  forcing a commit, unmarking text or consuming a sticky modifier. Composition
  that begins during a run cancels it.
- The pad cancels on responder or focus loss, scene deactivation, keyboard
  dismissal, view removal, input-capability loss, attachment replacement,
  disconnect and geometry change.
- A held-key record captures its input context and a generation, both validated
  before every press and repeat. A release goes only to the original,
  still-valid destination; otherwise held state is discarded unsent.
  Reconnection never resumes a held gesture.

### K.8 Accessibility

- The pad is one accessible control named **Arrow keys**, with a hint such as
  **Slide to move; additional actions send individual arrows**.
- Four localized custom actions (Move left, Move down, Move up, Move right)
  each admit one press/release pair, without drag, enlargement or repeat.
  Primary activation opens Keys → Navigate, which has the same four arrows.
- Sectors and the enlarged artwork are not separate accessibility elements.
  Repeats are not announced; modifier state and disabled state are.
- Color only supplements the sector shape, arrow emphasis and lock indicator.

### K.9 Verification and acceptance

Timing tests use a fake clock (`DirectionPadModelTests`). Delivery and geometry
need the hosted UIKit harness on an iPhone and an iPad simulator
(`DirectionPadEventTests`, `Scripts/test-ios-simulator.sh <UDID>`).

| ID | Acceptance |
| --- | --- |
| P01 | Pad and compact keys rest at 44 × 44 pt hit regions |
| P02 | Touch-down, tap, stationary hold: no arrow, no scaling |
| P03 | Activation needs both thresholds; exactly one press |
| P04 | Active artwork is 56 pt; nothing else moves |
| P05 | No repeat before 350 ms, then 12 Hz; movement adds none |
| P06 | Direction change: old release, new press, new delay |
| P07 | Release at ≤9 pt; no reactivation below 12 pt |
| P08 | Pause outside the 64 pt envelope; reentry inside 60 pt |
| P09 | Samples within the 8-degree margin keep the sector |
| P10 | Lift, cancellation, detach, focus loss, geometry change: one stop |
| P11 | Cancellation inside the first press callback stops later repeats |
| P12 | Captured modifier survives repeats and release (K.5.2) |
| P13 | No stale event reaches a replacement session |
| P14 | Physical and virtual keys never overlap; stale callbacks are ignored |
| P15 | During composition the pad sends nothing, consumes no modifier |
| P16 | Hover and focus never scale or send input; custom actions need no drag |
| P17 | Expanded artwork takes no touch meant for another key |
| P18 | Full row at ≥356 pt; Paste collapses below; larger content reflows |
| P19 | Floating and hardware keyboards and iPad resizing keep layout and focus |
| P20 | Reduce Motion scales at once; contrast and transparency settings stay legible |
| P21 | Cursor modes and negotiated keyboard modes encode correctly |
| P22 | Unicode, IME and dictation stay correct; paste appends no Return |

Physical-device checks cover a phone and a tablet: repeated direction changes,
accidental diagonals, center pausing, one-handed use and keyboard arrangement
changes. Gesture distances and repeat speed are validated before release.

### K.10 Completion and record

The feature is complete when the acceptance matrix passes and each
device-validated change to a constant is recorded here with old value, new
value, device and reason. Transport protocols, public APIs, platform minimums
and dependencies are out of scope.

Record, 2026-10-30: implemented; builds for iOS, iPadOS, visionOS and tvOS. All
230 hosted tests pass on iPhone 18 Pro and iPad Pro 11-inch simulators (iOS
27.2). P19 and P22 rest on existing behavior only. No phone or tablet check is
done, so every constant in K.2–K.5 ships unchanged. Key size grows with Dynamic
Type up to 66 pt, with the thresholds.

## U. Updates from GitHub Releases

The native macOS app finds, downloads, verifies and installs its own updates
from the project's GitHub Releases, in the Developer ID build only
([A07](#a07--distribution-updates)). Status: implemented in
`Sources/Swiftty/Update/`; tests in `AppUpdateTests`.

### U.1 What exists

- Publishing: `Scripts/release-mac-github.sh`. A pushed `vX[.Y[.Z]]` tag gives
  a normal release (the stable channel); a manual run gives a
  `mac-v<version>-<build>` prerelease. Each has
  `<Name>-<version>-<build>-macOS.zip` (a notarized, stapled `Swiftty.app`) and
  `<zip>.sha256`.
- Trust: `MuxUpdateBundle.validate` and `validateSignature` require the
  candidate app and its four `Contents/MacOS` helpers to satisfy a Developer ID
  designated requirement pinned to the running app's signing identifier and
  Team ID. Ad-hoc and development builds refuse to update.

### U.2 Manual update: Check for Updates…

1. One unauthenticated request (`Accept: application/vnd.github+json`, generic
   User-Agent, no user data). Stable reads
   `GET /repos/chr33s/swiftty/releases/latest` (404: no release yet); preview
   reads `GET /repos/chr33s/swiftty/releases?per_page=20`.
2. Pick a candidate ([U.4](#u4-choosing-a-release)), or report "Swiftty is up
   to date."
3. Show version, build and release notes, with Download, View on GitHub and
   Cancel.
4. Download and verify ([U.5](#u5-download-and-verification)), then install
   ([U.6](#u6-installing)).

This is the only network call made when automatic updates are disabled.

### U.3 Opt-in automatic updates

Configuration `updates`, all off by default: `check` (periodic background
check), `install` (download and stage without asking; needs `check`) and
`channel` (`"stable"`, or `"preview"` to include prereleases). Settings shows
them as `update-check`, `update-install` and `update-channel`. A first-run
prompt, if ever added, defaults to "Not Now".

- Schedule: `NSBackgroundActivityScheduler` (`<bundle id>.update-check`),
  interval 24 h, tolerance 6 h, `.utility` QoS, skipped in Low Power Mode.
  Unattended downloads refuse expensive and Low Data Mode networks.
- Requests send `If-None-Match` with the channel's last `ETag`; a 304 costs no
  rate limit (unauthenticated: 60 per hour per IP).
- `check` alone notifies and opens the U.2 sheet. With `install`, the update is
  downloaded and verified silently, then announced. Nothing installs until the
  user chooses it from the menu, and the automatic path never ends workspaces.
- A verified download survives relaunches: at launch the newest prepared app
  newer than the running one is re-verified and offered; other download
  directories are removed.
- A version the user skipped, or whose download failed verification, is never
  downloaded again unattended; the manual check still offers it.
- Checks continue while a verified download waits, and installing checks first.
  The download is kept only while U.4 still selects its version: a newer
  release replaces it, and a pulled one (stable no longer names it, or nothing
  newer than the running app remains) is removed. A failed check keeps it, so
  it can install offline.
- A background check cannot take over an open update or install dialog, and
  never starts while downloading or installing.

### U.4 Choosing a release

`GitHubReleaseFeed`, pure:

- Ignore `draft`; ignore `prerelease` unless the channel is `preview`.
- Require exactly one asset matching
  `^[A-Za-z0-9._-]+-(\d[\d.]*)-(\d+)-macOS\.zip$` and its `.sha256` sibling;
  otherwise skip the release.
- The build number comes from the asset name. The candidate is the highest
  build **strictly greater** than the running `CFBundleVersion`; versions
  compare `CFBundleShortVersionString` first, then `CFBundleVersion`.
- The automatic path never downgrades; only Install from File… may.
- Accept only a `browser_download_url` on `github.com` or
  `objects.githubusercontent.com` over HTTPS.

### U.5 Download and verification

Downloads go to `~/Library/Caches/<bundle id>/Updates/<build>/` (0700, removed
after install or failure). Any failure rejects the release.

1. Download the `.sha256` (≤ 1 KiB) and the zip (capped by the asset `size`, ≤
   512 MiB) with resumable `URLSession` download tasks.
2. The SHA-256 must match. It catches only corrupt downloads and proves nothing
   about the author.
3. `UpdateArchive.inspect` reads the zip's central directory and local headers
   before extraction, because ditto extracts by local header. They must match
   one for one and cover every byte, with no encryption or Zip64. Each entry is
   a plain relative path (no `/` prefix, `.`, `..` or `\`) under one top-level
   `*.app`, apart from AppleDouble metadata (`__MACOSX/…`, top-level `._*`). No
   duplicates (case-folded), devices or FIFOs, and nothing inside a symlink. A
   symlink is relative and stays inside the app: leading `..` may climb no
   higher than the app, and no `..` may follow a name. Framework links such as
   `Versions/Current -> A` pass.
4. Extract with `/usr/bin/ditto -x -k` into a fresh 0700 directory. The result
   must be exactly one `*.app` directory, not a symlinked root, with no symlink
   leaving the tree.
5. `MuxUpdateBundle.validate` and `validateSignature(_:notarized: true)`: one
   strict check of `notarized and (<Developer ID requirement>)`, offline
   because releases are stapled. Install from File… does not require
   notarization.
6. The build number in the download's Info.plist must equal the one chosen in
   U.4, so a re-pointed asset cannot downgrade.

The code signature, not GitHub, proves an update genuine: whoever can publish a
release and sign with the Developer ID key, which CI holds, can ship one. A
later option is an Ed25519-signed `appcast.json` whose key stays outside CI.

### U.6 Installing

- Durable topology (`DurableSessions.isInstalled`, the normal case):
  `AppBundleInstaller` copies the verified app beside the installed one,
  verifies the copy again, swaps them with `renamex_np(RENAME_SWAP)` and runs
  the new app's `swiftty --durable-sessions update` (sessions keep running).
  That command exits 3 unless the gateway was updated (deferred and rolled back
  included), and the swap is then reversed. On success the app relaunches; if
  only the relaunch fails, the user is told to reopen it.
- Legacy single agent: `MuxUpdateController.stage(_:)` stages the download,
  asks whether to wait for sessions or end them, waits for SwiftMux's
  empty-state barrier, unregisters the agent, replaces the bundle, re-registers
  and asks the user to relaunch. With a gateway but no durable record
  (`--gateway-service`), updating is refused.
- A non-writable install location (for example App Translocation) reports an
  error and keeps the download for a retry.
