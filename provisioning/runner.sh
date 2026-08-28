#!/usr/bin/env bash
# runner: test-linux 上安装 GitLab Runner（docker executor）
# 注意：registration token 需等 GitLab 创建完成后回填（P4 阶段配置）
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo ">>> [runner] 安装 GitLab Runner（清华镜像源）"
# 清华 TUNA gitlab-runner 镜像（避免 packages.gitlab.com 国内极慢）
curl -fsSL "https://mirrors.tuna.tsinghua.edu.cn/gitlab-runner/ubuntu/gitlab-runner.gpg.key" | gpg --dearmor -o /usr/share/keyrings/gitlab-runner.gpg 2>/dev/null || \
curl -fsSL "https://mirrors.tuna.tsinghua.edu.cn/gitlab-runner/ubuntu/gitlab-runner.gpg.key" | apt-key add - 2>/dev/null || true
echo "deb [signed-by=/usr/share/keyrings/gitlab-runner.gpg] https://mirrors.tuna.tsinghua.edu.cn/gitlab-runner/ubuntu/ jammy main" > /etc/apt/sources.list.d/gitlab-runner.list
apt-get update -y
apt-get install -y gitlab-runner

echo ">>> [runner] 安装 Docker（阿里云 docker-ce 源）"
apt-get install -y ca-certificates curl gnupg
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://mirrors.aliyun.com/docker-ce/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://mirrors.aliyun.com/docker-ce/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" > /etc/apt/sources.list.d/docker.list
apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin
mkdir -p /etc/docker
cat > /etc/docker/daemon.json <<'EOF'
{
  "registry-mirrors": ["https://docker.m.daocloud.io", "https://docker.1ms.run", "https://docker.xuanyuan.me"]
}
EOF
systemctl restart docker || true
usermod -aG docker gitlab-runner || true

# 占位注册：token 待 P4 阶段回填后重新 register
if [ -n "${GITLAB_RUNNER_TOKEN:-}" ]; then
  gitlab-runner register --non-interactive \
    --url "http://gitlab.local" \
    --token "${GITLAB_RUNNER_TOKEN}" \
    --executor "docker" \
    --docker-image "alpine:latest" \
    --docker-privileged true \
    --description "docker-runner" || true
else
  echo ">>> [runner] GITLAB_RUNNER_TOKEN 未设置，注册跳过（P4 阶段处理）"
fi

echo ">>> [runner] 完成，延迟应用静态 IP"
nohup bash -c "sleep 3; netplan apply" >/dev/null 2>&1 &
