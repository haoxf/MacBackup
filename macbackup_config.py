#!/usr/bin/env python3
"""Discover local backup candidates and generate backup_config.sh."""

from __future__ import annotations

import argparse
import os
import re
import sys
from datetime import datetime
from pathlib import Path


USER_DIR_EXCLUDE_NAMES = frozenset(
    {
        ".Trash",
        ".cache",
        ".local/share/Trash",
        "Library",
    }
)
KNOWN_DOTFILES = (
    ".ssh",
    ".gitconfig",
    ".gitignore_global",
    ".zshrc",
    ".zprofile",
    ".z",
    ".profile",
    ".bash_profile",
    ".bashrc",
    ".oh-my-zsh",
    ".fzf.bash",
    ".fzf.zsh",
    ".npmrc",
    ".yarnrc",
    ".vuerc",
    ".vimrc",
    ".viminfo",
    ".config",
    ".cursor",
    ".codex",
    ".local/bin",
)

LIBRARY_RELATIVE_DEFAULTS = (
    "Library/Keychains",
    "Library/Preferences",
    "Library/Fonts",
    "Library/LaunchAgents",
)

APP_SUPPORT_SKIP_NAMES = frozenset(
    {
        "Caches",
        "CrashReporter",
        "Logs",
        "Saved Application State",
        "com.apple.sharedfilelist",
    }
)

SYSTEM_APPS = frozenset(
    {
        "App Store.app",
        "Automator.app",
        "Books.app",
        "Calculator.app",
        "Calendar.app",
        "Chess.app",
        "Clock.app",
        "Contacts.app",
        "Dictionary.app",
        "FaceTime.app",
        "FindMy.app",
        "Font Book.app",
        "Home.app",
        "Image Capture.app",
        "Launchpad.app",
        "Mail.app",
        "Maps.app",
        "Messages.app",
        "Mission Control.app",
        "Music.app",
        "News.app",
        "Notes.app",
        "Photo Booth.app",
        "Photos.app",
        "Podcasts.app",
        "Preview.app",
        "QuickTime Player.app",
        "Reminders.app",
        "Safari.app",
        "Shortcuts.app",
        "Siri.app",
        "Stickies.app",
        "System Settings.app",
        "TV.app",
        "TextEdit.app",
        "Time Machine.app",
        "Utilities",
        "VoiceMemos.app",
        "Weather.app",
    }
)

DEV_EXCLUDE_PATTERNS = (
    "._*",
    ".AppleDouble/",
    ".DS_Store",
    ".cache/",
    ".build/",
    ".dart_tool/",
    ".gradle/",
    ".next/",
    ".nuxt/",
    ".parcel-cache/",
    ".pytest_cache/",
    ".turbo/",
    ".vite/",
    "node_modules/",
    "build/",
    "dist/",
    "out/",
    "target/",
    "DerivedData/",
    "cmake-build-debug/",
    "cmake-build-release/",
    "unpackage/",
    "*.log",
)

BASH_STRING_RE = re.compile(r'"((?:\\.|[^"\\])*)"')


def target_home() -> Path:
    return Path(os.environ.get("TARGET_HOME", os.path.expanduser("~"))).expanduser()


def quote_bash(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def parse_bash_array_lines(text: str, name: str) -> list[str]:
    pattern = re.compile(
        rf"^{re.escape(name)}=\(\s*(.*?)\s*\)\s*$",
        re.DOTALL | re.MULTILINE,
    )
    match = pattern.search(text)
    if not match:
        return []
    return [m.group(1) for m in BASH_STRING_RE.finditer(match.group(1))]


def discover_user_relative_paths(home: Path) -> list[str]:
    return discover_user_relative_paths_with_excludes(home, USER_DIR_EXCLUDE_NAMES)


def discover_user_relative_paths_with_excludes(home: Path, excludes: set[str] | frozenset[str]) -> list[str]:
    paths: list[str] = []
    for child in sorted(home.iterdir()):
        if not child.is_dir():
            continue
        name = child.name
        if name in excludes:
            continue
        paths.append(name)
    for name in KNOWN_DOTFILES:
        if (home / name).exists():
            if name not in paths:
                paths.append(name)
    return paths


def discover_library_relative_paths(home: Path) -> list[str]:
    return [rel for rel in LIBRARY_RELATIVE_DEFAULTS if (home / rel).exists()]


def discover_app_support_paths(home: Path) -> list[str]:
    root = home / "Library/Application Support"
    if not root.is_dir():
        return []
    paths: list[str] = []
    for child in sorted(root.iterdir()):
        if not child.is_dir():
            continue
        if child.name in APP_SUPPORT_SKIP_NAMES:
            continue
        if child.name.startswith("."):
            continue
        paths.append(f"Library/Application Support/{child.name}")
    return paths


def discover_apps() -> list[str]:
    apps_root = Path("/Applications")
    if not apps_root.is_dir():
        return []
    apps: list[str] = []
    for child in sorted(apps_root.iterdir()):
        if not child.name.endswith(".app"):
            continue
        if child.name in SYSTEM_APPS:
            continue
        apps.append(str(child))
    return apps


CONFIG_HEADER = """# MacBackup 配置文件
# 由 macbackup_config.py init 生成，可自由编辑。软件环境大变后可重新 init 刷新发现列表。
#
# 路径规则：
# - USER_/LIBRARY_/APP_SUPPORT_ 下为相对 TARGET_HOME 的路径（默认当前用户 $HOME）
# - APPS 为绝对路径（/Applications/xxx.app）
# - 删除数组中的某一行 = 不备份该项；BACKUP_*=0 = 关闭整类备份
"""

CONFIG_COMMENTS = {
    "target_home": (
        "# 恢复/备份时展开路径用的主目录，默认 $HOME。测试或特殊场景可用环境变量 TARGET_HOME 覆盖。"
    ),
    "user_relative_paths": (
        "# 用户主目录下的目录（按排除名单过滤后自动发现）与常见 dotfiles。\n"
        "# backup-data 会逐项 rsync。"
    ),
    "user_discovery_excludes": (
        "# init 扫描 USER_RELATIVE_PATHS 时排除的一级目录名。\n"
        "# 可按需增删；下次 init 会复用该列表。"
    ),
    "library_relative_paths": (
        "# ~/Library 下系统级用户数据（偏好设置、字体、启动项等）。"
    ),
    "app_support_relative_paths": (
        "# ~/Library/Application Support 下各应用数据。\n"
        "# init 会扫描本机已安装应用对应目录，请删减不需要的项（体积可能很大）。"
    ),
    "apps": (
        "# 要备份的 .app，绝对路径。恢复时复制到 /Applications/。"
    ),
    "excludes": (
        "# rsync 排除规则（glob）。配合 EXCLUDE_DEV_ARTIFACTS 跳过 node_modules、DerivedData 等。"
    ),
    "exclude_dev_artifacts": (
        "# 1=备份时应用 EXCLUDES（推荐，默认）；0=不排除，会备份 dev 产物（体积大）。"
    ),
    "backup_switches": (
        "# 类别总开关：1=启用，0=跳过该类。也可只用 backup-data / backup-apps 等子命令。"
    ),
    "backup_dest": (
        "# 备份目的地：BACKUP_PARENT 为空则自动检测外置盘根目录；\n"
        "# 实际目录名为 BACKUP_NAME_PREFIX_<日期>；PROMPT_BACKUP_DEST=1 时备份前交互确认。"
    ),
}


def render_config(home: Path, user_discovery_excludes: list[str] | None = None) -> str:
    effective_excludes = (
        set(user_discovery_excludes)
        if user_discovery_excludes is not None
        else set(USER_DIR_EXCLUDE_NAMES)
    )
    user_paths = discover_user_relative_paths_with_excludes(home, effective_excludes)
    library_paths = discover_library_relative_paths(home)
    app_support_paths = discover_app_support_paths(home)
    apps = discover_apps()
    timestamp = datetime.now().isoformat(timespec="seconds")

    def render_array(name: str, values: list[str]) -> str:
        if not values:
            return f"{name}=(" "\n)"
        lines = [f"{name}=("]
        lines.extend(f"  {quote_bash(value)}" for value in values)
        lines.append(")")
        return "\n".join(lines)

    sections = [
        CONFIG_HEADER.rstrip(),
        f"# Generated at: {timestamp}",
        "",
        CONFIG_COMMENTS["target_home"],
        'TARGET_HOME="${TARGET_HOME:-$HOME}"',
        "",
        CONFIG_COMMENTS["user_relative_paths"],
        render_array("USER_RELATIVE_PATHS", user_paths),
        "",
        CONFIG_COMMENTS["user_discovery_excludes"],
        render_array("USER_DISCOVERY_EXCLUDES", sorted(effective_excludes)),
        "",
        CONFIG_COMMENTS["library_relative_paths"],
        render_array("LIBRARY_RELATIVE_PATHS", library_paths),
        "",
        CONFIG_COMMENTS["app_support_relative_paths"],
        render_array("APP_SUPPORT_RELATIVE_PATHS", app_support_paths),
        "",
        CONFIG_COMMENTS["apps"],
        render_array("APPS", apps),
        "",
        CONFIG_COMMENTS["excludes"],
        render_array("EXCLUDES", list(DEV_EXCLUDE_PATTERNS)),
        "",
        CONFIG_COMMENTS["exclude_dev_artifacts"],
        "EXCLUDE_DEV_ARTIFACTS=1",
        "",
        CONFIG_COMMENTS["backup_switches"],
        "BACKUP_USER_PATHS=1",
        "BACKUP_LIBRARY_PATHS=1",
        "BACKUP_APP_SUPPORT=1",
        "BACKUP_APPS=1",
        "BACKUP_BREW=1",
        "",
        CONFIG_COMMENTS["backup_dest"],
        'BACKUP_PARENT=""',
        'BACKUP_NAME_PREFIX="MAC_BACKUP"',
        "PROMPT_BACKUP_DEST=1",
        "",
    ]
    return "\n".join(sections) + "\n"


def validate_config_text(text: str) -> list[str]:
    errors: list[str] = []
    required_arrays = (
        "USER_RELATIVE_PATHS",
        "USER_DISCOVERY_EXCLUDES",
        "LIBRARY_RELATIVE_PATHS",
        "APP_SUPPORT_RELATIVE_PATHS",
        "APPS",
        "EXCLUDES",
    )
    for name in required_arrays:
        if f"{name}=(" not in text:
            errors.append(f"missing array: {name}")
    for rel in parse_bash_array_lines(text, "USER_RELATIVE_PATHS"):
        if rel.startswith("/"):
            errors.append(f"USER_RELATIVE_PATHS must be relative, got: {rel}")
    return errors


def cmd_init(args: argparse.Namespace) -> int:
    home = target_home()
    output = Path(args.output).expanduser()
    user_discovery_excludes: list[str] | None = None
    if output.exists():
        try:
            user_discovery_excludes = parse_bash_array_lines(
                output.read_text(), "USER_DISCOVERY_EXCLUDES"
            )
        except OSError:
            user_discovery_excludes = None
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists() and not args.force:
        alt = output.with_suffix(output.suffix + ".new")
        output = alt
        print(f"Config exists; writing to {output}", file=sys.stderr)
    output.write_text(render_config(home, user_discovery_excludes=user_discovery_excludes))
    print(f"Wrote config for {home} -> {output}")
    return 0


def cmd_validate(args: argparse.Namespace) -> int:
    path = Path(args.config).expanduser()
    if not path.is_file():
        print(f"Config not found: {path}", file=sys.stderr)
        return 1
    errors = validate_config_text(path.read_text())
    if errors:
        for error in errors:
            print(f"ERROR: {error}", file=sys.stderr)
        return 1
    print(f"OK: {path}")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Generate and validate MacBackup config.")
    sub = parser.add_subparsers(dest="command", required=True)

    init_parser = sub.add_parser("init", help="Scan this machine and write backup_config.sh")
    init_parser.add_argument(
        "--output",
        default=str(Path(__file__).resolve().parent / "config" / "backup_config.sh"),
        help="Output config path",
    )
    init_parser.add_argument("--force", action="store_true", help="Overwrite existing config")
    init_parser.set_defaults(func=cmd_init)

    validate_parser = sub.add_parser("validate", help="Validate a backup_config.sh file")
    validate_parser.add_argument("--config", required=True, help="Path to backup_config.sh")
    validate_parser.set_defaults(func=cmd_validate)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
