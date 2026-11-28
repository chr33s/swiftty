# Swiftty updates from GitHub Releases (sketch)

Status: implemented in `Sources/Swiftty/Update/` (tests:
`Tests/SwifttyAppTests/AppUpdateTests.swift`). Applies to the Developer ID
build only; App Store builds never enable any of this
([spec.apple.md A07](spec.apple.md)).

## 1. What exists

- **Publishing.** `.github/workflows/release.yml` runs
  `Scripts/release-mac-github.sh`. A pushed `vX[.Y[.Z]]` tag gives a
  normal release; a manual run gives a `mac-v<version>-<build>`
  prerelease. Each release has `<Name>-<version>-<build>-macOS.zip`
  (notarized, stapled `Swiftty.app`) and `<zip>.sha256`.
- **Installing.** `MuxUpdateController` / `UpdateCoordinator` stage a
  bundle, wait for SwiftMux's empty-state barrier, unregister the agent,
  replace the bundle, re-register, then ask the user to relaunch.
- **Trust.** `MuxUpdateBundle.validate` (structure) plus
  `MuxUpdateBundle.validateSignature` (MuxUpdateSignature.swift): the
  candidate app and its four `Contents/MacOS` helpers must satisfy a
  Developer ID designated requirement pinned to the running app's
  signing identifier and Team ID. Ad-hoc/dev builds refuse to update.

Both new paths below end in the same `stage → install` path, so they get
the barrier, the validation and the rollback for free.

## 2. Manual update: "Check for Updates…"

Menu (next to the existing items, which become **Install from File…** and
**Install Staged Update…**):

1. One request (unauthenticated, `Accept: application/vnd.github+json`, generic
   User-Agent, no user data): stable reads
   `GET /repos/chr33s/swiftty/releases/latest`, which GitHub resolves
   however many prereleases followed it (404 = no release yet); preview
   reads `GET /repos/chr33s/swiftty/releases?per_page=20`.
2. Pick a candidate (§4). None → "Swiftty is up to date."
3. Show version, build and the release body; buttons **Download**,
   **View on GitHub**, **Cancel**.
4. Download + verify (§5), then `coordinator.stage(app)` and run the
   existing install confirmation ("Update When Sessions End" /
   "End Workspaces and Update").

Manual check works whether or not auto-update is enabled, and is the only
network call made when it is disabled.

## 3. Opt-in automatic updates

Config (`schema.json` / SwifttyConfig), all off by default:

```jsonc
"updates": {
  "check": false,        // periodic background check
  "install": false,      // download + stage without asking (needs check)
  "channel": "stable"    // "stable" = releases, "preview" = also prereleases
}
```

Settings shows the same as two checkboxes and a channel picker. No first-run
prompt is required; if one is added, its default button is "Not Now".

Behaviour:

- `NSBackgroundActivityScheduler` (identifier `<bundle id>.update-check`,
  interval 24h, tolerance 6h, `qualityOfService = .utility`); skips when
  `ProcessInfo.isLowPowerModeEnabled`. Unattended downloads use a session
  that refuses expensive (cellular, hotspot) and Low Data Mode networks.
- Sends `If-None-Match` with the last `ETag` (per channel); a 304 costs no rate limit
  (unauthenticated limit is 60/h/IP).
- `check` only → a notification/badge "Swiftty 0.4 (412) is available"
  that opens the §2 sheet.
- `check` + `install` → download and verify silently, then notify. Nothing
  installs until the user chooses it from the menu (§6).
- A verified download survives relaunches: at launch the newest prepared
  app newer than the running one is re-verified and offered; every other
  download directory is removed.
- Skip This Version, and a release whose download failed verification,
  are never downloaded again unattended (Check for Updates… still offers
  them).
- Checks keep running while a verified download waits to be installed,
  and choosing **Install … and Relaunch…** checks first. The download is
  kept only while §4 still selects its version: a newer release replaces
  it (download or notify, as above), and one that was pulled (stable's
  `/releases/latest` no longer names it, or nothing newer than the running
  app remains) is removed. A failed check keeps it, and the menu can still
  install it offline.
- The update and install dialogs hold an `offering` state, so a background
  check that fires while one is open cannot take over the user's choice;
  checks never start while downloading or installing.

## 4. Choosing a release

`GitHubReleaseFeed` (pure, unit-tested from fixture JSON):

- Ignore `draft`; ignore `prerelease` unless channel is `preview`.
- Exactly one asset matching `^[A-Za-z0-9._-]+-(\d[\d.]*)-(\d+)-macOS\.zip$`
  and its `.sha256` sibling; otherwise skip the release.
- Build number from the asset name (the stable `vX.Y` tags don't carry
  one). Candidate = highest build **strictly greater** than the running
  `CFBundleVersion`. The automatic path never downgrades; only
  Install from File… may.
- Only `browser_download_url`s on `github.com` /
  `objects.githubusercontent.com` over HTTPS are accepted.

## 5. Download and verification

Into `~/Library/Caches/<bundle id>/Updates/<build>/` (0700, removed after
install or failure):

1. Download the `.sha256` (≤ 1 KiB) and the zip (cap from the asset
   `size` field, ≤ 512 MiB) with `URLSession` download tasks;
   resumable, cancellable.
2. SHA-256 must match. This only catches corrupted or truncated downloads:
   the checksum comes from the same place as the zip, so it proves nothing
   about who made it.
3. Before extracting, `UpdateArchive.inspect` reads the zip's central
   directory *and* its local headers (ditto streams the local headers, so
   it extracts entries missing from the central directory and uses the
   local names): they must match one for one and cover every byte, with
   no encryption or Zip64. Every entry must be a plain relative path (no
   `/` prefix, `.`, `..` or `\`) under one top-level `*.app`, apart from
   AppleDouble metadata (`__MACOSX/…`, top-level `._*` files); no
   duplicates (case-folded), devices or FIFOs, and nothing inside a
   symlink. A symlink must be relative and stay inside the app: leading
   `..` may climb no higher than the app, and no `..` may follow a name
   (that name may itself be a link). Framework links such as
   `Versions/Current -> A` pass. ditto on its own already keeps `/` and
   `..` names inside the destination and does not write through links it
   created, but does create links pointing anywhere.
4. Extract with `/usr/bin/ditto -x -k` into a fresh 0700 directory; the
   result must be exactly one `*.app` directory, no symlinked root, and a
   walk of the extracted tree finds no symlink leaving it. Any failure
   here is a rejection of the release.
5. `MuxUpdateBundle.validate` + `validateSignature(_:notarized: true)`:
   one strict check of `notarized and (<Developer ID requirement>)`
   (releases are stapled, so this works offline). Checked against the
   published `mac-v0.3-5` release; an unnotarized local build fails it.
   "Install from File…" does not require notarization.
6. Downloaded build number re-read from its Info.plist must equal the one
   chosen in §4 (stops a re-pointed asset from downgrading).

What proves the update is genuine is the code signature, not GitHub. Anyone
who can publish a release *and* sign with the Developer ID key can ship an
update. Since CI holds that key, a stronger option for later is an
Ed25519-signed `appcast.json` asset (version, build, zip SHA-256), signed
with a key kept outside CI and checked against a public key built into the
app.

## 6. Installing

- **Durable topology** (`DurableSessions.isInstalled`, the normal case):
  `AppBundleInstaller` copies the verified app beside the installed one,
  verifies that copy again (it may have waited in Caches for days), swaps
  them with `renamex_np(RENAME_SWAP)` and runs the new app's
  `swiftty --durable-sessions update` (gateway + worker build, sessions
  keep running). That command exits 3 unless the gateway was updated
  (deferred and rolled back included), and the swap is then reversed.
  Then the app relaunches; if only the relaunch fails, the user is told to
  reopen it. Work directories an interrupted install left beside the app
  are removed. This is what `Scripts/install.sh` does; it reports exit 3
  as a warning.
- **Legacy single agent:** the download is handed to
  `MuxUpdateController.stage(_:)` and installed through the existing
  barrier flow, which asks whether to wait for sessions or end them and
  leaves relaunching to the user; the dialog text and menu title say so.
  The updater waits for that flow to finish before it can check again.
  With a gateway but no durable record (`--gateway-service`), updating is
  refused, as for the Stage/Install Update… items.
- A non-writable install location (e.g. App Translocation) reports an error
  and leaves the download in place to retry.

## 7. Code layout

```
Sources/Swiftty/Update/
  GitHubReleaseFeed.swift     parse + select (§4), AppVersion; no I/O
  UpdateDownloader.swift      transport, hashing, ditto, caps (§5)
  UpdateArchive.swift         zip entry and symlink checks around ditto (§5)
  AppBundleInstaller.swift    swap, durable helper update, relaunch (§6)
  AppUpdater.swift            menu, alerts, scheduler, ETag cache (§2–3)
Sources/Swiftty/MuxUpdateSignature.swift   signer, notarization checks
```

Config: `updates` in SwifttyConfig/schema.json; Settings keys
`update-check`, `update-install`, `update-channel`.

Release side needs no change, except that stable releases should come from
`v*` tags (not prereleases) so the stable channel has something to follow.
Versions compare `CFBundleShortVersionString` first, then `CFBundleVersion`:
CI builds number by run (`github.run_number`) while local packaging uses a
timestamp, so a local build at the same short version looks newer than any
CI release of it.

## 8. Tests

- Feed: drafts, prereleases per channel, missing/duplicate assets, bad
  names, equal/older builds, foreign download hosts.
- Downloader: hash mismatch, oversize, multiple apps in zip, symlink root,
  build mismatch (local HTTP fixture server).
- Archive: byte-built zips with traversal, absolute, duplicate, hidden
  and renamed local entries, escaping links and entries through links are
  rejected unextracted; ditto-made zips with in-app framework links pass.
- Trust: existing `MuxUpdateBundleTests` signature cases; a signed
  positive case needs a Developer ID fixture (see the device-UI-test
  signing setup).
- Auto path never calls `install(endWorkspaces: true)`; disabled settings
  make zero network requests.
