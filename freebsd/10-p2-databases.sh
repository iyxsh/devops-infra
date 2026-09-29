#!/bin/sh
# =============================================================================
# 10-p2-databases.sh —— P2：PostgreSQL 17 server + nginx（FreeBSD 15.1 主机）
#
# 设计原则：
#   * 幂等（可重复执行，已做过的步骤跳过）
#   * 非破坏（改动前备份到 /root/bootstrap-backup-<ts>）
#   * 判据可测（pg_isready / nginx -t / zfs recordsize 三处硬判据）
#
# 用法（需 root）：doas sh /tmp/10-p2-databases.sh [pkg|zfs|pg|nginx|verify|all]
#
# ★ 版本决策依据（不要凭印象改）：
#   GitLab 19.x 官方支持矩阵 —— PostgreSQL 最低 17.x、最高 17.x
#   （PG16 在 19.0 被移除；PG18 未在支持矩阵内）。
#   FreeBSD port www/gitlab 只依赖 postgresql18-client（libpq），
#   **不指定服务端版本** ⇒ 服务端由管理员自选 ⇒ 选 17.11，与现网
#   WSL2 侧 postgres:17-alpine 同大版本，同步链路阻力最小。
# =============================================================================
set -e

TS=$(date +%Y%m%d-%H%M%S)
BK=/root/bootstrap-backup-$TS
PGDATA=/var/db/postgres/data17
PGVER=17

mkdir -p "$BK"

# --------------------------------------------------------------------------
# [1] 装包
# --------------------------------------------------------------------------
do_pkg() {
    echo "== [1/4] 装包 postgresql${PGVER}-server / contrib / nginx =="
    pkg install -y "postgresql${PGVER}-server" "postgresql${PGVER}-contrib" nginx
    pkg info -q "postgresql${PGVER}-server" "postgresql${PGVER}-contrib" nginx
}

# --------------------------------------------------------------------------
# [2] ZFS：PG 专用数据集（recordsize=16k）+ ARC 上限 1GB
#     ★ 8GB 内存 + ZFS，ARC 不限会被 GitLab 挤爆（风险登记已列）
# --------------------------------------------------------------------------
do_zfs() {
    echo "== [2/4] ZFS 数据集 + ARC 上限 =="
    mkdir -p /var/db/postgres

    if ! zfs list zroot/pgsql >/dev/null 2>&1; then
        # PG 数据页 8k；ZFS 默认 128k recordsize 对 OLTP 是灾难性放大
        zfs create -o recordsize=16k \
                   -o logbias=throughput \
                   -o primarycache=metadata \
                   -o atime=off \
                   -o compress=zstd \
                   -o mountpoint="$PGDATA" zroot/pgsql
        echo "created zroot/pgsql"
    else
        echo "zroot/pgsql 已存在，跳过"
    fi

    chown postgres:postgres /var/db/postgres "$PGDATA"

    # ARC 上限：写 loader.conf（重启生效）+ 尝试运行时生效
    if ! grep -q 'vfs.zfs.arc.max' /boot/loader.conf 2>/dev/null; then
        cp /boot/loader.conf "$BK/loader.conf" 2>/dev/null || true
        printf 'vfs.zfs.arc.max="1G"\n' >> /boot/loader.conf
        echo "loader.conf: 已写入 vfs.zfs.arc.max=1G（备份于 $BK/loader.conf）"
    fi
    sysctl vfs.zfs.arc.max=1073741824 2>/dev/null \
        && echo "运行时 ARC 上限已设为 1G" \
        || echo "运行时不可写（属正常），重启后生效"
}

# --------------------------------------------------------------------------
# [3] PostgreSQL：initdb + 起服务
# --------------------------------------------------------------------------
do_pg() {
    echo "== [3/4] PostgreSQL ${PGVER}：initdb + 启动 =="
    sysrc postgresql_enable=YES
    sysrc postgresql_data="$PGDATA"

    if [ ! -f "$PGDATA/PG_VERSION" ]; then
        # 数据目录非空时 initdb 会拒绝 —— 先判空，避免半途失败留下残局
        if [ -n "$(ls -A "$PGDATA" 2>/dev/null)" ]; then
            echo "!! $PGDATA 非空且无 PG_VERSION，拒绝 initdb（人工介入）" >&2
            exit 1
        fi
        service postgresql initdb
    else
        echo "已初始化（PG_VERSION 存在），跳过 initdb"
    fi

    service postgresql start || service postgresql restart
    sleep 2
    su -m postgres -c 'pg_isready' || exit 1
    su -m postgres -c 'psql -tAc "select version()"'
}

# --------------------------------------------------------------------------
# [4] nginx：只启用 + 语法自检（GitLab 站点配置属 P3，此处不写）
# --------------------------------------------------------------------------
do_nginx() {
    echo "== [4/4] nginx：启用 + 语法自检（不启动） =="
    sysrc nginx_enable=YES
    nginx -t
    echo "注：不启动 nginx —— 站点配置要等 P3 GitLab 装完再写"
}

# --------------------------------------------------------------------------
# verify：三处硬判据
# --------------------------------------------------------------------------
do_verify() {
    echo "===== P2 验收 ====="
    printf '%-28s ' "pg_isready";        su -m postgres -c 'pg_isready' || FAIL=1
    printf '%-28s ' "PG version";        su -m postgres -c 'psql -tAc "show server_version"'
    printf '%-28s ' "listen/端口";        sockstat -l -P tcp 2>/dev/null | grep 5432 || echo "(未在 TCP 监听，走 unix socket)"
    printf '%-28s ' "nginx -t";           nginx -t 2>&1 | tail -1
    printf '%-28s ' "zfs recordsize";    zfs get -H -o value recordsize zroot/pgsql
    printf '%-28s ' "ARC 上限(loader)";   grep vfs.zfs.arc.max /boot/loader.conf || echo "(未设置)"
    printf '%-28s ' "postgresql_enable";  sysrc -n postgresql_enable
    printf '%-28s ' "nginx_enable";       sysrc -n nginx_enable
    printf '%-28s ' "磁盘剩余";            df -h /var/db/postgres | tail -1
}

case "${1:-all}" in
    pkg)   do_pkg ;;
    zfs)   do_zfs ;;
    pg)    do_pg ;;
    nginx) do_nginx ;;
    verify) do_verify ;;
    all)   do_pkg; do_zfs; do_pg; do_nginx; do_verify ;;
    *)     echo "usage: $0 [pkg|zfs|pg|nginx|verify|all]" >&2; exit 2 ;;
esac
