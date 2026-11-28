#!/bin/sh
# Runs Tests/SimulatorRuntime in a simulator runtime against the durable
# SwiftMux topology from this checkout (guardian, gateway with roaming, worker;
# loopback QUIC, real PTY). The helpers admit only team-signed peers, so they
# are signed with --identity and registered under fixture-unique labels
# (Scripts/durable-fixture.py); the installed SwiftMux is not touched.
#   Scripts/test-roaming-simulator.sh <simulator-udid> [platform] --identity ID [--configuration debug|release]
# platform: iOS (default), tvOS or visionOS.
# Configuration applies to both the native host and simulator tests; default debug.
set -eu
repository_root=$(CDPATH= cd "$(dirname "$0")/.." && pwd)
exec python3 -I "$repository_root/Scripts/roaming-simulator.py" "$@"
