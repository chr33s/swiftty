"""Reject successful process exits that leave Swift Testing runs incomplete."""

import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "check_test_output", ROOT / "Scripts/check-test-output.py"
)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)
START = "◇ Test run started.\n"
PASS = "✔ Test run with 2 tests in 1 suite passed after 0.012 seconds.\n"


class TestOutputCompletionTests(unittest.TestCase):
    def test_all_completed_runs_pass(self):
        MODULE.check_suite_completion(START + PASS + START + PASS, "suite")
        MODULE.check_suite_completion(
            START + "✔ Test run with 1 test passed after 0.001 seconds.\n",
            "single",
        )

    def test_truncated_target_fails_despite_other_successful_summaries(self):
        # The app target may exit 0 halfway through a test, then SwiftPM runs
        # the remaining targets. A passing summary anywhere is insufficient.
        for incomplete in range(8):
            with self.subTest(incomplete=incomplete):
                output = "".join(
                    START + ("◇ Test nativeToolbar() started.\n" if i == incomplete else PASS)
                    for i in range(8)
                )
                with self.assertRaisesRegex(RuntimeError, "8 started.*7 passing"):
                    MODULE.check_suite_completion(output, "suite")

    def test_known_issue_runs_pass(self):
        for count in ["1 known issue", "3 known issues"]:
            with self.subTest(count=count):
                MODULE.check_suite_completion(
                    START + "\x1b[90m━\x1b[0m Test run with 1222 tests in 116 suites "
                    f"passed after 89.960 seconds with {count}.\n",
                    "suite",
                )

    def test_known_issue_marker_requires_known_issue_summary(self):
        output = START + "━ Test run with 2 tests in 1 suite passed after 0.012 seconds.\n"
        with self.assertRaises(RuntimeError):
            MODULE.check_suite_completion(output, "suite")

    def test_missing_or_unmatched_reports_fail(self):
        for output in ["", "Build complete!\n", START, PASS, START + PASS + PASS]:
            with self.subTest(output=output), self.assertRaises(RuntimeError):
                MODULE.check_suite_completion(output, "suite")

    def test_failed_run_cannot_borrow_another_targets_success(self):
        output = START + "✘ Test run with 2 tests failed after 0.012 seconds.\n"
        with self.assertRaises(RuntimeError):
            MODULE.check_suite_completion(output + START + PASS, "suite")

    def test_standard_color_sequences_do_not_hide_completion(self):
        colored = START + "\x1b[32m" + PASS.rstrip("\n") + "\x1b[0m\n"
        MODULE.check_output(colored, "suite")
        MODULE.check_suite_completion(colored, "suite")


class SuiteLogCommandTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="swiftty-test-command-")
        self.addCleanup(self.directory.cleanup)
        self.path = Path(self.directory.name)

    def test_log_only_mode_preserves_control_bytes(self):
        log = self.path / "suite.log"
        for control in ["\r", "\x07", "\x1b[6n"]:
            with self.subTest(control=repr(control)):
                log.write_bytes((START + PASS + control).encode("utf-8"))
                result = subprocess.run(
                    [sys.executable, str(ROOT / "Scripts/check-test-output.py"),
                     "--suite-log", str(log)],
                    capture_output=True, text=True, timeout=10,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("contains terminal controls", result.stderr)

    def test_log_only_mode_does_not_launch_the_swift_command(self):
        log = self.path / "suite.log"
        for output, succeeds in [(START + PASS, True), (START + PASS + START, False)]:
            with self.subTest(succeeds=succeeds):
                log.write_text(output)
                result = subprocess.run(
                    [sys.executable, str(ROOT / "Scripts/check-test-output.py"),
                     "--swift", "/nonexistent/swift", "--suite-log", str(log)],
                    capture_output=True, text=True, timeout=10,
                )
                self.assertEqual(result.returncode == 0, succeeds, result.stderr)


if __name__ == "__main__":
    unittest.main()
