#!/usr/bin/env bash
# prune-merged-feature-branches.sh —— 分支卫生「次级安全网」
#
# 目的：删除**已合并进 develop 的、非保护的**功能分支，清理"合并时删源失败"留下的漏网分支。
#       主机制是「合并即删源」（见技能 gitlab-release-promotion §6b）；本脚本只兜底。
#
# 安全性：
#   - 默认 **dry-run**（只打印，不删除）；加 `--apply` 才真正删除。
#   - **永不触碰** develop / test / main / master / release/* / hotfix/*（固定分支）。
#   - 只删「已合并进该端 develop/test/main」的普通分支（未合并的分支一律保留）。
#   - 逐端独立判断（gitlab / cnb / atomgit 各自的分支集合可能不同）。
#
# 用法：
#   bash scripts/prune-merged-feature-branches.sh              # dry-run（默认）
#   bash scripts/prune-merged-feature-branches.sh --apply      # 真删
#   REMOTES="gitlab cnb" bash scripts/prune-merged-feature-branches.sh
#
# 风险：删除的是**远端分支**。虽然只删已合并的，仍建议先跑 dry-run 复核输出再 --apply。

set -uo pipefail

REMOTES="${REMOTES:-gitlab cnb atomgit}"
BASE_BRANCHES="${BASE_BRANCHES:-develop test main}"   # 合并到其中之一即视为"已合并"
APPLY=0
[ "${1:-}" = "--apply" ] && APPLY=1

# 固定/受保护分支：任何情况下都不删
PROTECTED_RE='^(develop|test|main|master)$|^(release|hotfix)/'

echo "=========================================================="
echo " prune-merged-feature-branches.sh"
echo " mode      : $([ $APPLY -eq 1 ] && echo 'APPLY（真删）' || echo 'DRY-RUN（只打印）')"
echo " remotes   : $REMOTES"
echo " bases     : $BASE_BRANCHES  （合并进其中之一即判为已合并）"
echo " protected : develop|test|main|master|release/*|hotfix/*  （永不删）"
echo "=========================================================="

total_deleted=0
total_skipped=0

for r in $REMOTES; do
  echo
  echo "### remote: $r"
  # 确保存在该远端
  if ! git remote get-url "$r" >/dev/null 2>&1; then
    echo "  (无此远端，跳过)"
    continue
  fi

  # 拉取所有分支引用 + 修剪已删除的
  if ! git fetch -q --prune --no-tags "$r" '+refs/heads/*:refs/remotes/'"$r"'/*' 2>/dev/null; then
    echo "  (fetch 失败，跳过)"
    continue
  fi

  # 该端的 base 引用（用于判断"已合并"）
  base_refs=()
  for b in $BASE_BRANCHES; do
    if git rev-parse --verify -q "$r/$b" >/dev/null; then
      base_refs+=("$r/$b")
    fi
  done
  if [ ${#base_refs[@]} -eq 0 ]; then
    echo "  (无任一 base 分支引用，跳过)"
    continue
  fi

  # 遍历该端所有远端分支
  while read -r branch; do
    [ -z "$branch" ] && continue
    # 固定/受保护分支 -> 跳过
    if echo "$branch" | grep -Eq "$PROTECTED_RE"; then
      continue
    fi

    # 是否已合并进任一 base？（是 base 的祖先即为已合并）
    merged=0
    for br in "${base_refs[@]}"; do
      if git merge-base --is-ancestor "$r/$branch" "$br" 2>/dev/null; then
        merged=1
        merged_into="$br"
        break
      fi
    done

    if [ $merged -eq 1 ]; then
      echo "  [MERGED] $branch  (已合并进 $merged_into)"
      if [ $APPLY -eq 1 ]; then
        if git push "$r" --delete "$branch" >/dev/null 2>&1; then
          echo "           -> 已删除"
          total_deleted=$((total_deleted+1))
        else
          echo "           -> 删除失败（可能受保护或无权限）"
          total_skipped=$((total_skipped+1))
        fi
      else
        echo "           -> [dry-run] 将执行: git push $r --delete $branch"
      fi
    else
      echo "  [KEEP]   $branch  (未合并，保留)"
      total_skipped=$((total_skipped+1))
    fi
  done < <(git for-each-ref --format='%(refname:short)' "refs/remotes/$r" 2>/dev/null \
             | sed -n "s#^$r/##p" \
             | grep -vE '^(HEAD)$')
done

echo
echo "=========================================================="
if [ $APPLY -eq 1 ]; then
  echo " 完成：删除 $total_deleted 个分支，保留/跳过 $total_skipped 个"
else
  echo " DRY-RUN 结束（未做任何删除）。确认无误后加 --apply 执行。"
fi
echo "=========================================================="
