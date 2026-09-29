#!/bin/sh
# 安装「有线优先」路由修正到 /etc/rc.local（幂等，可反复执行）
# 用法: doas sh /tmp/99-install-wired-first.sh   （需先把 rc.local.wired-first 推到 /tmp/）
set -e
SRC=/tmp/rc.local.wired-first
DST=/etc/rc.local

[ -f "$SRC" ] || { echo "ERR: missing $SRC"; exit 1; }

if [ ! -f "$DST" ]; then
  printf '#!/bin/sh\n' > "$DST"
fi
if [ ! -f "$DST.orig" ]; then
  cp "$DST" "$DST.orig"
fi

if grep -q 'AIO wired-first' "$DST"; then
  echo "already-installed (skip append)"
else
  cat "$SRC" >> "$DST"
  echo "appended"
fi

chmod 755 "$DST"
sh -n "$DST" && echo "RCLOCAL-SYNTAX-OK"
echo "--- $DST ---"
cat "$DST"
