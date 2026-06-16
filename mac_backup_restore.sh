#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLKIT_SOURCE_DIR="${TOOLKIT_SOURCE_DIR:-$SCRIPT_DIR}"

DRY_RUN=1
OVERWRITE=0
RUN_SETUP=0
SETUP_ALL=0
SETUP_INSTALL_CLT=0
SETUP_INSTALL_BREW=0
SETUP_INSTALL_PYTHON=0
BACKUP_DIR_ARG=""
ONLY_CATEGORIES=""
PROMPT_BACKUP_DEST_EFFECTIVE=""

# Resumable copy behavior for all rsync operations.
RSYNC_RESUME_ARGS=( "--partial" )
if rsync --help 2>&1 | grep -q -- '--append-verify'; then
  RSYNC_RESUME_ARGS+=("--append-verify" "--delay-updates")
elif rsync --help 2>&1 | grep -q -- '--append'; then
  RSYNC_RESUME_ARGS+=("--append")
fi

BACKUP_BASE=""
DATA_BACKUP_ROOT=""
APP_BACKUP_ROOT=""
BREW_BACKUP_ROOT=""
CONFIG_FILE=""
SOURCE_HOME_PREFIX=""

usage() {
  cat <<EOF
Usage:
  $(basename "$0") init [--force]
  $(basename "$0") validate
  $(basename "$0") setup [--run] [--all | --install-clt | --install-brew | --install-python]
  $(basename "$0") list
  $(basename "$0") backup-data [--run] [--backup-dir PATH] [--only data]
  $(basename "$0") restore-data [--run] [--overwrite]
  $(basename "$0") backup-brew [--run] [--backup-dir PATH]
  $(basename "$0") restore-brew [--run]
  $(basename "$0") backup-apps [--run] [--backup-dir PATH] [--only apps]
  $(basename "$0") restore-apps [--run] [--overwrite]
  $(basename "$0") backup-all [--run] [--backup-dir PATH] [--only data,brew,apps]
  $(basename "$0") restore-all [--run] [--overwrite] [--setup] [--only data,brew,apps]

Default mode is dry-run. Pass --run to copy/restore.

Backup destination:
  Default parent is an external volume root, or ~/ if none is found.
  Default folder name: MAC_BACKUP_<YYYY-MM-DD> (time suffix if it already exists).

Config:
  $(basename "$0") reads config/backup_config.sh next to the script, or
  \$BACKUP_BASE/config/backup_config.sh when restoring from a backup folder.

All file copies use rsync with --partial --append-verify --delay-updates.
EOF
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

require_config() {
  if [[ -z "$CONFIG_FILE" || ! -f "$CONFIG_FILE" ]]; then
    die "Config not found. Run: $(basename "$0") init"
  fi
  # shellcheck disable=SC1090
  source "$CONFIG_FILE"
  TARGET_HOME="${TARGET_HOME:-$HOME}"
}

is_backup_root_dir() {
  local dir="$1"
  [[ -f "$dir/.macbackup-root" ]] || [[ -d "$dir/mac-backup-selected" ]]
}

resolve_config_file() {
  if [[ -n "${CONFIG_FILE:-}" ]]; then
    return 0
  fi
  if [[ -n "${BACKUP_BASE:-}" && -f "$BACKUP_BASE/config/backup_config.sh" ]]; then
    CONFIG_FILE="$BACKUP_BASE/config/backup_config.sh"
    return 0
  fi
  if is_backup_root_dir "$SCRIPT_DIR" && [[ -f "$SCRIPT_DIR/config/backup_config.sh" ]]; then
    CONFIG_FILE="$SCRIPT_DIR/config/backup_config.sh"
    return 0
  fi
  if [[ -f "$SCRIPT_DIR/config/backup_config.sh" ]]; then
    CONFIG_FILE="$SCRIPT_DIR/config/backup_config.sh"
    return 0
  fi
  CONFIG_FILE="$SCRIPT_DIR/config/backup_config.sh"
}

init_paths_from_backup_base() {
  BACKUP_BASE="${BACKUP_BASE:-$SCRIPT_DIR}"
  DATA_BACKUP_ROOT="$BACKUP_BASE/mac-backup-selected"
  APP_BACKUP_ROOT="$BACKUP_BASE/mac-backup-apps"
  BREW_BACKUP_ROOT="$BACKUP_BASE/mac-backup-homebrew"
}

detect_external_volumes() {
  local vol name
  for vol in /Volumes/*; do
    [[ -d "$vol" ]] || continue
    name="$(basename "$vol")"
    case "$name" in
      Macintosh\ HD|Macintosh\ HD\ -\ Data|Recovery|Preboot|Update|VM|Time\ Machine*) continue ;;
    esac
    if diskutil info "$vol" 2>/dev/null | grep -q 'Device Location:.*External'; then
      printf '%s\n' "$vol"
    fi
  done
}

default_backup_parent() {
  local configured="${BACKUP_PARENT:-}"
  if [[ -n "$configured" ]]; then
    printf '%s' "$configured"
    return 0
  fi
  local volumes=()
  while IFS= read -r vol; do
    volumes+=("$vol")
  done < <(detect_external_volumes)
  if [[ "${#volumes[@]}" -gt 0 ]]; then
    printf '%s' "${volumes[0]}"
    return 0
  fi
  printf '%s' "$HOME"
}

default_backup_dir_name() {
  local prefix="${BACKUP_NAME_PREFIX:-MAC_BACKUP}"
  local date_part
  date_part="$(date +%Y-%m-%d)"
  local candidate="${prefix}_${date_part}"
  local parent
  parent="$(default_backup_parent)"
  if [[ ! -e "$parent/$candidate" ]]; then
    printf '%s' "$candidate"
    return 0
  fi
  printf '%s_%s' "$candidate" "$(date +%H%M%S)"
}

resolve_backup_destination() {
  if [[ -n "$BACKUP_DIR_ARG" ]]; then
    local dest="$BACKUP_DIR_ARG"
    BACKUP_BASE="$(cd "$(dirname "$dest")" && pwd)/$(basename "$dest")"
    init_paths_from_backup_base
    return 0
  fi
  if is_backup_root_dir "$SCRIPT_DIR"; then
    BACKUP_BASE="$SCRIPT_DIR"
    init_paths_from_backup_base
    return 0
  fi
  if [[ -n "${BACKUP_BASE:-}" ]]; then
    init_paths_from_backup_base
    return 0
  fi

  local dest=""
  local parent dir_name
  parent="$(default_backup_parent)"
  dir_name="$(default_backup_dir_name)"
  dest="$parent/$dir_name"
  local prompt="${PROMPT_BACKUP_DEST_EFFECTIVE:-${PROMPT_BACKUP_DEST:-1}}"
  if [[ "$prompt" == "1" && -t 0 ]]; then
    echo "Backup destination:"
    echo "  Default [1]: $dest"
    echo "  Custom  [2]: enter a path"
    local choice
    read -r -p "Choice [1]: " choice
    choice="${choice:-1}"
    if [[ "$choice" == "2" ]]; then
      read -r -p "Backup directory path: " dest
      [[ -n "$dest" ]] || die "empty backup directory"
    fi
  fi
  BACKUP_BASE="$(cd "$(dirname "$dest")" && pwd)/$(basename "$dest")"
  init_paths_from_backup_base
}

prepare_backup_base() {
  mkdir -p "$BACKUP_BASE/config"
  local files=(mac_backup_restore.sh macbackup_config.py)
  local file
  for file in "${files[@]}"; do
    local src="$TOOLKIT_SOURCE_DIR/$file"
    local dest="$BACKUP_BASE/$file"
    if [[ -f "$src" && "$src" != "$dest" ]]; then
      cp -f "$src" "$dest"
      chmod +x "$dest" 2>/dev/null || true
    fi
  done
  if [[ -f "$CONFIG_FILE" ]]; then
    cp -f "$CONFIG_FILE" "$BACKUP_BASE/config/backup_config.sh"
    CONFIG_FILE="$BACKUP_BASE/config/backup_config.sh"
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
  fi
  cat > "$BACKUP_BASE/.macbackup-root" <<EOF
created_at=$(date -Iseconds)
source_home=$TARGET_HOME
source_user=$(id -un)
EOF
}

expand_home_path() {
  local rel="$1"
  if [[ "$rel" == /* ]]; then
    printf '%s' "$rel"
  else
    printf '%s/%s' "$TARGET_HOME" "$rel"
  fi
}

category_enabled() {
  local category="$1"
  case "$category" in
    data)
      [[ "${BACKUP_USER_PATHS:-1}" == "1" || "${BACKUP_LIBRARY_PATHS:-1}" == "1" || "${BACKUP_APP_SUPPORT:-1}" == "1" ]]
      ;;
    user)
      [[ "${BACKUP_USER_PATHS:-1}" == "1" ]]
      ;;
    library)
      [[ "${BACKUP_LIBRARY_PATHS:-1}" == "1" ]]
      ;;
    app_support)
      [[ "${BACKUP_APP_SUPPORT:-1}" == "1" ]]
      ;;
    apps)
      [[ "${BACKUP_APPS:-1}" == "1" ]]
      ;;
    brew)
      [[ "${BACKUP_BREW:-1}" == "1" ]]
      ;;
    *) return 1 ;;
  esac
}

only_allows() {
  local category="$1"
  if [[ -z "$ONLY_CATEGORIES" ]]; then
    return 0
  fi
  [[ ",$ONLY_CATEGORIES," == *",$category,"* ]]
}

all_data_relative_paths() {
  local rel
  if category_enabled user && only_allows data; then
    for rel in "${USER_RELATIVE_PATHS[@]:-}"; do
      printf '%s\n' "$rel"
    done
  fi
  if category_enabled library && only_allows data; then
    for rel in "${LIBRARY_RELATIVE_PATHS[@]:-}"; do
      printf '%s\n' "$rel"
    done
  fi
  if category_enabled app_support && only_allows data; then
    for rel in "${APP_SUPPORT_RELATIVE_PATHS[@]:-}"; do
      printf '%s\n' "$rel"
    done
  fi
}

all_data_paths() {
  local rel
  while IFS= read -r rel; do
    [[ -n "$rel" ]] || continue
    expand_home_path "$rel"
  done < <(all_data_relative_paths)
}

detect_source_user_name() {
  local manifest="$DATA_BACKUP_ROOT/backup_manifest.txt"
  if [[ -f "$manifest" ]]; then
    local line
    line="$(grep -E '^source_user=' "$manifest" | tail -n 1 || true)"
    if [[ -n "$line" ]]; then
      printf '%s' "${line#source_user=}"
      return 0
    fi
  fi
  local users_dir="$DATA_BACKUP_ROOT/Users"
  if [[ -d "$users_dir" ]]; then
  find "$users_dir" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; | head -n 1
    return 0
  fi
  id -un
}

backup_dest_for_relative() {
  local rel="$1"
  printf '%s/Users/%s/%s' "$DATA_BACKUP_ROOT" "$(id -un)" "$rel"
}

detect_source_home_prefix() {
  if [[ -n "$SOURCE_HOME_PREFIX" ]]; then
    printf '%s' "$SOURCE_HOME_PREFIX"
    return 0
  fi
  local manifest="$DATA_BACKUP_ROOT/backup_manifest.txt"
  if [[ -f "$manifest" ]]; then
    local line
    line="$(grep -E '^source_home=' "$manifest" | tail -n 1 || true)"
    if [[ -n "$line" ]]; then
      SOURCE_HOME_PREFIX="${line#source_home=}"
      printf '%s' "$SOURCE_HOME_PREFIX"
      return 0
    fi
  fi
  SOURCE_HOME_PREFIX="$TARGET_HOME"
  printf '%s' "$SOURCE_HOME_PREFIX"
}

print_list() {
  echo "Backup base: $BACKUP_BASE"
  echo "Config: $CONFIG_FILE"
  echo "Target home: $TARGET_HOME"
  echo "Exclude dev artifacts: ${EXCLUDE_DEV_ARTIFACTS:-1}"
  echo
  echo "Data paths:"
  all_data_paths || true
  echo
  echo "Homebrew backup: $BREW_BACKUP_ROOT"
  echo
  echo "Apps:"
  if category_enabled apps; then
    printf '%s\n' "${APPS[@]:-}"
  else
    echo "(disabled)"
  fi
}

rsync_args() {
  local args=(-a --human-readable --itemize-changes)
  args+=("${RSYNC_RESUME_ARGS[@]}")
  if [[ "$DRY_RUN" -eq 1 ]]; then
    args+=(--dry-run)
  fi
  if [[ "${EXCLUDE_DEV_ARTIFACTS:-1}" == "1" ]]; then
    local exclude
    for exclude in "${EXCLUDES[@]:-}"; do
      args+=(--exclude "$exclude")
    done
  fi
  printf '%s\0' "${args[@]}"
}

run_rsync() {
  local -a args=()
  while IFS= read -r -d '' arg; do
    args+=("$arg")
  done < <(rsync_args)

  set +e
  rsync "${args[@]}" "$@"
  local rsync_status=$?
  set -e
  if [[ "$rsync_status" -eq 23 ]]; then
    echo "WARNING: rsync reported partial transfer. Some protected or disappearing files were skipped." >&2
    return 0
  fi
  return "$rsync_status"
}

backup_data() {
  category_enabled user || category_enabled library || category_enabled app_support || die "data backup disabled in config"
  only_allows data || return 0
  resolve_backup_destination
  prepare_backup_base
  mkdir -p "$DATA_BACKUP_ROOT"
  echo "$([[ "$DRY_RUN" -eq 1 ]] && echo "DRY RUN" || echo "RUN MODE"): data backup to $DATA_BACKUP_ROOT"

  local manifest="$DATA_BACKUP_ROOT/backup_manifest.txt"
  {
    echo "Data backup started: $(date)"
    echo "Source host: $(hostname)"
    echo "source_home=$TARGET_HOME"
    echo "source_user=$(id -un)"
    echo "Backup root: $DATA_BACKUP_ROOT"
    echo "Mode: $([[ "$DRY_RUN" -eq 1 ]] && echo dry-run || echo run)"
    echo
    echo "Paths:"
    all_data_paths
  } > "$manifest"

  local rel src dest_parent backup_path
  while IFS= read -r rel; do
    [[ -n "$rel" ]] || continue
    src="$(expand_home_path "$rel")"
    if [[ ! -e "$src" ]]; then
      echo "SKIP missing: $src"
      continue
    fi
    backup_path="$(backup_dest_for_relative "$rel")"
    dest_parent="$(dirname "$backup_path")"
    mkdir -p "$dest_parent"
    echo
    echo "Backing up: $src"
    echo "        to: $dest_parent/"
    run_rsync "$src" "$dest_parent/"
  done < <(all_data_relative_paths)

  echo
  echo "Manifest: $manifest"
}

restore_data() {
  only_allows data || return 0
  if [[ ! -d "$DATA_BACKUP_ROOT" ]]; then
    die "Data backup folder not found: $DATA_BACKUP_ROOT"
  fi
  echo "$([[ "$DRY_RUN" -eq 1 ]] && echo "DRY RUN" || echo "RUN MODE"): data restore from $DATA_BACKUP_ROOT"

  local rel src backup_path target target_parent source_user
  source_user="$(detect_source_user_name)"
  while IFS= read -r rel; do
    [[ -n "$rel" ]] || continue
    backup_path="$DATA_BACKUP_ROOT/Users/$source_user/$rel"
    if [[ ! -e "$backup_path" ]]; then
      echo "SKIP missing backup: $backup_path"
      continue
    fi
    target="$(expand_home_path "$rel")"
    target_parent="$(dirname "$target")"
    mkdir -p "$target_parent"
    echo
    echo "Restoring: $backup_path"
    echo "       to: $target_parent/"
    run_rsync "$backup_path" "$target_parent/"
  done < <(all_data_relative_paths)
}

backup_brew() {
  category_enabled brew || return 0
  only_allows brew || return 0
  resolve_backup_destination
  prepare_backup_base
  mkdir -p "$BREW_BACKUP_ROOT"
  echo "$([[ "$DRY_RUN" -eq 1 ]] && echo "DRY RUN" || echo "RUN MODE"): Homebrew metadata backup to $BREW_BACKUP_ROOT"

  if ! command -v brew >/dev/null 2>&1; then
    echo "SKIP: brew not found on this system."
    return 0
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "Would write Brewfile and brew metadata under $BREW_BACKUP_ROOT"
    return 0
  fi

  brew --prefix > "$BREW_BACKUP_ROOT/brew-prefix.txt"
  brew --version > "$BREW_BACKUP_ROOT/brew-version.txt"
  brew tap > "$BREW_BACKUP_ROOT/taps.txt"
  brew list --formula > "$BREW_BACKUP_ROOT/formulae.txt"
  brew list --cask > "$BREW_BACKUP_ROOT/casks.txt"
  brew services list > "$BREW_BACKUP_ROOT/services.txt" 2>/dev/null || true
  brew bundle dump --force --describe --file="$BREW_BACKUP_ROOT/Brewfile"
}

restore_brew() {
  only_allows brew || return 0
  if [[ ! -f "$BREW_BACKUP_ROOT/Brewfile" ]]; then
    die "Brewfile not found: $BREW_BACKUP_ROOT/Brewfile"
  fi
  echo "$([[ "$DRY_RUN" -eq 1 ]] && echo "DRY RUN" || echo "RUN MODE"): Homebrew restore from $BREW_BACKUP_ROOT/Brewfile"

  if ! command -v brew >/dev/null 2>&1; then
    die "brew is not installed. Run setup --run --install-brew first."
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "Would run: brew bundle install --file=\"$BREW_BACKUP_ROOT/Brewfile\""
    return 0
  fi

  brew bundle install --file="$BREW_BACKUP_ROOT/Brewfile"
}

backup_apps() {
  category_enabled apps || return 0
  only_allows apps || return 0
  resolve_backup_destination
  prepare_backup_base
  mkdir -p "$APP_BACKUP_ROOT/Applications"
  echo "$([[ "$DRY_RUN" -eq 1 ]] && echo "DRY RUN" || echo "RUN MODE"): app backup to $APP_BACKUP_ROOT/Applications"

  local manifest="$APP_BACKUP_ROOT/app_manifest.txt"
  {
    echo "App backup started: $(date)"
    echo "Source host: $(hostname)"
    echo "Backup root: $APP_BACKUP_ROOT"
    echo "Mode: $([[ "$DRY_RUN" -eq 1 ]] && echo dry-run || echo run)"
    echo
    echo "Apps:"
    printf '%s\n' "${APPS[@]:-}"
  } > "$manifest"

  local app
  for app in "${APPS[@]:-}"; do
    if [[ ! -e "$app" ]]; then
      echo "SKIP missing: $app"
      continue
    fi
    echo
    echo "Backing up app: $app"
    run_rsync "$app" "$APP_BACKUP_ROOT/Applications/"
  done

  echo
  echo "Manifest: $manifest"
}

restore_apps() {
  only_allows apps || return 0
  if [[ ! -d "$APP_BACKUP_ROOT/Applications" ]]; then
    die "App backup folder not found: $APP_BACKUP_ROOT/Applications"
  fi
  echo "$([[ "$DRY_RUN" -eq 1 ]] && echo "DRY RUN" || echo "RUN MODE"): app restore from $APP_BACKUP_ROOT/Applications"

  local app app_name backup_app
  for app in "${APPS[@]:-}"; do
    app_name="$(basename "$app")"
    backup_app="$APP_BACKUP_ROOT/Applications/$app_name"

    if [[ ! -e "$backup_app" ]]; then
      echo "SKIP missing backup: $backup_app"
      continue
    fi
    if [[ -e "$app" && "$OVERWRITE" -ne 1 ]]; then
      echo "SKIP existing app: $app (pass --overwrite to resume/update)"
      continue
    fi

    echo
    echo "Restoring app: $backup_app"
    echo "          to: /Applications/"
    run_rsync "$backup_app" "/Applications/"
  done
}

cmd_init() {
  if ! command -v python3 >/dev/null 2>&1; then
    die "python3 is required for init"
  fi
  local -a args=(python3 "$SCRIPT_DIR/macbackup_config.py" init --output "$SCRIPT_DIR/config/backup_config.sh")
  if [[ "${INIT_FORCE:-0}" == "1" ]]; then
    args+=(--force)
  fi
  "${args[@]}"
}

cmd_validate() {
  python3 "$SCRIPT_DIR/macbackup_config.py" validate --config "$CONFIG_FILE"
}

have_clt() {
  xcode-select -p >/dev/null 2>&1
}

install_clt() {
  if have_clt; then
    echo "Xcode CLT already installed."
    return 0
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "Would run: xcode-select --install"
    return 0
  fi
  xcode-select --install || true
  echo "Complete the Xcode CLT installer dialog, then rerun setup."
}

install_brew() {
  if command -v brew >/dev/null 2>&1; then
    echo "Homebrew already installed."
    return 0
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "Would install Homebrew from https://brew.sh/"
    return 0
  fi
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
}

install_python() {
  if command -v python3 >/dev/null 2>&1; then
    echo "python3 already available."
    return 0
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "Would install python via brew"
    return 0
  fi
  if ! command -v brew >/dev/null 2>&1; then
    die "brew required to install python3"
  fi
  brew install python
}

setup_deps() {
  echo "Dependency check (TARGET_HOME=$TARGET_HOME):"
  local -a missing=()
  command -v rsync >/dev/null 2>&1 && echo "  [ok] rsync" || { echo "  [miss] rsync"; missing+=(clt); }
  command -v zsh >/dev/null 2>&1 && echo "  [ok] zsh" || echo "  [warn] zsh"
  command -v python3 >/dev/null 2>&1 && echo "  [ok] python3" || { echo "  [miss] python3"; missing+=(python); }
  command -v brew >/dev/null 2>&1 && echo "  [ok] brew" || { echo "  [miss] brew"; missing+=(brew); }
  have_clt && echo "  [ok] Xcode CLT" || { echo "  [miss] Xcode CLT"; missing+=(clt); }

  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "Dry-run only. Pass --run to install missing dependencies."
    return 0
  fi

  local do_clt=0 do_brew=0 do_python=0
  if [[ "$SETUP_ALL" -eq 1 ]]; then
    do_clt=1
    do_brew=1
    do_python=1
  fi
  [[ "$SETUP_INSTALL_CLT" -eq 1 ]] && do_clt=1
  [[ "$SETUP_INSTALL_BREW" -eq 1 ]] && do_brew=1
  [[ "$SETUP_INSTALL_PYTHON" -eq 1 ]] && do_python=1

  if [[ "$do_clt$do_brew$do_python" == "000" && -t 0 ]]; then
    echo
    read -r -p "Install missing dependencies? [y/N] " answer
    if [[ "$answer" =~ ^[Yy]$ ]]; then
      do_clt=1
      do_brew=1
      do_python=1
    fi
  fi

  [[ "$do_clt" -eq 1 ]] && install_clt
  [[ "$do_brew" -eq 1 ]] && install_brew
  [[ "$do_python" -eq 1 ]] && install_python
}

COMMAND="${1:-}"
if [[ -n "$COMMAND" ]]; then
  shift
fi

INIT_FORCE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --run) DRY_RUN=0 ;;
    --overwrite) OVERWRITE=1 ;;
    --force) INIT_FORCE=1 ;;
    --setup) RUN_SETUP=1 ;;
    --all) SETUP_ALL=1 ;;
    --install-clt) SETUP_INSTALL_CLT=1 ;;
    --install-brew) SETUP_INSTALL_BREW=1 ;;
    --install-python) SETUP_INSTALL_PYTHON=1 ;;
    --backup-dir)
      shift
      BACKUP_DIR_ARG="${1:-}"
      [[ -n "$BACKUP_DIR_ARG" ]] || die "--backup-dir requires a path"
      PROMPT_BACKUP_DEST_EFFECTIVE=0
      ;;
    --only)
      shift
      ONLY_CATEGORIES="${1:-}"
      [[ -n "$ONLY_CATEGORIES" ]] || die "--only requires categories"
      ;;
    --no-prompt-dest) PROMPT_BACKUP_DEST_EFFECTIVE=0 ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown argument: $1" ;;
  esac
  shift
done

case "$COMMAND" in
  init)
    cmd_init
    exit 0
    ;;
  validate|list|setup|backup-data|restore-data|backup-brew|restore-brew|backup-apps|restore-apps|backup-all|restore-all)
    resolve_config_file
  ;;
  ""|-h|--help)
    usage
    exit 0
    ;;
  *)
    die "Unknown command: $COMMAND"
    ;;
esac

if [[ "$COMMAND" != "init" ]]; then
  require_config
fi

if is_backup_root_dir "$SCRIPT_DIR"; then
  BACKUP_BASE="$SCRIPT_DIR"
  init_paths_from_backup_base
elif [[ "$COMMAND" == backup-* ]]; then
  BACKUP_BASE=""
  DATA_BACKUP_ROOT=""
  APP_BACKUP_ROOT=""
  BREW_BACKUP_ROOT=""
else
  BACKUP_BASE="${BACKUP_BASE:-$SCRIPT_DIR}"
  init_paths_from_backup_base
fi

if [[ -f "$BACKUP_BASE/config/backup_config.sh" ]]; then
  CONFIG_FILE="$BACKUP_BASE/config/backup_config.sh"
  # shellcheck disable=SC1090
  source "$CONFIG_FILE"
  TARGET_HOME="${TARGET_HOME:-$HOME}"
fi

case "$COMMAND" in
  validate) cmd_validate ;;
  list) print_list ;;
  setup) setup_deps ;;
  backup-data) backup_data ;;
  restore-data) restore_data ;;
  backup-brew) backup_brew ;;
  restore-brew) restore_brew ;;
  backup-apps) backup_apps ;;
  restore-apps) restore_apps ;;
  backup-all)
    if only_allows data || [[ -z "$ONLY_CATEGORIES" ]]; then backup_data; fi
    if only_allows brew || [[ -z "$ONLY_CATEGORIES" ]]; then backup_brew; fi
    if only_allows apps || [[ -z "$ONLY_CATEGORIES" ]]; then backup_apps; fi
    ;;
  restore-all)
    [[ "$RUN_SETUP" -eq 1 ]] && setup_deps
    if only_allows data || [[ -z "$ONLY_CATEGORIES" ]]; then restore_data; fi
    if only_allows brew || [[ -z "$ONLY_CATEGORIES" ]]; then restore_brew; fi
    if only_allows apps || [[ -z "$ONLY_CATEGORIES" ]]; then restore_apps; fi
    ;;
esac
