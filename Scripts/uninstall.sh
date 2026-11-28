#!/bin/sh
# Removes what Scripts/install.sh installed: Swiftty.app, the durable SwiftMux
# helpers (guardian and gateway, spec.durability.md §9) and the swifttyd
# bootstrap helper. Removing the helpers ends every SwiftMux session, so it
# asks first.
#
# usage: Scripts/uninstall.sh [options]
#   --dest DIR   install directory (default /Applications)
#   --purge      also delete SwiftMux state (~/Library/Application Support/SwiftMux,
#                including the roaming configuration) and ~/.config/swmux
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
    -h | --help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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

# The app's installer ends the sessions (already confirmed above) behind the
# gateway's empty-state barrier, then unregisters the gateway and guardian.
if [ -x "$app/Contents/MacOS/swiftty" ]; then
  durable=$(run_command "$app/Contents/MacOS/swiftty" --durable-sessions status) \
    || fail "cannot read durable session status: $durable"
  case "$durable" in
    notInstalled) ;;
    *)
      result=$("$app/Contents/MacOS/swiftty" --durable-sessions uninstall --confirm) \
        || fail "SwiftMux helpers were not removed: $result; installation files preserved"
      case "$result" in
        uninstalled) echo "removed the SwiftMux helpers" ;;
        *) fail "SwiftMux helpers were not removed ($result); installation files preserved" ;;
      esac ;;
  esac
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
