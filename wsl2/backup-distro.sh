#!/usr/bin/env bash
# backup-distro.sh —— WSL2 DevOps 平台「全量备份」（自包含：tar + 宿主侧文件 + 恢复手册）
#
# 用途：把承载平台的 WSL2 发行版整体导出为 tar，便于**跨机复用 / 本机恢复**。
#       先优雅停容器（docker compose stop）→ wsl --shutdown → wsl --export（保证 DB 一致）。
#       随后补齐 tar 之外的宿主机文件（host-side/）与恢复手册，使备份目录**自包含**。
# 归属：平台层资产 devops-infra/wsl2/。恢复步骤见同目录 BACKUP-RESTORE.md。
#
# 用法（在 **Windows git-bash** 里跑）：
#   bash devops-infra/wsl2/backup-distro.sh
#
# 环境变量（皆可选）：
#   DISTRO=Ubuntu              发行版名
#   OUTROOT='E:\backups\wsl2'  备份根目录（Windows 路径）；实际落 <OUTROOT>\<YYYY-MM-DD>\
#   DEPLOY_DIR=/home/lifan/devops  compose 部署目录（发行版内路径）
#   SKIP_STOP=1                跳过 docker compose stop（不推荐）
#   SKIP_SHUTDOWN=1            跳过 wsl --shutdown（不推荐）
#   SKIP_HOSTSIDE=1            不收集宿主侧文件（仅导 tar）
#   WITH_SECRETS=0             不把 .secrets/ 快照进 host-side/（默认 1=含，见 §凭据安全）
#
# ★ 备份期间 WSL 会被关闭；脚本结束时不自动拉起（平台本就是手动启停）。
# ★★ 实测坑：`wsl --export` 会**自行启动 VM 并保持 Running**（WSL 2.7.14.0）——
#    脚本已在导出后再 `wsl --shutdown` 一次，确保「备份完保持关闭」。SKIP_SHUTDOWN=1 会跳过这步。
# ★ 目标盘需 ≥70GB 空闲（本机 tar 实测 62GB / 61.74 GiB）。
# ★ host-side/secrets/ 含明文凭据；若备份会离开本机，务必加密或置 WITH_SECRETS=0。
set -euo pipefail
export MSYS_NO_PATHCONV=1

DISTRO="${DISTRO:-Ubuntu}"
OUTROOT="${OUTROOT:-E:\\backups\\wsl2}"
DEPLOY_DIR="${DEPLOY_DIR:-/home/lifan/devops}"
TS="$(date +%F)"
NAME="ubuntu-devops-${TS}"
TAR_WIN="${OUTROOT}\\${TS}\\${NAME}.tar"

REPO_WSL2="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SECRETS_SRC="$(cd "$REPO_WSL2/.." && pwd)/.secrets"

# Windows 路径 → MSYS/Unix 路径（仅本脚本用于 mkdir / ls / cp / 校验）
to_unix() { printf '%s' "$1" | sed -E 's#^([A-Za-z]):\\#/\L\1/#; s#\\#/#g'; }
OUTDIR_UNIX="$(to_unix "${TAR_WIN%\\*}")"
TAR_UNIX="$(to_unix "$TAR_WIN")"
WINHOME_UX="$(to_unix "${USERPROFILE:-C:\\Users\\${USERNAME:-pc}}")"

echo "============================================================"
echo " WSL2 DevOps 平台全量备份"
echo "   发行版  : $DISTRO"
echo "   部署目录: $DEPLOY_DIR"
echo "   目标文件: $TAR_WIN"
echo "============================================================"
mkdir -p "$OUTDIR_UNIX"

if [ "${SKIP_STOP:-0}" != "1" ]; then
  echo "[1/4] 优雅停止容器 (docker compose stop) ..."
  wsl.exe -d "$DISTRO" -u root --exec /usr/bin/bash -lc "cd '$DEPLOY_DIR' && /usr/bin/docker compose stop" 2>&1 | tr -d '\0' || true
else
  echo "[1/4] 跳过 docker compose stop (SKIP_STOP=1)"
fi

if [ "${SKIP_SHUTDOWN:-0}" != "1" ]; then
  echo "[2/4] 关闭 WSL 虚拟机 (wsl --shutdown) ..."
  wsl.exe --shutdown 2>&1 | tr -d '\0' || true
  sleep 3
else
  echo "[2/4] 跳过 wsl --shutdown (SKIP_SHUTDOWN=1)"
fi

echo "[3/4] 导出发行版 (wsl --export) ..."
START=$(date +%s)
wsl.exe --export "$DISTRO" "$TAR_WIN"
END=$(date +%s)
echo "导出完成，用时 $((END - START))s"

# ★ 实测：wsl --export 会自行启动 VM 并在结束后让它保持 Running。
#   若目标是「备份完保持关闭」，必须再 shutdown 一次。
if [ "${SKIP_SHUTDOWN:-0}" != "1" ]; then
  echo "[3b] 再关闭 VM (wsl --export 会自行拉起 VM) ..."
  wsl.exe --shutdown 2>&1 | tr -d '\0' || true
  sleep 5
fi

# ---------------------------------------------------------------- 宿主侧 + 手册
if [ "${SKIP_HOSTSIDE:-0}" != "1" ]; then
  echo "[4/4] 收集宿主侧文件 + 恢复手册 ..."
  HS="$OUTDIR_UNIX/host-side"
  mkdir -p "$HS/secrets"

  cp -f "$WINHOME_UX/.wslconfig"        "$HS/.wslconfig"        2>/dev/null || echo "  ! 未找到 $WINHOME_UX/.wslconfig"
  cp -f "$WINHOME_UX/devops-start.cmd"  "$HS/devops-start.cmd"  2>/dev/null || cp -f "$REPO_WSL2/devops-start.cmd" "$HS/" 2>/dev/null || true
  cp -f "$WINHOME_UX/devops-stop.cmd"   "$HS/devops-stop.cmd"   2>/dev/null || cp -f "$REPO_WSL2/devops-stop.cmd"  "$HS/" 2>/dev/null || true
  if [ -r /c/Windows/System32/drivers/etc/hosts ]; then
    /usr/bin/grep -iE 'gitlab\.local|n8n\.local' /c/Windows/System32/drivers/etc/hosts > "$HS/hosts-entries.txt" 2>/dev/null || true
  fi

  if [ "${WITH_SECRETS:-1}" = "1" ] && [ -d "$SECRETS_SRC" ]; then
    cp -rf "$SECRETS_SRC/." "$HS/secrets/" 2>/dev/null || true
  fi

  cat > "$HS/README.md" <<'HSDOC'
# 宿主侧文件（不包含在 distro tar 内）

`wsl --export` 只导出**发行版文件系统**；平台运行还依赖下列宿主侧文件，恢复时拷回即可。

| 文件 | 恢复到 | 说明 |
|---|---|---|
| `.wslconfig` | `C:\Users\<你>\.wslconfig` | WSL2 资源档（memory/processors/swap/autoMemoryReclaim）。**决定平台行为，必拷** |
| `devops-start.cmd` / `devops-stop.cmd` | `C:\Users\<你>\` | 平台启停 |
| `hosts-entries.txt` | 追加到 `C:\Windows\System32\drivers\etc\hosts`（需管理员） | gitlab.local / n8n.local → 127.0.0.1 |
| `secrets/` | 建议放回 `devops-infra\.secrets\` | 栈凭据与私钥（⚠️ 明文） |

## ⚠️ `secrets/` 是明文凭据

含明文 GitLab/n8n/atomgit/cnb 凭据与 SSH 私钥。若本备份会离开本机（U 盘 / 网盘 / 另一台机器）：

1. **加密**：`7z a -p -mhe=on <备份目录>.7z <备份目录>` 后删除明文目录；或
2. **移除**：`rm -rf secrets/`（凭据另存受控位置）；或
3. 接受现状（仅当目标盘本机独占、不外借、不同步云）。

> 另注：即使不含本目录，`ubuntu-devops-*.tar` 内的 GitLab 数据卷**本身也含全部仓库内容与用户口令散列**。
HSDOC

  # 恢复手册：仓库 canonical 文档复制为备份目录入口
  cp -f "$REPO_WSL2/BACKUP-RESTORE.md" "$OUTDIR_UNIX/RESTORE.md" 2>/dev/null || true

  # 顶层索引
  TARSZ="$(du -h "$TAR_UNIX" 2>/dev/null | cut -f1 || echo '?')"
  cat > "$OUTDIR_UNIX/README.md" <<IDX
# WSL2 DevOps 平台备份 —— ${TS}

一键恢复入口：**先读 [\`RESTORE.md\`](./RESTORE.md)**（完整步骤 + 校验清单）。

| 条目 | 大小 | 说明 |
|---|---|---|
| \`${NAME}.tar\` | ${TARSZ} | WSL2 发行版 \`${DISTRO}\` 全量导出（OS + docker 引擎 + 镜像/卷/构建缓存 + \`${DEPLOY_DIR}\`） |
| \`RESTORE.md\` | — | 恢复手册：\`wsl --import\`、宿主侧文件、启动与校验 |
| \`host-side/\` | — | tar 之外必需的宿主机文件（见其 \`README.md\`） |

### 恢复一句话版

\`\`\`powershell
wsl --import Ubuntu "D:\\WSL\\Ubuntu" "<备份目录>\\${NAME}.tar" --version 2
# 再按 RESTORE.md §二 恢复 host-side/ 与默认用户 ${DISTRO}
\`\`\`

> ⚠️ \`host-side/secrets/\` 是**明文凭据**；备份若离开本机请先加密或移除。
IDX
else
  echo "[4/4] 跳过宿主侧收集 (SKIP_HOSTSIDE=1)"
fi

echo "--- 产物 ---"
ls -lh "$TAR_UNIX"
ls -lh "$OUTDIR_UNIX"
echo "当前 WSL 状态："
wsl.exe -l -v 2>&1 | tr -d '\0'
