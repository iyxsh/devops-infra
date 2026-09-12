#!/usr/bin/env bash
# n8n: Docker 方式安装 n8n
# ---------------------------------------------------------------------------
# 安全加固（2026-09-12，见 docs/N8N-INTEGRATION-PLAN.md §P0-a）：
#   1) N8N_ENCRYPTION_KEY 改为强随机（openssl rand -hex 32）且持久化到
#      /opt/n8n/.env（600），容器经 env_file 读取；重复执行不覆盖。
#      为什么：该 key 加密 n8n 存储的凭据，必须有熵且**永不丢失**（丢失 =
#      已存凭据不可解密）。旧版写死 "…-change-me" 占位符，既弱又易被误改。
#   2) EXECUTIONS_DATA_PRUNE + MAX_AGE=168h —— 防止 execution 表无限膨胀
#      （2G 内存 VM 上 SQLite 无节流会持续吃盘）。
#   3) N8N_DIAGNOSTICS_ENABLED=false —— 关闭遥测外发。
#   4) WEBHOOK_URL/EDITOR_BASE_URL 指向 guest 静态 IP，保证 webhook 回显地址
#      与 GitLab 实际调用地址一致（GitLab hook 填的是 192.168.77.11:5678）。
# ---------------------------------------------------------------------------
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo ">>> [n8n] 安装 Docker（阿里云 docker-ce 镜像源）"
apt-get update -y
apt-get install -y ca-certificates curl gnupg openssl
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

# --- 加密密钥：强随机 + 持久化（幂等，重复 provision 不覆盖）---------------
N8N_ENV_FILE=/opt/n8n/.env
if [ ! -f "$N8N_ENV_FILE" ] || ! grep -q '^N8N_ENCRYPTION_KEY=' "$N8N_ENV_FILE"; then
  umask 077
  echo "N8N_ENCRYPTION_KEY=$(openssl rand -hex 32)" > "$N8N_ENV_FILE"
  echo "    [n8n] 已生成新的 N8N_ENCRYPTION_KEY → $N8N_ENV_FILE"
else
  echo "    [n8n] 复用既有 N8N_ENCRYPTION_KEY（$N8N_ENV_FILE）"
fi
chmod 600 "$N8N_ENV_FILE"

cat > /opt/n8n/docker-compose.yml <<'EOF'
services:
  n8n:
    image: n8nio/n8n:latest
    container_name: n8n
    restart: unless-stopped
    ports:
      - "5678:5678"
    # 密钥经独立 env_file 注入（600 权限），不落进本仓库的模板文件
    env_file:
      - /opt/n8n/.env
    environment:
      - N8N_HOST=n8n.local
      - N8N_PORT=5678
      - N8N_PROTOCOL=http
      - N8N_SECURE_COOKIE=false
      # webhook / 编辑器回显地址 = GitLab hook 实际调用地址（guest 静态 IP）
      - WEBHOOK_URL=http://192.168.77.11:5678/
      - N8N_EDITOR_BASE_URL=http://192.168.77.11:5678
      - GENERIC_TIMEZONE=Asia/Shanghai
      - TZ=Asia/Shanghai
      # 关闭遥测与版本/模板外发（私有实例，减少不必要出网）
      - N8N_DIAGNOSTICS_ENABLED=false
      - N8N_VERSION_NOTIFICATIONS_ENABLED=false
      - N8N_TEMPLATES_ENABLED=false
      # 执行记录治理：保留 7 天、上限 5000 条，防 SQLite 膨胀
      - EXECUTIONS_DATA_PRUNE=true
      - EXECUTIONS_DATA_MAX_AGE=168
      - EXECUTIONS_DATA_PRUNE_MAX_COUNT=5000
    volumes:
      - /opt/n8n/data:/home/node/.n8n
EOF
cd /opt/n8n
docker compose up -d

echo ">>> [n8n] 完成，延迟应用静态 IP"
nohup bash -c "sleep 3; netplan apply" >/dev/null 2>&1 &
