#!/usr/bin/env bash
# ============================================================
# WSL 入口脚本（以 root 运行）—— Windows 计划任务 AIO-DevOps-WSL-Boot 调它
#   1) 首次运行做一次性 root 初始化（/etc/wsl.conf、/usr/local/sbin、daemon.json）
#   2) 之后每次都跑 devops-boot.sh（拉起 docker + compose 栈并落盘报告）
# ============================================================
set -u
BASE=/home/lifan/devops

if [ ! -f /etc/devops-root-setup.done ]; then
  if /usr/bin/bash "$BASE/wsl2-root-setup.sh"; then
    touch /etc/devops-root-setup.done
  fi
fi

exec /usr/bin/bash "$BASE/devops-boot.sh" "$@"
