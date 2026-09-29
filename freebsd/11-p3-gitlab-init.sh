#!/bin/sh
# =============================================================================
# 11-p3-gitlab-init.sh —— P3 配置初始化：Redis + PostgreSQL + 目录 + 配置文件
#
# 依据：官方 FreeBSD GitLab 安装手册（mfechner）
#       https://gitlab.com/mfechner/freebsd-gitlab-docu/blob/master/install/19.4-freebsd.md
# 已在主机上落地副本：/root/gitlab-install-19.4.md
#
# 幂等 + 改前备份到 /root/bootstrap-backup-<ts>
# ★ 口令不落脚本（本仓会镜像到公网）：随机生成后写入主机 /root/.gitlab-dbpass(600)
#
# ★ 权限约定（E70 教训）：本机 ssh 登录用户是普通用户 iyxsh（wheel, doas nopass）。
#   直接 `su -m postgres` / `su -l git` 会卡在密码提示（非 root 切换其他用户需口令）。
#   故脚本内一律用 `doas -u postgres` / `doas -u git`（root 下亦可用，且更稳）。
#   脚本必须经 `doas sh /root/11-p3-gitlab-init.sh <step>` 调用。
#
# 用法：doas sh /root/11-p3-gitlab-init.sh [redis|db|dirs|config|verify|all]
# =============================================================================
set -e

TS=$(date +%Y%m%d-%H%M%S)
BK=/root/bootstrap-backup-$TS
GL=/usr/local/www/gitlab
mkdir -p "$BK"

# 以 postgres 身份跑 SQL 文件（避开层层引号转义；用 doas -u 而非 su，避免非 root 卡口令）
pq() { doas -u postgres psql "$1" -f "$2"; }

# --------------------------------------------------------------------------
# [1] Redis：unix socket + 开机自启 + git 加入 redis 组
# --------------------------------------------------------------------------
do_redis() {
    echo "== [1/4] Redis =="
    if ! grep -q '^unixsocket /var/run/redis/redis.sock' /usr/local/etc/redis.conf; then
        cp /usr/local/etc/redis.conf "$BK/redis.conf"
        printf 'unixsocket /var/run/redis/redis.sock\nunixsocketperm 770\n' \
            >> /usr/local/etc/redis.conf
        echo "redis.conf 已追加 unixsocket（备份于 $BK/redis.conf）"
    else
        echo "unixsocket 已配置，跳过"
    fi

    sysrc redis_enable=YES
    mkdir -p /var/run/redis
    chown redis:redis /var/run/redis
    service redis restart 2>/dev/null || service redis start
    pw groupmod redis -m git
    sleep 1
    [ -S /var/run/redis/redis.sock ] && echo "socket OK: /var/run/redis/redis.sock" \
        || echo "!! socket 未出现" >&2
    redis-cli ping 2>/dev/null || true
}

# --------------------------------------------------------------------------
# [2] PostgreSQL：角色 git + 库 + 扩展 + max_connections=200
#     ★ 版本决策：PG18（gitlab-ce 19.4.x 端口强制依赖 postgresql18-client，
#       与 PG17 的客户端/服务端文件冲突 ⇒ PG17 server 无法共存，已反转到 18，
#       与官方手册「我们用 18」一致；GitLab 19.x 官方矩阵支持 PG17/18）。
# --------------------------------------------------------------------------
do_db() {
    echo "== [2/4] PostgreSQL =="

    if [ ! -f /root/.gitlab-dbpass ]; then
        openssl rand -hex 24 > /root/.gitlab-dbpass
        chmod 600 /root/.gitlab-dbpass
    fi
    PW=$(cat /root/.gitlab-dbpass)

    cat > /tmp/p3-role.sql <<EOS
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'git') THEN
    CREATE USER git CREATEDB SUPERUSER PASSWORD '$PW';
  END IF;
END
\$\$;
EOS
    pq "-d template1" /tmp/p3-role.sql

    HASDB=$(doas -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='gitlabhq_production'")
    if [ "$HASDB" != "1" ]; then
        doas -u postgres psql -d template1 -c "CREATE DATABASE gitlabhq_production OWNER git;"
    else
        echo "库 gitlabhq_production 已存在，跳过"
    fi

    cat > /tmp/p3-ext.sql <<'EOS'
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE EXTENSION IF NOT EXISTS btree_gist;
CREATE EXTENSION IF NOT EXISTS plpgsql;
EOS
    pq "-d gitlabhq_production" /tmp/p3-ext.sql

    doas -u postgres psql -c "ALTER SYSTEM SET max_connections TO '200';"
    doas -u postgres psql -c "SELECT pg_reload_conf();"
    service postgresql restart
    sleep 2
    echo -n "max_connections = "
    doas -u postgres psql -tAc "show max_connections"
    echo -n "角色 git 存在 = "
    doas -u postgres psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='git'"
}

# --------------------------------------------------------------------------
# [3] git 用户全局配置 + 目录权限
# --------------------------------------------------------------------------
do_dirs() {
    echo "== [3/4] git 用户与目录 =="
    doas -u git git config --global core.autocrlf input
    doas -u git git config --global gc.auto 0
    doas -u git git config --global repack.writeBitmaps true
    doas -u git git config --global receive.advertisePushOptions true
    doas -u git git config --global core.fsync objects,derived-metadata,reference
    doas -u git mkdir -p /usr/local/git/.ssh
    doas -u git mkdir -p /usr/local/git/repositories
    chown git /usr/local/git/repositories
    chgrp git /usr/local/git/repositories
    chmod 2770 /usr/local/git/repositories
    echo "OK"
}

# --------------------------------------------------------------------------
# [4] 配置文件：database.yml / gitlab.yml（从 sample 生成，只改必要项）
#     ★ 自检修复：若已存在但口令仍是占位符 / host 仍是 localhost，则强制重生成。
# --------------------------------------------------------------------------
do_config() {
    echo "== [4/4] 配置文件 =="
    PW=$(cat /root/.gitlab-dbpass)

    # database.yml
    if [ ! -f "$GL/config/database.yml" ] || grep -q 'secure password' "$GL/config/database.yml"; then
        cp "$GL/config/database.yml.sample" "$GL/config/database.yml"
        sed -i '' "s/password: \"secure password\"/password: \"$PW\"/g" \
            "$GL/config/database.yml"
        echo "database.yml 已生成/修复并注入口令"
    else
        echo "database.yml 已存在且口令正确，跳过"
    fi

    # gitlab.yml（仅前 40 行的 production host 由 localhost 改 gitlab.local）
    if [ ! -f "$GL/config/gitlab.yml" ] || sed -n '1,40p' "$GL/config/gitlab.yml" | grep -q '^    host: localhost$'; then
        cp "$GL/config/gitlab.yml.sample" "$GL/config/gitlab.yml"
        sed -i '' '1,40s/^    host: localhost$/    host: gitlab.local/' \
            "$GL/config/gitlab.yml"
        echo "gitlab.yml 已生成/修复，host=gitlab.local"
    else
        echo "gitlab.yml 已存在且 host 正确，跳过"
    fi

    # 权限归属：GitLab 以 git 用户运行，配置须 git 可读
    chown git:git "$GL/config/database.yml" "$GL/config/gitlab.yml"
    chmod 640 "$GL/config/database.yml" "$GL/config/gitlab.yml"
}

do_verify() {
    echo "===== P3 初始化验收 ====="
    printf '%-26s ' "redis socket";  [ -S /var/run/redis/redis.sock ] && echo OK || echo MISSING
    printf '%-26s ' "redis_enable";   sysrc -n redis_enable
    printf '%-26s ' "git 在 redis 组"; id git | grep -o 'redis' || echo "不在"
    printf '%-26s ' "PG max_connections"; doas -u postgres psql -tAc "show max_connections"
    printf '%-26s ' "PG 角色 git";     doas -u postgres psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='git'"
    printf '%-26s ' "库 gitlabhq_production"; doas -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='gitlabhq_production'"
    printf '%-26s ' "扩展";            doas -u postgres psql -tAc "SELECT count(*) FROM pg_extension WHERE extname IN ('pg_trgm','btree_gist','plpgsql')"
    printf '%-26s ' "database.yml 口令"; grep -q 'secure password' "$GL/config/database.yml" && echo "!! 仍是占位符" || echo OK
    printf '%-26s ' "gitlab.yml host"; sed -n '1,40p' "$GL/config/gitlab.yml" | grep -q '^    host: gitlab.local$' && echo "gitlab.local" || echo "!! 仍非 gitlab.local"
    printf '%-26s ' "配置文件权限"; ls -l "$GL/config/database.yml" "$GL/config/gitlab.yml" | awk '{print $1,$3,$4}'
}

case "${1:-all}" in
    redis)  do_redis ;;
    db)     do_db ;;
    dirs)   do_dirs ;;
    config) do_config ;;
    verify) do_verify ;;
    all)    do_redis; do_db; do_dirs; do_config; do_verify ;;
    *)      echo "usage: $0 [redis|db|dirs|config|verify|all]" >&2; exit 2 ;;
esac
