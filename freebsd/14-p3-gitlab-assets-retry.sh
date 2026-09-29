#!/bin/sh
# =============================================================================
# 14-p3-gitlab-assets-retry.sh —— 资产编译重试（OOM 修复版）
#
# 首次编译失败：webpack 默认 4 路并行 + 同时跑 PG/redis/nginx ⇒ 8GB 内存被顶爆，
# 内核 OOM killer 发 SIGKILL（kernel: pid NNN (node) was killed: failed to reclaim memory）。
#
# 修复：
#   1. 编译期间停掉 postgresql / redis（USE_DB=false，assets:compile 不需要它们）
#   2. WEBPACK_COMPILE_CONCURRENCY=1（单 worker，峰值内存大降）
#   3. NODE_OPTIONS=--max-old-space-size=2048（JS 堆上限收紧）
# 调用：doas sh /root/14-p3-gitlab-assets-retry.sh
# =============================================================================
set -e

GL=/usr/local/www/gitlab
LOG=/var/log/p3-assets2.log

echo "$(date) [assets2] 停 PG/redis 释放内存" | tee -a "$LOG"
doas service postgresql stop 2>&1 | tee -a "$LOG"
doas service redis stop 2>&1 | tee -a "$LOG"

echo "$(date) [assets2] 单 worker 重跑 assets:compile (heap=8192, no sourcemaps)" | tee -a "$LOG"
doas -u git sh -c "cd $GL && RAILS_ENV=production NODE_ENV=production USE_DB=false SKIP_STORAGE_VALIDATION=true DISABLE_SOURCEMAPS=1 WEBPACK_COMPILE_CONCURRENCY=1 NODE_OPTIONS=--max-old-space-size=8192 bundle exec rake gitlab:assets:compile" 2>&1 | tail -40 | tee -a "$LOG"

echo "$(date) [assets2] DONE" | tee -a "$LOG"
