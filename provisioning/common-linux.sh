#!/usr/bin/env bash
# 所有 Linux 虚拟机的公共配置：静态内网 IP + 默认路由 + 内部域名映射
# 单网卡架构：唯一网卡连 DevOps-Switch，静态 IP 192.168.77.x，
#             默认路由 via 192.168.77.1（宿主 NetNat）上外网。
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo ">>> [common] 配置静态内网 IP: ${MACHINE_IP}"

# 唯一网卡：取第一个非 lo 的接口（Hyper-V 单网卡，名称 eth0）
STATIC_IFACE=""
for iface in $(ls /sys/class/net); do
  [ "$iface" = "lo" ] && continue
  STATIC_IFACE="$iface"
  break
done

if [ -z "$STATIC_IFACE" ]; then
  echo "!!! [common] 未找到网卡，跳过网络配置"
else
  echo ">>> [common] 网卡: ${STATIC_IFACE}，配置 ${MACHINE_IP}/24，网关 ${GATEWAY}"
  cat > /etc/netplan/99-static.yaml <<EOF
network:
  version: 2
  ethernets:
    ${STATIC_IFACE}:
      addresses:
        - ${MACHINE_IP}/24
      routes:
        - to: 0.0.0.0/0
          via: ${GATEWAY}
      nameservers:
        addresses: [${DNS1}, ${DNS2}]
EOF
  # 立即应用：只动 IP/路由/DNS，SSH 会话（link-local 或同网段）不受影响。
  # 不立即 apply 会导致后续脚本（如 gitlab.sh 下载安装包）拿不到网络。
  netplan apply || echo "!!! [common] netplan apply 失败，将稍后重试"
fi

echo ">>> [common] 写入内部域名映射"
grep -q "gitlab.local" /etc/hosts || cat >> /etc/hosts <<'EOF'

# ---- DevOps 平台内部域名（固定 IP）----
192.168.77.10 gitlab.local
192.168.77.11 n8n.local
192.168.77.21 dev-linux.local
192.168.77.22 test-linux.local
192.168.77.23 prod-linux.local
192.168.77.31 dev-win.local
192.168.77.32 test-win.local
192.168.77.33 prod-win.local
EOF

echo ">>> [common] 切换 Ubuntu 软件源为阿里云镜像（国内加速）"
if [ -f /etc/apt/sources.list ]; then
  cp /etc/apt/sources.list /etc/apt/sources.list.bak 2>/dev/null || true
  cat > /etc/apt/sources.list <<'EOF'
deb https://mirrors.aliyun.com/ubuntu/ jammy main restricted universe multiverse
deb https://mirrors.aliyun.com/ubuntu/ jammy-updates main restricted universe multiverse
deb https://mirrors.aliyun.com/ubuntu/ jammy-backports main restricted universe multiverse
deb https://mirrors.aliyun.com/ubuntu/ jammy-security main restricted universe multiverse
EOF
  echo ">>> [common] 已写入阿里云镜像源（原配置备份: /etc/apt/sources.list.bak）"
fi

echo ">>> [common] 完成"
