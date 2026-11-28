"""Installer, native publication and durable-session setup against owned
apps and fake tools."""

import json
import os
from pathlib import Path
import plistlib
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

import cached_executable


ROOT = Path(__file__).resolve().parents[2]
IDENTITY = "Developer ID Application: Fixture (TEAMID1234)"
TOOL = r'''#!/PYTHON
import json, os, plistlib, shutil, signal, subprocess, sys, time
from pathlib import Path
root = Path(os.environ['INSTALL_FIXTURE_ROOT'])
name = Path(sys.argv[0]).name
args = sys.argv[1:]
with (root/'calls.jsonl').open('a') as stream:
    stream.write(json.dumps([name, args])+'\n')
if name == 'package-swiftmux.sh': pass
elif name == 'swift': print(root/'repo/products')
elif name == 'launchctl':
    if args[0] == 'getenv':
        # launchd's own environment, not this process's.
        value = os.environ.get('INSTALL_FIXTURE_LAUNCHD_' + args[1])
        if value is not None: print(value)
    elif args[0] != 'kickstart': sys.exit(113)
elif name == 'pgrep': sys.exit(0)
elif name == 'codesign':
    if '-dv' in args:
        team = os.environ.get('INSTALL_FIXTURE_TEAM','not set')
        if '.Swiftty-install-' in args[-1]:
            if os.environ.get('INSTALL_FIXTURE_FAILURE') == 'metadata': sys.exit(44)
            team = os.environ.get('INSTALL_FIXTURE_STAGED_TEAM',team)
        print('TeamIdentifier='+team, file=sys.stderr)
    elif '--verify' in args:
        failure = os.environ.get('INSTALL_FIXTURE_FAILURE')
        if failure == 'verify': sys.exit(43)
        if failure == 'publish': (root/'applications with spaces').chmod(0o500)
        if failure == 'race':
            competitor = root/'applications with spaces/Swiftty.app'
            competitor.mkdir()
            (competitor/'competing').write_text('competing installation')
elif name == 'ditto':
    source, destination = map(Path, args)
    if os.environ.get('INSTALL_FIXTURE_FAILURE') == 'copy':
        destination.mkdir(parents=True, exist_ok=True)
        (destination/'partial').write_text('incomplete replacement')
        sys.exit(42)
    if os.environ.get('INSTALL_FIXTURE_FAILURE') == 'interrupt':
        destination.mkdir(parents=True, exist_ok=True)
        (destination/'partial').write_text('incomplete replacement')
        marker = root/'copy-worker.json.tmp'
        marker.write_text(json.dumps({'helper':os.getppid(),'worker':os.getpid()}))
        marker.replace(root/'copy-worker.json')
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        while True: time.sleep(0.1)
    shutil.copytree(source, destination, dirs_exist_ok=True)
elif name == 'sudo':
    if args[0] == 'install':
        shutil.copyfile(args[-2], args[-1])
        Path(args[-1]).chmod(0o755)
    else: sys.exit(subprocess.run(args).returncode)
elif name == 'socketfilterfw':
    if args[0] == os.environ.get('INSTALL_FIXTURE_FIREWALL_FAILURE'): sys.exit(45)
    if args[0] == '--getglobalstate':
        state = os.environ.get('INSTALL_FIXTURE_FIREWALL_ENABLED', '1')
        print('Firewall is '+('enabled' if state == '1' else 'disabled')+'. (State = '+state+')')
    elif args[0] == '--getblockall':
        print('Firewall has block all state set to '+os.environ.get('INSTALL_FIXTURE_BLOCKALL', 'disabled')+'.')
    elif args[0] == '--getappblocked':
        print('Incoming connection to '+args[1]+' is '+os.environ.get('INSTALL_FIXTURE_APP_STATE', 'permitted')+'.')
    elif args[0] not in ['--add', '--unblockapp']: raise RuntimeError(args)
elif name == 'nc': sys.exit(1)
elif name == 'swifttyd': print('ready')
elif name == 'open': pass
else: raise RuntimeError(name)
'''
APP = r'''#!/PYTHON
import json, os, sys
from pathlib import Path
root = Path(os.environ['INSTALL_FIXTURE_ROOT'])
with (root/'calls.jsonl').open('a') as stream:
    stream.write(json.dumps(['swiftty', sys.argv[1:]])+'\n')
if sys.argv[1:2] == ['--running-app']:
    print(os.environ.get('INSTALL_FIXTURE_INSTANCE_STATE', 'running'))
    sys.exit(int(os.environ.get('INSTALL_FIXTURE_APP_QUERY_STATUS', '0')))
if sys.argv[1:2] == ['--configure-roaming']:
    print('roaming: configured')
    sys.exit(int(os.environ.get('INSTALL_FIXTURE_ROAMING_CODE', '0')))
if sys.argv[1:3] == ['--durable-sessions', 'status']:
    print(os.environ.get('INSTALL_FIXTURE_DURABLE_STATUS', 'notInstalled'))
    sys.exit(int(os.environ.get('INSTALL_FIXTURE_DURABLE_STATUS_CODE', '0')))
if sys.argv[1:2] == ['--durable-sessions']:
    print(os.environ.get('INSTALL_FIXTURE_DURABLE_RESULT', 'installed(guardian: FIXTURE)'))
    sys.exit(int(os.environ.get('INSTALL_FIXTURE_DURABLE_CODE', '0')))
raise RuntimeError(sys.argv[1:])
'''


@unittest.skipUnless(sys.platform == "darwin", "native macOS app publication")
class InstallTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="swiftty-install-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.repo = self.root / "repo"
        scripts = self.repo / "Scripts"
        scripts.mkdir(parents=True)
        source = (ROOT / "Scripts/install.sh").read_text()
        # Keep roaming setup and every privileged operation inside the fixture.
        source = source.replace('helper=/usr/local/libexec/swifttyd',
                                'helper=' + shlex.quote(str(self.root / "libexec/swifttyd")))
        source = source.replace('roaming_dir="$HOME/Library/Application Support/SwiftMux/roaming"',
                                'roaming_dir=' + shlex.quote(str(self.root / "roaming")))
        source = source.replace('firewall=/usr/libexec/ApplicationFirewall/socketfilterfw',
                                'firewall=' + shlex.quote(str(self.root / "bin/socketfilterfw")))
        (scripts / "install.sh").write_text(source)
        helper = ROOT / "Scripts/install-app.py"
        if helper.exists():
            shutil.copyfile(helper, scripts / helper.name)
        self.tools = self.root / "bin"
        self.tools.mkdir()
        # Links to one cached tool: the exec gate scans it once per machine.
        for path in [scripts / "package-swiftmux.sh", *(self.tools / name for name in
                     ["swift", "codesign", "launchctl", "pgrep", "ditto", "open", "sudo",
                      "socketfilterfw", "nc"])]:
            cached_executable.link(TOOL.replace("/PYTHON", sys.executable), path)
        self.built = self.repo / ".build/package/Swiftty.app"
        self.create_app(self.built, "new")
        products = self.repo / "products"
        products.mkdir()
        (products / "swifttyd").write_text(TOOL.replace("/PYTHON", sys.executable))
        self.destination = self.root / "applications with spaces"
        self.destination.mkdir()
        self.app = self.destination / "Swiftty.app"
        self.create_app(self.app, "old")
        self.environment = dict(os.environ)
        # The gateway helper (the firewall's target) lives under HOME.
        self.home = self.root / "home"
        self.home.mkdir()
        self.environment.update(INSTALL_FIXTURE_ROOT=str(self.root), HOME=str(self.home),
                                PATH=str(self.tools) + os.pathsep + self.environment["PATH"])
        for name in ["NOTARY_PROFILE", "NOTARY_KEY_ID", "SWIFTTY_CONFIG", "XDG_CONFIG_HOME"]:
            self.environment.pop(name, None)

    def create_app(self, path, marker):
        executables = path / "Contents/MacOS"
        executables.mkdir(parents=True)
        # Regular files: the installer rightly rejects bundles whose
        # executables are symbolic links, so these cannot be cached links.
        for name in ["swiftty", "swmux-launcher", "swmux", "swsh"]:
            file = executables / name
            file.write_text(APP.replace("/PYTHON", sys.executable))
            file.chmod(0o700)
        with (path / "Contents/Info.plist").open("wb") as stream:
            plistlib.dump({"CFBundleIdentifier": "com.chr33s.swiftty",
                          "CFBundleExecutable": "swiftty"}, stream)
        (path / marker).write_text(marker)

    def install(self, *arguments, **environment):
        return subprocess.run(
            # These tests cover the Mac install; --no-devices keeps a
            # resolved team from reaching for USB-connected iPhones/iPads.
            # The fake codesign accepts any identity name.
            ["/bin/sh", str(self.repo / "Scripts/install.sh"), "--identity", IDENTITY,
             "--dest", str(self.destination), "--no-devices", *arguments],
            env={**self.environment, **environment}, capture_output=True, text=True, timeout=15,
        )

    def calls(self):
        path = self.root / "calls.jsonl"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def durable(self):
        """The `swiftty --durable-sessions` actions, in order."""
        return [args[1:] for name, args in self.calls()
                if name == "swiftty" and args[:1] == ["--durable-sessions"]]

    def assert_prior_app(self):
        self.assertEqual((self.app / "old").read_text(), "old")
        self.assertFalse((self.app / "new").exists())
        self.assertFalse((self.app / "partial").exists())
        self.assertFalse(any(name == "open" or name == "swiftty" and args[:1] != ["--running-app"]
                             for name, args in self.calls()))

    def test_unrelated_same_named_process_does_not_suppress_opening_selected_app(self):
        # pgrep deliberately reports a process named swiftty. Only the exact
        # destination's application state determines whether to open this copy.
        result = self.install(INSTALL_FIXTURE_INSTANCE_STATE="stopped")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(["open", ["-n", str(self.app)]], self.calls())
        self.assertNotIn("running the previous build", result.stdout)

    def test_running_destination_is_left_running_and_query_precedes_publication(self):
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        query = calls.index(["swiftty", ["--running-app", str(self.app)]])
        copy = next(i for i, (name, _) in enumerate(calls) if name == "ditto")
        self.assertLess(query, copy)
        self.assertFalse(any(name == "open" for name, _ in calls))
        self.assertIn("running the previous build", result.stdout)

    def test_failed_or_invalid_instance_query_preserves_previous_app(self):
        for state, status in [("stopped", "1"), ("unexpected", "0")]:
            with self.subTest(state=state, status=status):
                result = self.install(INSTALL_FIXTURE_INSTANCE_STATE=state,
                                      INSTALL_FIXTURE_APP_QUERY_STATUS=status)
                self.assertNotEqual(result.returncode, 0, result.stderr)
                self.assert_prior_app()

    def test_copy_failure_preserves_previous_app_and_skips_registration(self):
        result = self.install(INSTALL_FIXTURE_FAILURE="copy")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assert_prior_app()
        self.assertEqual(list(self.destination.iterdir()), [self.app])

    def test_staged_signature_failure_preserves_previous_app(self):
        for failure in ["verify", "metadata"]:
            with self.subTest(failure=failure):
                result = self.install(INSTALL_FIXTURE_FAILURE=failure)
                self.assertNotEqual(result.returncode, 0, result.stderr)
                self.assert_prior_app()
                self.assertEqual(list(self.destination.iterdir()), [self.app])

    def test_successful_native_swap_preserves_open_old_file_and_installs_after_validation(self):
        with (self.app / "old").open("rb") as old:
            result = self.install()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(old.read(), b"old")
        self.assertEqual((self.app / "new").read_text(), "new")
        self.assertFalse((self.app / "old").exists())
        self.assertEqual(list(self.destination.iterdir()), [self.app])
        calls = self.calls()
        verify = next(i for i, (name, args) in enumerate(calls) if name == "codesign" and "--verify" in args)
        # The installed app, not the staged build, sets up durable sessions.
        install = calls.index(["swiftty", ["--durable-sessions", "install"]])
        self.assertLess(verify, install)
        self.assertEqual(self.durable(), [["status"], ["install"]])
        self.assertIn("durable sessions: installed(guardian: FIXTURE)", result.stdout)
        self.assertFalse(any(name == "launchctl" for name, _ in calls))

    def test_durable_status_selects_the_installer_action(self):
        # docs/specs/durability.md §9: install once, later update in place and
        # finish interrupted steps; maintenance ends sessions only on request.
        cases = [("notInstalled", (), [["status"], ["install"]]),
                 ("interrupted(installing)", (), [["status"], ["install"]]),
                 ("running(guardian: X)", (), [["status"], ["update"]]),
                 ("sessionsEnded(previous: nil, guardian: X)", (), [["status"], ["update"]]),
                 ("interrupted(maintaining)", (), [["status"], ["maintain"]]),
                 ("interrupted(maintaining)", ("--end-sessions",),
                  [["status"], ["maintain", "--confirm"]])]
        for status, arguments, expected in cases:
            with self.subTest(status=status, arguments=arguments):
                (self.root / "calls.jsonl").unlink(missing_ok=True)
                result = self.install(*arguments, INSTALL_FIXTURE_DURABLE_STATUS=status)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.durable(), expected)
                # Nothing is unregistered or stopped around an install.
                self.assertFalse(any(name == "launchctl" for name, _ in self.calls()))

    def test_unavailable_gateway_is_started_before_its_update(self):
        result = self.install(INSTALL_FIXTURE_DURABLE_STATUS="unavailable")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        kickstart = next(i for i, (name, args) in enumerate(calls)
                         if name == "launchctl" and args[0] == "kickstart")
        self.assertEqual(calls[kickstart][1][1:],
                         [f"gui/{os.getuid()}/com.chr33s.swiftty.swiftmux-gateway"])
        self.assertLess(kickstart, calls.index(["swiftty", ["--durable-sessions", "update"]]))

    def test_declined_maintenance_fails_and_asks_for_end_sessions(self):
        result = self.install(INSTALL_FIXTURE_DURABLE_STATUS="interrupted(maintaining)",
                              INSTALL_FIXTURE_DURABLE_RESULT="declined(workspaces: 2)")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("SwiftMux is running sessions (declined(workspaces: 2))", result.stderr)
        self.assertIn("Re-run with --end-sessions", result.stderr)
        self.assertFalse(any(name == "open" for name, _ in self.calls()))

    def test_deferred_update_keeps_previous_helpers_and_finishes(self):
        result = self.install(INSTALL_FIXTURE_DURABLE_STATUS="running(guardian: X)",
                              INSTALL_FIXTURE_DURABLE_CODE="3",
                              INSTALL_FIXTURE_DURABLE_RESULT="deferred")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("SwiftMux helpers were not updated (deferred)", result.stderr)

    def test_durable_failures_and_unknown_status_stop_the_installation(self):
        for settings, message in [
            ({"INSTALL_FIXTURE_DURABLE_CODE": "1", "INSTALL_FIXTURE_DURABLE_RESULT": "boom"},
             "durable sessions (install): boom"),
            ({"INSTALL_FIXTURE_DURABLE_STATUS_CODE": "1"}, "cannot read durable session status"),
            ({"INSTALL_FIXTURE_DURABLE_STATUS": "confused"},
             "unexpected durable session status: confused"),
        ]:
            with self.subTest(settings=settings):
                (self.root / "calls.jsonl").unlink(missing_ok=True)
                result = self.install(INSTALL_FIXTURE_INSTANCE_STATE="stopped", **settings)
                self.assertNotEqual(result.returncode, 0, result.stderr)
                self.assertIn(message, result.stderr)
                self.assertFalse(any(name == "open" for name, _ in self.calls()))

    def test_ad_hoc_or_missing_identity_is_refused_before_building(self):
        security = self.tools / "security"
        security.write_text("#!/bin/sh\nexit 0\n")
        security.chmod(0o700)
        for arguments in [["--identity", "-"], []]:
            with self.subTest(arguments=arguments):
                result = subprocess.run(
                    ["/bin/sh", str(self.repo / "Scripts/install.sh"), "--dest",
                     str(self.destination), "--no-devices", *arguments],
                    env=self.environment, capture_output=True, text=True, timeout=15)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("need a Developer ID signing identity", result.stderr)
                self.assertEqual(self.calls(), [])
                self.assert_prior_app()

    def test_first_install_and_concurrent_target_creation(self):
        shutil.rmtree(self.app)
        result = self.install(INSTALL_FIXTURE_FAILURE="race")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("File exists", result.stderr)
        self.assertEqual((self.app / "competing").read_text(), "competing installation")
        self.assertFalse((self.app / "new").exists())
        self.assertEqual(self.durable(), [])
        shutil.rmtree(self.app)
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.app / "new").read_text(), "new")
        self.assertEqual(list(self.destination.iterdir()), [self.app])

    def test_native_publication_permission_failure_preserves_previous_app(self):
        try:
            result = self.install(INSTALL_FIXTURE_FAILURE="publish")
        finally:
            self.destination.chmod(0o700)
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("Permission denied", result.stderr)
        self.assert_prior_app()
        self.assertIn("cannot clean staging directory", result.stderr)
        for leftover in self.destination.iterdir():
            if leftover != self.app:
                self.assertEqual(list(leftover.iterdir()), [])

    def test_invalid_bundle_metadata_or_executables_preserve_previous_app(self):
        metadata = self.built / "Contents/Info.plist"
        original = metadata.read_bytes()
        for data in [b"not a plist", b'<?xml version="1.0"?><plist><dict>',
                     plistlib.dumps({"CFBundleIdentifier": "other.app", "CFBundleExecutable": "swiftty"})]:
            with self.subTest(data=data[:50]):
                metadata.write_bytes(data)
                result = self.install()
                self.assertNotEqual(result.returncode, 0, result.stderr)
                self.assertNotIn("Traceback", result.stderr)
                self.assert_prior_app()
        metadata.write_bytes(original)
        executable = self.built / "Contents/MacOS/swmux-launcher"
        executable.chmod(0o600)
        result = self.install()
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assert_prior_app()
        executable.unlink()
        result = self.install()
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assert_prior_app()

    def test_staged_team_change_is_refused_before_publication(self):
        result = self.install(INSTALL_FIXTURE_TEAM="SAME123456",
                              INSTALL_FIXTURE_STAGED_TEAM="DIFF123456")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assert_prior_app()
        self.assertEqual(list(self.destination.iterdir()), [self.app])

    def test_relative_destination_directory_alias_keeps_the_selected_location(self):
        alias = self.repo / "alias directory"
        alias.symlink_to(self.destination, target_is_directory=True)
        result = self.install("--dest", alias.name)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.app / "new").read_text(), "new")
        self.assertEqual(list(self.destination.iterdir()), [self.app])

    def test_replacing_a_destination_symlink_keeps_its_external_target(self):
        previous = self.root / "previous.app"
        self.app.rename(previous)
        self.app.symlink_to(previous, target_is_directory=True)
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.app.is_symlink())
        self.assertEqual((self.app / "new").read_text(), "new")
        self.assertEqual((previous / "old").read_text(), "old")
        self.assertEqual(list(self.destination.iterdir()), [self.app])

    def test_empty_or_option_like_destinations_fail_before_commands(self):
        for value in ["", "-", "-directory"]:
            with self.subTest(value=value):
                result = self.install("--dest", value)
                self.assertEqual(result.returncode, 64, result.stderr)
                self.assertEqual(self.calls(), [])
                self.assert_prior_app()

    def test_firewall_option_requires_roaming_before_any_commands(self):
        result = self.install("--configure-firewall")
        self.assertEqual(result.returncode, 64, result.stderr)
        self.assertIn("--configure-firewall requires --roaming", result.stderr)
        self.assertEqual(self.calls(), [])

    def test_missing_firewall_tool_fails_before_installation(self):
        (self.tools / "socketfilterfw").unlink()
        result = self.install("--roaming", "--configure-firewall")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("firewall tool unavailable", result.stderr)
        self.assertEqual(self.calls(), [])
        self.assert_prior_app()

    def test_roaming_leaves_firewall_untouched_by_default(self):
        result = self.install("--roaming", "--host", "test.local")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(any(name == "socketfilterfw" for name, _ in self.calls()))
        self.assertIn("nothing is changed", result.stdout)
        self.assertIn("--roaming --configure-firewall", result.stdout)

    def test_roaming_writes_only_the_given_options_through_the_app(self):
        # config.jsonc's roaming section is edited by the installed app's
        # typed editor; unnamed values keep what the section already has.
        result = self.install("--roaming", "--host", "192.0.2.8", "--port", "4000")
        self.assertEqual(result.returncode, 0, result.stderr)
        configure = [args for name, args in self.calls()
                     if name == "swiftty" and args[:1] == ["--configure-roaming"]]
        self.assertEqual(configure, [["--configure-roaming", "--host", "192.0.2.8",
                                      "--port", "4000"]])
        self.assertFalse((self.root / "roaming/config.json").exists())
        result = self.install("--roaming")
        self.assertEqual(result.returncode, 0, result.stderr)
        configure = [args for name, args in self.calls()
                     if name == "swiftty" and args[:1] == ["--configure-roaming"]]
        self.assertEqual(configure[-1], ["--configure-roaming"])

    def test_roaming_refuses_a_config_environment_launchd_does_not_share(self):
        # The gateway is started by launchd and reads the file its own
        # environment selects; a mismatch is refused before any work.
        cases = [
            ({"SWIFTTY_CONFIG": "/tmp/other.jsonc"}, "launchctl setenv SWIFTTY_CONFIG"),
            ({"SWIFTTY_CONFIG": "/tmp/other.jsonc",
              "INSTALL_FIXTURE_LAUNCHD_SWIFTTY_CONFIG": "/tmp/launchd.jsonc"},
             'but "/tmp/launchd.jsonc" for launchd'),
            ({"INSTALL_FIXTURE_LAUNCHD_SWIFTTY_CONFIG": "/tmp/launchd.jsonc"},
             "launchctl unsetenv SWIFTTY_CONFIG"),
            ({"XDG_CONFIG_HOME": "/tmp/xdg"}, "launchctl setenv XDG_CONFIG_HOME"),
            ({"INSTALL_FIXTURE_LAUNCHD_XDG_CONFIG_HOME": "/tmp/xdg"},
             "launchctl unsetenv XDG_CONFIG_HOME"),
        ]
        for environment, message in cases:
            with self.subTest(environment=environment):
                (self.root / "calls.jsonl").unlink(missing_ok=True)
                result = self.install("--roaming", **environment)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(message, result.stderr)
                self.assertNotIn("installed", result.stdout)
                self.assertEqual([name for name, _ in self.calls()],
                                 ["launchctl", "launchctl"])
                self.assert_prior_app()

    def test_roaming_accepts_a_config_environment_launchd_shares(self):
        result = self.install("--roaming", SWIFTTY_CONFIG="/tmp/shared.jsonc",
                              INSTALL_FIXTURE_LAUNCHD_SWIFTTY_CONFIG="/tmp/shared.jsonc",
                              XDG_CONFIG_HOME="/tmp/xdg",
                              INSTALL_FIXTURE_LAUNCHD_XDG_CONFIG_HOME="/tmp/xdg")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(any(name == "swiftty" and args[:1] == ["--configure-roaming"]
                            for name, args in self.calls()))

    def test_config_environment_is_not_checked_without_roaming(self):
        result = self.install(SWIFTTY_CONFIG="/tmp/other.jsonc")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(any(name == "launchctl" and args[:1] == ["getenv"]
                             for name, args in self.calls()))

    def test_roaming_setup_failure_stops_installation(self):
        result = self.install("--roaming", INSTALL_FIXTURE_ROAMING_CODE="1")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertFalse(any(name == "launchctl" and "-k" in args
                             for name, args in self.calls()))

    def test_firewall_exception_targets_installed_gateway_and_is_reapplied(self):
        # The durable gateway owns the QUIC listener. Its installed helper is
        # the exception, whatever directory --dest names.
        alias = self.repo / "alias directory"
        alias.symlink_to(self.destination, target_is_directory=True)
        for _ in range(2):
            result = self.install("--roaming", "--host", "test.local", "--configure-firewall",
                                  "--dest", alias.name)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("macOS firewall exception configured for SwiftMux", result.stdout)
            self.assertNotIn("nothing is changed", result.stdout)
            self.assertIn("remote reachability is not verified", result.stdout)
        agent = str(self.home / "Library/Application Support/SwiftMux/Helpers"
                    / "SwiftMuxGateway.app/Contents/MacOS/swiftmux-gateway")
        expected = [["--getglobalstate"], ["--getblockall"], ["--add", agent],
                    ["--unblockapp", agent], ["--getappblocked", agent]]
        calls = self.calls()
        self.assertEqual([args for name, args in calls if name == "socketfilterfw"], expected * 2)
        privileged = [args for name, args in calls
                      if name == "sudo" and Path(args[0]).name == "socketfilterfw"]
        tool = str(self.tools / "socketfilterfw")
        self.assertEqual(privileged, [[tool, "--add", agent], [tool, "--unblockapp", agent]] * 2)
        verify = next(i for i, (name, args) in enumerate(calls)
                      if name == "codesign" and "--verify" in args)
        configure = next(i for i, (name, args) in enumerate(calls)
                         if name == "socketfilterfw" and "--add" in args)
        self.assertLess(verify, configure)

    def test_firewall_reports_disabled_and_block_all_without_changing_global_policy(self):
        result = self.install("--roaming", "--host", "test.local", "--configure-firewall",
                              INSTALL_FIXTURE_FIREWALL_ENABLED="0")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("macOS firewall is off", result.stdout)
        result = self.install("--roaming", "--configure-firewall", INSTALL_FIXTURE_BLOCKALL="enabled")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Block all incoming connections overrides the SwiftMux exception", result.stdout)
        self.assertFalse(any(name == "socketfilterfw" and args[0].startswith("--set")
                             for name, args in self.calls()))

    def test_firewall_command_failures_are_not_reported_as_success(self):
        for operation in ["--getglobalstate", "--getblockall", "--add", "--unblockapp", "--getappblocked"]:
            with self.subTest(operation=operation):
                (self.root / "calls.jsonl").unlink(missing_ok=True)
                result = self.install("--roaming", "--host", "test.local", "--configure-firewall",
                                      INSTALL_FIXTURE_FIREWALL_FAILURE=operation)
                self.assertNotEqual(result.returncode, 0, result.stderr)
                self.assertIn("install.sh:", result.stderr)
                self.assertNotIn("macOS firewall exception configured", result.stdout)
                firewall_calls = [args for name, args in self.calls() if name == "socketfilterfw"]
                self.assertEqual(firewall_calls[-1][0], operation)

    def test_firewall_denied_or_unrecognized_exception_is_not_reported_as_success(self):
        for state in ["blocked", "unknown"]:
            with self.subTest(state=state):
                result = self.install("--roaming", "--host", "test.local", "--configure-firewall",
                                      INSTALL_FIXTURE_APP_STATE=state)
                self.assertNotEqual(result.returncode, 0, result.stderr)
                self.assertIn("exception was not verified", result.stderr)
                self.assertNotIn("macOS firewall exception configured", result.stdout)

    def test_repeated_interruption_joins_the_owned_copy_worker_and_preserves_previous_app(self):
        with tempfile.TemporaryFile() as output:
            process = subprocess.Popen(
                ["/usr/bin/python3", "-I", str(self.repo / "Scripts/install-app.py"),
                 str(self.built), str(self.app), ""],
                env={**self.environment, "INSTALL_FIXTURE_FAILURE": "interrupt"},
                stdout=output, stderr=output,
            )
            self.addCleanup(self.finish_helper, process)
            marker = self.root / "copy-worker.json"
            deadline = time.monotonic() + 5
            while not marker.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            self.assertTrue(marker.exists())
            owned = json.loads(marker.read_text())
            self.assertEqual(owned["helper"], process.pid)
            process.send_signal(signal.SIGTERM)
            for _ in range(20):
                if process.poll() is not None:
                    break
                try:
                    process.send_signal(signal.SIGTERM)
                except ProcessLookupError:
                    break
                time.sleep(0.005)
            self.assertEqual(process.wait(timeout=5), 128 + signal.SIGTERM)
            with self.assertRaises(ProcessLookupError):
                os.kill(owned["worker"], 0)
        self.assert_prior_app()
        self.assertEqual(list(self.destination.iterdir()), [self.app])

    def finish_helper(self, process):
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=5)

    def sign_owned_app(self):
        resources = self.built / "Contents/Resources"
        resources.mkdir()
        (self.built / "new").rename(resources / "new")
        executable = self.root / "native-main"
        compiled = subprocess.run(["/usr/bin/clang", "-x", "c", "-o", str(executable), "-"],
                                  input="int main(void) { return 0; }\n", text=True,
                                  capture_output=True, timeout=20)
        self.assertEqual(compiled.returncode, 0, compiled.stderr)
        for name in ["swiftty", "swmux-launcher", "swmux", "swsh"]:
            target = self.built / "Contents/MacOS" / name
            shutil.copyfile(executable, target)
            target.chmod(0o700)
        for name in ["swmux-launcher", "swmux", "swsh"]:
            target = self.built / "Contents/MacOS" / name
            signed = subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-",
                                     "--timestamp=none", str(target)], capture_output=True,
                                    text=True, timeout=10)
            self.assertEqual(signed.returncode, 0, signed.stderr)
        signed = subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-",
                                 "--timestamp=none", str(self.built)],
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(signed.returncode, 0, signed.stderr)

    def run_native_helper(self):
        return subprocess.run(
            ["/usr/bin/python3", "-I", str(ROOT / "Scripts/install-app.py"),
             str(self.built), str(self.app), ""],
            env={**self.environment, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"},
            capture_output=True, text=True, timeout=15,
        )

    def test_real_ditto_codesign_and_native_swap_publish_an_owned_ad_hoc_app(self):
        self.sign_owned_app()
        result = self.run_native_helper()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.app / "Contents/Resources/new").read_text(), "new")
        self.assertFalse((self.app / "old").exists())
        verified = subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(self.app)],
                                  capture_output=True, text=True, timeout=10)
        self.assertEqual(verified.returncode, 0, verified.stderr)
        self.assertEqual(list(self.destination.iterdir()), [self.app])

    def test_real_signature_verification_rejects_a_tampered_owned_app_without_replacement(self):
        self.sign_owned_app()
        (self.built / "Contents/Resources/new").write_text("changed after signing")
        result = self.run_native_helper()
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("cannot replace app", result.stderr)
        self.assert_prior_app()
        self.assertEqual(list(self.destination.iterdir()), [self.app])


if __name__ == "__main__":
    unittest.main()
