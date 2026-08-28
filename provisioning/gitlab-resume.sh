#!/bin/sh
# gitlab-resume.sh: 从中断点续跑 GitLab CE 19.2.4 安装（幂等，可重复执行）
# 中断点：redis 配置完成后（pkg 安装/PG initdb/建库/redis unixsocket 均已完成）
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT_PW="DevOps@2026"
GITLAB_HOST="gitlab.local"
GITLAB_DIR="/usr/local/www/gitlab"
GP="export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin;"

echo "=== [resume 1/8] Redis 启动 ==="
sysrc redis_enable=YES
service redis status >/dev/null 2>&1 || service redis start
sleep 2
pw groupmod redis -m git 2>/dev/null || true
ls -l /var/run/redis/redis.sock 2>&1

echo "=== [resume 2/8] git 用户全局配置与目录 ==="
su -l git -c "$GP git config --global core.autocrlf input"
su -l git -c "$GP git config --global gc.auto 0"
su -l git -c "$GP git config --global repack.writeBitmaps true"
su -l git -c "$GP git config --global receive.advertisePushOptions true"
su -l git -c "$GP git config --global core.fsync objects,derived-metadata,reference"
su -l git -c "$GP mkdir -p /usr/local/git/.ssh /usr/local/git/repositories"
chown git /usr/local/git/repositories
chgrp git /usr/local/git/repositories
chmod 2770 /usr/local/git/repositories
echo "gitconfig:"; ls -la /usr/local/git/.gitconfig

echo "=== [resume 3/8] gitlab.yml / database.yml / gitlab-shell ==="
cd "$GITLAB_DIR"
grep -q "host: $GITLAB_HOST" config/gitlab.yml || sed -i '' '35s/localhost/gitlab.local/' config/gitlab.yml
echo "gitlab.yml line35: $(sed -n '35p' config/gitlab.yml)"
grep -q 'gitlabpass' config/database.yml || sed -i '' 's/secure password/gitlabpass/g' config/database.yml
grep -n 'password' config/database.yml | head -n 2
sed -i '' "s|gitlab.example.com|$GITLAB_HOST|g" /usr/local/share/gitlab-shell/config.yml 2>/dev/null || true

echo "=== [resume 4/8] rake gitlab:setup（root 密码=$ROOT_PW，约 5-10 分钟）==="
chown git /usr/local/share/gitlab-shell
printf 'yes\n' | su -l git -c "$GP cd $GITLAB_DIR && bundle exec rake gitlab:setup RAILS_ENV=production GITLAB_ROOT_PASSWORD=$ROOT_PW"
SETUP_RC=$?
chown root /usr/local/share/gitlab-shell
echo "gitlab:setup exit code: $SETUP_RC"

echo "=== [resume 5/8] 前端 assets 编译（15-40 分钟）==="
su -l git -c "$GP cd $GITLAB_DIR && yarn config set python /usr/local/bin/python3.12" || true
su -l git -c "$GP cd $GITLAB_DIR && yarn install --production --pure-lockfile --ignore-optional"
echo "yarn exit: $?"
su -l git -c "$GP cd $GITLAB_DIR && RAILS_ENV=production NODE_ENV=production USE_DB=false SKIP_STORAGE_VALIDATION=true bundle exec rake gitlab:assets:compile"
echo "assets compile exit: $?"

echo "=== [resume 6/8] Nginx 配置 ==="
sed -i '' "s/YOUR_SERVER_FQDN/$GITLAB_HOST/g" "$GITLAB_DIR/lib/support/nginx/gitlab"
grep -q "lib/support/nginx/gitlab" /usr/local/etc/nginx/nginx.conf || \
  sed -i '' '/^http {/a\
    include /usr/local/www/gitlab/lib/support/nginx/gitlab;
' /usr/local/etc/nginx/nginx.conf
sysrc nginx_enable=YES
nginx -t

echo "=== [resume 7/8] 回收 git 超级权限并启动全部服务 ==="
psql -U postgres -d template1 -c "ALTER USER git WITH NOSUPERUSER;"
sysrc gitlab_enable=YES
service gitlab start
sleep 15
service nginx start
sleep 5
echo "--- 服务状态 ---"
service gitlab status 2>&1 | head -n 10
service nginx status 2>&1
service redis status 2>&1

echo "=== [resume 8/8] Web 健康检查（最长 15 分钟）==="
for i in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 http://localhost/-/health 2>/dev/null || true)
  echo "    ... 第 ${i} 次探测: HTTP $code"
  if [ "$code" = "200" ] || [ "$code" = "302" ]; then
    echo ">>> Web 就绪! http://$GITLAB_HOST (root / $ROOT_PW)"
    break
  fi
  sleep 15
done

echo "=== [resume] 全部完成 ==="
