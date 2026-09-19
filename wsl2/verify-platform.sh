#!/usr/bin/env bash
# ============================================================
# WSL2 DevOps 平台体检脚本
# 用法（在 WSL 发行版内，需要 root 才能读 docker）：
#   sudo bash /mnt/e/data/gitCode/AIO/devops-infra/wsl2/verify-platform.sh
# 报告落盘到：/mnt/e/data/gitCode/AIO/.workbuddy/tmp/wsl-verify.txt
# ============================================================
set -uo pipefail

REPORT="/mnt/e/data/gitCode/AIO/.workbuddy/tmp/wsl-verify.txt"
if [ ! -d /mnt/e ]; then
  REPORT="/mnt/c/Users/pc/wsl-verify.txt"
fi
mkdir -p "$(dirname "$REPORT")" 2>/dev/null || REPORT="$HOME/wsl-verify.txt"
: > "$REPORT"

say()  { echo "$*" | tee -a "$REPORT" >/dev/null; echo "$*"; }
hdr()  { echo "" | tee -a "$REPORT" >/dev/null; say "================ $* ================"; }
run()  { say "\$ $*"; eval "$*" 2>&1 | sed 's/^/  /' | tee -a "$REPORT" >/dev/null; }
mask() { sed -E 's/(glrt|glpat)-[A-Za-z0-9_.-]+/\1-***MASKED***/g'; }

CMP="${1:-/home/lifan/devops}"
say "verify-platform.sh  $(date -Is)"
say "report -> $REPORT"

# ---------- 0. 基础环境 ----------
hdr "0. HOST / KERNEL / SYSTEMD"
say "whoami=$(whoami)  hostname=$(hostname)"
run "uname -a"
run "cat /etc/os-release | head -3"
run "cat /proc/uptime"
run "cat /proc/meminfo | head -5"
run "nproc; cat /proc/loadavg"
say "-- systemd --"
run "systemctl is-system-running 2>&1"
run "ls -d /sys/fs/cgroup/system.slice /sys/fs/cgroup/init.scope 2>&1"

# ---------- 1. docker 守护进程 ----------
hdr "1. DOCKER DAEMON"
run "docker version --format 'client={{.Client.Version}} server={{.Server.Version}}' 2>&1"
run "systemctl is-enabled docker 2>&1; systemctl is-active docker 2>&1"
run "ls -l /var/run/docker.sock 2>&1"
run "docker info --format 'driver={{.Driver}} cgroup={{.CgroupVersion}} mem={{.MemTotal}} ncpu={{.NCPU}} root={{.DockerRootDir}}' 2>&1"
run "cat /etc/docker/daemon.json 2>&1"

# ---------- 2. 容器状态 ----------
hdr "2. CONTAINERS"
cd "$CMP" 2>/dev/null || say "!! cannot cd $CMP"
run "docker compose ps -a 2>&1"
run "docker ps -a --format 'table {{.Names}}\t{{.Status}}\t{{.RunningFor}}\t{{.Ports}}' 2>&1"
say "-- restart counts / health --"
for c in gitlab gitlab-runner n8n n8n-postgres; do
  st=$(docker inspect -f '{{.State.Status}} health={{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}} restarts={{.RestartCount}} started={{.State.StartedAt}} oom={{.State.OOMKilled}}' "$c" 2>/dev/null)
  say "  $c : ${st:-<not found>}"
  if [ -n "${st:-}" ] && [ -n "$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$c" 2>/dev/null)" ]; then
    say "     last health log:"
    docker inspect -f '{{range .State.Health.Log}}{{.ExitCode}} {{.Output}}{{end}}' "$c" 2>/dev/null | tail -2 | sed 's/^/       /' | tee -a "$REPORT" >/dev/null
  fi
done

# ---------- 3. 资源占用 ----------
hdr "3. RESOURCE USAGE"
run "docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}' 2>&1"
run "docker system df 2>&1"
run "df -h / /mnt/c /mnt/e 2>&1"
say "-- docker log sizes (top) --"
run "du -sh /var/lib/docker/containers/*/*-json.log 2>/dev/null | sort -h | tail -8"
say "-- data dir sizes --"
run "du -sh $CMP/data/* 2>/dev/null"

# ---------- 4. 网络与端口（发行版内部视角）----------
hdr "4. IN-WSL LISTENERS"
run "ss -tlnp 2>/dev/null | grep -E ':(8080|5050|22|5678|5432|5000)\b' || echo '(none of 8080/5050/22/5678/5432/5000 listening)'"
run "docker network ls 2>&1"
run "docker network inspect devops_devops-net -f '{{range .Containers}}{{.Name}}={{.IPv4Address}} {{end}}' 2>&1"

# ---------- 5. 服务健康（容器内视角）----------
hdr "5. SERVICE HEALTH (inside WSL)"
for u in "http://localhost:8080/-/health" "http://localhost:8080/-/readiness" "http://localhost:5678/healthz" "http://localhost:5050/v2/"; do
  code=$(curl -s -o /dev/null -m 8 -w '%{http_code}' "$u" 2>/dev/null)
  say "  $u -> HTTP $code"
done

# ---------- 6. 跨容器解析（localhost 陷阱的关键验证）----------
hdr "6. CROSS-CONTAINER DNS / LOOPBACK TRAP TEST"
say "-- 从 gitlab 容器看它给外部发的 URL 用的是什么主机名 --"
run "docker exec gitlab grep -E \"^external_url|^registry_external_url|gitlab_shell_ssh_port\" /etc/gitlab/gitlab.rb 2>&1"
run "docker exec gitlab gitlab-rails runner \"puts Gitlab.config.gitlab.url; puts Gitlab.config.registry.enabled\" 2>&1 | tail -5"
say "-- 作业容器里 gitlab.local 能否解析（这是 CI 克隆成败的关键）--"
run "docker run --rm --network devops_devops-net registry.gitlab.cn/omnibus/gitlab-jh:19.3.1-jh.0 getent hosts gitlab.local 2>&1 | head -3"
say "-- n8n 侧 webhook URL --"
run "docker exec n8n printenv N8N_HOST WEBHOOK_URL N8N_EDITOR_BASE_URL 2>&1"

# ---------- 7. GitLab 版本与组件 ----------
hdr "7. GITLAB"
run "docker exec gitlab cat /opt/gitlab/embedded/service/gitlab-rails/VERSION 2>&1"
run "docker exec gitlab gitlab-ctl status 2>&1 | head -30"
run "docker exec gitlab gitlab-ctl status puma 2>&1"
say "-- puma 实际绑定（验证 puma['listen']/['port'] 写法是否生效）--"
run "docker exec gitlab sh -c 'cat /var/opt/gitlab/gitlab-rails/etc/puma.rb 2>/dev/null | grep -E \"^(bind|port|workers|threads)\" ' 2>&1"
run "docker exec gitlab sh -c 'grep -nE \"listen|server unix|server 127\" /var/opt/gitlab/nginx/conf/gitlab-http.conf 2>/dev/null | head -10' 2>&1"

# ---------- 8. Runner ----------
hdr "8. RUNNER"
run "docker exec gitlab-runner gitlab-runner --version 2>&1 | head -3"
run "docker exec gitlab-runner cat /etc/gitlab-runner/config.toml 2>&1 | mask"
say "-- GitLab 侧 runner 列表（需 token）--"
run "docker exec gitlab gitlab-rails runner \"puts Ci::Runner.all.map{|r| %(id=#{r.id} desc=#{r.description} online=#{r.online?} status=#{r.status} tag=#{r.tag_list.inspect})}\" 2>&1 | tail -5"

# ---------- 9. n8n ----------
hdr "9. N8N"
run "docker exec n8n n8n --version 2>&1 | tail -2"
say "-- owner 账号是否存在（n8n>=1.0 的真实鉴权方式）--"
run "docker exec n8n-postgres psql -U n8n -d n8n -c 'select email, role, \"firstName\" from \"user\";' 2>&1"
say "-- 工作流数量 --"
run "docker exec n8n-postgres psql -U n8n -d n8n -c 'select count(*) as workflows from workflow_entity;' 2>&1"

# ---------- 10. 最近错误日志 ----------
hdr "10. RECENT ERRORS (last 20 lines each)"
for c in gitlab gitlab-runner n8n n8n-postgres; do
  say "---- $c ----"
  docker logs --tail 40 "$c" 2>&1 | grep -iE "error|fatal|exceeded|oom|panic|denied|refused" | tail -12 | sed 's/^/  /' | tee -a "$REPORT" >/dev/null
done

hdr "SUMMARY HINTS"
say "对照审计报告验收清单逐项核对："
say "  [ ] 宿主 8080/5678/5050/8929 全部 LISTENING"
say "  [ ] gitlab /-/health = 200，puma 状态 run"
say "  [ ] external_url 指向 gitlab.local 而非 localhost"
say "  [ ] 作业网络内 gitlab.local 可解析（CI 克隆才可能成功）"
say "  [ ] runner online=true"
say "  [ ] n8n user 表有 owner 记录"
say "  [ ] docker stats 总内存 < 5GB，宿主仍有余量"
say "  [ ] *-json.log 无单个 >100MB"

echo ""
echo "报告已写入：$REPORT"
