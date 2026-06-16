# MacBackup 配置文件示例。可复制为 backup_config.sh 后编辑。
#
# 路径规则：
# - USER_/LIBRARY_/APP_SUPPORT_ 下为相对 TARGET_HOME 的路径（默认当前用户 $HOME）
# - APPS 为绝对路径（/Applications/xxx.app）
# - 删除数组中的某一行 = 不备份该项；BACKUP_*=0 = 关闭整类备份

# 恢复/备份时展开路径用的主目录，默认 $HOME。测试或特殊场景可用环境变量 TARGET_HOME 覆盖。
TARGET_HOME="${TARGET_HOME:-$HOME}"

# 用户主目录下的目录（按排除名单过滤后自动发现）与常见 dotfiles。backup-data 会逐项 rsync。
USER_RELATIVE_PATHS=(
  "Documents"
  "Desktop"
  "Downloads"
  ".ssh"
  ".zshrc"
)

# init 扫描 USER_RELATIVE_PATHS 时排除的一级目录名。
# 可按需增删；下次 init 会复用该列表。
USER_DISCOVERY_EXCLUDES=(
  ".Trash"
  ".cache"
  ".local/share/Trash"
  "Library"
)

# ~/Library 下系统级用户数据（偏好设置、字体、启动项等）。
LIBRARY_RELATIVE_PATHS=(
  "Library/Preferences"
  "Library/LaunchAgents"
)

# ~/Library/Application Support 下各应用数据。
# init 会扫描本机已安装应用对应目录，请删减不需要的项（体积可能很大）。
APP_SUPPORT_RELATIVE_PATHS=(
  "Library/Application Support/Cursor"
)

# 要备份的 .app，绝对路径。恢复时复制到 /Applications/。
APPS=(
  "/Applications/Cursor.app"
)

# rsync 排除规则（glob）。配合 EXCLUDE_DEV_ARTIFACTS 跳过 node_modules、DerivedData 等。
EXCLUDES=(
  "._*"
  ".AppleDouble/"
  ".DS_Store"
  ".cache/"
  ".build/"
  ".dart_tool/"
  ".gradle/"
  ".next/"
  ".nuxt/"
  ".parcel-cache/"
  ".pytest_cache/"
  ".turbo/"
  ".vite/"
  "node_modules/"
  "build/"
  "dist/"
  "out/"
  "target/"
  "DerivedData/"
  "cmake-build-debug/"
  "cmake-build-release/"
  "unpackage/"
  "*.log"
)

# 1=备份时应用 EXCLUDES（推荐，默认）；0=不排除，会备份 dev 产物（体积大）。
EXCLUDE_DEV_ARTIFACTS=1

# 类别总开关：1=启用，0=跳过该类。也可只用 backup-data / backup-apps 等子命令。
BACKUP_USER_PATHS=1
BACKUP_LIBRARY_PATHS=1
BACKUP_APP_SUPPORT=1
BACKUP_APPS=1
BACKUP_BREW=1

# 备份目的地：BACKUP_PARENT 为空则自动检测外置盘根目录；
# 实际目录名为 BACKUP_NAME_PREFIX_<日期>；PROMPT_BACKUP_DEST=1 时备份前交互确认。
BACKUP_PARENT=""
BACKUP_NAME_PREFIX="MAC_BACKUP"
PROMPT_BACKUP_DEST=1
