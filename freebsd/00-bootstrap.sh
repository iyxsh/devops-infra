#!/bin/sh
# ---------------------------------------------------------------------------
# FreeBSD 15.1 主机引导脚本（主 = 192.168.10.9，主机名 homefreebsd15）
#
# 用途：一次性修掉阻塞项，为后续 gitlab-ce 原生安装铺路
#   1) ntpd 开机报错（控制台形如 `ntpd[2305]: ...`，2305 是 PID 不是错误码）
#   2) pkg 换国内源（USTC latest；实测 TUNA 403、腾讯云 404，USTC/NJU/Aliyun 200）
#   3) 建普通用户 iyxsh + **ed25519 公钥登录**，并关闭 root SSH 与口令登录
#
# 安全模型（第 3 项，按 aohke 2026-09-28 要求）：
#   - SSH 只允许 iyxsh 用密钥登录；root 禁止 SSH 登录；口令认证关闭
#   - 提权走 sudo（iyxsh 属 wheel，NOPASSWD —— 单机自用 homeostasis，可后续收紧）
#   - 私钥只留在控制端 ~/.ssh/，**公钥才进仓库**；私钥绝不入库
#   ⚠️ 执行前确认你有**控制台**（物理/带外）访问权限，以便配置写错时能本地救回。
#
# 设计原则：
#   - 幂等：可反复执行
#   - 可回滚：所有被改的 /etc 文件先做时间戳备份到 $BK
#   - 非破坏：不删任何数据，只写配置
#   - 顺序安全：先落钥匙并校验成功，才关闭 root/口令登录（避免把自己锁在门外）
#
# 用法（FreeBSD 控制台以 root 执行，或 SSH 后 sudo 执行）：
#   sh 00-bootstrap.sh            # 全部执行
#   sh 00-bootstrap.sh diag       # 只做诊断取证（不改任何东西）—— NTP 报错先跑这个
#   sh 00-bootstrap.sh ntpd       # 只修 NTP
#   sh 00-bootstrap.sh mirror     # 只换 pkg 源
#   sh 00-bootstrap.sh user       # 只建 iyxsh + 装公钥 + sudo
#   sh 00-bootstrap.sh sshd       # 只加固 sshd（禁 root / 禁口令）
#   sh 00-bootstrap.sh netfix     # TCP 全丢弃排障（pf/blackhole）
# ---------------------------------------------------------------------------
set -e

# 控制端公钥（ed25519，私钥在控制端 ~/.ssh/id_ed25519_freebsd_iyxsh）
IYXSH_PUBKEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMPHw4Tj5opzuRjY7Zto1a8DVmQ40zlg/HmHfO98Rbaf iyxsh@homefreebsd15"

TS=$(date +%Y%m%d-%H%M%S)
BK="/root/bootstrap-backup-$TS"

backup() {
    # backup <file>  —— 存在才备份
    [ -f "$1" ] || return 0
    mkdir -p "$BK/$(dirname "$1")"
    cp -p "$1" "$BK/$1"
}

say() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
ok()  { printf '    [OK] %s\n' "$*"; }
warn(){ printf '    [!!] %s\n' "$*"; }

# --------------------------------------------------------------------------
# diag：只取证，不改任何东西。**报 ntpd 错时先跑这一段并把输出贴回来。**
# --------------------------------------------------------------------------
do_diag() {
    say "NTP 报错取证（把这一段完整输出贴回来）"
    echo "--- 1) 控制台/内核缓冲区里的 ntp 相关行 ---"
    dmesg 2>/dev/null | grep -i ntp || echo "(dmesg 无 ntp 行)"
    echo "--- 2) /var/log/messages 里最近的 ntp 行 ---"
    [ -f /var/log/messages ] && grep -i ntp /var/log/messages | tail -20 || echo "(无 messages)"
    echo "--- 3) rc.conf 里 ntp 相关设置 ---"
    grep -E '^(ntpd|ntpdate|ntpd_)' /etc/rc.conf 2>/dev/null || echo "(rc.conf 无 ntp 设置)"
    echo "--- 4) /etc/ntp.conf 生效行 ---"
    grep -vE '^\s*#|^\s*$' /etc/ntp.conf 2>/dev/null || echo "(无 ntp.conf)"
    echo "--- 5) 手工启动 ntpd，直接看它说什么 ---"
    service ntpd onestop >/dev/null 2>&1 || true
    service ntpd onestart 2>&1 | sed 's/^/    /' || true
    echo "--- 6) 123 端口占用 ---"
    sockstat -4 -l 2>/dev/null | grep ':123' || echo "(123 未被占用)"
    echo "--- 7) drift 文件 ---"
    ls -l /var/db/ntpd.drift 2>/dev/null || echo "(/var/db/ntpd.drift 不存在)"
    echo "--- 8) 校时服务器连通性 ---"
    for h in ntp.aliyun.com time1.cloud.tencent.com cn.pool.ntp.org; do
        if drill -Q "$h" >/dev/null 2>&1 || host "$h" >/dev/null 2>&1; then
            ok "DNS 可解析: $h"
        else
            warn "DNS 解析失败: $h"
        fi
    done
    echo "--- 9) 系统时间 ---"
    date
}

# --------------------------------------------------------------------------
# ntpd：按概率覆盖三种根因
#   (a) 时钟偏差过大，ntpd 拒绝渐进同步 -> ntpd_sync_on_start=YES（最常见）
#   (b) pool 域名在国内解析慢/不通 -> 改国内 NTP 服务器
#   (c) drift 文件缺失或格式错 -> 重建
# --------------------------------------------------------------------------
do_ntpd() {
    say "修复 ntpd 开机报错"

    backup /etc/ntp.conf
    backup /etc/rc.conf

    # (c) drift 文件：不存在就建一个空的；存在但内容非法就重建
    if [ ! -f /var/db/ntpd.drift ]; then
        : > /var/db/ntpd.drift
        chmod 644 /var/db/ntpd.drift
        ok "已创建空的 /var/db/ntpd.drift"
    else
        # driftfile 首行应当是一个浮点数
        first=$(head -1 /var/db/ntpd.drift 2>/dev/null || echo "")
        case "$first" in
            ''|-*.*|*.*) ok "drift 文件存在且首行合法: '$first'" ;;
            *)
                warn "drift 首行 '$first' 非法，重建"
                mv /var/db/ntpd.drift "/var/db/ntpd.drift.bad-$TS"
                : > /var/db/ntpd.drift
                chmod 644 /var/db/ntpd.drift
                ;;
        esac
    fi

    # (b) 换成国内校时源（原文件备份在 $BK）
    cat > /etc/ntp.conf <<'NTPEOF'
# 由 devops-infra/freebsd/00-bootstrap.sh 生成
# 说明：FreeBSD 默认的 0.freebsd.pool.ntp.org 在国内解析慢/不可达，
#       是 ntpd 开机失败的常见根因，故换成国内源。
server ntp.aliyun.com iburst
server ntp1.aliyun.com iburst
server time1.cloud.tencent.com iburst
server cn.pool.ntp.org iburst

restrict default limited kod nomodify notrap noquery nopeer
restrict 127.0.0.1
restrict ::1

driftfile /var/db/ntpd.drift
logfile /var/log/ntpd.log
NTPEOF
    ok "已写入国内 NTP 源（ntp.aliyun.com / 腾讯云 / cn.pool）"

    # (a) 允许开机大幅校正
    sysrc ntpd_enable=YES            >/dev/null
    sysrc ntpd_sync_on_start=YES     >/dev/null
    sysrc ntpd_flags="-g -N"         >/dev/null
    ok "已设 ntpd_enable=YES / ntpd_sync_on_start=YES / flags='-g -N'"

    # 先做一次硬同步，把偏差拉回来（失败不致命，ntpd -g 仍会兜底）
    if command -v ntpdate >/dev/null 2>&1; then
        ntpdate -b ntp.aliyun.com >/dev/null 2>&1 && ok "ntpdate 硬同步成功" \
            || warn "ntpdate 硬同步失败（可能 DNS/网络未通，ntpd -g 仍会自行校正）"
    fi

    service ntpd restart >/dev/null 2>&1 || service ntpd onestart >/dev/null 2>&1 || true
    sleep 2
    echo "--- ntpq -p（st<16 且出现 * 才算真同步）---"
    ntpq -p 2>&1 | sed 's/^/    /' || warn "ntpq 不可用"
}

# --------------------------------------------------------------------------
# mirror：换国内 pkg 源
#   实测：USTC / NJU / Aliyun 200；TUNA 403；腾讯云 404
#   切 latest 分支（gitlab-ce 19.4.0 在 latest）
# --------------------------------------------------------------------------
do_mirror() {
    say "pkg 换国内源（USTC，latest 分支）"

    mkdir -p /usr/local/etc/pkg/repos
    backup /etc/pkg/FreeBSD.conf
    backup /usr/local/etc/pkg/repos/ustc.conf

    # 关掉官方源（/usr/local/etc/pkg/repos 优先级高于 /etc/pkg）
    cat > /usr/local/etc/pkg/repos/FreeBSD.conf <<'EOF'
FreeBSD: {
  enabled: no
}
EOF

    cat > /usr/local/etc/pkg/repos/ustc.conf <<'EOF'
ustc: {
  url: "https://mirrors.ustc.edu.cn/freebsd-pkg/${ABI}/latest",
  enabled: yes,
  priority: 100
}
EOF
    ok "已写 /usr/local/etc/pkg/repos/{FreeBSD.conf,ustc.conf}"

    pkg update -f 2>&1 | tail -15 || warn "pkg update 失败（检查网络）"
    echo "--- 校验关键包可见性 ---"
    for p in gitlab-ce gitlab-runner gitlab-registry postgresql17-server redis nginx node24; do
        v=$(pkg search -e "^${p}$" 2>/dev/null | awk '{print $1}' | head -1)
        [ -n "$v" ] && ok "$v" || warn "$p 未找到"
    done
}

# --------------------------------------------------------------------------
# netfix：TCP 全丢弃排障
#   症状：ping 通（2ms/TTL=64），但 1038 个 TCP 端口**全部 timeout**（不是 refused）。
#         timeout 而非 refused ⇒ 包被丢弃，不是服务拒收。两种成因：
#         (a) pf/ipfw 规则丢包；(b) sshd 没监听 + net.inet.tcp.blackhole=2 吞掉 RST。
#   注意：控制端已验证到网关 192.168.10.1:80 与公网 443 均通 ⇒ 问题在主机侧。
# --------------------------------------------------------------------------
do_netfix() {
    say "排查 TCP 全丢弃"
    echo "--- 当前监听 ---"
    sockstat -4 -l 2>/dev/null | head -20 || echo "(sockstat 不可用)"
    echo "--- pf 状态 ---"
    if pfctl -s info >/dev/null 2>&1; then
        warn "pf 已启用"
        pfctl -sr 2>/dev/null | head -15 | sed 's/^/    /'
        echo "    如需临时关闭排障: pfctl -d"
    else
        ok "pf 未启用"
    fi
    echo "--- ipfw 状态 ---"
    ipfw list 2>/dev/null | head -10 | sed 's/^/    /' || ok "ipfw 未加载"
    echo "--- blackhole ---"
    echo "    net.inet.tcp.blackhole=$(sysctl -n net.inet.tcp.blackhole 2>/dev/null || echo '?')"
    sysctl net.inet.tcp.blackhole=0 >/dev/null 2>&1 && ok "已临时置 0（重启失效；持久化见下）"
    grep -q '^net.inet.tcp.blackhole' /etc/sysctl.conf 2>/dev/null \
        || echo 'net.inet.tcp.blackhole=0' >> /etc/sysctl.conf
    ok "已写入 /etc/sysctl.conf 持久化"
    echo "--- 防火墙持久化开关 ---"
    for k in pf_enable ipfw_enable; do
        echo "    $k=$(sysrc -n "$k" 2>/dev/null || echo '?')"
    done
}

# --------------------------------------------------------------------------
# user：建普通用户 iyxsh + 装公钥 + sudo 提权
# --------------------------------------------------------------------------
do_user() {
    say "创建普通用户 iyxsh 并配置公钥"

    # 1) 建用户（幂等）。wheel 组用于 sudo；operator 非必需，不加。
    if pw usershow iyxsh >/dev/null 2>&1; then
        ok "用户 iyxsh 已存在，跳过创建"
    else
        pw useradd iyxsh -m -s /bin/sh -G wheel -c "iyxsh (devops admin)"
        ok "已创建 iyxsh（home=/home/iyxsh, shell=/bin/sh, 附加组 wheel）"
    fi
    # 确保 group 正确（已存在时也补齐 wheel）
    pw usermod iyxsh -G wheel 2>/dev/null || true

    # 2) 装公钥
    SSH_DIR=/home/iyxsh/.ssh
    mkdir -p "$SSH_DIR"
    AK="$SSH_DIR/authorized_keys"
    touch "$AK"
    if grep -qF "$IYXSH_PUBKEY" "$AK" 2>/dev/null; then
        ok "公钥已存在，跳过写入"
    else
        printf '%s\n' "$IYXSH_PUBKEY" >> "$AK"
        ok "已写入 authorized_keys"
    fi
    chown -R iyxsh:iyxsh "$SSH_DIR"
    chmod 700 "$SSH_DIR"
    chmod 600 "$AK"
    ok "权限已修正 (dir 700 / file 600, owner iyxsh)"

    # 3) 提权：优先 doas（FreeBSD 原生、更轻），回退 sudo
    if pkg install -y doas >/dev/null 2>&1 || command -v doas >/dev/null 2>&1; then
        mkdir -p /usr/local/etc
        grep -q '^permit nopass :wheel' /usr/local/etc/doas.conf 2>/dev/null \
            || printf 'permit nopass :wheel\n' >> /usr/local/etc/doas.conf
        chmod 600 /usr/local/etc/doas.conf
        ok "doas 已配置：permit nopass :wheel"
    elif pkg install -y sudo >/dev/null 2>&1 || command -v sudo >/dev/null 2>&1; then
        mkdir -p /usr/local/etc/sudoers.d
        printf 'iyxsh ALL=(ALL) NOPASSWD: ALL\n' > /usr/local/etc/sudoers.d/iyxsh
        chmod 440 /usr/local/etc/sudoers.d/iyxsh
        ok "sudo 已配置：iyxsh NOPASSWD"
    else
        warn "doas/sudo 均不可用（pkg 源未通？）—— 先用 su - 提权，稍后补装"
    fi

    # 4) 校验公钥文件确实可读（避免下一步关掉口令后把自己锁外面）
    if [ -s "$AK" ] && grep -qF "ssh-ed25519" "$AK"; then
        ok "钥匙校验通过：$(wc -l < "$AK" | tr -d ' ') 条公钥"
    else
        warn "钥匙校验失败！已中止 —— 不会关闭口令登录"
        return 1
    fi
}

# --------------------------------------------------------------------------
# sshd：加固 —— 禁 root SSH、禁口令、仅 iyxsh 公钥登录
#   ⚠️ 必须先跑 user（钥匙校验通过）才能跑这一段
# --------------------------------------------------------------------------
do_sshd() {
    say "加固 sshd（禁 root / 禁口令 / 仅公钥）"

    [ -s /home/iyxsh/.ssh/authorized_keys ] \
        || { warn "未检测到 iyxsh 公钥，先跑: sh $0 user"; return 1; }

    backup /etc/ssh/sshd_config

    sysrc sshd_enable=YES >/dev/null
    ok "sshd_enable=YES（开机自启）"

    # 用「删旧 + 追加」的方式改，保证幂等且不受原文件顺序影响
    sed -i '' -E '/^[[:space:]]*(PermitRootLogin|PasswordAuthentication|PubkeyAuthentication|PermitEmptyPasswords|KbdInteractiveAuthentication|ChallengeResponseAuthentication|UsePAM|AllowUsers|AuthorizedKeysFile)[[:space:]]/d' \
        /etc/ssh/sshd_config 2>/dev/null || true

    cat >> /etc/ssh/sshd_config <<'SSHEOF'

# ===== devops-infra/freebsd/00-bootstrap.sh 加固段 =====
# 安全模型：仅允许 iyxsh 用 ed25519 公钥登录；root 禁止 SSH；口令认证关闭。
Port 22
PermitRootLogin no
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
PasswordAuthentication no
PermitEmptyPasswords no
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no
UsePAM yes
AllowUsers iyxsh
# ===== 加固段结束 =====
SSHEOF
    ok "已写入加固配置"

    # sshd 语法自检（FreeBSD 原生 sshd 支持 -t）
    if sshd -t 2>&1 | sed 's/^/    /'; then
        ok "sshd -t 配置自检通过"
    else
        warn "sshd -t 报错！未重启，请修正后再 service sshd restart"
        return 1
    fi

    service sshd restart >/dev/null 2>&1 || service sshd onestart >/dev/null 2>&1 || true
    sleep 1
    echo "--- 监听检查 ---"
    sockstat -4 -l 2>/dev/null | grep ':22' || warn "22 端口仍未监听"
    echo
    echo "自测（在 FreeBSD 本机执行，应返回 iyxsh）："
    echo "    ssh -o StrictHostKeyChecking=no iyxsh@localhost 'id -un'"
}

# --------------------------------------------------------------------------
case "${1:-all}" in
    diag)   do_diag ;;
    ntpd)   do_ntpd ;;
    mirror) do_mirror ;;
    netfix) do_netfix ;;
    user)   do_user ;;
    sshd)   do_sshd ;;
    all)
        do_diag
        do_ntpd
        do_mirror
        do_netfix
        do_user
        do_sshd
        ;;
    *) echo "用法: $0 [diag|ntpd|mirror|netfix|user|sshd|all]" ; exit 2 ;;
esac

printf '\n备份目录: %s\n' "$BK"
printf '完成。\n'
