---
name: gitlab-release-promotion
description: >
  本地 DevOps 平台所有仓库的「develop → test → main 三级晋升 + 三端镜像同步」标准闭环。
  当需要提交/推送代码、合并 MR、切 tag、给新仓建发布门禁、或排查「推送后流水线没跑 / MR 合不了 /
  镜像被回退」时使用。覆盖三类分支门禁（成员角色 ∩ 分支保护 ∩ CI 合并门禁）、MR 合并必带 sha、
  Draft 前缀致拒合、服务端合并后本地分支过期导致镜像回退等高频陷阱，以及自建 CI 门禁的设计约束
  （纯离线零凭据、口令指纹棘轮、不做 docs-only 跳过）。
agent_created: true
---

# 三级晋升闭环（develop → test → main）

> 配套：`devops-ops-runbook`（路由）｜`gitlab-cli-skills`（glab 业务操作）｜
> `devops-infra/docs/OPS-GUIDE.md` §4.31（CI 门禁细节）｜`devops-infra/docs/EXPERIENCE-LOG.md` E47（过程档案）

## 0. 铁律（用户 2026-09-22 拍板，不可绕）

1. **一轮推送 = 三级晋升**：`develop` → `test` → `main`，**每级流水线必须通过**。
2. **严禁直落 `main`**。`main` 只接收来自 `test` 的合并。
3. **tag 只从 `main` 切**。
4. **三端（gitlab / cnb / atomgit）每一级合并后各自推送，并 `git ls-remote` 复核**。
5. 历史已直落 `main` 的提交不回退；**新工作一律从 `develop` 起**。

## 1. 标准流程（六个动作，顺序不可换）

```
① 侦察    确认三分支存在 / 门禁位形 / PAT 等级 / 有无 CI
② 提交    develop 提交 → push 三端 → 等 dev 档流水线 success
③ 晋升1   MR develop→test（**不带 Draft**）→ 等流水线 → PUT merge(sha, should_remove_source_branch=false)
④ 晋升2   MR test→main  （**不带 Draft**）→ 等流水线 → PUT merge(sha, ...)
⑤ 同步    git fetch gitlab main:main test:test → 再推 cnb / atomgit 三支 → ls-remote 逐位比对
⑥ 归档    文档 / memory / 本技能；给用户下一步分支建议
```

### 侦察（每次必做，别凭记忆）

```bash
# 项目与门禁位形
curl -s -H "PRIVATE-TOKEN: $P" "$GL/api/v4/projects/$ID" | python -c "
import sys,json;d=json.load(sys.stdin)
print(d['default_branch'], d.get('ci_config_path'),
      d.get('only_allow_merge_if_pipeline_succeeds'),
      d.get('only_allow_merge_if_all_discussions_are_resolved'))"
# 三分支 + 保护白名单
curl -s -H "PRIVATE-TOKEN: $P" "$GL/api/v4/projects/$ID/protected_branches"
# 该仓有没有 CI
curl -s -H "PRIVATE-TOKEN: $P" "$GL/api/v4/projects/$ID/repository/files/.gitlab-ci.yml/raw?ref=main"
```

**三点必须确认**：
- **有没有 `.gitlab-ci.yml`**？没有 ⇒ 「每级流水线必过」无门禁可依，先建门禁（§4）再晋升。
- **`only_allow_merge_if_pipeline_succeeds`** 是否为 `true`？为 `false` 时第③层是装饰性的，红流水线照样能合。
- PAT 所属用户与等级（推受保护分支需 ≥40）。

## 2. ★★ 两条最贵的操作陷阱（都真实踩过）

### 陷阱 1：MR 标题带 `Draft:` ⇒ 合并必被拒

`PUT .../merge` 返回 `detailed_merge_status=draft_status`。Draft 是「防误合」闸门，与 CI 门禁是
**两道独立的锁**。自动化建 MR 时**给干净标题**，别带 `Draft:` / `WIP:`。

**判据**：合并前先读 `detailed_merge_status`，应为 `mergeable`。
拿到非 `mergeable` 时按值分派：`draft_status`=去 Draft；`not_approved`=补审批；
`discussions_not_resolved`=解讨论；`ci_still_running`=等流水线。

### 陷阱 2：★★ 服务端合并后本地分支即过期，直接推镜像会**回退**远端

MR 合并由**服务端**产出 `merge_commit_sha`，本地工作区**完全不知情**。此时 `git push cnb main`
会把 cnb 的 `main` **倒退**到合并前的提交 —— 不可逆的镜像回退。

**正确顺序恒为**：
```bash
git fetch gitlab main:main test:test   # 先拉回服务端事实
git push cnb main                      # 再推
```

**判据**：任何 GitLab 侧 **merge / rebase / cherry-pick / API 改分支** 之后，本地分支一律视为过期；
推镜像前必先 `fetch`。

### 附：跨镜像推分支要用显式 refspec

本地没有 `test` 分支时 `git push cnb test` 报 `error: src refspec test does not match any`。
两种解法：`git push cnb develop:test`，或先 `git fetch gitlab test:test` 建出本地分支再推。

## 3. MR 合并（照抄，换 id 即可）

```bash
GL=http://gitlab.local:8080; P=$(tr -d '\r\n' < .secrets/gitlab_pat.txt); ID=5

# 建 MR（★ 标题无 Draft）
curl -s -X POST -H "PRIVATE-TOKEN: $P" \
  --data-urlencode "source_branch=test" --data-urlencode "target_branch=main" \
  --data-urlencode "title=晋升 test -> main（<原因>）" \
  "$GL/api/v4/projects/$ID/merge_requests"

# 等 MR 流水线（注意：MR 流水线取**目标分支**档位）
curl -s -H "PRIVATE-TOKEN: $P" "$GL/api/v4/projects/$ID/merge_requests/<iid>/pipelines"

# 合并：★ 必带 sha；★ 三固定分支禁删源
SHA=$(curl -s -H "PRIVATE-TOKEN: $P" "$GL/api/v4/projects/$ID/merge_requests/<iid>" \
      | python -c "import sys,json;print(json.load(sys.stdin)['sha'])")
curl -s -X PUT -H "PRIVATE-TOKEN: $P" \
  --data-urlencode "sha=$SHA" --data-urlencode "should_remove_source_branch=false" \
  "$GL/api/v4/projects/$ID/merge_requests/<iid>/merge"
```

- `sha` 是乐观锁：**先 GET 再 PUT**，防止期间有他人推送。
- `should_remove_source_branch=false`：develop/test/main 是固定分支，**绝不删源**。
- **MR 流水线取「目标分支」档位**（`test→main` 的 MR 跑 **prod** 档）——这是设计，不是 bug：
  晋升 MR 即预演 main 的门禁，无需为 MR 另定强度。
- 合并会在**目标分支**再触发一条流水线，`concurrent=1` 下与 MR 流水线**串行排队**，别以为是卡住。

## 4. 给新仓建 CI 门禁（照抄模板）

**先决判断**：该仓有没有 `.gitlab-ci.yml`？没有 ⇒ 先建门禁，`develop` 跑绿，**再**建 `test`
与开合并门禁（**门禁先于分支**，否则中间窗口的推送因无门禁可依被挡）。

**可直接复制的资产**（`devops-infra`）：
- `.gitlab-ci.yml` —— 三段逐级包含：`lint_syntax`(dev 全分支) / `govern_standard`(test 档) / `strict_release`(prod 档)
- `scripts/tools/ci_lint.py` —— **纯标准库**门禁本体，本机 `--tier dev|test|prod` 直接复跑，exit 0 = 通过
- `scripts/tools/ci_bootstrap.sh` —— 尽力装 python3-yaml，失败自动降级（不致命）
- `config/ci-lint-secret-{fingerprints,baseline}.txt` —— 口令指纹 + 存量基线

**五条设计约束（违反会做出「错的」或「装饰性」的门禁）**：

| # | 约束 | 理由 |
|---|---|---|
| 1 | **纯离线、零凭据** | 把 admin PAT 塞进 CI 变量 ⇒ 任何 job 都能读到 ⇒ 最小权限治理倒退。实盘验收脚本留宿主侧按需跑 |
| 2 | **不做 docs-only 跳过** | 秒级静态检查跳过只会让「改文档」失去门禁（AAS 的 `workflow.changes` 是为跳过 2 小时构建矩阵而设，别照搬） |
| 3 | **明文指纹 + 棘轮** | 只存 SHA-256 前 16 位与长度比对 ⇒ 同一明文出现在**新位置立刻 FAIL**，存量由基线冻结只 WARN。修一处删一行，清单删空 = 零明文存量 |
| 4 | **不检查反引号路径存在性** | 实测 18/135 不可解析但全是历史档案旧路径/通配符/跨仓引用 ⇒ 会产出**错的**红灯 |
| 5 | **门禁必须本机可复跑** | 「可 trust-but-verify」的前提；CI 里绿、本机跑不了 = 不可验证 |

**硬特征 vs 软特征**：`glpat-*` / `glrt-*` / `PRIVATE KEY` / URL 内嵌凭据 = **FAIL**；
`password=...` 这类疑似 = **WARN**（存量多，只报不挡）。

> **已知误报**：文档类软特征判据是「凭据类关键词后 24 字符内出现 ≥6 字符的反引号包裹片段」，
> 因此**解释该机制本身的散文也会被命中**（本技能首版就这么中过一条）。WARN 不挡合并，但会
> 污染计数。规避方式是改述；**绝不要**为了消 WARN 去改指纹文件或基线清单 —— 那才是真正的破坏。

## 5. 分支保护与三层权限（改之前先读）

**三层叠加，缺一层就漏**：成员角色 ∩ 分支保护白名单 ∩ CI 合并门禁。

- ★ **白名单必须写等级数值，不能写用户名**。等级比较自动包含更高等级（Owner 50 ⊇ Maint 40）；
  写用户名列表会把 `root` 排除 ⇒ **直接锁死晋升闭环**。
- ★ 收敛等级：`allowed_to_push[]` 是**追加**语义，重复提交已有等级 ⇒ `422 access level已经被使用`。
  移除必须 `{"id":N,"_destroy":true}` **定点销毁 + JSON 体**（表单编码表达不了嵌套 hash）。
  **改分支保护一律走受审脚本** `scripts/provision-role-identities.py --harden-branches`（默认 dry-run）。
- ★ **`shared_with_groups` 是旁门**：按固定等级挂整组，**绕过项目成员名单**。接入新项目必查为空。
- ★ 顺序即安全：**先收敛分支保护，再排查其它通道**。

## 6. 三端同步

| 变体 | 特性 |
|---|---|
| `gitlab` | 权威源，带 `:8080`；CI 只在此跑 |
| `cnb` | 镜像，有 `.cnb.yml` 流水线 |
| `atomgit` | 镜像，有 Git Hooks 检查（PASSED 才算过） |

```bash
# 每级合并后
for r in cnb atomgit; do git push "$r" develop; git push "$r" test; git push "$r" main; done
# 复核：三端逐位一致
for r in gitlab cnb atomgit; do echo "--- $r"; for b in develop test main; do
  printf "  %-8s %s\n" "$b" "$(git ls-remote --heads "$r" "$b" | cut -f1)"; done; done
```

- gitlab 远端 URL **必须带 `:8080`**。
- bot 身份（`svc-*`）**只能推 GitLab**（AtomGit/CNB 无对应账号）⇒ 镜像推送须用独立凭据。
- `atomgit` 的 `HEAD` 指向自身 `develop`，**勿用 `ls-remote HEAD` 判定**。
- commits API 须带 `?sha=main`。

## 7. 常见故障对照

| 现象 | 根因 | 处置 |
|---|---|---|
| `merge` 返回 `draft_status` | MR 标题带 `Draft:` | 去掉前缀，重取 sha 再合 |
| `merge` 返回 `not_open` | 已合并/已关闭 | 先读 `state`，别重复合 |
| 镜像 `main` 突然倒退 | 服务端合并后本地过期就推了 | `git fetch gitlab main:main` 后重推 |
| 推送成功但无流水线 | `workflow.rules` 把该事件挡了；或该仓无 CI | 读流水线 API 的 `ref`，确认档位与门禁位形 |
| `src refspec test does not match any` | 本地无该分支 | 用 `develop:test` 或先 `fetch gitlab test:test` |
| 流水线「卡住」不动 | `concurrent=1` 串行排队 | 等前一条跑完，别重跑 |
| 新增明文位置被门禁挡 | 棘轮按预期工作 | 改引用 `.secrets/` 或环境变量，**别改指纹文件** |

## 8. 结束前自检（缺一项不算完成）

- [ ] 三级流水线**各自** success（含 MR 流水线与合并后目标分支流水线）
- [ ] 三端 `develop` / `test` / `main` **逐位一致**
- [ ] `main` 是最新合并的 `merge_commit_sha`
- [ ] 受保护分支白名单仍为预期等级（改过就复核）
- [ ] 文档 / memory / 本技能已归档
- [ ] 给用户**带优先级的下一步分支建议**
