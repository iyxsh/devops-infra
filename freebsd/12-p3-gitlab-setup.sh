#!/bin/sh
# =============================================================================
# 12-p3-gitlab-setup.sh —— P3 应用装配：puma 调优 + rake gitlab:setup
#
# 依据：官方 mfechner FreeBSD 安装手册 §4 GitLab / gitlab:setup
# 前置：11-p3-gitlab-init.sh 的 redis|db|dirs|config 全部完成
# 调用：doas sh /root/12-p3-gitlab-setup.sh
#
# 权限约定：本机以 iyxsh(doas nopass) 登录，脚本一律 doas -u git / doas -u postgres，
#          禁止裸 su -m postgres / su -l git（非 root 切换会卡口令提示）。
# =============================================================================
set -e

GL=/usr/local/www/gitlab
TS=$(date +%Y%m%d-%H%M%S)
BK=/root/bootstrap-backup-$TS
mkdir -p "$BK"

# --------------------------------------------------------------------------
# [1] puma workers：2C/8GB 降到 2（默认 3 偏重）
# --------------------------------------------------------------------------
echo "== [1] puma 调优 =="
if grep -q '^workers 3$' "$GL/config/puma.rb"; then
    cp "$GL/config/puma.rb" "$BK/puma.rb"
    sed -i '' 's/^workers 3$/workers 2/' "$GL/config/puma.rb"
    echo "workers 3 -> 2"
else
    echo "workers 当前: $(grep -n '^workers' "$GL/config/puma.rb")"
fi

# --------------------------------------------------------------------------
# [2] gitlab-shell 在 setup 期间需 git 可写（建 symlink），完成后还原 root
# --------------------------------------------------------------------------
echo "== [2] gitlab-shell 权限放行 =="
chown git /usr/local/share/gitlab-shell

# --------------------------------------------------------------------------
# [3] 初始 root 口令：随机生成存主机 600，绝不入库
# --------------------------------------------------------------------------
echo "== [3] 生成初始 root 口令 =="
if [ ! -f /root/.gitlab-rootpass ]; then
    openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 20 > /root/.gitlab-rootpass
    chmod 600 /root/.gitlab-rootpass
fi
RP=$(cat /root/.gitlab-rootpass)

# --------------------------------------------------------------------------
# [4] rake gitlab:setup（建表 + seed + 初始 root）
#     gitlab:setup 在空库时不提示；为防万一仍喂 yes。
# --------------------------------------------------------------------------
echo "== [4] rake gitlab:setup RAILS_ENV=production =="
echo yes | doas -u git sh -c "cd $GL && RAILS_ENV=production bundle exec rake gitlab:setup GITLAB_ROOT_PASSWORD=$RP" 2>&1 | tail -40

# --------------------------------------------------------------------------
# [5] 还原 gitlab-shell 归属
# --------------------------------------------------------------------------
echo "== [5] 还原 gitlab-shell 归属 =="
chown root /usr/local/share/gitlab-shell

echo "SETUP DONE"
