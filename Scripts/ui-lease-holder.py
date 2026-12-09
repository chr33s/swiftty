#!/usr/bin/env python3
"""Holds a roaming UI test's workspace on the Mac (docs/specs/roaming.md §7.7).

    ui-lease-holder.py <fixture-workspace> <signing-identity>

Waits for the first workspace that was attached and is then detached, and
attaches the signed `swmux` to it from a private PTY, as a terminal on the
Mac would. The phone then finds that workspace held elsewhere and opens it
as an observer. Runs until terminated.
"""
import json
import os
import pty
import re
import select
import shutil
import subprocess
import sys
import time


def main() -> int:
    workspace, identity = sys.argv[1], sys.argv[2]
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    bin_dir = subprocess.run(
        ["swift", "build", "--show-bin-path"], cwd=root,
        capture_output=True, text=True, check=True,
    ).stdout.strip()
    swmux = os.path.join(workspace, "ui-holder-swmux")
    shutil.copy(os.path.join(bin_dir, "swmux"), swmux)
    subprocess.run(
        ["codesign", "--force", "--sign", identity, "--timestamp=none",
         "--identifier", "com.chr33s.swiftty.swmux", swmux],
        check=True, capture_output=True,
    )
    service = None
    deadline = time.time() + 120
    while service is None and time.time() < deadline:
        for name in os.listdir(workspace):
            path = os.path.join(workspace, name)
            if not os.path.isfile(path):
                continue
            try:
                text = open(path, errors="replace").read()
            except OSError:
                continue
            match = re.search(r"[\w.-]+\.gateway\.control", text)
            if match:
                service = match.group(0)
                break
        time.sleep(0.5)
    if service is None:
        print("ui-lease-holder: no gateway service found", file=sys.stderr)
        return 1

    def listing():
        out = subprocess.run(
            [swmux, "--gateway-service", service, "list", "--json"],
            capture_output=True, text=True, timeout=30,
        )
        return json.loads(out.stdout) if out.returncode == 0 else []

    seen_attached = set()
    target = None
    while target is None:
        for row in listing():
            if row["attached"]:
                seen_attached.add(row["id"])
            elif row["id"] in seen_attached and row["state"] == "available":
                target = row["id"]
        time.sleep(0.5)

    pid, fd = pty.fork()
    if pid == 0:
        env = dict(os.environ, TERM="xterm-256color", TERM_PROGRAM="swiftty")
        for key in ("SWMUX", "SWMUX_PANE", "AI_AGENT", "COPILOT_AGENT"):
            env.pop(key, None)
        os.execve(swmux, [swmux, "--gateway-service", service, "attach",
                          "-t", target], env)
    print(f"ui-lease-holder: holding {target}", file=sys.stderr, flush=True)
    while True:
        ready, _, _ = select.select([fd], [], [], 1)
        if ready:
            try:
                os.read(fd, 65536)
            except OSError:
                return 0


if __name__ == "__main__":
    sys.exit(main())
