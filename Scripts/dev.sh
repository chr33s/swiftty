#!/bin/sh
# Runs a debug Swiftty against a private durable SwiftMux topology built from
# this checkout, leaving any installed SwiftMux alone. The guardian and gateway
# admit only team-signed peers, so the helpers (Scripts/durable-fixture.py) and
# the debug app are signed with a Developer ID identity. Quitting the app
# unregisters the helpers and ends their sessions.
#
# usage: Scripts/dev.sh [--identity ID]
#   --identity ID   Developer ID Application identity (default: the first one)
set -eu
cd "$(dirname "$0")/.."

identity=""
case "${1-}" in
  --identity) [ $# -eq 2 ] || { echo "usage: $0 [--identity ID]" >&2; exit 64; }; identity=$2 ;;
  --identity=*) [ $# -eq 1 ] || { echo "usage: $0 [--identity ID]" >&2; exit 64; }; identity=${1#*=} ;;
  '') [ $# -eq 0 ] || { echo "usage: $0 [--identity ID]" >&2; exit 64; } ;;
  *) echo "usage: $0 [--identity ID]" >&2; exit 64 ;;
esac
if [ -z "$identity" ]; then
  identity=$(security find-identity -v -p codesigning \
    | awk '/"Developer ID Application/ { print $2; exit }')
fi
case "$identity" in
  '' | -) echo "dev.sh: durable SwiftMux helpers need a Developer ID identity (--identity)" >&2; exit 1 ;;
esac

swift build
bin=$(swift build --show-bin-path)
# The gateway admits only clients signed by its own team.
codesign --force --sign "$identity" --timestamp=none \
  --identifier com.chr33s.swiftty "$bin/swiftty"

workspace=$(mktemp -d /tmp/swiftty-dev.XXXXXX)
echo "dev topology: $workspace" >&2
python3 -I Scripts/durable-fixture.py --identity "$identity" --bin-dir "$bin" \
  --workspace "$workspace" >"$workspace/service" 2>"$workspace/fixture.log" &
fixture=$!
stop_fixture() {
  trap - EXIT
  trap '' INT TERM
  kill -TERM "$fixture" 2>/dev/null || true
  wait "$fixture" || echo "dev.sh: fixture cleanup failed; see $workspace/fixture.log" >&2
}
trap stop_fixture EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
until [ -s "$workspace/service" ]; do
  if ! kill -0 "$fixture" 2>/dev/null; then
    cat "$workspace/fixture.log" >&2
    exit 1
  fi
  sleep 0.2
done
"$bin/swiftty" --gateway-service "$(cat "$workspace/service")"
