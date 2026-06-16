import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
CONFIG_PY = ROOT / "macbackup_config.py"


class MacBackupConfigTests(unittest.TestCase):
    def setUp(self):
        self.temp_dir = Path(tempfile.mkdtemp(prefix="macbackup-config-"))
        self.home = self.temp_dir / "home"
        self.home.mkdir()
        (self.home / "Documents").mkdir()
        (self.home / "Downloads").mkdir()
        (self.home / "RandomWork").mkdir()
        (self.home / ".Trash").mkdir()
        (self.home / ".zshrc").write_text("export PATH=1\n")
        (self.home / "Library/Preferences").mkdir(parents=True)

    def tearDown(self):
        shutil.rmtree(self.temp_dir)

    def run_config(self, *args: str) -> subprocess.CompletedProcess[str]:
        env = os.environ.copy()
        env["TARGET_HOME"] = str(self.home)
        return subprocess.run(
            [sys.executable, str(CONFIG_PY), *args],
            text=True,
            capture_output=True,
            check=False,
            env=env,
            cwd=ROOT,
        )

    def test_init_writes_relative_paths(self):
        output = self.temp_dir / "backup_config.sh"
        completed = self.run_config("init", "--output", str(output), "--force")
        self.assertEqual(completed.returncode, 0, completed.stderr)
        text = output.read_text()
        self.assertIn('"Documents"', text)
        self.assertIn('"Downloads"', text)
        self.assertIn('"RandomWork"', text)
        self.assertNotIn('USER_RELATIVE_PATHS=(\n  ".Trash"', text)
        self.assertIn("USER_DISCOVERY_EXCLUDES=(", text)
        self.assertIn("EXCLUDE_DEV_ARTIFACTS=1", text)
        self.assertNotIn("DEV_PROJECT_ROOTS", text)
        self.assertNotIn("/Users/", text)

    def test_validate_accepts_generated_config(self):
        output = self.temp_dir / "backup_config.sh"
        self.run_config("init", "--output", str(output), "--force")
        completed = self.run_config("validate", "--config", str(output))
        self.assertEqual(completed.returncode, 0, completed.stderr)


if __name__ == "__main__":
    unittest.main()
