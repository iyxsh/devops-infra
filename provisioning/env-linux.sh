#!/usr/bin/env bash
# env-linux: 环境机（开发/测试/生产 x Linux）
# 图形界面：桌面镜像自带 GNOME（gusztavvargadr/ubuntu-desktop-2204-lts）
# 远程访问：xrdp（RDP 远程桌面）+ Hyper-V VMConnect（控制台）
# 开发工具：docker / node 20 / python3 / git / ssh
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo ">>> [env-linux] 桌面已随镜像自带（GNOME），配置 xrdp 远程桌面"
apt-get update -y
apt-get install -y xrdp dbus-x11 xorgxrdp
usermod -aG ssl-cert vagrant
# 使用 Xorg 会话（比 Xvnc 兼容性更好）
sed -i 's/^#\?use_vsock=.*/use_vsock=false/' /etc/xrdp/xrdp.ini 2>/dev/null || true
sed -i 's/^#\?port=.*/port=3389/' /etc/xrdp/xrdp.ini 2>/dev/null || true
systemctl enable xrdp
systemctl restart xrdp

echo ">>> [env-linux] 基础工具"
apt-get install -y git curl wget vim net-tools openssh-server htop

echo ">>> [env-linux] 安装 Docker（阿里云 docker-ce 镜像源）"
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://mirrors.aliyun.com/docker-ce/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://mirrors.aliyun.com/docker-ce/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" > /etc/apt/sources.list.d/docker.list
apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin
usermod -aG docker vagrant
# Docker Hub 镜像加速器
mkdir -p /etc/docker
cat > /etc/docker/daemon.json <<'EOF'
{
  "registry-mirrors": ["https://docker.m.daocloud.io", "https://docker.1ms.run", "https://docker.xuanyuan.me"]
}
EOF
systemctl restart docker || true

echo ">>> [env-linux] 安装 Node.js 20 LTS（USTC nodesource 镜像）与 Python3"
curl -fsSL https://mirrors.ustc.edu.cn/nodesource/deb/setup_20.x | bash -
# setup 脚本生成的源指向官方 deb.nodesource.com，替换为 USTC 镜像
sed -i 's|deb.nodesource.com|mirrors.ustc.edu.cn/nodesource/deb|g' /etc/apt/sources.list.d/nodesource.list 2>/dev/null || true
apt-get update -y
apt-get install -y nodejs python3 python3-pip

echo ">>> [env-linux] 配置 pip 阿里云源"
pip3 config set global.index-url https://mirrors.aliyun.com/pypi/simple/

echo ">>> [env-linux] 完成，延迟应用静态 IP"
nohup bash -c "sleep 3; netplan apply" >/dev/null 2>&1 &
