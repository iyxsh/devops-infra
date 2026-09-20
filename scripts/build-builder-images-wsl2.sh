#!/usr/bin/env bash
# build-builder-images.sh — 批量构建 builder-* 预构建工具链镜像（WSL2 版，本地构建 + 推 GitLab 内置 Registry）
# ============================================================
# 背景：CI 每个 job 全新容器，6 平台每次 apt/apk/dnf 现场重装工具链
#       （ubuntu-22.04 实测 ~400s）。把工具链预构建进 builder-* 镜像后，
#       runner(pull_policy=if-not-present) 直接复用本地镜像零拉取，
#       before_script 检测 cmake 存在 -> 整段跳过。build job 从 ~8min 降到 ~1-2min。
#
# ★ 2026-09-19 改版（PVE/VM → WSL2）：
#   旧版 ssh 到 n8n VM(192.168.56.11) 构建、推旧的外部 registry(192.168.56.11:5000)。
#   WSL2 拓扑下改为：
#     · **在 WSL 发行版内用原生 docker 本地构建**（daemon 与 runner 共享同一镜像存储）
#     · **推送到 GitLab 内置 Container Registry**（gitlab.local:5050）
#     · Dockerfile 构建上下文直接读 /mnt/e/...（drvfs 直通，只有 9 个小文件，开销可忽略）
#
# 用法（Windows git-bash / cmd 均可；脚本会自己转交 WSL 执行）：
#   bash scripts/build-builder-images.sh                    # 全量 8 平台
#   bash scripts/build-builder-images.sh ubuntu-22.04       # 只构建单平台（先跑它验通路）
#   bash scripts/build-builder-images.sh --list             # 只列平台表，不构建
#   PUSH_REGISTRY=0 bash scripts/build-builder-images.sh    # 只本地 tag，不推 registry
#   NO_CACHE=1 bash scripts/build-builder-images.sh         # 强制不使用构建缓存
#   REGISTRY_NS=other.host:5050/ns/proj bash scripts/...    # 覆盖目标仓库
#   BASE_IMAGE=<reg>/iyxsh/ci-images/base-ubuntu-22.04:latest bash scripts/...  # 覆盖共享底座
#
# ★ 依赖（2026-09-19 起）：ubuntu 系 builder（ubuntu-22.04 / windows / android）改为
#   FROM 平台共享底座 iyxsh/ci-images/base-ubuntu-22.04。首次使用前先跑：
#     bash ci-images/build.sh base-ubuntu-22.04
#   底座缺失时本脚本会自动尝试 pull；仍失败则中止（不静默降级）。
#   非 ubuntu 系平台不依赖底座，可单独构建。
#
# ★ Dockerfile 位置（2026-09-19 修正）：读 $ROOT/docker/ 即 devops-infra/docker/，
#   与 AstrologAsStar/docker/（CNB 靶向、自包含）**故意不同源**。
#
# ★ 一致性铁律：REGISTRY_NS 必须 == 目标项目 .gitlab-ci.yml 里 BUILDER_REGISTRY 的展开值。
#   本项目 CI 中 BUILDER_REGISTRY 默认 = $CI_REGISTRY_IMAGE = <实例registry>/<项目小写路径>，
#   本机即 gitlab.local:5050/iyxsh/astrologasstar ⇒ 与下方默认 REGISTRY_NS 一致。
#   若在 GitLab 项目变量里覆盖了 BUILDER_REGISTRY，这里必须同步，否则 CI 拉不到镜像。
#
# ★ 为什么还要 push（既然本地已有镜像）：
#   runner 用 socket binding 共享宿主 daemon，if-not-present 命中本地镜像 ⇒ 日常确实零拉取；
#   push 是为了「镜像与代码同源可重建」—— 换机器/清空 docker 数据后仍能恢复，且是 registry 的正式副本。
# ============================================================
set -euo pipefail

WSL_DISTRO="${WSL_DISTRO:-Ubuntu}"

# ------------------------------------------------------------
# ① Windows 侧：转交 WSL 执行（本脚本只认 Linux 路径与原生 docker）
# ------------------------------------------------------------
if ! grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null; then
  SELF_POSIX="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  case "$SELF_POSIX" in
    /[a-zA-Z]/*)
      # ★★ 盘符必须**转小写**：git-bash 的 $PWD 可能是 /E/...，而 WSL 侧只有 /mnt/e/...
      #    （NTFS 大小写不敏感，但 WSL 的 drvfs 挂载点是小写）⇒ 原样保留大小写会
      #    `/usr/bin/bash: /mnt/E/...: No such file or directory`。2026-09-20 实测踩到。
      _drv="$(printf '%s' "$SELF_POSIX" | sed -E 's|^/([a-zA-Z])/.*$|\1|' | tr 'A-Z' 'a-z')"
      _rest="$(printf '%s' "$SELF_POSIX" | sed -E 's|^/[a-zA-Z]/||')"
      SELF_WSL="/mnt/$_drv/$_rest" ;;
    *) SELF_WSL="$SELF_POSIX" ;;
  esac
  echo ">>> [Windows] 转交 WSL 发行版 '${WSL_DISTRO}' 执行：$SELF_WSL"

  FWD=""
  for v in REGISTRY_NS PUSH_REGISTRY NO_CACHE FAIL_FAST GITLAB_PAT SKIP_LOGIN LOG_DIR; do
    eval "val=\${$v-}"
    [ -n "$val" ] && FWD="$FWD $v='$val'"
  done

  CMD="$FWD /usr/bin/bash '$SELF_WSL'${1:+ $*}"
  exec wsl.exe -d "$WSL_DISTRO" -u root --exec /usr/bin/bash -lc "$CMD"
fi

# ------------------------------------------------------------
# ② WSL 侧：正式执行
# ------------------------------------------------------------
REGISTRY_NS="${REGISTRY_NS:-gitlab.local:5050/iyxsh/astrologasstar}"
REGISTRY_HOST="${REGISTRY_NS%%/*}"

# ---- 平台共享底座（Layer 1）----
# ubuntu 系的 builder（ubuntu-22.04 / windows / android）改为 FROM 该底座、只落差异层
# （底座 = 平台级公共工具链，跨项目在 registry 内全局共享一份 blob）。
# 底座镜像由 devops-infra/ci-images/build.sh 构建推送（仓 iyxsh/ci-images）。
# 非 ubuntu 系（ubuntu-24.04 / debian-12 / alpine / rocky / fedora）无法共用 ubuntu 底座，
# 其 Dockerfile 不声明 ARG BASE_IMAGE ⇒ 本脚本自动跳过注入。
CI_BASE_REGISTRY="${CI_BASE_REGISTRY:-$REGISTRY_HOST/iyxsh/ci-images}"
# 全局覆盖（可选）：显式设 BASE_IMAGE 时对所有平台生效；不设则按平台自动选底座。
BASE_IMAGE_OVERRIDE="${BASE_IMAGE:-}"
# 平台 → 共享底座名（与 ci-images/catalog.yml 的 bases 段一一对应）
declare -A BASE_FOR=(
  [ubuntu-22.04]=base-ubuntu-22.04
  [ubuntu-24.04]=base-ubuntu-24.04
  [debian-12]=base-debian-12
  [alpine-3.20]=base-alpine-3.20
  [rockylinux-9]=base-rockylinux-9
  [fedora-40]=base-fedora-40
  [windows]=base-ubuntu-22.04
  [android]=base-ubuntu-22.04
)
PUSH_REGISTRY="${PUSH_REGISTRY:-1}"
NO_CACHE="${NO_CACHE:-0}"
SKIP_LOGIN="${SKIP_LOGIN:-0}"
FAIL_FAST="${FAIL_FAST:-1}"
LOG_DIR="${LOG_DIR:-/tmp/builder-img-logs}"

DOCKER=/usr/bin/docker
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOCKER_DIR="$ROOT/docker"
ONLY="${1:-ALL}"
[ "$ONLY" = "--list" ] && ONLY="__LIST__"

# ---- 平台表（顺序即构建顺序：金样平台 ubuntu-22.04 打头，便于快速验通路）----
# ★ 2026-09-19 二轮起：全部平台均为「**纯 FROM 对应 OS 家族底座**」（零差异层），
#   故 DESC 描述的是「由哪个底座提供工具链」，而非本镜像自装了什么。
PLATFORMS_ORDERED=(ubuntu-22.04 ubuntu-24.04 debian-12 alpine-3.20 rockylinux-9 fedora-40 windows android)
declare -A DESC=(
  [ubuntu-22.04]="base-ubuntu-22.04 + lcov（差异层仅 lcov）"
  [ubuntu-24.04]="base-ubuntu-24.04（零差异层）"
  [debian-12]="base-debian-12（零差异层）"
  [alpine-3.20]="base-alpine-3.20（零差异层）"
  [rockylinux-9]="base-rockylinux-9（零差异层）"
  [fedora-40]="base-fedora-40（零差异层）"
  [windows]="base-ubuntu-22.04 + mingw-w64 posix（交叉工具链）"
  [android]="base-ubuntu-22.04（零差异层；NDK 在宿主卷 /opt/ci-cache/ndk）"
)
# 注：CNB 侧（.cnb.yml）以 docker.build 直接复用本目录 Dockerfile.builder-<平台>，由 CNB 现场构建；
#     其中 android 因 CNB 无宿主卷可挂，改用 docker/Dockerfile.builder-cnb-android（NDK 打进镜像）。
#     该文件不在本平台表内 ⇒ 本脚本不构建/推送它。

if [ "$ONLY" = "__LIST__" ]; then
  printf '%-16s %-12s %s\n' "平台 id" "Dockerfile" "说明"
  printf '%-16s %-12s %s\n' "----------------" "------------" "------------------------------------------"
  for p in "${PLATFORMS_ORDERED[@]}"; do
    printf '%-16s %-12s %s\n' "$p" "Dockerfile.builder-$p" "${DESC[$p]}"
  done
  exit 0
fi

if [ "$ONLY" != "ALL" ]; then
  BUILD_LIST=()
  hit=0
  for p in "${PLATFORMS_ORDERED[@]}"; do [ "$p" = "$ONLY" ] && { BUILD_LIST+=("$p"); hit=1; }; done
  [ "$hit" = "1" ] || { echo "!! 未知平台: $ONLY"; echo "   可选: ${PLATFORMS_ORDERED[*]}  或 --list"; exit 1; }
else
  BUILD_LIST=("${PLATFORMS_ORDERED[@]}")
fi

echo "============================================================"
echo "  builder 工具链镜像构建（WSL2 本地）"
echo "------------------------------------------------------------"
echo "  发行版      : $WSL_DISTRO   （内核 $(uname -r)）"
echo "  仓库根      : $ROOT"
echo "  目标 Registry: $REGISTRY_NS"
echo "  待构建平台  : ${BUILD_LIST[*]}"
echo "  推送        : $([ "$PUSH_REGISTRY" = "1" ] && echo 是 || echo 否)   免缓存: $([ "$NO_CACHE" = "1" ] && echo 是 || echo 否)"
echo "============================================================"

# ---- ③ 前置检查 ----
echo ">>> 前置检查 ..."
$DOCKER info >/dev/null 2>&1 || { echo "!! docker daemon 不可用。先跑 devops-start.cmd。"; exit 1; }
echo "    docker daemon : OK ($($DOCKER info --format '{{.ServerVersion}}'))"

for p in "${BUILD_LIST[@]}"; do
  f="$DOCKER_DIR/Dockerfile.builder-$p"
  [ -f "$f" ] || { echo "!! 缺少 $f"; exit 1; }
done
echo "    Dockerfile    : OK (${#BUILD_LIST[@]} 个)"

AVAIL_MB=$(df -Pm / | awk 'NR==2{print $4}')
echo "    rootfs 余量   : ${AVAIL_MB}MB"
if [ "${AVAIL_MB:-0}" -lt 8000 ]; then
  echo "    ⚠ rootfs 余量 < 8GB，8 个镜像可能不够（估算需 6~9GB）。建议先清理：$DOCKER image prune -a"
fi

# ---- ④ Registry 登录（仅推送时需要）----
if [ "$PUSH_REGISTRY" = "1" ] && [ "$SKIP_LOGIN" != "1" ]; then
  # ★★ 坑（2026-09-19 实测）：GitLab 新版 **routable token** 形如
  #    glpat-<32字符>.<后缀>  —— **中间有点**。用 `[A-Za-z0-9_-]+` 提取会在点处截断，
  #    拿到 38 字符的残缺串 ⇒ docker login 报 "HTTP Basic: Access denied"，
  #    且报错文案会误导成"token 错误/过期/scope 不足"。正则必须含 `.`。
  declare -a PAT_SRC=() PAT_VAL=()
  if [ -n "${GITLAB_PAT:-}" ]; then
    PAT_SRC+=("\$GITLAB_PAT 环境变量"); PAT_VAL+=("$GITLAB_PAT")
  fi
  for src in /home/lifan/devops/.bootstrap \
             /mnt/e/data/gitCode/AIO/devops-infra/.secrets/gitlab_pat.txt; do
    [ -f "$src" ] || continue
    tok="$(grep -oE 'glpat-[A-Za-z0-9._-]+' "$src" 2>/dev/null | head -1 || true)"
    [ -n "$tok" ] && { PAT_SRC+=("$src"); PAT_VAL+=("$tok"); }
  done
  [ "${#PAT_VAL[@]}" -gt 0 ] || { echo "!! 未找到 PAT。设 GITLAB_PAT=<token> 或检查 .secrets/gitlab_pat.txt"; exit 1; }

  echo ">>> 登录 $REGISTRY_HOST （user=root，PAT 候选 ${#PAT_VAL[@]} 个）..."
  login_ok=0
  for i in "${!PAT_VAL[@]}"; do
    tok="${PAT_VAL[$i]}"
    if printf '%s' "$tok" | $DOCKER login "$REGISTRY_HOST" -u root --password-stdin >/dev/null 2>&1; then
      echo "    docker login : OK  （len=${#tok}，取自 ${PAT_SRC[$i]}）"
      login_ok=1; break
    fi
    echo "    候选 len=${#tok} 登录失败（取自 ${PAT_SRC[$i]}），试下一个…"
  done
  [ "$login_ok" = "1" ] || { echo "!! 所有 PAT 候选均登录失败。确认 GitLab 已就绪（冷启动约 10 分钟）且 PAT scope=api。"; exit 1; }
fi

# ---- ⑤ 构建 ----
mkdir -p "$LOG_DIR"
declare -a OK_LIST=() FAIL_LIST=()
for p in "${BUILD_LIST[@]}"; do
  echo ""
  echo "==================== builder-$p ===================="
  echo "    说明: ${DESC[$p]}"
  LOG="$LOG_DIR/build-$p.log"
  DF="$DOCKER_DIR/Dockerfile.builder-$p"
  # ★★ 坑（2026-09-19 实测）：buildkit 默认(--provenance=mode=min)会额外产出
  #    attestation 清单，把结果包成 OCI image index（manifest list）。
  #    GitLab 内置 registry 拒收这种 index，push 报：
  #      error from registry: blob unknown to registry - sha256:<attestation 清单>
  #    注意此时**上传的 layer 其实都成功了**（同层已存在），只有 manifest 落不下去，
  #    所以失败信息很具迷惑性。关掉 provenance/sbom 后 push 正常返回 digest。
  ARGS=(--provenance=false --sbom=false)
  [ "$NO_CACHE" = "1" ] && ARGS+=(--no-cache)
  # 按平台注入对应的共享底座地址（Dockerfile 里声明了 ARG BASE_IMAGE 才注入）
  PLAT_BASE="${BASE_IMAGE_OVERRIDE:-$CI_BASE_REGISTRY/${BASE_FOR[$p]:-base-ubuntu-22.04}:latest}"
  if grep -q '^ARG BASE_IMAGE' "$DF"; then
    ARGS+=(--build-arg "BASE_IMAGE=$PLAT_BASE")
    # 底座预检：本地有就用本地的（零拉取）；没有则尝试 pull；仍失败直接中止，不静默降级
    if ! $DOCKER image inspect "$PLAT_BASE" >/dev/null 2>&1; then
      if $DOCKER pull "$PLAT_BASE" >/dev/null 2>&1; then
        echo "    base     : pulled $PLAT_BASE"
      else
        echo "    ❌ 共享底座缺失且拉取失败：$PLAT_BASE"
        echo "       先构建底座：bash ci-images/build.sh ${BASE_FOR[$p]:-base-ubuntu-22.04}"
        exit 1
      fi
    else
      echo "    base     : local $PLAT_BASE"
    fi
  fi

  # ★ docker 29 的 `docker build` 已是 buildx 别名：-f 必须在位置参数(PATH)之前，
  #   漏写 -f 会把 Dockerfile 路径当成 PATH 传进去，报 "buildx build requires 1 argument"。
  if $DOCKER build "${ARGS[@]}" -f "$DF" -t "builder-$p" "$DOCKER_DIR" >"$LOG" 2>&1; then
    SIZE=$($DOCKER image inspect "builder-$p" --format '{{.Size}}' | awk '{printf "%.1fMB", $1/1048576}')
    echo "    ✅ 构建 OK  (size: $SIZE)"
    OK_LIST+=("$p")
  else
    echo "    ❌ 构建 FAIL —— 日志尾部（完整日志 $LOG）:"
    tail -25 "$LOG" | sed 's/^/       /'
    FAIL_LIST+=("$p")
    if [ "$FAIL_FAST" = "1" ]; then
      echo ""
      echo "!! FAIL_FAST=1：中断。已成功 ${#OK_LIST[@]} 个：[${OK_LIST[*]:-}]"
      exit 1
    fi
  fi
done

# ---- ⑥ 打 tag 到目标仓库 + 推送 ----
echo ""
echo "==================== 打 tag / 推送 ===================="
for p in "${OK_LIST[@]}"; do
  FULL="$REGISTRY_NS/builder-$p:latest"
  $DOCKER tag "builder-$p" "$FULL" || { echo "  !! tag 失败: builder-$p"; continue; }
  echo "  tagged  $FULL"

  if [ "$PUSH_REGISTRY" = "1" ]; then
    if $DOCKER push "$FULL" >"$LOG_DIR/push-$p.log" 2>&1; then
      DIGEST=$($DOCKER image inspect "$FULL" --format '{{index .RepoDigests 0}}' 2>/dev/null || echo '-')
      echo "  pushed  ✅  $DIGEST"
    else
      echo "  pushed  ❌  日志尾部:"; tail -8 "$LOG_DIR/push-$p.log" | sed 's/^/       /'
      FAIL_LIST+=("$p(push)")
    fi
  fi
done

# ---- ⑦ 汇总 ----
echo ""
echo "============================================================"
echo "  汇总"
echo "------------------------------------------------------------"
printf '  成功: %d  %s\n' "${#OK_LIST[@]}" "[${OK_LIST[*]:-}]"
printf '  失败: %d  %s\n' "${#FAIL_LIST[@]}" "[${FAIL_LIST[*]:-}]"
echo ""
echo "  CI 期望的镜像名（.gitlab-ci.yml → BUILD_IMAGE）:"
echo "    ${REGISTRY_NS}/builder-ubuntu-22.04:latest"
echo "    ...（其余平台同理）"
echo ""
echo "  下一步："
echo "    1) 本地镜像已就位 ⇒ runner(socket binding + if-not-present) 直接命中，无需等待拉取"
echo "    2) 触发 pipeline 验证：gitlab.local:8080 → 项目 → CI/CD → Pipelines → Run pipeline"
echo "============================================================"

[ "${#FAIL_LIST[@]}" -eq 0 ] || exit 1
