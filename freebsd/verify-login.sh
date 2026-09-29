#!/bin/sh
# 浏览器等价的登录验证：取 CSRF token -> POST 登录 -> 用会话查 /api/v4/user
# 口令从 /root/.gitlab-rootpass 读取，不在命令行出现明文
set -e
BASE=http://127.0.0.1
CK=/tmp/wb-ck.txt
H=/tmp/wb-signin.html
rm -f "$CK" "$H"

PW="$(doas cat /root/.gitlab-rootpass)"

# 1) 取登录页与 CSRF token（同时建立会话 cookie）
doas curl -s -c "$CK" -b "$CK" -o "$H" "$BASE/users/sign_in"
TOKEN="$(grep -o 'name="authenticity_token" value="[^"]*"' "$H" | head -1 | sed 's/.*value="//; s/"$//')"
echo "csrf_token_len=${#TOKEN}"
[ -n "$TOKEN" ] || { echo "ERR: no csrf token"; exit 1; }

# 2) 提交登录
CODE="$(doas curl -s -b "$CK" -c "$CK" -o /dev/null -w '%{http_code}' \
  --data-urlencode "authenticity_token=$TOKEN" \
  --data-urlencode 'user[login]=root' \
  --data-urlencode "user[password]=$PW" \
  "$BASE/users/sign_in")"
echo "signin_post=$CODE"

# 3) 用会话调 API 验证身份
echo -n "whoami="
doas curl -s -b "$CK" "$BASE/api/v4/user" | head -c 300
echo

doas rm -f "$CK" "$H"
