#!/usr/bin/env bash
# ============================================================================
# mem-forensics.sh —— WSL2 DevOps 平台「内存取证 / 主动回收」工具
# ----------------------------------------------------------------------------
# 建立日期：2026-09-19（内存深度分析 v2 + memory.reclaim 实验产物）
#
# 用法（WSL 内 root；本脚本会自动把 Windows 侧调用转交进 WSL）：
#   ./mem-forensics.sh              → report（等价 report，只读，零副作用）
#   ./mem-forensics.sh report       → 只读取证：真实占用 + swap 压力 + 谁在占
#   ./mem-forensics.sh reclaim      → 把各容器冷 anon 推进 swap，把 RAM 还给宿主
#   ./mem-forensics.sh reclaim 1G 3 → 每容器每轮 1G、共 3 轮
#   ./mem-forensics.sh dropcache    → 只丢页缓存（anon 不动，效果有限）
#   ./mem-forensics.sh health       → 4 容器 + GitLab/n8n 接口可用性
#
# ★★ 核心事实（实测，别再走弯路）：
#   1. 容器真实占用看 **cgroup v2 memory.stat 的 anon**，不要看 `docker stats`
#      （后者含页缓存，虚高 1GB+）。
#   2. 跨进程共享页要用 **PSS**（/proc/<pid>/smaps_rollup）才算得准；
#      RSS 会把 fork 出来的共享页重复计数（puma cluster RSS 虚高约 37%）。
#   3. 匹配 cgroup scope 必须用 docker inspect 的**完整**容器 Id；
#      `docker ps` 的短 id 匹配不到 /sys/fs/cgroup/system.slice/docker-<Id>.scope。
#   4. ★ dropCache / autoMemoryReclaim 只管**页缓存**，从不碰 **anon**。
#      anon 只有在有后备存储时才可能被换出 —— 也就是 swap。
#      2026-09-19 实测：dropCache 已开启的情况下 anon 仍稳在 4178MB，
#      显式执行 memory.reclaim 后才 4224MB → 606MB。这是两个不同机制。
#   5. ★ 「swap 已用」才是真正的压力指标，不是 anon。
#      有空余 RAM 时 Linux 会把已回收的页留在内存里；逻辑需求下降时，
#      表现为 swap used 下降，而不是 anon 下降。
# ============================================================================
set -euo pipefail

# ---- Windows 侧调用 → 自动转交进 WSL（与 build-builder-images-wsl2.sh 同套路） ----
if ! grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null; then
  SELF="$0"
  case "$SELF" in
    /e/*|/E/*)  SELF="/mnt/$(echo "${SELF#/}" | sed 's|^\([a-zA-Z]\)|/\L\1|')" ;;
  esac
  # 转成 WSL 内可见路径（E:\x\y.sh / E:/x/y.sh → /mnt/e/x/y.sh）
  if command -v cygpath >/dev/null 2>&1; then
    SELF="$(cygpath -u "$SELF" 2>/dev/null || echo "$SELF")"
  fi
  exec wsl.exe -d Ubuntu -u root --exec /usr/bin/bash -lc "MEMF_NO_RELAY=1 /usr/bin/bash '$SELF' $*"
fi

MEMF_NO_RELAY="${MEMF_NO_RELAY:-0}"

# ---------------------------------------------------------------- helpers ---
hr() { printf '%s\n' "------------------------------------------------------------"; }

# 全量容器 Id（★ 短 id 匹配不到 cgroup scope）
scope_of() {
  local cid="$1" id
  id="$(docker inspect -f '{{.Id}}' "$cid" 2>/dev/null)" || return 1
  printf '/sys/fs/cgroup/system.slice/docker-%s.scope' "$id"
}

containers() { docker ps --format '{{.ID}}'; }

name_of() { docker inspect -f '{{.Name}}' "$1" 2>/dev/null | tr -d '/'; }

# cgroup v2 memory.stat 单字段（字节）
cstat() {
  local scope="$1" key="$2"
  awk -v k="$key" '$1==k{print $2}' "$scope/memory.stat" 2>/dev/null || echo 0
}

mbref() { awk -v v="${1:-0}" 'BEGIN{printf "%.1f", v/1048576}'; }

# 单容器 PSS 合计（MB）—— 真实占比，天然处理 fork 共享页
pss_mb() {
  local scope="$1" total=0 p v
  [ -r "$scope/cgroup.procs" ] || { echo 0; return; }
  while read -r p; do
    [ -r "/proc/$p/smaps_rollup" ] || continue
    v="$(awk '/^Pss:/{print $2}' "/proc/$p/smaps_rollup" 2>/dev/null || echo 0)"
    total=$((total + ${v:-0}))
  done < "$scope/cgroup.procs"
  echo $((total / 1024))
}

# 宿主侧（Windows）内存 —— 尽力而为，interop 关掉时不报错
host_probe() {
  local ps=''
  for c in /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe \
           /mnt/c/Program\ Files/PowerShell/7/pwsh.exe; do
    [ -x "$c" ] && { ps="$c"; break; }
  done
  [ -n "$ps" ] || { echo "  (宿主探测跳过：interop 不可用)"; return 0; }
  "$ps" -NoProfile -Command '
    $os = Get-CimInstance Win32_OperatingSystem
    $v  = Get-Process -Name vmmemWSL -ErrorAction SilentlyContinue
    $wb = Get-Process -Name "WorkBuddy*" -ErrorAction SilentlyContinue
    "  TotalMB      = {0}" -f [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory/1MB,0)
    "  FreeMB       = {0}" -f [math]::Round($os.FreePhysicalMemory/1KB,0)
    if($v){"  vmmemWSL_MB  = {0}" -f [math]::Round(($v|Measure-Object WorkingSet64 -Sum).Sum/1MB,0)}else{"  vmmemWSL     = NOT RUNNING"}
    if($wb){"  WorkBuddy_MB = {0}  (procs={1})" -f [math]::Round(($wb|Measure-Object WorkingSet64 -Sum).Sum/1MB,0), $wb.Count}
  ' 2>/dev/null | tr -d '\r' || true
}

# ------------------------------------------------------------------ report ---
do_report() {
  echo "=== A) 容器真实占用（cgroup v2 anon / file / current，MB） ==="
  printf '%-16s %10s %10s %10s %10s\n' NAME anon_MB file_MB cur_MB PSS_MB
  local tot_a=0 tot_p=0
  for c in $(containers); do
    local scope n a f cu p
    scope="$(scope_of "$c")" || continue
    n="$(name_of "$c")"
    a=$(cstat "$scope" anon); f=$(cstat "$scope" file)
    cu="$(cat "$scope/memory.current" 2>/dev/null || echo 0)"
    p="$(pss_mb "$scope")"
    printf '%-16s %10s %10s %10s %10s\n' "$n" "$(mbref "$a")" "$(mbref "$f")" "$(mbref "$cu")" "$p"
    tot_a=$((tot_a + a)); tot_p=$((tot_p + p))
  done
  printf '%-16s %10s %10s %10s %10s\n' '== 合计 ==' "$(mbref "$tot_a")" - - "$tot_p"

  hr
  echo "=== B) guest 整体（free -m） ==="
  free -m

  hr
  echo "=== C) ★ swap 压力（真正的压力指标） ==="
  swapon --show 2>/dev/null || echo "  (无 swap)"
  awk '/^SwapTotal|^SwapFree/{printf "  %s %.0f MB\n", $1, $2/1024}' /proc/meminfo
  local st sf
  st=$(awk '/^SwapTotal/{print $2}' /proc/meminfo)
  sf=$(awk '/^SwapFree/{print $2}' /proc/meminfo)
  if [ "${st:-0}" -gt 0 ]; then
    awk -v s="$st" -v f="$sf" 'BEGIN{printf "  swap 使用率 = %.1f%%\n", (s-f)*100/s}'
  fi
  echo "  pswpin/pswpout 累计（页）: $(awk '/^pswpin|^pswpout/{printf "%s=%s ", $1, $2}' /proc/vmstat)"

  hr
  echo "=== D) 谁在 swap 里（top 8 by VmSwap） ==="
  local f p s
  for f in /proc/[0-9]*/status; do
    p="${f#/proc/}"; p="${p%/status}"
    s="$(awk '/^VmSwap:/{print $2}' "$f" 2>/dev/null || echo 0)"
    [ -n "$s" ] && [ "$s" -gt 20000 ] && \
      echo "$s|$p|$(tr -d '\000' < "/proc/$p/cmdline" 2>/dev/null | cut -c1-56)"
  done | sort -t'|' -k1 -rn | head -8 | \
    awk -F'|' '{printf "  %8.1f MB  pid=%-7s %s\n", $1/1024, $2, $3}'

  hr
  echo "=== E) 谁在内存里（top 8 by PSS） ==="
  local total=0 v
  for f in /proc/[0-9]*/smaps_rollup; do
    p="${f#/proc/}"; p="${p%/smaps_rollup}"
    v="$(awk '/^Pss:/{print $2}' "$f" 2>/dev/null || echo 0)"
    [ -n "$v" ] && [ "$v" -gt 30000 ] && \
      echo "$v|$p|$(tr -d '\000' < "/proc/$p/cmdline" 2>/dev/null | cut -c1-56)"
  done | sort -t'|' -k1 -rn | head -8 | \
    awk -F'|' '{printf "  %8.1f MB  pid=%-7s %s\n", $1/1024, $2, $3}'

  hr
  echo "=== F) 宿主（Windows）侧 ==="
  host_probe

  hr
  echo "★ 读法：anon=真实占用 / file=页缓存(可回收) / swap used=真实压力"
  echo "★ 若宿主吃紧 → ./mem-forensics.sh reclaim   把冷 anon 推进 swap 换回 RAM"
}

# ----------------------------------------------------------------- reclaim ---
do_reclaim() {
  local per="${1:-1G}" rounds="${2:-3}" r c scope n
  echo "=== memory.reclaim：每容器每轮 $per，共 $rounds 轮 ==="
  echo "--- 回收前 ---"
  free -m | awk '/^Mem:|^Swap:/{print "  "$0}'
  for r in $(seq 1 "$rounds"); do
    echo "  [第 $r 轮]"
    for c in $(containers); do
      scope="$(scope_of "$c")" || continue
      n="$(name_of "$c")"
      [ -w "$scope/memory.reclaim" ] || { echo "    $n: 无 memory.reclaim 接口，跳过"; continue; }
      # 半途满足会返回 EAGAIN/部分回收错误 → 忽略，下一轮继续
      if printf '%s' "$per" > "$scope/memory.reclaim" 2>/dev/null; then
        echo "    $n: ok"
      else
        echo "    $n: partial/none（已无可回收冷页）"
      fi
    done
  done
  echo "--- 回收后 ---"
  free -m | awk '/^Mem:|^Swap:/{print "  "$0}'
  echo "★ 完全可逆：被换出的页在下次访问时自动换回，无数据丢失风险。"
  echo "★ 代价：冷路径首次访问会多一次缺页（换回），延迟略升。"
}

# --------------------------------------------------------------- dropcache ---
do_dropcache() {
  local before after
  before=$(awk '/^MemFree:/{print $2}' /proc/meminfo)
  sync
  echo 3 > /proc/sys/vm/drop_caches
  after=$(awk '/^MemFree:/{print $2}' /proc/meminfo)
  awk -v b="$before" -v a="$after" 'BEGIN{printf "drop_caches 完成：MemFree %.0f → %.0f MB（+%.0f）\n", b/1024, a/1024, (a-b)/1024}'
  echo "★ 只影响页缓存；anon 纹丝不动（这是预期，别误判失败）。"
}

# ------------------------------------------------------------------ health ---
do_health() {
  echo "=== 容器状态 ==="
  docker ps --format '  {{.Names}}\t{{.Status}}'
  echo "=== ① GitLab 自身活性（★ 必须在容器内探：client IP=127.0.0.1 才落白名单） ==="
  local u code
  for u in /-/health /-/readiness /-/liveness; do
    code="$(docker exec gitlab curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://127.0.0.1:8080$u" 2>/dev/null || echo ERR)"
    printf '  docker exec gitlab %-14s -> %s\n' "$u" "$code"
  done
  echo "=== ② 宿主可达路径（经 docker-proxy，真实用户视角） ==="
  for u in "http://gitlab.local:8080/users/sign_in" \
           "http://n8n.local:5678/healthz" \
           "http://gitlab.local:5050/v2/"; do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$u" 2>/dev/null || echo ERR)"
    printf '  %-46s -> %s\n' "$u" "$code"
  done
  echo "★ ★★ 同一个 /-/health：容器内 200、宿主侧 404 —— 这不是故障。"
  echo "  该端点受 gitlab_rails['monitoring_whitelist']（默认只含 127.0.0.1）限制，"
  echo "  宿主机访问经 docker-proxy 后 client IP 变成 172.x，被 404 掉（GitLab 故意用 404 而非 403 以免泄漏存在性）。"
  echo "  ∴ 判 GitLab 活性看容器内探测；判对外可用性看 /users/sign_in=200。"
  echo "★ registry /v2/ 返回 401 是正常的 Bearer 挑战，不是鉴权失败。"
}

# -------------------------------------------------------------------- main ---
case "${1:-report}" in
  report)     do_report ;;
  reclaim)    do_reclaim "${2:-1G}" "${3:-3}" ;;
  dropcache)  do_dropcache ;;
  health)     do_health ;;
  all)        do_report; hr; do_health ;;
  -h|--help|help)
    sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//' ;;
  *)
    echo "未知子命令：$1" >&2
    echo "可用：report | reclaim [SIZE] [ROUNDS] | dropcache | health | all" >&2
    exit 2 ;;
esac
