#!/usr/bin/env bash
# n8n: Docker 方式安装 n8n
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo ">>> [n8n] 安装 Docker（阿里云 docker-ce 镜像源）"
apt-get update -y
apt-get install -y ca-certificates curl gnupg
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://mirrors.aliyun.com/docker-ce/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://mirrors.aliyun.com/docker-ce/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" > /etc/apt/sources.list.d/docker.list
apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin

echo ">>> [n8n] 配置 Docker Hub 镜像加速器"
mkdir -p /etc/docker
cat > /etc/docker/daemon.json <<'EOF'
{
  "registry-mirrors": ["https://docker.m.daocloud.io", "https://docker.1ms.run", "https://docker.xuanyuan.me"]
}
EOF
systemctl restart docker || true

echo ">>> [n8n] 部署 n8n 容器"
mkdir -p /opt/n8n/data
cat > /opt/n8n/docker-compose.yml <<'EOF'
services:
  n8n:
    image: n8nio/n8n:latest
    container_name: n8n
    restart: unless-stopped
    ports:
      - "5678:5678"
    environment:
      - N8N_HOST=n8n.local
      - N8N_PORT=5678
      - N8N_PROTOCOL=http
      - N8N_SECURE_COOKIE=false
      - N8N_ENCRYPTION_KEY=devops-n8n-local-encrypt-key-change-me
      - GENERIC_TIMEZONE=Asia/Shanghai
      - TZ=Asia/Shanghai
    volumes:
      - /opt/n8n/data:/home/node/.n8n
EOF
cd /opt/n8n
docker compose up -d

echo ">>> [n8n] 完成，延迟应用静态 IP"
nohup bash -c "sleep 3; netplan apply" >/dev/null 2>&1 &
