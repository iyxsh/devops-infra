#!/bin/sh
# fix-locale-loops.sh: 修复 /usr/share/locale 中的自指/循环符号链接
# 根因: nn_NO.ISO8859-15/LC_MESSAGES -> ../nn_NO.ISO8859-15/LC_MESSAGES (自指)
#       Ruby (gettext) 遍历时触发 Errno::ELOOP
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

echo "== 扫描失效/循环符号链接 =="
find /usr/share/locale -type l | while read l; do
  if [ ! -e "$l" ]; then
    echo "BROKEN: $l -> $(readlink "$l")"
  fi
done > /tmp/locale-broken.txt
cat /tmp/locale-broken.txt

echo "== 修复: 循环链接改为指向同语言 UTF-8 目录 =="
fixed=0
while read line; do
  l=$(echo "$line" | sed 's/ -> .*//')
  lang=$(basename "$(dirname "$l")")
  base=$(echo "$lang" | cut -d. -f1)
  for cand in "/usr/share/locale/${base}.UTF-8" "/usr/share/locale/${base}.utf8"; do
    if [ -e "$cand/LC_MESSAGES" ]; then
      rm -f "$l"
      ln -s "../${base}.UTF-8/LC_MESSAGES" "$l" 2>/dev/null || ln -s "$cand/LC_MESSAGES" "$l"
      echo "FIXED: $l -> ${base}.UTF-8/LC_MESSAGES"
      fixed=$((fixed+1))
      break
    fi
  done
done < /tmp/locale-broken.txt

echo "共修复 $fixed 个链接"
echo "== 验证 =="
find /usr/share/locale -type l | while read l; do
  [ ! -e "$l" ] && echo "STILL BROKEN: $l"
done
ruby -e 'File.stat("/usr/share/locale/nn_NO.ISO8859-1/LC_MESSAGES"); puts "ruby ELOOP 已消除"'
echo DONE
