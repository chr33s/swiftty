#!/bin/sh
# Removes what Scripts/install.sh installed: Swiftty.app, the durable SwiftMux
# helpers (guardian and gateway, docs/specs/durability.md §9) and the swifttyd
# bootstrap helper. Removing the helpers ends every SwiftMux session, so it
# asks first. When the gateway is unreachable (or the app is gone), the
# helpers are unregistered directly, without the gateway's barrier.
#
# usage: Scripts/uninstall.sh [options]
#   --dest DIR   install directory (default /Applications)
#   --purge      also delete SwiftMux state (~/Library/Application Support/SwiftMux,
#                including the roaming state) and ~/.config/swmux
#   -y, --yes    do not ask before ending sessions
set -eu

dest=/Applications
purge=0
yes=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dest)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        echo "uninstall.sh: --dest requires a directory" >&2; exit 64
      fi
      case "$2" in
        --* | -h | -y) echo "uninstall.sh: --dest requires a directory" >&2; exit 64 ;;
      esac
      dest=$2; shift 2 ;;
    --purge) purge=1; shift ;;
    -y | --yes) yes=1; shift ;;
    -h | --help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "uninstall.sh: unknown option $1" >&2; exit 64 ;;
  esac
done

bundle_id=com.chr33s.swiftty
app="$dest/Swiftty.app"
helper=/usr/local/libexec/swifttyd

fail() { echo "uninstall.sh: $*" >&2; exit 1; }

command_runner="$(dirname "$0")/uninstall-command.py"
run_command() { python3 "$command_runner" "$@"; }

# Quitting the app or removing the helpers can end the invoking terminal.
if [ "${TERM:-}" = swmux-256color ] || [ "${TERM_PROGRAM:-}" = swiftty ]; then
  echo "uninstall.sh: run this outside Swiftty and SwiftMux" >&2
  exit 1
fi

if [ "$yes" -eq 0 ]; then
  printf 'This ends all running SwiftMux sessions. Continue? [y/N] '
  read -r answer
  case "$answer" in y | Y | yes) ;; *) echo "aborted"; exit 1 ;; esac
fi

command -v python3 >/dev/null 2>&1 || fail "python3 is required for bounded shutdown commands"
[ -r "$command_runner" ] || fail "missing uninstall command runner: $command_runner"

app_running() {
  if run_command pgrep -xq swiftty; then return 0; else process_status=$?; fi
  [ "$process_status" -eq 1 ] || fail "cannot inspect running Swiftty processes (status $process_status)"
  return 1
}

if app_running; then
  run_command osascript -e "tell application id \"$bundle_id\" to quit" >/dev/null \
    || fail "could not request Swiftty to quit"
  run_command --wait-app-exit >/dev/null \
    || fail "Swiftty did not quit; installation files preserved"
fi

support="$HOME/Library/Application Support/SwiftMux"
record="$support/durable-install.json"
helpers="$support/Helpers"

unbarriered_warning() { # REASON
  echo "warning: $1; unregistering the SwiftMux helpers without the gateway." >&2
  echo "  Any sessions the guardian still runs end now." >&2
}

# Without a gateway there is no barrier to take: each helper unregisters its
# own agent, then launchd drops whatever remains. Verified per label, so a
# still-loaded agent is reported, never assumed gone.
unregister_directly() {
  user_id=$(id -u)
  case "$user_id" in *[!0-9]* | '') fail "invalid user ID" ;; esac
  for agent in gateway guardian; do
    case "$agent" in
      gateway) executable="$helpers/SwiftMuxGateway.app/Contents/MacOS/swiftmux-gateway" ;;
      *) executable="$helpers/SwiftMuxGuardian.app/Contents/MacOS/swiftmux-guardian" ;;
    esac
    service="gui/$user_id/com.chr33s.swiftty.swiftmux-$agent"
    if [ -x "$executable" ]; then
      # A failed SMAppService unregister falls through to bootout below.
      unregister_status=0
      run_command "$executable" unregister >/dev/null || unregister_status=$?
      [ "$unregister_status" -lt 124 ] \
        || fail "$agent helper unregister did not complete (status $unregister_status); installation files preserved"
    fi
    bootout_status=0
    run_command launchctl bootout "$service" >/dev/null || bootout_status=$?
    [ "$bootout_status" -lt 124 ] \
      || fail "launchctl bootout $service did not complete (status $bootout_status); installation files preserved"
    probe_status=0
    run_command launchctl print "$service" >/dev/null || probe_status=$?
    case "$probe_status" in
      113) ;; # "Could not find specified service": gone, or never loaded.
      0) fail "$service remains loaded after bootout; installation files preserved" ;;
      *) fail "cannot verify that $service was removed (status $probe_status); installation files preserved" ;;
    esac
  done
  if [ -e "$record" ] || [ -L "$record" ]; then rm -f -- "$record"; fi
  echo "removed the SwiftMux helpers"
}

# The app's installer ends the sessions (already confirmed above) behind the
# gateway's empty-state barrier, then unregisters the gateway and guardian.
# --force matters only when the gateway is unreachable: then the app
# unregisters both helpers without the barrier. A reachable gateway still
# takes it, and its failures preserve everything.
if [ -x "$app/Contents/MacOS/swiftty" ]; then
  durable=$(run_command "$app/Contents/MacOS/swiftty" --durable-sessions status) \
    || fail "cannot read durable session status: $durable"
  case "$durable" in
    notInstalled) ;;
    *)
      [ "$durable" != unavailable ] || unbarriered_warning "the SwiftMux gateway is unreachable"
      removal_status=0
      result=$("$app/Contents/MacOS/swiftty" --durable-sessions uninstall --confirm --force) \
        || removal_status=$?
      if [ "$removal_status" -eq 0 ] && [ "$result" = uninstalled ]; then
        echo "removed the SwiftMux helpers"
      elif [ "$durable" = unavailable ]; then
        echo "note: swiftty did not unregister the helpers (${result:-status $removal_status}); using launchctl" >&2
        unregister_directly
      else
        fail "SwiftMux helpers were not removed (${result:-status $removal_status}); installation files preserved"
      fi ;;
  esac
elif [ -e "$record" ] || [ -d "$helpers" ]; then
  unbarriered_warning "$app is missing"
  unregister_directly
fi

if [ -d "$app" ]; then
  if [ -w "$dest" ]; then rm -rf -- "$app"; else sudo rm -rf -- "$app"; fi
  echo "removed $app"
fi
if [ -e "$helper" ] || [ -L "$helper" ]; then
  sudo rm -f -- "$helper"
  echo "removed $helper"
fi

if [ "$purge" -eq 1 ]; then
  rm -rf -- "$HOME/Library/Application Support/SwiftMux" "$HOME/.config/swmux"
  echo "removed SwiftMux state and settings"
fi
