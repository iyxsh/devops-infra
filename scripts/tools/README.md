# `scripts/tools/` —— 平台管理面工具

本目录存放**可复用**的平台管理工具（宿主/WorkBuddy 侧执行，不进 CI 流水线）。

| 工具 | 作用 |
|---|---|
| `release_promote.py` | **通用三端发布晋升工具**（GitLab × AtomGit × CNB） |
| `ci_lint.py` | CI 门禁（三段档位：dev / test / prod） |
| `ci_bootstrap.sh` | CI job 的统一引导脚本 |
| `docker-hygiene.sh` | Docker 卫生巡检 |
| `registry-storage-report.sh` | Registry 存储报表 |
| `n8n_e89_hitl.py` | E89 HITL 双模式迁移工具（wf-08/12/13/15 分步 PATCH→发布→回读校验，含备份与 --dry） |
| `ha_switch.py` | 主备切换控制面（FreeBSD 主 / WSL2 备 failover） |
| `sync_standby.py` | 备机数据同步 |
| `n8n_align_project_ids.py` | n8n 工作流项目 id 与仓库真值表对齐（--check-repo-map / --apply） |

---

## `release_promote.py`

### 为什么有这个工具

在它之前，「一级晋升」是靠**一次性脚本**跑的（`.workbuddy/tmp/p3_promote.py`），
每接一个新仓库就要模型重新生成/改写一遍 —— 项目 id 写死、令牌路径写死、仓库路径写死。
`release_promote.py` 把那套逻辑收编成**参数化、零硬编码、幂等**的单一入口，
**对任意本地仓库可用**。

### 用法

```bash
# 巡检：三端分支 / 最近流水线 / 树一致性（只读）
python scripts/tools/release_promote.py status

# 树一致性核对（只读）
python scripts/tools/release_promote.py verify

# 晋升一级（默认经 HITL 闸门由 svc-release 合并 GitLab 侧）
python scripts/tools/release_promote.py promote docs/xxx develop --yes

# 功能分支连跑三级晋升
python scripts/tools/release_promote.py full feat/xxx --yes

# 经 HITL 打发布标签
python scripts/tools/release_promote.py tag v1.2.0 main --yes

# 清理已合并的非保护分支（默认 dry-run）
python scripts/tools/release_promote.py prune --apply

# 对别的仓库跑（--repo 指过去；凭据自动从平台仓借用）
python scripts/tools/release_promote.py --repo E:/data/gitCode/AstrologAsStar status
```

### 零硬编码：一切都是发现的

| 项 | 怎么来 |
|---|---|
| 三端远端 | `git remote -v`，**按 host 判别**（`gitlab` / `atomgit` / `cnb`），不按 remote 名假设 |
| GitLab 项目 id | `GET /api/v4/projects/<urlencoded-path>` **反查**（跨实例重建后 id 会变，不能写死） |
| 凭据 | `<目标仓>/.secrets/` → **`<平台仓>/.secrets/`**（`WB_PLATFORM_REPO` 可覆盖）→ 环境变量 |
| n8n 端点 | `.secrets/devops.env` 的 `N8N_HOST` |
| 审批人 | `WB_APPROVERS` 环境变量 > `.secrets/approvers.txt` > `root` |
| cnb CLI | `CNB_CLI` 环境变量 > `~/.workbuddy/binaries/node/**/@cnbcool/cnb-cli/bin/cnb.js` > `PATH` |

★ **凭据分层**是「每个项目都能用」的关键：业务仓（如 `AstrologAsStar`）**不需要**自带
`.secrets/` —— 工具从自己所在的平台仓借。令牌只存一处，不散落。

### 三端规则差异（实现依据，均为 2026-09-25 实测）

| 维度 | GitLab | AtomGit | CNB |
|---|---|---|---|
| 协议 | REST v4，`PRIVATE-TOKEN` 头 | REST v5，`access_token` **走 query** | **CLI**（内置鉴权；手写 Bearer 不被识别） |
| 项目标识 | 数字 id 或 URL 编码 path | `owner/repo` | `org/repo` |
| 建单 | `POST /projects/:id/merge_requests` | `POST /api/v5/repos/:o/:r/pulls` | `cnb pulls post-pull` |
| 列表 | `?state=opened&source_branch=&target_branch=` | `?state=open` | `--state open`（★ **必须 `-v`**） |
| 合并 | `PUT .../merge`，**先 GET 拿 `sha` 再带 sha 提交** | `PUT .../pulls/:n/merge` `{"merge_method":"merge"}` | `merge-pull --merge-style merge --commit-title` |
| 删源 | MR 字段 `should_remove_source_branch`（合并时生效） | 建 PR 时 `prune_source_branch` | **无 flag** ⇒ 合并后 `git push --delete` |
| 状态字段 | `state`: opened/merged/closed | `state`: open/merged/closed；`mergeable` | `state`: open/closed；`mergeable_state` |
| CI | `.gitlab-ci.yml` 三段档位 | 无 | 有（`check-status`） |

### 安全属性（不可绕过）

* **合并默认走 HITL 闸门**：工具**只负责发起与等待** —— 触发 `wf-08` 建审批单 → 以人类身份
  评论 `/wb-approve` → `wf-13` 以 `svc-release` 执行合并。**没有「跳过审批」的开关。**
* `--merge-mode direct` 是给**尚未接闸门的仓库**用的逃生路径（仍走合并请求，但无审批记录），
  必须显式 `--yes`，且会在输出里警告。**接入闸门后不应用它。**
* 非交互环境**必须** `--yes` 才放行（这就是 HITL 里「人的那一票」）。
* **固定分支 `develop`/`test`/`main` 永不删源**；只有功能分支合入 `develop` 才删源 ——
  由「源分支性质」派生，`--source keep|remove` 可覆盖（慎用）。

### 每级晋升的固定动作（工具已实现）

1. 三端各自查/建合并请求（**幂等**：已存在则复用）；
2. 等 GitLab **MR 流水线**（选择器按 `ref` 过滤成 `merge-requests/<iid>/` ——
   否则会混入源分支的 push 流水线，出现 `405 ci_still_running`）；
3. 流水线必须 `success`，否则**中止且不合并**；
4. HITL 放行 → 等 GitLab MR `merged` → 核对 `merged_by` / `merge_commit` / 删源结果；
5. 合并 AtomGit / CNB（CNB 合并后按需删源）；
6. **核对三端目标分支树全等**（保真判据 —— commit SHA 三端必然不同，各端产自己的 merge commit）。

### 陷阱

| # | 陷阱 | 现象 | 修法 |
|---|---|---|---|
| ① | `cnb pulls list-pulls` 默认输出 **YAML-ish 文本** | 跨字段正则跨度超限 ⇒ 静默漏匹配 ⇒ **重复建 PR** | 加 `-v` 拿真 JSON |
| ② | `cnb pulls merge-pull` 参数**必须成对** | 缺 body → `2000006 invalid HTTP body, EOF`；只给 `--merge-style` → `2000001 commit_title is required` | 同时给 `--merge-style` + `--commit-title` |
| ③ | GitLab 合并**必须带 `sha`** | 并发推进时报 sha mismatch | 先 `GET` MR 拿 `sha` 再 `PUT` merge |
| ④ | 从托管 Python 调 `cnb` 报 `WinError 2` | `cnb` 是 shell 包装脚本，子进程找不到 | 显式用 node 跑 `cnbcool/cnb-cli/bin/cnb.js` |
| ⑤ | 端点缺端口 ⇒ **502 静默失败** | 请求被本机代理接走返回 502+HTML，被误判成「没有数据」 | 端点一律带端口（见 `.secrets/devops.env`） |
| ⑥ | 别把凭据写进 remote URL | `.git/config` 明文泄漏 | 用 `.secrets/`；工具不读 remote 里的 token |

### 与 CI 的关系

本工具是**宿主/管理面**工具，**不进 CI 流水线**：CI 里做写操作的应当是角色身份（`svc-*`），
且 merge/tag 必须经 HITL。`ci_lint.py` 只对它做**语法与门禁检查**（纯离线、零凭据）。
