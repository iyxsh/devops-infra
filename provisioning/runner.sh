#!/usr/bin/env bash
# runner: test-linux 上安装 GitLab Runner（docker executor）
# 注意：registration token 需等 GitLab 创建完成后回填（P4 阶段配置）
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo ">>> [runner] 安装 GitLab Runner"
curl -L "https://packages.gitlab.com/install/repositories/runner/gitlab-runner/script.deb.sh" | bash
apt-get install -y gitlab-runner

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
