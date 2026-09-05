#!/bin/sh
# gitlab.sh: FreeBSD 上安装 GitLab CE 19.x（pkg 二进制包，官方源直连）
# 依据: https://gitlab.com/mfechner/freebsd-gitlab-docu/blob/master/install/19.2-freebsd.md
# 背景: 官方 .deb 托管在 GCS 被墙；FreeBSD 官方 pkg 源实测直连 4.8MB/s，
#       gitlab-ce 19.2.4 包完备（112MB），无需 self-compiled。
# 环境: FreeBSD 14 + PostgreSQL 17 + Redis(unix socket) + Nginx
set -eu

# FreeBSD sshd 默认 PATH 不含 /usr/local（pkg 安装的命令都在这）
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT_PW="${GITLAB_ROOT_PASSWORD:-DevOps@2026}"
GITLAB_HOST="gitlab.local"
GITLAB_DIR="/usr/local/www/gitlab"

echo ">>> [gitlab] ============ FreeBSD 安装 GitLab CE ============"
echo ">>> [gitlab] 版本: gitlab-ce 19.2.4 | PG 18 | Redis 8 | Nginx"

# ---------- 1. 安装包 ----------
echo ">>> [gitlab] 安装 gitlab-ce + postgresql18 + nginx（官方源，依赖自动解析）"
env ASSUME_ALWAYS_YES=YES pkg install -y gitlab-ce postgresql18-server postgresql18-contrib nginx
env ASSUME_ALWAYS_YES=YES pkg install -y ca_root_nss || true

echo ">>> [gitlab] 已安装包版本:"
pkg info -E "gitlab-ce|postgresql18-server|redis|nginx|node|yarn" 2>/dev/null || true

# ---------- 2. PostgreSQL ----------
echo ">>> [gitlab] 初始化 PostgreSQL 18"
sysrc postgresql_enable=YES
service postgresql initdb
service postgresql start

PG="/usr/local/bin/psql"
echo ">>> [gitlab] 创建 git 用户与 gitlabhq_production 数据库"
$PG -U postgres -d template1 -c "CREATE USER git CREATEDB SUPERUSER PASSWORD 'gitlabpass';"
$PG -U postgres -d template1 -c "CREATE DATABASE gitlabhq_production OWNER git;"
$PG -U postgres -d gitlabhq_production -c "CREATE EXTENSION IF NOT EXISTS pg_trgm;"
$PG -U postgres -d gitlabhq_production -c "CREATE EXTENSION IF NOT EXISTS btree_gist;"
$PG -U postgres -d gitlabhq_production -c "CREATE EXTENSION IF NOT EXISTS plpgsql;"
$PG -U postgres -c "ALTER SYSTEM SET max_connections TO '200';"
service postgresql restart
$PG -U postgres -c "show max_connections;"

# ---------- 3. Redis (unix socket) ----------
echo ">>> [gitlab] 配置 Redis unix socket"
mkdir -p /var/run/redis
chown redis:redis /var/run/redis
sysrc redis_enable=YES
echo 'unixsocket /var/run/redis/redis.sock' >> /usr/local/etc/redis.conf
echo 'unixsocketperm 770' >> /usr/local/etc/redis.conf
service redis start
pw groupmod redis -m git

# ---------- 4. git 用户全局配置与目录 ----------
echo ">>> [gitlab] git 用户全局 git 配置"
su -l git -c "git config --global core.autocrlf input"
su -l git -c "git config --global gc.auto 0"
su -l git -c "git config --global repack.writeBitmaps true"
su -l git -c "git config --global receive.advertisePushOptions true"
su -l git -c "git config --global core.fsync objects,derived-metadata,reference"
su -l git -c "mkdir -p /usr/local/git/.ssh"
su -l git -c "mkdir -p /usr/local/git/repositories"
chown git /usr/local/git/repositories
chgrp git /usr/local/git/repositories
chmod 2770 /usr/local/git/repositories

# ---------- 5. GitLab 配置 (gitlab.yml / gitlab-shell) ----------
echo ">>> [gitlab] 配置 gitlab.yml: host=$GITLAB_HOST"
cd "$GITLAB_DIR"
sed -i '' "s|gitlab.example.com|$GITLAB_HOST|g" config/gitlab.yml
grep -n "host:" config/gitlab.yml | head -5

echo ">>> [gitlab] database.yml 数据库密码对齐 (secure password -> gitlabpass)"
sed -i '' 's/secure password/gitlabpass/g' config/database.yml
grep -n "password" config/database.yml | head -5

echo ">>> [gitlab] 配置 gitlab-shell config.yml"
sed -i '' "s|gitlab.example.com|$GITLAB_HOST|g" config/gitlab-shell/config.yml 2>/dev/null || true

# 按内存调整 puma workers（4GB -> 3 workers）
NCORES=$(sysctl -n hw.ncpu)
WORKERS=$(( NCORES > 3 ? 3 : NCORES ))
echo ">>> [gitlab] puma workers = $WORKERS (cpu=$NCORES)"

# ---------- 6. 数据库初始化 (rake gitlab:setup) ----------
echo ">>> [gitlab] 初始化数据库 (rake gitlab:setup, root 密码=$ROOT_PW)"
chown git /usr/local/share/gitlab-shell
printf 'yes\n' | su -l git -c "cd $GITLAB_DIR && rake gitlab:setup RAILS_ENV=production GITLAB_ROOT_PASSWORD=$ROOT_PW" || true
chown root /usr/local/share/gitlab-shell

echo ">>> [gitlab] 环境信息检查"
su -l git -c "cd $GITLAB_DIR && rake gitlab:env:info RAILS_ENV=production" || true

# ---------- 7. 前端 Assets 编译（耗时 15-40 分钟） ----------
echo ">>> [gitlab] 编译前端 assets（yarn install + rake gitlab:assets:compile，预计 15-40 分钟）"
su -l git -c "cd $GITLAB_DIR && yarn config set python /usr/local/bin/python3.12" || true
su -l git -c "cd $GITLAB_DIR && yarn install --production --pure-lockfile --ignore-optional" || true
su -l git -c "cd $GITLAB_DIR && RAILS_ENV=production NODE_ENV=production USE_DB=false SKIP_STORAGE_VALIDATION=true bundle exec rake gitlab:assets:compile" || true

# ---------- 8. Nginx 配置（先配置不启动，等 gitlab workhorse socket 就绪） ----------
echo ">>> [gitlab] 配置 Nginx"
sed -i '' "s/YOUR_SERVER_FQDN/$GITLAB_HOST/g" "$GITLAB_DIR/lib/support/nginx/gitlab"
# nginx.conf 的 http 块注入 gitlab site
grep -q "lib/support/nginx/gitlab" /usr/local/etc/nginx/nginx.conf || \
  sed -i '' '/^http {/a\
    include /usr/local/www/gitlab/lib/support/nginx/gitlab;
' /usr/local/etc/nginx/nginx.conf
sysrc nginx_enable=YES
nginx -t

# ---------- 9. 回收 git 超级权限并启动 GitLab ----------
echo ">>> [gitlab] 回收 git 数据库超级权限"
$PG -U postgres -d template1 -c "ALTER USER git WITH NOSUPERUSER;" || true

echo ">>> [gitlab] 启动 GitLab 全套服务（puma/sidekiq/gitaly/workhorse）"
sysrc gitlab_enable=YES
service gitlab start || true

echo ">>> [gitlab] 启动 Nginx（workhorse socket 已就绪）"
service nginx start || true

# ---------- 10. 验证 ----------
echo ">>> [gitlab] 等待 Web 就绪 (http://$GITLAB_HOST)"
for i in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 http://localhost/-/health 2>/dev/null || true)
  echo "    ... 第 ${i} 次探测: HTTP $code"
  if [ "$code" = "200" ] || [ "$code" = "302" ]; then
    echo ">>> [gitlab] Web 就绪!"
    break
  fi
  sleep 15
done

echo ">>> [gitlab] gitlab:check 全面体检"
su -l git -c "cd $GITLAB_DIR && rake gitlab:check RAILS_ENV=production SANITIZE=true" || true

echo ">>> [gitlab] 完成: http://$GITLAB_HOST (root / $ROOT_PW)"
echo ">>> [gitlab] 服务管理: service gitlab start|stop|status"

# ---------- 11. 自愈机制（gitlab_wait 调优 + 开机看门狗） ----------
# 背景：gitlab rc 默认 gitlab_wait=120s，但每次启动 gitlab_init 会 rm Gemfile.lock +
#       bundle install --local + puma 单进程预载(~35-117s)，冷启动/强停恢复时易超时，
#       导致 puma 未就绪、nginx 卡 "Waiting for GitLab to boot"。
# 方案：
#   1) gitlab_wait=300 —— rc 等待 5 分钟（根因修复，可随 pkg 升级保留，在 /etc/rc.conf）
#   2) gitlab-heal 看门狗 —— 开机后台轮询 http://127.0.0.1/，puma 缺失且无启动进程在跑时
#      幂等执行 service gitlab start（只补拉起缺失组件），最长守护 15 分钟（兜底）
echo ">>> [gitlab] 安装自愈机制（gitlab_wait=300 + gitlab-heal 看门狗）"
install -m 755 /dev/stdin /usr/local/bin/gitlab-heal-watchdog.sh <<'WDSH'
#!/bin/sh
LOG=/var/log/gitlab-heal.log
END=$(( $(date +%s) + 900 ))
GRACE=90
next_log=0
attempt_at=0
echo "$(date '+%F %T') watchdog start (pid $$)" >> $LOG
sleep $GRACE
# E40(2026-09-05): ntpd 曾停摆未随 boot 自启 → 5.8h 漂移 23min，打乱 CI 时间线。
# boot 后守护一次：rc.conf 已配 ntpd_enable=YES + ntpd_flags=-g，此处兜底拉起(幂等)。
if ! pgrep -x ntpd >/dev/null 2>&1; then
    echo "$(date '+%F %T') ntpd not running, starting" >> $LOG
    service ntpd start >> $LOG 2>&1
fi
while [ "$(date +%s)" -lt "$END" ]; do
    code=$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1/ 2>/dev/null)
    if [ "$code" = "200" ] || [ "$code" = "302" ]; then
        echo "$(date '+%F %T') OK http=$code, gitlab healthy" >> $LOG
        exit 0
    fi
    now=$(date +%s)
    if pgrep -f 'rc\.d/gitlab|bundle install|bin/web start' >/dev/null 2>&1; then
        if [ $(( now - next_log )) -ge 60 ]; then
            echo "$(date '+%F %T') gitlab start still in progress, waiting" >> $LOG
            next_log=$now
        fi
        sleep 45
        continue
    fi
    if [ $(( now - attempt_at )) -ge 120 ]; then
        echo "$(date '+%F %T') puma down, running: service gitlab start" >> $LOG
        service gitlab start >> $LOG 2>&1
        attempt_at=$(date +%s)
    fi
    sleep 30
done
echo "$(date '+%F %T') TIMEOUT: gitlab still unhealthy after 15min" >> $LOG
exit 1
WDSH
chmod 755 /usr/local/bin/gitlab-heal-watchdog.sh

install -m 755 /dev/stdin /usr/local/etc/rc.d/gitlab-heal <<'RCHEAL'
#!/bin/sh
# PROVIDE: gitlab-heal
# REQUIRE: LOGIN postgresql redis
# KEYWORD: nojail
. /etc/rc.subr
name=gitlab_heal
rcvar=gitlab_heal_enable
start_cmd="gitlab_heal_start"
stop_cmd=":"
gitlab_heal_start()
{
    echo "Starting gitlab-heal watchdog (background)"
    nohup /usr/local/bin/gitlab-heal-watchdog.sh >/dev/null 2>&1 &
}
load_rc_config $name
run_rc_command "$1"
RCHEAL
chmod 755 /usr/local/etc/rc.d/gitlab-heal

sysrc gitlab_wait=300
sysrc gitlab_heal_enable=YES
echo ">>> [gitlab] 自愈机制安装完成：gitlab_wait=$(sysrc -n gitlab_wait) gitlab_heal_enable=$(sysrc -n gitlab_heal_enable)"

# ---------- 11b. E41(2026-09-05): ntpd 长期守护 + panic 禁自杀 ----------
# 背景：E40 watchdog 只守 boot 后 15min。运行中 peer 失联(16:20 no peer) →
#       offset 超 panic 阈值(16:30) → ntpd 自杀退出 → 88min 自由漂(打乱 CI)。
# 两层修复：
#   1) ntp.conf tinker panic 0 —— 禁运行中自杀，允许大步 step 自愈（虚拟时钟
#      漂移源在 guest 侧，peer 可靠时大步校正安全）
#   2) ntpd-guard cron */5 —— 进程消失/启动失败兜底拉起（覆盖 E40 15min 窗口外）
echo ">>> [gitlab] E41: ntpd panic 禁自杀 + cron 长期守护"
grep -q '^tinker panic' /etc/ntp.conf || sed -i '' '2i\
tinker panic 0
' /etc/ntp.conf
install -m 755 /dev/stdin /usr/local/bin/ntpd-guard.sh <<'GUARDSH'
#!/bin/sh
# 2026-09-05 E41: ntpd 长期守护（cron 每 5 分钟）。
if ! pgrep -x ntpd > /dev/null 2>&1; then
    echo "$(date '+%F %T') ntpd not running, starting" >> /var/log/ntpd-guard.log
    service ntpd start
fi
GUARDSH
grep -q ntpd-guard /etc/crontab || echo '*/5 * * * * root /usr/local/bin/ntpd-guard.sh' >> /etc/crontab
service ntpd restart >/dev/null 2>&1 || true
echo ">>> [gitlab] E41 完成: $(grep -c '^tinker panic' /etc/ntp.conf) panic-line, cron=$(grep -c ntpd-guard /etc/crontab)"
