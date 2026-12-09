#!/usr/bin/env python3
"""Concurrent `swmux open` race (docs/specs/swiftmux.md §14.2, §14.8).

    guest-open-race.py <signed-swmux> <gateway-service> <project-dir> <N>

Creates N workspaces of one origin, detaches them, then starts N+1 opens at
once: each free workspace must be resumed exactly once and one created.
Use a private signed gateway (Scripts/durable-fixture.py).
"""
import os, pty, sys, time, json, subprocess, signal, select, re
swmux, service, project, n = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])

def spawn():
    pid, fd = pty.fork()
    if pid == 0:
        env = dict(os.environ, TERM="xterm-256color", TERM_PROGRAM="vscode", PS1="$ ")
        os.chdir(project)
        os.execve(swmux, [swmux, "--gateway-service", service, "open", "--", "/bin/sh", "-i"], env)
    return pid, fd

def drain(fds, seconds):
    end = time.time() + seconds
    while time.time() < end:
        r, _, _ = select.select(fds, [], [], 0.1)
        for fd in r:
            try: os.read(fd, 65536)
            except OSError: pass

def listing():
    out = subprocess.run([swmux, "--gateway-service", service, "list", "--json"], capture_output=True, text=True)
    return [r for r in json.loads(out.stdout) if r.get("origin")]

def hangup(clients):
    for pid, fd in clients:
        os.kill(pid, signal.SIGHUP)
    end = time.time() + 10
    for pid, fd in clients:
        while time.time() < end:
            drain([fd], 0.1)
            if os.waitpid(pid, os.WNOHANG)[0]: break
        os.close(fd)

first = [spawn() for _ in range(n)]
drain([fd for _, fd in first], 10)
created = {r["id"] for r in listing()}
print("created", len(created))
hangup(first)
time.sleep(1)
print("detached", sum(not r["attached"] for r in listing()))
# All at once.
second = [spawn() for _ in range(n + 1)]
drain([fd for _, fd in second], 12)
rows = listing()
attached = [r for r in rows if r["attached"]]
reused = {r["id"] for r in attached} & created
print(f"after {n + 1} concurrent opens: {len(rows)} workspaces, {len(attached)} attached, "
      f"{len(reused)} of {n} resumed, {len(rows) - n} created")
ok = len(rows) == n + 1 and len(attached) == n + 1 and reused == created
print("RACE", "PASS" if ok else "FAIL")
hangup(second)
for r in listing():
    subprocess.run([swmux, "--gateway-service", service, "end", "-t", r["id"]], capture_output=True)
sys.exit(0 if ok else 1)
