#!/bin/sh
# =============================================================================
# 13-p3-gitlab-assets.sh —— P3 前端资产编译（包未带预编译资产，必须自编）
#
# 依据：官方 mfechner FreeBSD 安装手册 §4 资产编译段
# 前置：12-p3-gitlab-setup.sh（rake gitlab:setup）已完成
# 调用：doas sh /root/13-p3-gitlab-assets.sh
#
# ★ 内存保护：webpack 极耗内存，2C/8GB 上必须给 NODE 设上限，否则 OOM 被杀。
#   以 git 用户运行（资产要写回 gitlab 目录）。
# =============================================================================
set -e

GL=/usr/local/www/gitlab
LOG=/var/log/p3-assets.log
export NODE_OPTIONS="--max-old-space-size=3072"

echo "$(date) [assets] start" | tee -a "$LOG"

echo "$(date) [assets] yarn config set python" | tee -a "$LOG"
doas -u git sh -c "cd $GL && yarn config set python /usr/local/bin/python3.12" 2>&1 | tee -a "$LOG"

echo "$(date) [assets] yarn install" | tee -a "$LOG"
doas -u git sh -c "cd $GL && yarn install --production --pure-lockfile --ignore-optional" 2>&1 | tail -25 | tee -a "$LOG"

echo "$(date) [assets] infection_scanner" | tee -a "$LOG"
doas -u git sh -c "cd $GL && node scripts/frontend/infection_scanner/infection_scanner.mjs" 2>&1 | tail -5 | tee -a "$LOG"

echo "$(date) [assets] rake gitlab:assets:compile" | tee -a "$LOG"
doas -u git sh -c "cd $GL && RAILS_ENV=production NODE_ENV=production USE_DB=false SKIP_STORAGE_VALIDATION=true bundle exec rake gitlab:assets:compile" 2>&1 | tail -30 | tee -a "$LOG"

echo "$(date) [assets] DONE" | tee -a "$LOG"
