#!/usr/bin/env bash
# ============================================================
# fix-wsl-hosts.sh — 让 WSL2 宿主 /etc/hosts 的 gitlab.local 随主备切换翻转
#
# 背景 (legacy #3 / E78 后续):
#   WSL2 备机的 /etc/hosts 里手工残留了一行 `gitlab.local -> 192.168.10.10`
#   (现役 FreeBSD 主机 IP)。稳态下它正确; 但备机被提升(standby 激活)时,
#   这一行不会跟着翻转, 导致 WSL2 内 gitlab.local 仍解析到已降级的 192.168.10.10,
#   而本机 GitLab 容器 advertise 的 registry realm `gitlab.local:8080/jwt/auth` 在
#   WSL2 内不可达 —— 隐性 split-brain。
#
# 本脚本是 gitlab-failover.ps1 的 WSL 侧执行体: 由后者在翻转主备时调用,
# 保证 WSL2 与 Windows 两侧的 gitlab.local 解析同源一致。
#
# 用法:
#   fix-wsl-hosts.sh primary        # gitlab.local -> 192.168.10.10 (指向 FreeBSD 主机)
#   fix-wsl-hosts.sh standby        # gitlab.local -> 127.0.0.1      (指向本机 WSL2 容器)
#   fix-wsl-hosts.sh primary --dry-run
#
# 设计:
#   - 幂等: 只动 gitlab.local 那一行(含注释行一并去掉), 其余条目原样保留。
#   - 原子写回: 临时文件 -> 覆盖, 避免 Set-Content 式先截断后失败的事故(E76 教训)。
#   - 不依赖 WSL 是否自动生成 /etc/hosts; 写完后用 getent 回读校验。
# ============================================================
set -u
MODE="${1:-}"
DRY="${2:-}"
PRIMARY_IP="192.168.10.10"
DOMAIN="gitlab.local"
HOSTS=/etc/hosts

case "$MODE" in
  primary) TARGET="$PRIMARY_IP" ;;
  standby) TARGET="127.0.0.1" ;;
  *) echo "usage: $0 primary|standby [--dry-run]" >&2; exit 2 ;;
esac

# 去掉所有以 <空格>gitlab.local 结尾的行(含注释残留), 再追加正确的一行
NEW=$(grep -v "[[:space:]]$DOMAIN\$" "$HOSTS" 2>/dev/null; printf '%s\t%s\n' "$TARGET" "$DOMAIN")

if [ "$DRY" = "--dry-run" ]; then
  echo "[dry-run] would set $DOMAIN -> $TARGET"
  printf '%s\n' "$NEW" | grep "$DOMAIN" || true
  exit 0
fi

TMP="$HOSTS.tmp.$$"
printf '%s\n' "$NEW" > "$TMP"
cat "$TMP" > "$HOSTS"
rm -f "$TMP"

VERIFIED=$(getent hosts "$DOMAIN" 2>/dev/null | awk '{print $1; exit}')
if [ "$VERIFIED" = "$TARGET" ]; then
  echo "[ok] $DOMAIN -> $TARGET (verified via getent)"
else
  echo "[WARN] $DOMAIN set to $TARGET but getent returned '${VERIFIED}'" >&2
  exit 1
fi
