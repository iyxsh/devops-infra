#!/bin/sh
# ============================================================================
# 功能分支「一键开出 + 推三端」—— 本地这一段流程的**唯一入口**。
#
# 用法
#   sh scripts/tools/dev-branch.sh new  <branch> [-m "初始提交说明"]
#   sh scripts/tools/dev-branch.sh push [-m "提交说明"] [<branch>]
#
#   new   从**最新远端 develop** 切出新分支（铁律：绝不从固定分支直接开发）
#   push  提交（给了 -m 才提交）并把当前分支推到三端
#
# ★★ 为什么把 gitlab 放在**最后**推（本脚本最重要的设计点）
#
#   服务端已实现「push 功能分支 ⇒ 自动发起 <分支>→develop 晋升」：
#     GitLab push 事件 → wf-02 事件网关 → wf-15 晋升编排（建三端 MR/PR）
#   GitLab 的 push 事件是**即时**投递的。若 gitlab 先推，n8n 立刻接手，
#   而此刻 atomgit / cnb 上**还没有这个分支** ⇒ wf-15 建镜像端 PR 必失败。
#   ⇒ 顺序固定为 atomgit → cnb → **gitlab 最后**：
#      「推 gitlab」= 宣布该分支已就绪，请服务端接手。
#
# ★ 末尾做**可判定终态**核对：三端 refs/heads/<branch> 的 sha 必须全等，
#   任一缺失或不等即以非 0 退出（不静默成功）。
# ============================================================================
set -eu

usage() {
    sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
}

[ $# -ge 1 ] || usage
CMD="$1"; shift

# --- 远端发现（按 remote 名，与 release_promote.py 的 host 判别保持一致的集合）---
REMOTES="atomgit cnb gitlab"          # ← 顺序即推送顺序，gitlab 必须最后
have_remote() { git remote | grep -qx "$1"; }

# --- 参数解析 ---
MSG=""
BRANCH=""
while [ $# -gt 0 ]; do
    case "$1" in
        -m) shift; MSG="${1:-}";;
        -h|--help) usage;;
        -*) echo "未知参数：$1" >&2; usage;;
        *) BRANCH="$1";;
    esac
    shift
done

is_fixed() {
    case "$1" in develop|test|main) return 0;; *) return 1;; esac
}

# --- 前置：不得在固定分支上开发（铁律）---
case "$CMD" in
    new)
        [ -n "$BRANCH" ] || { echo "new 需要 <branch> 参数" >&2; usage; }
        if is_fixed "$BRANCH"; then
            echo "拒绝：$BRANCH 是固定分支（develop/test/main），不得作为功能分支开发。" >&2
            exit 1
        fi
        echo "[1/4] fetch 三端（拿最新 develop）"
        git fetch --all --prune
        echo "[2/4] 从最新远端 develop 切出 $BRANCH"
        if git show-ref --verify --quiet "refs/heads/$BRANCH"; then
            git checkout "$BRANCH"
        else
            git checkout -b "$BRANCH" gitlab/develop 2>/dev/null || git checkout -b "$BRANCH" origin/develop
        fi
        if [ -n "$MSG" ]; then
            git add -A
            git commit -m "$MSG"
        fi
        BRANCH_NOW="$(git branch --show-current)"
        ;;
    push)
        BRANCH_NOW="${BRANCH:-$(git branch --show-current)}"
        if [ -z "$BRANCH_NOW" ]; then echo "无法确定分支（detached HEAD？）" >&2; exit 1; fi
        if is_fixed "$BRANCH_NOW"; then
            echo "拒绝：$BRANCH_NOW 是固定分支，固定分支一律走合并请求，不得本地直推。" >&2
            exit 1
        fi
        if [ -n "$MSG" ]; then
            git add -A
            git commit -m "$MSG"
        fi
        echo "[1/4] fetch 三端"
        git fetch --all --prune
        ;;
    *) usage;;
esac

echo "[3/4] 按 atomgit → cnb → gitlab 顺序推送 $BRANCH_NOW"
for r in $REMOTES; do
    have_remote "$r" || { echo "  跳过：无远端 $r"; continue; }
    if [ "$r" = gitlab ]; then
        echo "  → $r（最后一个：推完即触发服务端晋升编排）"
    else
        echo "  → $r"
    fi
    git push "$r" "refs/heads/$BRANCH_NOW:refs/heads/$BRANCH_NOW"
done

echo "[4/4] 核对三端 refs/heads/$BRANCH_NOW 是否全等"
SHA=""
BAD=""
for r in $REMOTES; do
    have_remote "$r" || continue
    S="$(git ls-remote "$r" "refs/heads/$BRANCH_NOW" 2>/dev/null | awk '{print $1}')"
    if [ -z "$S" ]; then
        echo "  $r: **缺失**"
        BAD="$BAD $r"
    else
        echo "  $r: $(echo "$S" | cut -c1-12)"
        if [ -z "$SHA" ]; then
            SHA="$S"
        elif [ "$SHA" != "$S" ]; then
            BAD="$BAD $r(不等)"
        fi
    fi
done
if [ -n "$BAD" ]; then
    echo "✗ 三端未达成一致：$BAD" >&2
    echo "  ⇒ 不要在这里停手：先补齐缺失端再重推（gitlab 必须最后推）。" >&2
    exit 1
fi
echo "✓ 三端一致 $(echo "$SHA" | cut -c1-12) —— gitlab 已最后推，服务端应已接手晋升（wf-02 ⇒ wf-15）。"
echo "  后续在 GitLab 审批单上评论 /wb-approve 即可；镜像端与三级晋升全在服务端完成。"
