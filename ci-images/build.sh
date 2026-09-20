#!/usr/bin/env bash
# ============================================================
# build.sh — 构建并推送「共享 CI 基础镜像」到 GitLab 内置 Container Registry
# ------------------------------------------------------------
# 目标仓（默认）：gitlab.local:5050/iyxsh/ci-images
#
# 用法（Windows git-bash / cmd 均可，脚本自行转交 WSL 执行）：
#   bash ci-images/build.sh                       # 构建全部（L1 底座 + L2 工具链，按依赖序）
#   bash ci-images/build.sh base-ubuntu-22.04     # 只构建指定镜像
#   bash ci-images/build.sh tc-rust tc-node       # 按序构建工具链层（顺序不能反）
#   bash ci-images/build.sh --list                # 只列清单，不构建
#   PUSH_REGISTRY=0 bash ci-images/build.sh       # 只本地 tag，不推 registry
#   NO_CACHE=1      bash ci-images/build.sh       # 强制不使用构建缓存
#
# ★ 平台锁（关键，勿删）：Docker 29 + containerd snapshotter 下 `docker build`
#   产出的 OCI image index 含 provenance attestation 子清单，直推 GitLab Registry
#   会报「blob unknown to registry」。构建与推送均加 `--platform linux/amd64`
#   只推单平台清单即可绕开（流水线 #7 实证：一次成功，rmi 后 pull 复核通过）。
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
  for v in REGISTRY_NS PUSH_REGISTRY NO_CACHE; do
    eval "val=\${$v-}"
    [ -n "$val" ] && FWD="$FWD $v='$val'"
  done
  CMD="$FWD /usr/bin/bash '$SELF_WSL'${1:+ $*}"
  exec wsl.exe -d "$WSL_DISTRO" -u root --exec /usr/bin/bash -lc "$CMD"
fi

# ------------------------------------------------------------
# ② WSL 侧：正式执行
# ------------------------------------------------------------
REGISTRY_NS="${REGISTRY_NS:-gitlab.local:5050/iyxsh/ci-images}"
PUSH_REGISTRY="${PUSH_REGISTRY:-1}"
NO_CACHE="${NO_CACHE:-0}"
PLATFORM="${PLATFORM:-linux/amd64}"
DOCKER=/usr/bin/docker
HERE="$(cd "$(dirname "$0")" && pwd)"
# ---- 位置参数解析 ----
# ★ 支持**多个**镜像名（按给出的顺序构建）——工具链层有依赖顺序，必须按序构建：
#     build.sh tc-rust tc-node      ← 顺序不能反
#   0 个参数 = 全部（ALL_IMAGES 的数组顺序，天然满足依赖序）。
ONLY="ALL"
if [ "$#" -gt 0 ]; then
  ONLY="ARGS"
  [ "$1" = "--list" ] && ONLY="__LIST__"
fi

# ---- 镜像清单（Dockerfile.<name>）----
# ★ 2026-09-19：从「单一底座」扩成「多 OS 家族底座目录」。
#   原因：AAS/ZM 两项目共有 **8 个 OS 家族**的 builder，但旧共享库只覆盖 ubuntu-22.04，
#   其余 5 个 OS 家族（ubuntu-24.04/debian-12/fedora-40/rockylinux-9/alpine-3.20）
#   各自 FROM 原始镜像重装 cmake/make/g++/git/curl/jq ⇒ 完全无法跨项目去重。
#   现为每个 OS 家族建一份底座，新项目只要同 OS 家族即可直接命中。
#   顺序：apt 系(USTC) → apt 系(USTC) → dnf 系(aliyun/USTC) → apk 系(aliyun)
#   清单与 ci-images/catalog.yml 的 bases 段一一对应。
BASES=(
  base-ubuntu-22.04
  base-ubuntu-24.04
  base-debian-12
  base-fedora-40
  base-rockylinux-9
  base-alpine-3.20
)

# ---- L2 工具链层（Dockerfile.tc-*）----
# ★ 2026-09-20：抽出「昂贵且高频复用」的工具链层，跨项目共享。
#   迁移前：Rust 与 Node 的**逐字相同**装法在 ZM 三个 builder 里各写一遍 ⇒ registry
#   里三份近重复层；新 Rust/Tauri 项目还要再抄一遍。
# ★★ 顺序铁律（勿打乱）：base → tc-rust → tc-node。
#   Docker 镜像是线性链，tc-node **FROM** tc-rust（file 内 ARG CI_TC_RUST），
#   故必须先构建 tc-rust 并推送到位，否则 tc-node 构建时拉不到基础镜像。
#   清单与 ci-images/catalog.yml 的 toolchains 段一一对应。
TOOLCHAINS=(
  tc-rust
  tc-node
)

declare -A DESC=(
  [base-ubuntu-22.04]="ubuntu22.04 + USTC源 + 公共工具链(cmake/build-essential/git/python3/curl/jq/unzip)"
  [base-ubuntu-24.04]="ubuntu24.04 + USTC源(deb822) + 同款公共工具链"
  [base-debian-12]="debian12   + USTC源(deb822) + 同款公共工具链"
  [base-fedora-40]="fedora40   + aliyun源(dnf)   + gcc-c++/pkgconf 等 dnf 等价包"
  [base-rockylinux-9]="rocky9     + USTC源(dnf)    + gcc-c++/pkgconf 等 dnf 等价包"
  [base-alpine-3.20]="alpine3.20  + aliyun源(apk)   + build-base/pkgconf 等等价包"
  [tc-rust]="[L2] base-ubuntu-22.04 + rustup/cargo(minimal stable, rsproxy.cn dist + rsproxy crates 稀疏索引)"
  [tc-node]="[L2] tc-rust + Node.js v22.14.0(npm/npx, npmmirror) —— 累积含 Rust"
)

# 全部镜像（构建顺序即数组顺序）
ALL_IMAGES=("${BASES[@]}" "${TOOLCHAINS[@]}")

log() { printf '\n=== %s ===\n' "$*"; }

if [ "$ONLY" = "__LIST__" ]; then
  echo "可用共享镜像（$REGISTRY_NS）："
  echo "  ── L1 原始系统底座（每 OS 家族一份）──"
  for b in "${BASES[@]}"; do printf '  %-22s %s\n' "$b" "${DESC[$b]:-}"; done
  echo "  ── L2 工具链层（跨项目共享，链式累积）──"
  for t in "${TOOLCHAINS[@]}"; do printf '  %-22s %s\n' "$t" "${DESC[$t]:-}"; done
  exit 0
fi

if [ "$ONLY" = "ARGS" ]; then
  for a in "$@"; do
    if [ -z "${DESC[$a]:-}" ]; then
      echo "!! 未知镜像：$a" >&2
      echo "   可用：${ALL_IMAGES[*]}" >&2
      exit 2
    fi
  done
fi

if [ "$PUSH_REGISTRY" = "1" ]; then
  log "docker login $REGISTRY_NS"
  PAT_FILE=/mnt/e/data/gitCode/AIO/devops-infra/.secrets/gitlab_pat.txt
  if [ -f "$PAT_FILE" ]; then
    PAT="$(tr -d '\r\n' < "$PAT_FILE")"
    printf '%s' "$PAT" | $DOCKER login "${REGISTRY_NS%%/*}" -u root --password-stdin >/dev/null \
      && echo "login OK (root via PAT)"
  else
    echo "!! 未找到 PAT 文件：$PAT_FILE（可 PUSH_REGISTRY=0 跳过推送）" >&2
    exit 3
  fi
fi

if [ "$ONLY" = "ALL" ]; then
  TARGETS=("${ALL_IMAGES[@]}")
else
  TARGETS=("$@")          # 按调用方给出的顺序 —— 依赖序由调用方负责（tc-rust 必在 tc-node 前）
fi

BUILD_ARGS=()
[ "$NO_CACHE" = "1" ] && BUILD_ARGS+=(--no-cache)

for b in "${TARGETS[@]}"; do
  DF="$HERE/Dockerfile.$b"
  IMG="$REGISTRY_NS/$b:latest"
  log "构建 $IMG  (${DESC[$b]:-})"
  [ -f "$DF" ] || { echo "!! 缺 Dockerfile：$DF" >&2; exit 4; }
  # 构建上下文 = ci-images/（本目录仅含若干 Dockerfile，上下文极小）
  $DOCKER build --platform "$PLATFORM" "${BUILD_ARGS[@]}" -f "$DF" -t "$IMG" "$HERE"

  if [ "$PUSH_REGISTRY" = "1" ]; then
    log "推送 $IMG"
    $DOCKER push --platform "$PLATFORM" "$IMG"
  fi
done

log "完成"
for b in "${TARGETS[@]}"; do
  IMG="$REGISTRY_NS/$b:latest"
  printf '  %-40s %s\n' "$IMG" "$($DOCKER image inspect "$IMG" --format '{{.Id}} ({{.Size}})' 2>/dev/null || echo '(missing)')"
done
