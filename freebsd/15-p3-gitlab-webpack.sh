#!/bin/sh
# 重新编译 webpack 前端产物（FreeBSD 低配变通方案）
# 关键：NO_MINIFY=true 关闭 terser 压缩 => 不再派发 worker-farm 子进程
#       （此前 4 次失败均为 terser worker 叠加导致 OOM / SIGABRT / EPIPE）
# 幂等：可反复执行；产物落在 public/assets/webpack/{manifest.json,vue3_migration.json}
LOG=/var/log/p3-webpack.log
GL=/usr/local/www/gitlab

echo "$(date) [webpack] 停服释放内存（gitlab/pg/redis）" | tee -a "$LOG"
service gitlab stop      >/dev/null 2>&1 || true
service postgresql stop  >/dev/null 2>&1 || true
service redis stop       >/dev/null 2>&1 || true
sleep 2
swapinfo | tail -2 >> "$LOG" 2>&1 || true

echo "$(date) [webpack] 开始编译 (NO_MINIFY=true, heap=6144)" | tee -a "$LOG"
doas -u git sh -c "cd $GL && NODE_ENV=production NO_MINIFY=true NO_SOURCEMAPS=true NO_COMPRESSION=true NODE_OPTIONS=--max-old-space-size=6144 yarn webpack" 2>&1 | tail -40 | tee -a "$LOG"

echo "$(date) [webpack] 校验产物" | tee -a "$LOG"
ls -la "$GL/public/assets/webpack/manifest.json" "$GL/public/assets/webpack/vue3_migration.json" >> "$LOG" 2>&1 || echo "MANIFEST-MISSING" >> "$LOG"

echo "$(date) [webpack] 重启服务" | tee -a "$LOG"
service postgresql start >> "$LOG" 2>&1 || true
service redis start      >> "$LOG" 2>&1 || true
sleep 2
service gitlab start     >> "$LOG" 2>&1 || true
sleep 5
echo "$(date) [webpack] DONE" | tee -a "$LOG"
