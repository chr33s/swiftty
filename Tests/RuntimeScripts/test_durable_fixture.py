"""The signed durable fixture's layout, without signing or registration."""

import importlib.util
import json
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("durable_fixture",
                                            ROOT / "Scripts/durable-fixture.py")
FIXTURE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(FIXTURE)


class DurableFixtureTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="durable-fixture-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.bin = self.root / "bin"
        self.bin.mkdir()
        for name in FIXTURE.PRODUCTS:
            (self.bin / name).write_text(name)
        javascript = self.bin / "swiftty_SwifttyJS.bundle"
        javascript.mkdir()
        (javascript / "config.js").write_text("// fixture")
        self.workspace = self.root / "workspace"
        self.workspace.mkdir()
        self.calls = []
        patcher = mock.patch.object(FIXTURE, "run",
                                    side_effect=lambda *args: self.calls.append(args) or "")
        patcher.start()
        self.addCleanup(patcher.stop)

    def plist(self, path):
        with path.open("rb") as stream:
            return plistlib.load(stream)

    def mode(self, path):
        return stat.S_IMODE(path.stat().st_mode)

    def test_layout_matches_what_guardian_and_gateway_validate(self):
        config = self.root / "config.jsonc"
        guardian, gateway, control = FIXTURE.assemble(self.workspace, "Developer ID Fixture",
                                                      self.bin, config)
        root = self.workspace / "durable"
        labels = json.loads((root / "labels.json").read_text())
        guardian_label, gateway_label = labels["guardian"], labels["gateway"]
        self.assertTrue(guardian_label.startswith("com.chr33s.swiftty.swiftmux-fixture."))
        self.assertNotEqual(guardian_label, "com.chr33s.swiftty.swiftmux-guardian")
        self.assertEqual(control, gateway_label + ".control")
        self.assertEqual(guardian, root / "SwiftMuxGuardian.app/Contents/MacOS/swiftmux-guardian")
        self.assertEqual(gateway, root / "SwiftMuxGateway.app/Contents/MacOS/swiftmux-gateway")

        # GuardianDaemonConfiguration: owner-only, canonical paths, distinct roles.
        configuration = root / "guardian.json"
        self.assertEqual(self.mode(configuration), 0o600)
        value = json.loads(configuration.read_text())
        self.assertEqual(value, {
            "schema": 1, "workerMachService": guardian_label,
            "gatewayMachService": guardian_label + ".control",
            "gatewayIdentifier": gateway_label + ".swiftmux-gateway",
            "buildRoot": str(root / "Versions"),
            "launcherPath": str(guardian.parent / "swmux-launcher"),
        })
        # GuardianBuildRegistry: private version directories and selection.
        for directory in [root / "Versions", root / "Versions" / FIXTURE.BUILD]:
            self.assertEqual(self.mode(directory), 0o700)
        selection = root / "Versions/.selection.json"
        self.assertEqual(self.mode(selection), 0o600)
        self.assertEqual(json.loads(selection.read_text()),
                         {"schema": 1, "selected": FIXTURE.BUILD})
        worker = root / "Versions" / FIXTURE.BUILD / "Worker.app/Contents"
        for name in ["swiftmux-worker", "swmux-launcher", "swsh"]:
            self.assertTrue(os.access(worker / "MacOS" / name, os.X_OK))
        self.assertTrue((worker / "Resources/terminfo/78/xterm-256color").is_file())
        self.assertTrue((worker / "Resources/swiftty_SwifttyJS.bundle/config.js").is_file())
        manifest = json.loads((worker / "Resources/build.json").read_text())
        self.assertEqual(manifest, {"schema": 1, "build": FIXTURE.BUILD,
                                    "guardianProtocol": 1, "workerProtocol": 2})

        guardian_agent = self.plist(root / "SwiftMuxGuardian.app/Contents/Library/LaunchAgents"
                                    / f"{guardian_label}.plist")
        self.assertEqual(guardian_agent["ProgramArguments"],
                         ["swiftmux-guardian", "--config", str(configuration)])
        self.assertEqual(guardian_agent["MachServices"],
                         {guardian_label: True, guardian_label + ".control": True})
        gateway_contents = root / "SwiftMuxGateway.app/Contents"
        gateway_agent = self.plist(gateway_contents / f"Library/LaunchAgents/{gateway_label}.plist")
        self.assertEqual(gateway_agent["ProgramArguments"], [
            "swiftmux-gateway", "--guardian-service", guardian_label + ".control",
            "--guardian-identifier", guardian_label + ".swiftmux-guardian",
            "--control-service", control])
        self.assertEqual(gateway_agent["MachServices"], {control: True})
        self.assertEqual(gateway_agent["EnvironmentVariables"],
                         {"SWIFTTY_CONFIG": str(config)})
        info = self.plist(gateway_contents / "Info.plist")
        self.assertEqual(info["SwiftMuxAgentLabel"], gateway_label)
        self.assertEqual(info["SwiftMuxSupportDirectory"], str(root / "support"))

        # Each helper's executables carry `<label>.<program>`, which the
        # guardian and gateway require of each other.
        signed = {args[-1]: args[args.index("--identifier") + 1]
                  for args in self.calls if "--identifier" in args}
        self.assertEqual(signed[str(guardian)], guardian_label + ".swiftmux-guardian")
        self.assertEqual(signed[str(root / "SwiftMuxGateway.app")],
                         gateway_label + ".swiftmux-gateway")
        self.assertTrue(all("Developer ID Fixture" in args for args in self.calls
                            if "--sign" in args))

    def test_without_roaming_the_gateway_reads_an_empty_private_configuration(self):
        # Never the owner's config.jsonc, whose roaming section would bind
        # the installed gateway's port and control socket.
        _, _, control = FIXTURE.assemble(self.workspace, "Developer ID Fixture", self.bin, None)
        label = control.removesuffix(".control")
        agent = self.plist(self.workspace / "durable/SwiftMuxGateway.app/Contents/Library"
                           / f"LaunchAgents/{label}.plist")
        config = self.workspace / "durable/config.jsonc"
        self.assertEqual(agent["EnvironmentVariables"], {"SWIFTTY_CONFIG": str(config)})
        self.assertEqual(json.loads(config.read_text()), {})
        self.assertEqual(self.mode(config), 0o600)

    def test_ad_hoc_identity_and_missing_products_are_refused_before_assembly(self):
        script = ROOT / "Scripts/durable-fixture.py"
        common = ["--bin-dir", str(self.bin), "--workspace", str(self.workspace)]
        for identity in ["-", " "]:
            with self.subTest(identity=identity):
                result = subprocess.run([sys.executable, "-I", str(script), "--identity",
                                         identity, *common], capture_output=True, text=True,
                                        timeout=10)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("Developer ID", result.stderr)
        (self.bin / "swiftmux-gateway").unlink()
        result = subprocess.run([sys.executable, "-I", str(script), "--identity", "Fixture",
                                 *common], capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("swiftmux-gateway", result.stderr)
        self.assertFalse((self.workspace / "durable").exists())

    def test_unregister_covers_every_helper_even_after_a_failure(self):
        attempted = []

        def run(*args):
            attempted.append(args[0])
            if args[0] == "gateway":
                raise RuntimeError("gateway failed")
            return ""

        with mock.patch.object(FIXTURE, "run", side_effect=run):
            with self.assertRaisesRegex(RuntimeError, "gateway failed"):
                FIXTURE.unregister(["gateway", "guardian"])
        self.assertEqual(sorted(attempted), ["gateway", "guardian"])


if __name__ == "__main__":
    unittest.main()
