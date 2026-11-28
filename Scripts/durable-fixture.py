#!/usr/bin/env python3
"""Run a private, signed durable SwiftMux topology for a manual test harness.

Assembles a guardian, a gateway and a worker build from SwiftPM products,
signs them with a Developer ID identity (the guardian and gateway admit only
team-signed peers, so ad-hoc builds cannot run them), registers both agents
under fixture-unique labels and serves until SIGTERM or SIGINT, then
unregisters them. With --config (a config.jsonc with a roaming section, passed
to the gateway as $SWIFTTY_CONFIG) the gateway also serves roaming; without
it the gateway gets an empty private configuration, never the owner's.
Nothing touches the installed SwiftMux helpers, their labels or support
directory. Once registered it prints the gateway's control service, for
`swiftty --gateway-service NAME` (Scripts/dev.sh).

    durable-fixture.py --identity ID --bin-dir DIR --workspace DIR [--config PATH]

Needs the products swiftmux-guardian, swiftmux-gateway, swiftmux-worker,
swmux-launcher and swsh in --bin-dir; a SwifttyJS resource bundle there is
added to the worker build so it loads ~/.config/swiftty/config.js, as the
packaged worker does. Registration uses each helper's own
`register` command (SMAppService). If this process is killed before it can
unregister, run `<workspace>/durable/<Helper>.app/Contents/MacOS/<program>
unregister` for the gateway, then the guardian (labels are in
<workspace>/durable/labels.json).
"""

import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import threading
import uuid

PRODUCTS = ["swiftmux-guardian", "swiftmux-gateway", "swiftmux-worker",
            "swmux-launcher", "swsh"]
BUILD = "fixture-1"
TERMINFO = Path("/usr/share/terminfo/78/xterm-256color")


class Stop(Exception):
    pass


def run(*command):
    result = subprocess.run(command, stdin=subprocess.DEVNULL,
                            capture_output=True, text=True, timeout=120)
    if result.returncode:
        raise RuntimeError(f"{command[0]} failed ({result.returncode}): "
                           f"{result.stderr.strip()}")
    return result.stdout


def sign(identity, path, identifier=None):
    run("/usr/bin/codesign", "--force", "--options", "runtime", "--timestamp",
        "--sign", identity, *(["--identifier", identifier] if identifier else []),
        str(path))


def private_directory(path):
    path.mkdir(mode=0o700, parents=True, exist_ok=False)
    path.chmod(0o700)
    return path


def write_private(path, data):
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "wb") as stream:
        stream.write(data)


def helper(root, identity, bin_dir, name, label, program, services, arguments,
           info=None, environment=None, log=None):
    """One helper bundle laid out as Scripts/package-swiftmux.sh does."""
    app = root / f"{name}.app"
    contents = app / "Contents"
    macos = contents / "MacOS"
    agents = contents / "Library/LaunchAgents"
    macos.mkdir(parents=True)
    agents.mkdir(parents=True)
    for executable in [program, "swmux-launcher"]:
        shutil.copyfile(bin_dir / executable, macos / executable)
        (macos / executable).chmod(0o755)
        sign(identity, macos / executable, f"{label}.{executable}")
    with (contents / "Info.plist").open("wb") as stream:
        plistlib.dump({
            "CFBundleIdentifier": label, "CFBundleName": name,
            "CFBundleExecutable": program, "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "27.0", "LSUIElement": True,
            "SwiftMuxAgentLabel": label, **(info or {}),
        }, stream)
    agent = {
        "Label": label, "BundleProgram": f"Contents/MacOS/{program}",
        "ProgramArguments": [program, *arguments],
        "MachServices": {service: True for service in services},
        "RunAtLoad": True, "KeepAlive": {"SuccessfulExit": False},
        "ProcessType": "Interactive", "EnablePressuredExit": False,
        "EnableTransactions": False,
    }
    if environment:
        agent["EnvironmentVariables"] = environment
    if log:
        agent["StandardErrorPath"] = agent["StandardOutPath"] = str(log)
    with (agents / f"{label}.plist").open("wb") as stream:
        plistlib.dump(agent, stream)
    sign(identity, app, f"{label}.{program}")
    run("/usr/bin/codesign", "--verify", "--strict", str(app))
    return macos / program


def worker_build(root, identity, bin_dir, prefix):
    """Versions/<build>/Worker.app plus the registry's selection record."""
    staged = root / "Worker.app"
    macos = staged / "Contents/MacOS"
    resources = staged / "Contents/Resources"
    macos.mkdir(parents=True)
    (resources / "terminfo/78").mkdir(parents=True)
    # Bytes only, not the protected system file's flags.
    shutil.copyfile(TERMINFO, resources / "terminfo/78/xterm-256color")
    for executable in ["swiftmux-worker", "swmux-launcher", "swsh"]:
        shutil.copyfile(bin_dir / executable, macos / executable)
        (macos / executable).chmod(0o755)
        sign(identity, macos / executable, f"{prefix}.worker.{executable}")
    javascript = bin_dir / "swiftty_SwifttyJS.bundle"
    if javascript.is_dir():
        shutil.copytree(javascript, resources / javascript.name)
    (resources / "build.json").write_text(json.dumps({
        "schema": 1, "build": BUILD, "guardianProtocol": 1, "workerProtocol": 2}))
    with (staged / "Contents/Info.plist").open("wb") as stream:
        plistlib.dump({
            "CFBundleIdentifier": f"{prefix}.worker", "CFBundleName": "SwiftMux Worker",
            "CFBundleExecutable": "swiftmux-worker", "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1", "LSMinimumSystemVersion": "27.0",
        }, stream)
    sign(identity, staged)
    run("/usr/bin/codesign", "--verify", "--strict", "--deep", str(staged))
    versions = private_directory(root / "Versions")
    build = private_directory(versions / BUILD)
    shutil.copytree(staged, build / "Worker.app")
    write_private(versions / ".selection.json",
                  json.dumps({"schema": 1, "selected": BUILD}).encode())
    return versions


def assemble(workspace, identity, bin_dir, config):
    root = private_directory(workspace / "durable")
    prefix = "com.chr33s.swiftty.swiftmux-fixture." + uuid.uuid4().hex
    guardian_label, gateway_label = prefix + ".guardian", prefix + ".gateway"
    (root / "labels.json").write_text(json.dumps(
        {"guardian": guardian_label, "gateway": gateway_label}))
    versions = worker_build(root, identity, bin_dir, prefix)
    guardian = helper(root, identity, bin_dir, "SwiftMuxGuardian", guardian_label,
                      "swiftmux-guardian", [guardian_label, guardian_label + ".control"],
                      ["--config", str(root / "guardian.json")],
                      log=root / "guardian.log")
    write_private(root / "guardian.json", json.dumps({
        "schema": 1, "workerMachService": guardian_label,
        "gatewayMachService": guardian_label + ".control",
        "gatewayIdentifier": gateway_label + ".swiftmux-gateway",
        "buildRoot": str(versions),
        "launcherPath": str(guardian.parent / "swmux-launcher"),
    }).encode())
    # A private support directory keeps saved layouts out of the owner's store.
    support = private_directory(root / "support")
    # The gateway never reads the owner's config.jsonc: without --config it
    # gets an empty one, so it serves no roaming.
    if config is None:
        config = root / "config.jsonc"
        write_private(config, b"{}\n")
    gateway = helper(root, identity, bin_dir, "SwiftMuxGateway", gateway_label,
                     "swiftmux-gateway", [gateway_label + ".control"],
                     ["--guardian-service", guardian_label + ".control",
                      "--guardian-identifier", guardian_label + ".swiftmux-guardian",
                      "--control-service", gateway_label + ".control"],
                     info={"SwiftMuxSupportDirectory": str(support)},
                     environment={"SWIFTTY_CONFIG": str(config)},
                     log=root / "gateway.log")
    return guardian, gateway, gateway_label + ".control"


def unregister(helpers):
    """Gateway and guardian together, so a bounded stop covers both."""
    errors = []

    def one(executable):
        try:
            run(str(executable), "unregister")
        except Exception as error:  # reported below; the other still runs
            errors.append(error)

    threads = [threading.Thread(target=one, args=(executable,)) for executable in helpers]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    if errors:
        raise RuntimeError("; ".join(map(str, errors)))


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--identity", required=True,
                        help="Developer ID Application signing identity")
    parser.add_argument("--bin-dir", required=True, type=Path)
    parser.add_argument("--workspace", required=True, type=Path)
    parser.add_argument("--config", type=Path,
                        help="config.jsonc whose roaming section the gateway serves")
    args = parser.parse_args()
    if args.identity.strip() in ("", "-"):
        parser.error("durable helpers need a Developer ID identity, not ad-hoc")
    bin_dir = args.bin_dir.resolve()
    missing = [name for name in PRODUCTS if not (bin_dir / name).is_file()]
    if missing:
        parser.error("build first: " + ", ".join(missing))

    def interrupt(signum, frame):
        raise Stop()

    signal.signal(signal.SIGTERM, interrupt)
    signal.signal(signal.SIGINT, interrupt)
    registered = []
    status = 0
    try:
        # Canonical paths: the guardian refuses configuration through symlinks.
        guardian, gateway, control = assemble(
            args.workspace.resolve(), args.identity, bin_dir,
            args.config.resolve() if args.config else None)
        for executable in [guardian, gateway]:
            registered.insert(0, executable)
            run(str(executable), "register")
        print(control, flush=True)
        print("durable fixture registered", file=sys.stderr, flush=True)
        while True:
            signal.pause()
    except Stop:
        pass
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        print(f"durable fixture failed: {error}", file=sys.stderr)
        status = 1
    finally:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        if registered:
            try:
                unregister(registered)
            except RuntimeError as error:
                print(f"durable fixture unregister failed: {error}", file=sys.stderr)
                status = 1
    return status


if __name__ == "__main__":
    sys.exit(main())
