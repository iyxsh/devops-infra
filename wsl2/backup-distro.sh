#!/usr/bin/env bash
# backup-distro.sh —— WSL2 DevOps 平台「全量备份」（wsl --export）
#
# 用途：把承载平台的 WSL2 发行版整体导出为 tar，便于**跨机复用 / 本机恢复**。
#       先优雅停容器（docker compose stop）→ wsl --shutdown → wsl --export（保证 DB 一致）。
# 归属：平台层资产 devops-infra/wsl2/。恢复步骤见同目录 BACKUP-RESTORE.md。
#
# 用法（在 **Windows git-bash** 或 cmd 的 bash 里跑）：
#   bash devops-infra/wsl2/backup-distro.sh
#
# 环境变量（皆可选）：
#   DISTRO=Ubuntu              发行版名
#   OUTROOT='E:\backups\wsl2'  备份根目录（Windows 路径）；实际落 <OUTROOT>\<YYYY-MM-DD>\
#   DEPLOY_DIR=/home/lifan/devops  compose 部署目录（发行版内路径）
#   SKIP_STOP=1                跳过 docker compose stop（不推荐）
#   SKIP_SHUTDOWN=1            跳过 wsl --shutdown（不推荐）
#
# ★ 备份期间 WSL 会被关闭；脚本结束时不自动拉起（平台本就是手动启停）。
# ★ 目标盘需 ≥70GB 空闲（发行版实际占用约 64GB，tar 大小随内容浮动）。
set -euo pipefail
export MSYS_NO_PATHCONV=1

DISTRO="${DISTRO:-Ubuntu}"
OUTROOT="${OUTROOT:-E:\\backups\\wsl2}"
DEPLOY_DIR="${DEPLOY_DIR:-/home/lifan/devops}"
TS="$(date +%F)"
NAME="ubuntu-devops-${TS}"
TAR_WIN="${OUTROOT}\\${TS}\\${NAME}.tar"

# Windows 路径 → MSYS/Unix 路径（仅本脚本用于 mkdir / ls / 校验）
to_unix() { printf '%s' "$1" | sed -E 's#^([A-Za-z]):\\#/\L\1/#; s#\\#/#g'; }
OUTDIR_UNIX="$(to_unix "${TAR_WIN%\\*}")"
TAR_UNIX="$(to_unix "$TAR_WIN")"

echo "============================================================"
echo " WSL2 DevOps 平台全量备份"
echo "   发行版  : $DISTRO"
echo "   部署目录: $DEPLOY_DIR"
echo "   目标文件: $TAR_WIN"
echo "============================================================"
mkdir -p "$OUTDIR_UNIX"

if [ "${SKIP_STOP:-0}" != "1" ]; then
  echo "[1/3] 优雅停止容器 (docker compose stop) ..."
  wsl.exe -d "$DISTRO" -u root --exec /usr/bin/bash -lc "cd '$DEPLOY_DIR' && /usr/bin/docker compose stop" 2>&1 | tr -d '\0' || true
else
  echo "[1/3] 跳过 docker compose stop (SKIP_STOP=1)"
fi

if [ "${SKIP_SHUTDOWN:-0}" != "1" ]; then
  echo "[2/3] 关闭 WSL 虚拟机 (wsl --shutdown) ..."
  wsl.exe --shutdown 2>&1 | tr -d '\0' || true
  sleep 3
else
  echo "[2/3] 跳过 wsl --shutdown (SKIP_SHUTDOWN=1)"
fi

echo "[3/3] 导出发行版 (wsl --export) ..."
START=$(date +%s)
wsl.exe --export "$DISTRO" "$TAR_WIN"
END=$(date +%s)
echo "导出完成，用时 $((END - START))s"

echo "--- 产物 ---"
ls -lh "$TAR_UNIX"
echo "提示：RESTORE.md 请从 devops-infra/wsl2/ 复制到备份目录；恢复见 BACKUP-RESTORE.md。"
echo "当前 WSL 状态："
wsl.exe -l -v 2>&1 | tr -d '\0'
