#!/bin/sh
# Assembles Swiftty.app with the durable SwiftMux helpers (guardian, gateway
# and a worker build), the PTY launcher and the swmux client, then signs it.
# `swiftty --durable-sessions install` (Scripts/install.sh) copies the helpers
# out of the app and registers them.
#
# usage: Scripts/package-swiftmux.sh [signing-identity] [output-dir]
#   signing-identity  Developer ID identity, or "-" for ad-hoc (default).
#                     Ad-hoc builds only get the same-user peer check.
#   NOTARY_PROFILE or NOTARY_KEY_ID/NOTARY_ISSUER_ID/NOTARY_KEY
#                     notarization credentials (Scripts/notarize.sh); when
#                     set with a Developer ID identity, the app is
#                     notarized, stapled and assessed.
#   SWIFTTY_LINK_DOMAINS  comma-separated Universal Link domains; see below.
#   SWIFTTY_LINK_MODE     "developer" signs applinks:<domain>?mode=developer.
#   SWIFTTY_PROVISIONING_PROFILE  Developer ID provisioning profile for
#                     com.chr33s.swiftty, embedded as
#                     Contents/embedded.provisionprofile. macOS honours the
#                     restricted entitlements below only with one: with it
#                     the app also gets the Keychain access group shared
#                     with the iOS app (data-protection Keychain, Secure
#                     Enclave handles); without it, keys and saved
#                     passwords stay in the login Keychain and nothing
#                     syncs (spec.ssh-identity.md §10).
#   SWIFTTY_TEAM_ID   team prefix of that access group (default: the
#                     profile's TeamIdentifier).
#   SWIFTTY_CLOUDKIT_CONTAINER  iCloud container for host/identity metadata
#                     sync (e.g. iCloud.dev.chr33s.swiftty, the iOS app's);
#                     only with a profile that has iCloud (CloudKit) for it.
#                     Unset: no iCloud entitlements, no sync.
#   SWIFTTY_VERSION   CFBundleShortVersionString (default 0.2).
#   SWIFTTY_BUILD     CFBundleVersion (default: the UTC time of packaging,
#                     YYYYMMDDhhmmss). Every package needs its own build: the
#                     worker build (`<version>-<build>`) installs only when new,
#                     and gateway updates tell candidate and previous apart by it.
set -eu
# Domain records are deliberately word-split below. Their developer-mode
# suffix is literal text, even when the caller has matching filenames.
set -f

identity=${1:--}
out=${2:-.build/package}
bundle_id=com.chr33s.swiftty
version=${SWIFTTY_VERSION:-0.2}
build=${SWIFTTY_BUILD:-$(date -u +%Y%m%d%H%M%S)}
# Up to three dot-separated integers each, as the bundle keys require.
for number in "$version" "$build"; do
  # Digits and single dots only (no newline can pass), at most two dots.
  case $number in
    '' | *[!0-9.]* | .* | *. | *..* | *.*.*.*)
      echo "package-swiftmux: invalid version or build number: $number" >&2
      exit 64
      ;;
  esac
done

# Attention deep links (spec.inbox.md §4.4): the `swiftty` scheme is
# always registered. SWIFTTY_LINK_DOMAINS (comma-separated hostnames,
# validated by Scripts/link-domains.sh before anything is built) lists
# the domains whose https://<domain>/a/<locator> Universal Links the app
# accepts. When set, the app is signed with
# com.apple.developer.associated-domains (applinks:<domain> each) and
# lists the domains in SwifttyAssociatedDomains; when unset, there is no
# entitlement and the list is empty. Each domain must serve the file from
# Scripts/make-aasa.sh at /.well-known/apple-app-site-association.
domains=$("$(dirname "$0")/link-domains.sh")
applinks=$("$(dirname "$0")/link-domains.sh" --entitlements)

# Keychain and iCloud (spec.ssh-identity.md §10, as Scripts/configure-links.sh
# does for the iOS app): restricted entitlements, so only with a profile.
profile=${SWIFTTY_PROVISIONING_PROFILE:-}
container=${SWIFTTY_CLOUDKIT_CONTAINER:-}
team=""
if [ -n "$profile" ]; then
  [ -f "$profile" ] || {
    echo "package-swiftmux: no provisioning profile at $profile" >&2
    exit 66
  }
  team=${SWIFTTY_TEAM_ID:-$(security cms -D -i "$profile" 2>/dev/null |
    plutil -extract TeamIdentifier.0 raw -o - - 2>/dev/null || true)}
  case $team in
    '' | *[!A-Z0-9]*)
      echo "package-swiftmux: set SWIFTTY_TEAM_ID (no team in the profile)" >&2
      exit 64
      ;;
  esac
fi
if [ -n "$container" ]; then
  [ -n "$profile" ] || {
    echo "package-swiftmux: SWIFTTY_CLOUDKIT_CONTAINER needs" \
      "SWIFTTY_PROVISIONING_PROFILE (a profile with iCloud for it)" >&2
    exit 64
  }
  case $container in
    iCloud.dev.chr33s.shell)
      echo "package-swiftmux: refusing Shell's CloudKit container" >&2
      exit 64 ;;
    iCloud.*[!A-Za-z0-9.-]* | iCloud.)
      echo "package-swiftmux: invalid SWIFTTY_CLOUDKIT_CONTAINER" >&2
      exit 64 ;;
    iCloud.*) ;;
    *)
      echo "package-swiftmux: SWIFTTY_CLOUDKIT_CONTAINER must start with iCloud." >&2
      exit 64 ;;
  esac
fi
access_group=${team:+$team.dev.chr33s.swiftty}

swift build -c release
bin=$(swift build -c release --show-bin-path)

app="$out/Swiftty.app"
rm -rf -- "${app:?}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

for exe in swiftty swmux-launcher swmux swsh; do
  cp "$bin/$exe" "$app/Contents/MacOS/$exe"
done
for bundle in SwifttyCore Swiftty SwifttyJS MuxNavigation RoamingApp \
  SSHIdentity; do
  cp -R "$bin/swiftty_$bundle.bundle" "$app/Contents/Resources/"
done

# The app icon, from the asset catalog's macOS images.
icons=Resources/Assets.xcassets/AppIcon.appiconset
iconset=$(mktemp -d)/AppIcon.iconset
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
  cp "$icons/mac-${size}x${size}-1x.png" "$iconset/icon_${size}x${size}.png"
  cp "$icons/mac-${size}x${size}-2x.png" "$iconset/icon_${size}x${size}@2x.png"
done
iconutil -c icns -o "$app/Contents/Resources/AppIcon.icns" "$iconset"
rm -rf -- "${iconset%/*}"

link_domains=""
for domain in $domains; do
  link_domains="$link_domains<string>$domain</string>"
done

cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleName</key><string>Swiftty</string>
  <key>CFBundleExecutable</key><string>swiftty</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>$bundle_id.attention</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>CFBundleURLSchemes</key><array><string>swiftty</string></array>
    </dict>
  </array>
  <key>SwifttyAssociatedDomains</key><array>$link_domains</array>
  <key>NSLocalNetworkUsageDescription</key>
  <string>Swiftty makes this Mac discoverable to your iPhone and iPad while Connect a Device is open, and finds and connects to your other Macs on your local network.</string>
  <key>NSBonjourServices</key><array><string>_swiftty._tcp</string></array>
</dict>
</plist>
EOF
# Read at run time by the Remote Hosts window (Apps/Store): absent keys mean
# the login Keychain and no iCloud sync.
if [ -n "$access_group" ]; then
  plutil -replace SwifttyKeychainAccessGroup -string "$access_group" \
    "$app/Contents/Info.plist"
fi
if [ -n "$container" ]; then
  plutil -replace SwifttyCloudKitContainer -string "$container" \
    "$app/Contents/Info.plist"
fi

# Notarization needs a secure timestamp; ad-hoc signatures cannot have one.
if [ "$identity" = "-" ]; then timestamp=--timestamp=none; else timestamp=--timestamp; fi

# Sign nested code first, then the app (no --deep).
for exe in swmux-launcher swmux swsh; do
  codesign --force --options runtime "$timestamp" --sign "$identity" \
    --identifier "$bundle_id.$exe" "$app/Contents/MacOS/$exe"
done
# Durable sessions (spec.durability.md §9), the only SwiftMux topology: the
# guardian and gateway helpers (the gateway also serves roaming clients) and a
# worker build, each separately signed. The app copies them into the owner's
# support directory and each registers its own agent
# (`swiftty --durable-sessions install`); nothing here registers.
{
  helpers="$app/Contents/Library/Helpers"
  guardian_label=com.chr33s.swiftty.swiftmux-guardian
  gateway_label=com.chr33s.swiftty.swiftmux-gateway
  helper_bundle() { # NAME LABEL EXECUTABLE MACHSERVICES ARGUMENTS...
    name=$1 helper_label=$2 program=$3 services=$4
    shift 4
    dir="$helpers/$name.app/Contents"
    mkdir -p "$dir/MacOS" "$dir/Library/LaunchAgents" "$dir/Resources"
    cp "$bin/$program" "$dir/MacOS/$program"
    cp "$bin/swmux-launcher" "$dir/MacOS/swmux-launcher"
    cat > "$dir/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$helper_label</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleExecutable</key><string>$program</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>LSUIElement</key><true/>
  <key>SwiftMuxAgentLabel</key><string>$helper_label</string>
</dict>
</plist>
PLIST
    arguments="<string>$program</string>"
    for argument in "$@"; do arguments="$arguments<string>$argument</string>"; done
    cat > "$dir/Library/LaunchAgents/$helper_label.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$helper_label</string>
  <key>BundleProgram</key><string>Contents/MacOS/$program</string>
  <key>ProgramArguments</key><array>$arguments</array>
  <key>AssociatedBundleIdentifiers</key><array><string>$bundle_id</string></array>
  <key>MachServices</key><dict>$services</dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
  <key>EnablePressuredExit</key><false/>
  <key>EnableTransactions</key><false/>
</dict>
</plist>
PLIST
    for exe in "$program" swmux-launcher; do
      codesign --force --options runtime "$timestamp" --sign "$identity" \
        --identifier "$helper_label.$exe" "$dir/MacOS/$exe"
    done
    # Signing the bundle re-signs its main executable: keep the identifier
    # the guardian and gateway require of each other (`<label>.<program>`).
    codesign --force --options runtime "$timestamp" --sign "$identity" \
      --identifier "$helper_label.$program" "$helpers/$name.app"
  }
  helper_bundle SwiftMuxGuardian "$guardian_label" swiftmux-guardian \
    "<key>$guardian_label</key><true/><key>$guardian_label.control</key><true/>" \
    --support-config
  helper_bundle SwiftMuxGateway "$gateway_label" swiftmux-gateway \
    "<key>$gateway_label.control</key><true/>" \
    --guardian-service "$guardian_label.control" \
    --guardian-identifier "$guardian_label.swiftmux-guardian" \
    --control-service "$gateway_label.control"
  cat > "$helpers/SwiftMuxGateway.app/Contents/Resources/gateway-build.json" <<JSON
{"schema": 1, "build": "$build", "guardianProtocol": 1, "workerProtocols": [2], "nativeControlProtocol": 1}
JSON
  codesign --force --options runtime "$timestamp" --sign "$identity" \
    --identifier "$gateway_label.swiftmux-gateway" "$helpers/SwiftMuxGateway.app"
  worker="$helpers/Worker.app/Contents"
  mkdir -p "$worker/MacOS" "$worker/Resources"
  for exe in swiftmux-worker swmux-launcher swsh; do
    cp "$bin/$exe" "$worker/MacOS/$exe"
    codesign --force --options runtime "$timestamp" --sign "$identity" \
      --identifier "$bundle_id.worker.$exe" "$worker/MacOS/$exe"
  done
  # config.js automation (spec.javascript.md §1) runs in the worker; without
  # these resources it would not load.
  cp -R "$bin/swiftty_SwifttyJS.bundle" "$worker/Resources/"
  # The inner TERM's entry, as a pinned per-build resource (bytes only).
  mkdir -p "$worker/Resources/terminfo/78"
  cat /usr/share/terminfo/78/xterm-256color \
    > "$worker/Resources/terminfo/78/xterm-256color"
  printf '{"schema": 1, "build": "%s", "guardianProtocol": 1, "workerProtocol": 2}\n' \
    "$version-$build" > "$worker/Resources/build.json"
  cat > "$worker/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$bundle_id.worker</string>
  <key>CFBundleName</key><string>SwiftMux Worker</string>
  <key>CFBundleExecutable</key><string>swiftmux-worker</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
</dict>
</plist>
PLIST
  codesign --force --options runtime "$timestamp" --sign "$identity" \
    "$helpers/Worker.app"
}

# Entitlements only when configured: associated domains (SWIFTTY_LINK_DOMAINS)
# and, with a profile, the app identifier, the shared Keychain access group
# and optional CloudKit. The app is unsandboxed and needs nothing else.
entitlements=""
if [ -n "$applinks" ] || [ -n "$profile" ]; then
  entitlements="$out/Swiftty.entitlements"
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    echo '<plist version="1.0">'
    echo '<dict>'
    if [ -n "$applinks" ]; then
      echo '  <key>com.apple.developer.associated-domains</key>'
      echo '  <array>'
      for entry in $applinks; do echo "    <string>$entry</string>"; done
      echo '  </array>'
    fi
    if [ -n "$profile" ]; then
      echo '  <key>com.apple.application-identifier</key>'
      echo "  <string>$team.$bundle_id</string>"
      echo '  <key>com.apple.developer.team-identifier</key>'
      echo "  <string>$team</string>"
      echo '  <key>keychain-access-groups</key>'
      echo "  <array><string>$access_group</string></array>"
    fi
    if [ -n "$container" ]; then
      echo '  <key>com.apple.developer.icloud-container-identifiers</key>'
      echo "  <array><string>$container</string></array>"
      echo '  <key>com.apple.developer.icloud-services</key>'
      echo '  <array><string>CloudKit</string></array>'
      # Developer ID apps name the CloudKit environment explicitly.
      echo '  <key>com.apple.developer.icloud-container-environment</key>'
      echo '  <string>Production</string>'
    fi
    echo '</dict>'
    echo '</plist>'
  } >"$entitlements"
  plutil -lint "$entitlements" >/dev/null
  if [ -n "$profile" ]; then
    cp "$profile" "$app/Contents/embedded.provisionprofile"
  else
    echo "warning: associated domains need SWIFTTY_PROVISIONING_PROFILE (a profile" \
      "with the Associated Domains capability); without one macOS will not" \
      "honour, and may refuse to launch, the signed entitlement" >&2
  fi
fi
codesign --force --options runtime "$timestamp" --sign "$identity" \
  ${entitlements:+--entitlements "$entitlements"} "$app"
codesign --verify --strict --verbose=1 "$app"

if [ -n "${NOTARY_PROFILE:-}${NOTARY_KEY_ID:-}" ] && [ "$identity" != "-" ]; then
  "$(dirname "$0")/notarize.sh" "$app"
fi
echo "$app"
