#!/usr/bin/env bash
# ============================================================
# root 初始化（幂等）—— 由 wsl-entry.sh 以 root 调用
# 负责「普通用户权限够不到」的那部分：/etc 与 /usr/local 下的落盘
#
# ★ 设计前提：平台「需要时手动启动/关闭」，因此这里
#     - 不写 [boot] command
#     - 不 enable docker.service（避免随便开个 WSL 就把 4GB 栈拉起来）
#   开机/开终端都不会自动起栈；起栈只由 devops-start.cmd 触发。
# ============================================================
set -u
BASE=/home/lifan/devops
LOG=$BASE/root-setup.log
say() { printf '%s\n' "$*" | tee -a "$LOG"; }

say "===== $(date -Is) root-setup 开始 ====="

# 1) /etc/wsl.conf：只开 systemd，不配 boot command
cat > /etc/wsl.conf <<'WSLCONF'
[boot]
systemd=true

[interop]
enabled=true
appendWindowsPath=true
WSLCONF
say "[1] /etc/wsl.conf 已写入（systemd=true，无 boot command）"

# 2) 安装引导脚本
if [ -f "$BASE/devops-boot.sh" ]; then
  install -m 0755 "$BASE/devops-boot.sh" /usr/local/sbin/devops-boot.sh
  say "[2] /usr/local/sbin/devops-boot.sh 已安装 (0755)"
else
  say "[2] !! 缺少 $BASE/devops-boot.sh"
fi

# 3) docker daemon.json：保留镜像加速 + 加全局日志上限
mkdir -p /etc/docker
cat > /etc/docker/daemon.json <<'DAEMONJSON'
{
  "registry-mirrors": [
    "https://docker.m.daocloud.io",
    "https://docker.1ms.run",
    "https://docker.1panel.live"
  ],
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "20m",
    "max-file": "3"
  }
}
DAEMONJSON
say "[3] /etc/docker/daemon.json 已写入（默认日志上限 20m×3）"

# 4) ★ 关掉 docker/containerd 的开机自启（手动启停模式的必要条件）
if systemctl disable docker.service containerd.service >/dev/null 2>&1; then
  say "[4] docker.service / containerd.service 已 disable（改为手动启动）"
  say "    docker 当前 enabled 状态: docker=$(systemctl is-enabled docker 2>&1) containerd=$(systemctl is-enabled containerd 2>&1)"
else
  say "[4] !! systemctl disable 失败（systemd 是否在跑？）"
fi

# 5) 权限收敛
chmod 600 "$BASE/.env" 2>/dev/null && say "[5] .env -> 600"
chmod 600 "$BASE/platform-credentials.json" 2>/dev/null || true
chmod 600 "$BASE/data/gitlab/etc/gitlab-secrets.json" 2>/dev/null || true
chmod 600 "$BASE/runner/config.toml" 2>/dev/null || true

say "===== root-setup 结束 ====="
