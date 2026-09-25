#!/bin/sh
# ci_bootstrap.sh —— 为 CI 作业尽力补齐 python3-yaml（YAML 完整解析所需的唯一可选依赖）
#
# 设计约束
# --------
# · **绝不失败**：装不上不是错误。ci_lint.py 会自动退化为「YAML 结构校验」并打一条
#   soft WARNING，门禁照常给出结论 —— 遵守「可选依赖缺失须优雅 skip」的既有铁律。
# · 共享底座 base-ubuntu-22.04 实测（2026-09-25）：有 python3(3.10) / bash / jq /
#   curl / git，**没有** pyyaml、**没有** pip ⇒ 只能走 apt。
# · 默认 apt 源在本网络下极慢，故先尽力换中科大 USTC 镜像；换源失败不影响后续尝试。
# · 若底座将来直接内置 python3-yaml，本脚本首行判断即会短路退出（零开销）。

set -u

if python3 -c 'import yaml' 2>/dev/null; then
  echo "[bootstrap] python3-yaml 已就绪 ⇒ YAML 走完整解析"
  exit 0
fi

echo "[bootstrap] 尝试安装 python3-yaml（失败不致命，门禁会退化为结构校验）"

if ! command -v apt-get >/dev/null 2>&1; then
  echo "[bootstrap] 本镜像无 apt-get ⇒ 跳过"
  exit 0
fi

if [ "$(id -u)" = "0" ]; then SUDO=""; else SUDO="sudo"; fi
command -v sudo >/dev/null 2>&1 || SUDO=""

# 换源（尽力而为）：Ubuntu 22.04 用 .list，24.04+ 用 deb822(.sources)，两者都处理
for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
  [ -f "$f" ] || continue
  $SUDO sed -i \
    's|http://archive.ubuntu.com/ubuntu|http://mirrors.ustc.edu.cn/ubuntu|g; s|https://archive.ubuntu.com/ubuntu|http://mirrors.ustc.edu.cn/ubuntu|g; s|http://security.ubuntu.com/ubuntu|http://mirrors.ustc.edu.cn/ubuntu|g; s|https://security.ubuntu.com/ubuntu|http://mirrors.ustc.edu.cn/ubuntu|g' \
    "$f" 2>/dev/null || true
done

$SUDO apt-get update -qq >/dev/null 2>&1 || true
DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y -qq python3-yaml >/dev/null 2>&1 || true

if python3 -c 'import yaml' 2>/dev/null; then
  echo "[bootstrap] python3-yaml 安装成功 ⇒ YAML 走完整解析"
else
  echo "[bootstrap][WARN] 未能安装 python3-yaml ⇒ ci_lint.py 退化为 YAML 结构校验"
fi
exit 0
