"""swiftty.d.ts's `Settings` type matches schema.json."""

from pathlib import Path
import subprocess
import sys
import unittest


ROOT = Path(__file__).resolve().parents[2]


class SettingsTypesTests(unittest.TestCase):
    def test_declarations_match_the_schema(self):
        result = subprocess.run(
            [sys.executable, str(ROOT / "Scripts/generate-settings-types.py"), "--check"],
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
