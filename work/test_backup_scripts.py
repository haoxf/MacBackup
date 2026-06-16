import getpass
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "mac_backup_restore.sh"


def write_test_config(config_dir: Path, home_name: str = "alice") -> Path:
    config_dir.mkdir(parents=True, exist_ok=True)
    config_path = config_dir / "backup_config.sh"
    config_path.write_text(
        f'''TARGET_HOME="${{TARGET_HOME:-$HOME}}"

USER_RELATIVE_PATHS=(
  "Documents"
  ".zshrc"
)

LIBRARY_RELATIVE_PATHS=(
)

APP_SUPPORT_RELATIVE_PATHS=(
)

APPS=(
)

EXCLUDES=(
  "node_modules/"
  "build/"
)

EXCLUDE_DEV_ARTIFACTS=1

BACKUP_USER_PATHS=1
BACKUP_LIBRARY_PATHS=0
BACKUP_APP_SUPPORT=0
BACKUP_APPS=0
BACKUP_BREW=0

BACKUP_PARENT=""
BACKUP_NAME_PREFIX="MAC_BACKUP"
PROMPT_BACKUP_DEST=0
'''
    )
    return config_path


class BackupScriptsTests(unittest.TestCase):
    def setUp(self):
        self.temp_dir = Path(tempfile.mkdtemp(prefix="macbackup-sh-"))
        self.fake_home = self.temp_dir / "home" / "alice"
        self.fake_home.mkdir(parents=True)
        (self.fake_home / "Documents").mkdir()
        (self.fake_home / ".zshrc").write_text("alias ll='ls -la'\n")
        project = self.fake_home / "GoProjects" / "demo"
        project.mkdir(parents=True)
        (project / "main.go").write_text("package main\n")
        node_modules = project / "node_modules" / "pkg"
        node_modules.mkdir(parents=True)
        (node_modules / "index.js").write_text("module.exports = {}\n")

        self.toolkit = self.temp_dir / "toolkit"
        self.toolkit.mkdir()
        for name in ("mac_backup_restore.sh", "macbackup_config.py"):
            shutil.copy2(ROOT / name, self.toolkit / name)
        write_test_config(self.toolkit / "config")

        self.backup_base = self.temp_dir / "MAC_BACKUP_test"
        self.env = os.environ.copy()
        self.env["TARGET_HOME"] = str(self.fake_home)
        self.env["HOME"] = str(self.fake_home)
        self.env["TOOLKIT_SOURCE_DIR"] = str(self.toolkit)

    def tearDown(self):
        shutil.rmtree(self.temp_dir)

    def run_script(self, *args: str, cwd: Path | None = None) -> subprocess.CompletedProcess[str]:
        env = self.env.copy()
        return subprocess.run(
            ["bash", str(self.toolkit / "mac_backup_restore.sh"), *args],
            text=True,
            capture_output=True,
            check=False,
            env=env,
            cwd=str(cwd or self.toolkit),
        )

    def test_bash_syntax_check(self):
        completed = subprocess.run(
            ["bash", "-n", str(SCRIPT)],
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)

    def test_script_uses_resumable_rsync_options(self):
        text = SCRIPT.read_text()
        self.assertIn("RSYNC_RESUME_ARGS=(", text)
        self.assertIn("--partial", text)
        self.assertIn("--delay-updates", text)
        self.assertTrue("--append-verify" in text or "--append" in text)

    def test_script_supports_selective_commands(self):
        text = SCRIPT.read_text()
        for command in (
            "init",
            "validate",
            "setup",
            "backup-data",
            "restore-data",
            "backup-brew",
            "restore-brew",
            "backup-apps",
            "restore-apps",
            "backup-all",
            "restore-all",
            "--only",
            "--backup-dir",
        ):
            self.assertIn(command, text)

    def test_missing_config_exits_nonzero(self):
        empty = self.temp_dir / "empty"
        empty.mkdir()
        shutil.copy2(SCRIPT, empty / "mac_backup_restore.sh")
        completed = subprocess.run(
            ["bash", str(empty / "mac_backup_restore.sh"), "list"],
            text=True,
            capture_output=True,
            check=False,
            env=self.env,
            cwd=str(empty),
        )
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("Config not found", completed.stderr + completed.stdout)

    def test_backup_data_deploys_toolkit_and_excludes_node_modules(self):
        user = getpass.getuser()
        completed = self.run_script(
            "backup-data",
            "--run",
            "--no-prompt-dest",
            "--backup-dir",
            str(self.backup_base),
        )
        self.assertEqual(completed.returncode, 0, completed.stderr + completed.stdout)

        backup_docs = self.backup_base / "mac-backup-selected" / "Users" / user / "Documents"
        self.assertTrue(backup_docs.exists())
        self.assertTrue((self.backup_base / "mac_backup_restore.sh").exists())
        self.assertTrue((self.backup_base / "config" / "backup_config.sh").exists())
        self.assertTrue((self.backup_base / ".macbackup-root").exists())

        restored_nm = (
            self.backup_base
            / "mac-backup-selected"
            / "Users"
            / user
            / "GoProjects"
            / "demo"
            / "node_modules"
        )
        self.assertFalse(restored_nm.exists())

    def test_restore_data_remaps_to_new_user(self):
        self.run_script(
            "backup-data",
            "--run",
            "--no-prompt-dest",
            "--backup-dir",
            str(self.backup_base),
        )

        new_home = self.temp_dir / "home" / "bob"
        new_home.mkdir()
        env = self.env.copy()
        env["TARGET_HOME"] = str(new_home)
        env["HOME"] = str(new_home)

        completed = subprocess.run(
            [
                "bash",
                str(self.backup_base / "mac_backup_restore.sh"),
                "restore-data",
                "--run",
            ],
            text=True,
            capture_output=True,
            check=False,
            env=env,
            cwd=str(self.backup_base),
        )
        self.assertEqual(completed.returncode, 0, completed.stderr + completed.stdout)
        self.assertTrue((new_home / "Documents").exists())
        self.assertTrue((new_home / ".zshrc").exists())

    def test_only_data_skips_brew_backup(self):
        completed = self.run_script(
            "backup-all",
            "--run",
            "--only",
            "data",
            "--no-prompt-dest",
            "--backup-dir",
            str(self.temp_dir / "only_data"),
        )
        self.assertEqual(completed.returncode, 0, completed.stderr + completed.stdout)
        self.assertTrue((self.temp_dir / "only_data" / "mac-backup-selected").exists())
        self.assertFalse((self.temp_dir / "only_data" / "mac-backup-homebrew").exists())


if __name__ == "__main__":
    unittest.main()
