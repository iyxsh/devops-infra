#!/bin/sh
# common-freebsd.sh: FreeBSD 基础配置（网络/静态IP/路由/DNS/pkg源）
# 架构：单网卡 -> DevOps-Switch（静态 192.168.77.x，默认路由 via 宿主 NAT）
# 管理通道：vagrant 经 IPv6 link-local 连接，配置 IPv4 期间不中断
set -eu

# FreeBSD sshd 默认 PATH 不含 /usr/local（pkg 安装的命令都在这）
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

echo ">>> [common-freebsd] 参数: IP=$MACHINE_IP GATEWAY=$GATEWAY DNS1=$DNS1 DNS2=$DNS2"

# 1) 找到第一块物理网卡（排除 lo0）
IFACE=$(ifconfig -l | tr ' ' '\n' | grep -v '^lo0$' | head -n 1)
[ -n "$IFACE" ] || { echo "!!! 未找到物理网卡"; exit 1; }
echo ">>> [common-freebsd] 物理网卡: $IFACE"

# 2) 立即生效（不重启接口，保持 SSH 连接）
ifconfig "$IFACE" inet "$MACHINE_IP" netmask 255.255.255.0
route delete default 2>/dev/null || true
route add default "$GATEWAY"

# 3) 写入 rc.conf 持久化
sysrc -f /etc/rc.conf ifconfig_${IFACE}="inet $MACHINE_IP netmask 255.255.255.0"
sysrc -f /etc/rc.conf defaultrouter="$GATEWAY"
sysrc -f /etc/rc.conf sshd_enable=YES

# 4) DNS
cat > /etc/resolv.conf <<EOF
nameserver $DNS1
nameserver $DNS2
EOF

# 5) pkg 源：官方源（实测 pkg.freebsd.org 直连 4.8MB/s，国内镜像 403/404 不可用）
mkdir -p /usr/local/etc/pkg/repos
cat > /usr/local/etc/pkg/repos/FreeBSD.conf <<'EOF'
FreeBSD: {
    url: "pkg+https://pkg.freebsd.org/${ABI}/latest",
    mirror_type: "srv",
    signature_type: "fingerprints",
    fingerprints: "/usr/share/keys/pkg",
    enabled: yes
}
EOF
# 禁用 pkg 的密码库强制 TLS 兼容设置（pkg.freebsd.org 支持 TLS）
env ASSUME_ALWAYS_YES=YES pkg update -f || env ASSUME_ALWAYS_YES=YES pkg update

echo ">>> [common-freebsd] 完成: $MACHINE_IP via $GATEWAY, 网卡 $IFACE"
