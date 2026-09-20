#!/usr/bin/env bash
# ============================================================
# docker-hygiene.sh —— WSL2 平台的 docker 生成物卫生工具
#
# ★★★ 设计动机（一次真实事故，2026-09-20）：
#   用 `docker volume ls -f dangling=true`「边删边重新查询」清垃圾，删掉了
#   14GB 的 **活跃 runner cache 卷**。根因：`dangling` 的**结果集会随删除动作变化**
#   —— 该卷原本被 2 个 exited 容器引用（不算 dangling）；删掉那 2 个容器后它失去
#   引用，于是在下一个步骤「重新查询」时进入了 dangling 集合，被一并删除。
#   后果不是灾难（runner 会自动重建同名卷）但会造成**下一次 CI 冷启动**
#   （/cache 空 ⇒ 重下 android SDK/NDK >6GB）。
#
#   由此确立三条铁律（本工具据此实现）：
#   ① **先物化清单，再执行删除** —— 绝不「边删边重新查询条件」；
#   ② **`dangling` 不是安全判据** —— 退出容器的缓存卷会暂时算 dangling 却仍要用；
#   ③ **`runner-*` 卷与 `devops_*` 卷默认永不删** —— 前者是 runner 自管的跨 job 缓存
#      （删了 = 下一次 CI 冷启动），后者是 compose 管理的（删了 compose 会重建，
#      但会造成误导性空卷）。
#
# 用法：
#   bash scripts/tools/docker-hygiene.sh              # 只读报告（默认，安全）
#   bash scripts/tools/docker-hygiene.sh --apply      # 执行清理（仅清「安全集」）
#   bash scripts/tools/docker-hygiene.sh --apply --build-cache   # 附带清 build cache
#
# 「安全集」= dangling images + exited/created 容器 + dangling volumes
#             **但排除** runner-* / devops-* / 名字含 protect 的卷
# ============================================================
set -uo pipefail

APPLY=0
CLEAN_BUILD_CACHE=0
for a in "$@"; do
  case "$a" in
    --apply) APPLY=1 ;;
    --build-cache) CLEAN_BUILD_CACHE=1 ;;
    -h|--help) sed -n '2,40p' "$0"; exit 0 ;;
    *) echo "未知参数：$a" >&2; exit 2 ;;
  esac
done

# ---------- Windows → WSL 自动转交（盘符转小写）----------
if ! command -v docker >/dev/null 2>&1; then
  if command -v wsl.exe >/dev/null 2>&1; then
    SELF_POSIX="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
    _drv="$(printf '%s' "$SELF_POSIX" | sed -E 's|^/([a-zA-Z])/.*$|\1|' | tr 'A-Z' 'a-z')"
    _rest="$(printf '%s' "$SELF_POSIX" | sed -E 's|^/[a-zA-Z]/||')"
    exec wsl.exe -d Ubuntu -u root --exec /usr/bin/bash -lc \
      "/usr/bin/bash /mnt/$_drv/$_rest $(printf '%q ' "$@")"
  fi
  echo "找不到 docker，且无 wsl.exe 可转交" >&2
  exit 1
fi

hr() { printf '%s\n' "------------------------------------------------------------"; }

echo "=== docker 生成物卫生 $(date '+%F %T') ==="
docker system df 2>/dev/null

# ------------------------------------------------------------
# 1) 物化清单（★ 铁律①：所有清单在此一次性确定，后续删除不再重新查询）
# ------------------------------------------------------------
echo
echo "=== 1) 物化清单（一次性确定，后续删除不再重查）==="

mapfile -t ALL_VOLS      < <(docker volume ls -q 2>/dev/null)
mapfile -t DANG_VOLS_RAW < <(docker volume ls -q -f dangling=true 2>/dev/null)
mapfile -t DANG_IMGS     < <(docker images -f dangling=true -q 2>/dev/null)
mapfile -t EXITED_CTS    < <(docker ps -aq -f status=exited 2>/dev/null; docker ps -aq -f status=created 2>/dev/null)

# 受保护卷：runner 自管缓存 / compose 管理 / 名字带 protect
PROTECTED_VOLS=()
SAFE_VOLS=()
for v in "${DANG_VOLS_RAW[@]}"; do
  [ -z "$v" ] && continue
  case "$v" in
    runner-*|devops_*|*protect*)
      PROTECTED_VOLS+=("$v")
      ;;
    *)
      SAFE_VOLS+=("$v")
      ;;
  esac
done

echo "  dangling images : ${#DANG_IMGS[@]} 个"
echo "  exited/created 容器 : ${#EXITED_CTS[@]} 个"
echo "  dangling volumes : ${#DANG_VOLS_RAW[@]} 个（其中受保护 ${#PROTECTED_VOLS[@]}，可删 ${#SAFE_VOLS[@]}）"

if [ "${#PROTECTED_VOLS[@]}" -gt 0 ]; then
  echo
  echo "  ★ 受保护卷（判为 dangling 但【不删】）——正是 2026-09-20 事故的靶点："
  for v in "${PROTECTED_VOLS[@]}"; do
    mp=$(docker volume inspect "$v" --format '{{.Mountpoint}}' 2>/dev/null)
    sz=$(du -sh "$mp" 2>/dev/null | awk '{print $1}')
    nref=$(docker ps -aq 2>/dev/null | while read -r c; do
             docker inspect "$c" --format '{{range .Mounts}}{{.Name}} {{end}}' 2>/dev/null
           done | tr ' ' '\n' | grep -cx "$v")
    printf '    %-78s %-7s 引用容器数=%s\n' "$v" "${sz:-?}" "${nref:-0}"
  done
  echo "    ⇒ runner-* 卷删掉 = 下一次 CI 冷启动（重下 SDK/NDK）；如需真清，"
  echo "      请显式执行 docker volume rm <名> 并自行承担一次冷启动。"
fi

# ------------------------------------------------------------
# 2) 只读报告
# ------------------------------------------------------------
if [ "$APPLY" -eq 0 ]; then
  echo
  hr
  echo "★ 只读模式（未做任何改动）。执行清理请加 --apply（可再附 --build-cache）。"
  exit 0
fi

# ------------------------------------------------------------
# 3) 执行（严格按已物化清单）
# ------------------------------------------------------------
echo
hr
echo "=== 3) 执行清理（按已物化清单）==="

echo "--- 3.1 删 exited/created 容器 ---"
for c in "${EXITED_CTS[@]}"; do
  [ -z "$c" ] && continue
  nm=$(docker inspect "$c" --format '{{.Name}}' 2>/dev/null | tr -d '/')
  docker rm "$c" >/dev/null 2>&1 && echo "  ok   $c ($nm)" || echo "  SKIP $c ($nm)"
done

echo "--- 3.2 删 dangling images（★ 不重查）---"
for i in "${DANG_IMGS[@]}"; do
  [ -z "$i" ] && continue
  docker rmi "$i" >/dev/null 2>&1 && echo "  ok   $i" || echo "  SKIP $i（可能被引用）"
done

echo "--- 3.3 删 dangling volumes【安全集】（★ 不重查，受保护卷已剔除）---"
for v in "${SAFE_VOLS[@]+"${SAFE_VOLS[@]}"}"; do
  [ -z "${v:-}" ] && continue
  docker volume rm "$v" >/dev/null 2>&1 && echo "  ok   $v" || echo "  SKIP $v（可能被引用）"
done

if [ "$CLEAN_BUILD_CACHE" -eq 1 ]; then
  echo "--- 3.4 清 build cache（仅未引用项）---"
  before=$(docker system df --format '{{.Size}}' 2>/dev/null | tail -1)
  docker builder prune -f >/dev/null 2>&1 && echo "  ok   docker builder prune -f" || echo "  FAILED"
  echo "  （改前 build cache 行：$before）"
fi

echo
hr
echo "=== 改后快照 ==="
docker system df 2>/dev/null
echo
df -h / 2>/dev/null | tail -1
