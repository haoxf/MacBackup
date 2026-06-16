# MacBackup

Mac 用户数据、应用程序与 Homebrew 的备份与恢复工具集。通过配置文件驱动，支持本机扫描生成清单、分项备份/恢复、断点续传，以及换机时的跨用户路径映射。

> **语言：** [English](README.md) · 中文（本文档）

## 组件

| 文件 | 作用 |
|------|------|
| `mac_backup_restore.sh` | 主入口：init、备份、恢复、依赖安装 |
| `macbackup_config.py` | 扫描本机并生成 `config/backup_config.sh` |
| `config/backup_config.sh` | 用户本地配置（由 `init` 生成，可手工编辑） |

## 前置依赖

- **备份机**：`bash`、`rsync`、`python3`
- **恢复机**：可先运行 `setup` 自动检测/安装 Xcode CLT、Homebrew、python3

## 快速开始

### 第一步：发现与定制

```bash
./mac_backup_restore.sh init
# 编辑 config/backup_config.sh：
# - 删除不需要的 App 或路径
# - 用 BACKUP_*=0 关闭整类备份
# - EXCLUDE_DEV_ARTIFACTS=1 表示备份时自动跳过 node_modules 等（默认开启）
./mac_backup_restore.sh list
```

### 第二步：备份

```bash
# 预览（dry-run，默认）
./mac_backup_restore.sh backup-all

# 正式备份：交互选择目的地，默认为外置盘根目录下 MAC_BACKUP_<日期>
./mac_backup_restore.sh backup-all --run

# 指定目录、跳过交互
./mac_backup_restore.sh backup-all --run --no-prompt-dest --backup-dir /Volumes/MyDisk/MAC_BACKUP_2026-06-16
```

备份完成后，目标目录结构如下（脚本与配置与数据同目录）：

```
/Volumes/MyDisk/MAC_BACKUP_2026-06-16/
├── mac_backup_restore.sh
├── macbackup_config.py
├── config/backup_config.sh
├── .macbackup-root
├── mac-backup-selected/
├── mac-backup-apps/
└── mac-backup-homebrew/
```

### 恢复（换机）

```bash
cd /Volumes/MyDisk/MAC_BACKUP_2026-06-16
./mac_backup_restore.sh setup --run
./mac_backup_restore.sh restore-all --run
```

恢复时读取**同目录下的** `config/backup_config.sh`，并将 `Users/<原用户名>/...` 映射到当前用户的 `$HOME`。

## 分项备份与恢复

按**类别**：

```bash
./mac_backup_restore.sh backup-data --run      # 用户数据
./mac_backup_restore.sh backup-brew --run      # Homebrew（Brewfile）
./mac_backup_restore.sh backup-apps --run      # 应用程序

./mac_backup_restore.sh restore-data --run
./mac_backup_restore.sh restore-brew --run
./mac_backup_restore.sh restore-apps --run [--overwrite]
```

组合类别：

```bash
./mac_backup_restore.sh backup-all --run --only data,apps
./mac_backup_restore.sh restore-all --run --only data,brew
```

按**配置项**删减：`init` 生成的列表中删除单行路径或 App，或将 `BACKUP_APPS=0` 等开关置 0。

## 断点续传

所有文件拷贝均通过 `rsync` 完成，并启用可恢复参数：

- `--partial`：保留中断的部分文件
- `--append` / `--append-verify`：续传未完成文件（按系统 rsync 能力自动选择）
- 较新版本 rsync 另启用 `--delay-updates`

恢复 App 时，若目标已存在，默认跳过；加 `--overwrite` 可继续/更新。

## 开发产物排除

默认 `EXCLUDE_DEV_ARTIFACTS=1`，备份时通过 `EXCLUDES` 跳过 `node_modules`、`DerivedData`、`build` 等可重建目录，不删除本机文件。可在配置中增删 `EXCLUDES` 条目，或设 `EXCLUDE_DEV_ARTIFACTS=0` 以完整备份（体积会显著增大）。

## 配置说明

路径使用**相对 `TARGET_HOME`**（默认 `$HOME`），不写死用户名：

```bash
USER_RELATIVE_PATHS=( "Documents" ".zshrc" "GoProjects" )
APPS=( "/Applications/Cursor.app" )
BACKUP_PARENT=""              # 空=自动检测外置盘；可写 /Volumes/MyDisk
BACKUP_NAME_PREFIX="MAC_BACKUP"
PROMPT_BACKUP_DEST=1          # 备份前交互确认目的地
```

## 本地测试

无需真实外置盘或全量备份，在临时目录模拟：

```bash
python3 -m unittest discover -s work -v
```

测试覆盖：配置生成、bash 语法、rsync 排除 `node_modules`、跨用户恢复、分项 `--only` 等。

## 注意事项

- `.ssh`、`Library/Keychains` 等含敏感信息，备份介质建议加密
- 恢复 Keychain 可能受 macOS 安全策略限制
- `Application Support` 体积可能很大，请在配置中删减不需要的项
- 默认不备份 `Library/Caches`；`init` 扫描 App Support 时会跳过明显缓存目录名
