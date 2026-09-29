#!/usr/bin/env bash
# ============================================================
# AIO DevOps 平台引导脚本
#   用途: 补上「Windows 开机 → WSL → systemd → docker → 容器」的自启闭环
#   位置: /home/lifan/devops/devops-boot.sh  (源) -> /usr/local/sbin/devops-boot.sh (root 安装)
#   触发: ① Windows 计划任务 AIO-DevOps-WSL-Boot（主）
#         ② /etc/wsl.conf 的 [boot] command（兜底）
#   设计: 幂等 / 单实例(flock) / 自身后台化(绝不阻塞发行版启动)
#   报告: /mnt/c/Users/pc/devops-boot-report.txt  ← 宿主侧直接可读
# ============================================================
set -u

DEVOPS_DIR=/home/lifan/devops
LOG=/var/log/devops-boot.log
REPORT=/mnt/c/Users/pc/devops-boot-report.txt
LOCK=/run/devops-boot.lock
DOCKER_WAIT=120
GITLAB_WAIT=600

# ---------- 0. 自身后台化 ----------
if [ "${DEVOPS_BOOT_FG:-0}" != "1" ]; then
  # 优先用 systemd-run 起瞬态单元：彻底脱离 wsl 会话。
  # 否则 `wsl --exec` 命令一退出，后台子进程会被一起收走（实测踩过）。
  if [ -S /run/systemd/private ] && command -v systemd-run >/dev/null 2>&1; then
    if systemd-run --collect --quiet \
         --unit="devops-boot-$(date +%s)" \
         --description="AIO DevOps platform bring-up" \
         --setenv=DEVOPS_BOOT_FG=1 \
         /usr/bin/bash "$0" >/dev/null 2>&1; then
      exit 0
    fi
  fi
  export DEVOPS_BOOT_FG=1
  if command -v setsid >/dev/null 2>&1; then
    setsid /usr/bin/bash "$0" >>"$LOG" 2>&1 </dev/null &
  else
    nohup /usr/bin/bash "$0" >>"$LOG" 2>&1 </dev/null &
  fi
  exit 0
fi

# 单实例
exec 9>"$LOCK" 2>/dev/null || exit 0
if ! flock -n 9; then
  echo "$(date -Is) 已有实例在运行，本次退出"
  exit 0
fi

: > "$REPORT"
say() { printf '%s\n' "$*" | tee -a "$LOG" >>"$REPORT"; }
hdr() { say ""; say "##### $* #####"; }

say "# AIO DevOps 平台自检报告"
say "生成时间: $(date -Is)"
say "主机名  : $(hostname)   内核: $(uname -r)"

# ---------- 1. systemd ----------
hdr "1. init / systemd"
sd_ok=0
i=0
while [ "$i" -lt 45 ]; do
  i=$((i+1))
  if [ -S /run/systemd/private ] || [ -d /run/systemd/system ]; then sd_ok=1; break; fi
  sleep 2
done
if [ "$sd_ok" = 1 ]; then
  say "systemd: OK（等待 $((i*2)) 秒）"
  say "is-system-running : $(systemctl is-system-running 2>&1 | head -1)"
  # 手动启停模式：不 enable docker.service，只 start
  systemctl reset-failed docker.service >/dev/null 2>&1 || true
  systemctl start docker.socket >/dev/null 2>&1 || true
  systemctl start docker.service >/dev/null 2>&1 || true
else
  say "systemd: !! 未就绪 —— 回退直接拉起 dockerd（请自查 /etc/wsl.conf 的 systemd=true）"
  if ! pgrep -x dockerd >/dev/null 2>&1; then
    setsid /usr/bin/dockerd >>/var/log/dockerd-manual.log 2>&1 </dev/null &
  fi
fi

# ---------- 2. docker ----------
hdr "2. docker 守护进程"
d_ok=0
end=$((SECONDS + DOCKER_WAIT))
while [ "$SECONDS" -lt "$end" ]; do
  if docker info >/dev/null 2>&1; then d_ok=1; break; fi
  sleep 3
done
if [ "$d_ok" != 1 ]; then
  say "docker: !! ${DOCKER_WAIT}s 内未就绪"
  say "--- dockerd 最近 30 行 ---"
  journalctl -u docker.service -n 30 --no-pager 2>&1 | tail -30 >>"$REPORT" || true
  say "BOOT-RESULT: FAIL (docker)"
  exit 1
fi
say "docker: OK  Server=$(docker version --format '{{.Server.Version}}' 2>&1)  Driver=$(docker info --format '{{.Driver}}' 2>&1)"

# ---------- 2.5 runner 容器 DNS 自愈 ----------
# WSL2 NAT 网关 IP 会随重启变化，而 runner 的 [runners.docker] dns 必须「网关在前」
# （网关解析国内包源快、公共 DNS 解析 github 快；详见 runner-config.toml.example）。
# 本步在起栈**之前**按 live `ip route` 校正，避免重启后 runner 拿着过期网关 IP 跑。
hdr "2.5 runner DNS 自愈"
DEVOPS_DIR_RCFG="$DEVOPS_DIR/runner/config.toml"
GW=$(ip route 2>/dev/null | awk '/^default/{print $3; exit}')
if [ -f "$DEVOPS_DIR_RCFG" ] && [ -n "$GW" ]; then
  if grep -qE "dns *= *\[\"$GW\"" "$DEVOPS_DIR_RCFG"; then
    say "runner dns: 已含网关 $GW（OK）"
  else
    cp -a "$DEVOPS_DIR_RCFG" "$DEVOPS_DIR_RCFG.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
    sed -i "s|^\( *\)dns *=.*$|\1dns = [\"$GW\", \"223.5.5.5\"]|" "$DEVOPS_DIR_RCFG"
    say "runner dns: !! 网关已变 -> 重写为 [\"$GW\", \"223.5.5.5\"]"
    RUNNER_DNS_CHANGED=1
  fi
else
  say "runner dns: !! 跳过（config 缺失或取不到网关 $GW）"
fi

# ---------- 3. 起栈 ----------
hdr "3. 启动 compose 栈"
if [ ! -d "$DEVOPS_DIR" ]; then
  say "!! 找不到 $DEVOPS_DIR"
  say "BOOT-RESULT: FAIL (deploy dir missing)"
  exit 1
fi
cd "$DEVOPS_DIR" || exit 1
docker compose up -d 2>&1 | tee -a "$REPORT"

# 若刚改过 dns，compose 的 up -d 不会重建已存在的 runner 容器 ⇒ 需显式重启使其生效
if [ "${RUNNER_DNS_CHANGED:-0}" = "1" ]; then
  say "runner dns 变更 -> 重启 runner 使其生效"
  docker restart gitlab-runner >/dev/null 2>&1 && say "gitlab-runner: restarted" || say "!! gitlab-runner 重启失败"
fi

# ---------- 4. 等 GitLab ----------
hdr "4. 等 GitLab 就绪（最长 ${GITLAB_WAIT}s）"
# ★ 判据修正（E74）：本 jihihu 构建的 /-/health 恒返 404（nginx 路由怪象，非故障——
#   容器 healthcheck 与 gitlab-ctl status 均健康）。旧逻辑只认 /-/health=200，
#   ⇒ 每次必空转等满 600s 且误报 PARTIAL（devops-start.cmd 因此表现成"启动失败"）。
#   新判据：/users/sign_in 或 /-/readiness 任一返 200 即就绪；其中 sign_in=200
#   同时证明资产与 DB 可用（E66：sign_in 500 ⇒ sprockets/webpack 资产缺失）。
gl_ok=0
end=$((SECONDS + GITLAB_WAIT))
gl_code() { curl -s -o /dev/null -w '%{http_code}' --max-time 8 "http://127.0.0.1:8080$1" 2>/dev/null; }
while [ "$SECONDS" -lt "$end" ]; do
  c_signin=$(gl_code /users/sign_in)
  c_ready=$(gl_code /-/readiness)
  if [ "$c_signin" = "200" ] || [ "$c_ready" = "200" ]; then gl_ok=1; break; fi
  printf '.'
  sleep 10
done
printf '\n'
if [ "$gl_ok" = 1 ]; then
  say "GitLab /users/sign_in : $(gl_code /users/sign_in)  (200=资产与DB皆可用)"
  say "GitLab /-/readiness   : $(gl_code /-/readiness)"
  say "GitLab /-/health      : $(gl_code /-/health)  (404=本构建已知 nginx 路由怪象，非故障)"
  say "GitLab /api/v4/version: $(curl -s --max-time 8 http://127.0.0.1:8080/api/v4/version 2>&1 | head -c 160)"
else
  say "GitLab : !! 未在 ${GITLAB_WAIT}s 内就绪（/users/sign_in 与 /-/readiness 均未返 200）"
  say "  末次探针: sign_in=$(gl_code /users/sign_in) readiness=$(gl_code /-/readiness) health=$(gl_code /-/health)"
fi

# ---------- 5. n8n / Registry / 监听端口 ----------
hdr "5. n8n / Registry / 监听端口"
say "n8n /healthz   : $(curl -s -o /dev/null -w '%{http_code}' --max-time 10 http://127.0.0.1:5678/healthz 2>&1)"
say "n8n /rest/login: $(curl -s -o /dev/null -w '%{http_code}' --max-time 10 http://127.0.0.1:5678/rest/login 2>&1)"
say "Registry /v2/  : $(curl -s -o /dev/null -w '%{http_code}' --max-time 10 http://127.0.0.1:5050/v2/ 2>&1)  (401=需认证，正常)"
say ""
say "--- 容器 ---"
docker compose ps 2>&1 | tee -a "$REPORT"
say ""
say "--- 监听端口 ---"
ss -ltn 2>/dev/null | grep -E ':(22|80|8080|5050|5678|5432)\b' | tee -a "$REPORT" || say "(无匹配)"

# ---------- 6. 资源 ----------
hdr "6. 资源占用"
free -m 2>&1 | head -3 | tee -a "$REPORT"
say "容器日志总量 : $(du -sh /var/lib/docker/containers 2>/dev/null | head -1)"
say "业务数据总量 : $(du -sh "$DEVOPS_DIR/data" 2>/dev/null | head -1)"
say ""
say "--- 各容器内存 ---"
docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}\t{{.CPUPerc}}' 2>&1 | tee -a "$REPORT"

# ---------- 7. GitLab 组件 ----------
hdr "7. GitLab 组件状态"
if docker compose exec -T gitlab gitlab-ctl status >/dev/null 2>&1; then
  docker compose exec -T gitlab gitlab-ctl status 2>&1 | head -30 | tee -a "$REPORT"
else
  say "gitlab-ctl status: !! 暂不可用（容器可能仍在初始化）"
fi

# ---------- 8. 结论 ----------
hdr "8. 结论"
if [ "$d_ok" = 1 ] && [ "$gl_ok" = 1 ]; then
  say "BOOT-RESULT: OK"
else
  say "BOOT-RESULT: PARTIAL (docker=$d_ok gitlab=$gl_ok)"
fi
say "完成时间: $(date -Is)"
