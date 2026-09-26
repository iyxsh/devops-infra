# 执行下沉平台：设计稿（Execution Offload）

> **状态：待确认**（2026-09-26 提出）。本文只是设计稿，**未落地任何改动**。
> 确认后再按 §6 分阶段实施。
>
> **⚠️ 定位（2026-09-26 更新）：本文已成为 `docs/CLIENT-AGNOSTIC-ARCHITECTURE.md` 的 P2 子集。**
> 那份总纲把判据从「宿主不执行」再提了一层，改为 **「客户端无关」**——因为用户指出
> **「本地宿主机只是其中一个开发环境机，且需要 WorkBuddy，可能还有其他开发者使用别的地方的机器」**，
> 即「存在一个特殊宿主」这个前提本身就不成立。
> ⇒ **本文 §0 的判据已被总纲 §2 的 C1–C6 取代**；本文保留为 P2 的实施细节（wf-15 扩展、
> 镜像同步、服务端 Commits API、删 py 写路径）。**二文冲突时以总纲为准。**

---

## §0 目标（用户口径，原文照录）

1. **n8n 作为唯一编排大脑。**
2. 「当前 WorkBuddy 直接操作的是本地工作空间，但是**执行直接在本地宿主机执行了**。要求采用
   最佳方案，**本地工作空间只存文件，执行完全不使用宿主机**才是正常的。」

⇒ 归纳为一条判据：

> **宿主（Windows，WorkBuddy 所在）只允许做两件事：读写本地文件、发 HTTP 请求。
> 任何「进程执行」（git / python / node / docker / wsl 命令）都不得在宿主发生，必须落在平台容器内。**

> ★ **该判据已被取代**（见文首定位）。总纲的写法是：「客户端 = 任意具备
> `{git, HTTP, 文本编辑器}` 的机器；平台能力不得依赖客户端是什么机器。」

---

## §1 现状：宿主承担的执行（取证）

| # | 动作 | 当前执行处 | 证据 |
|---|---|---|---|
| 1 | 建功能分支 / 提交 / 三端 push | **宿主 git** | `git remote -v`：gitlab/atomgit/cnb 三远端在本机配置 |
| 2 | 三级晋升编排（三端建单→等流水线→开闸门→收敛镜像→核树→关单） | **宿主 `release_promote.py`** | 本轮日志 `.workbuddy/tmp/full_e59.log`：MR `!75`/`!76`/`!77` 全由 py 建 |
| 3 | 三端树校验 | **宿主 `git rev-parse`** | `release_promote.py::verify_trees` |
| 4 | 分支清理 prune / 打 tag | **宿主 py** | `prune` / `tag` 子命令 |
| 5 | CI 门禁复跑（本机三档） | **宿主 py** | `ci_lint.py --tier` |
| 6 | 运维（容器启停、探针） | **宿主 wsl/docker** | `devops-start.cmd` 等 |

**同轮另一定性（编排大脑双实现）**：`wf-15`（37 节点，`active=True`，id `M7NQJ0Yrrsq39Zv9`）
**零调用** —— 最近执行停在 03:58（E54 那轮）；本轮 05:00–05:02 的 n8n 执行清单里只有
`wf-14`/`wf-02`/`wf-11`/`wf-08`(exec 2098 waiting)/`wf-13`(exec 2103/2106/2115)，**没有 wf-15**。
py 的 `cmd_promote` 与 wf-15 的节点**逐节点同构**。

> 已排除误判：本轮合并**没有绕过治理** —— 审批单 `#80`/`#83` 由 wf-08 建、`merged_by` 恒为
> `svc-release`（wf-13 执行）。病在**编排层职责重叠**，不在权限。

---

## §2 ★ 决定性事实（本轮实测，推翻两条旧定论）

### 2.1 旧定论 A 被证伪 —— 「n8n 容器内没有本地 git」

E54 原文：「**n8n 容器内没有本地 git**，做不到三端树精确校验」。**实测不成立**：

```
docker exec n8n git --version                      → git version 2.55.0
docker exec n8n git ls-remote \
  http://oauth2:<PAT>@gitlab.local:8080/iyxsh/devops-infra.git refs/heads/main
  → 58d78b0a638bf4fb5346306b85c9ad25960f6a38   （与外部一致）
```

⇒ 容器**自带 git 且能直连 GitLab 内网仓库**。「无 git」这条前提不存在。

### 2.2 旧定论 B 被证伪 —— 「跨端树比对在 n8n 内不可实现」

三端各有可用的**纯 REST** 树数据源：

| 端 | 接口 | 返回 |
|---|---|---|
| GitLab | `GET /projects/:id/repository/tree?ref=<b>&per_page=100` | 顶层条目 `{mode, name, id}` |
| AtomGit | `GET /api/v5/repos/<o>/<r>/git/trees/<ref>` | `{tree:[{mode,name,path,sha}]}` |
| CNB | `GET /<o>/<r>/-/git/branches/<b>` | **直接给** `commit.commit.tree.sha` |

**实测（2026-09-26，devops-infra `main`）**：

| 来源 | root tree sha |
|---|---|
| GitLab（顶层条目重算） | `82e556c7c9f4fd85893cc6cfb3811f3de7aeec8b` |
| AtomGit（顶层条目重算） | `82e556c7c9f4fd85893cc6cfb3811f3de7aeec8b` |
| CNB（直取） | `82e556c7c9f4fd85893cc6cfb3811f3de7aeec8b` |
| **本地 `git rev-parse gitlab/main^{tree}`（真值）** | `82e556c7c9f4fd85893cc6cfb3811f3de7aeec8b` |

⇒ **三端全等，且与 git 真值逐位一致。保真校验可以 100% 纯 REST 完成，不需要任何本地 git。**

> **★ 附注（本轮踩过的坑，务必写进实现）**：git 树对象序列化里**目录 mode 写作 `40000`（无前导
> 零）**，而 GitLab/AtomGit 的 API 返回 `040000`。不做这一步归一，重算出的 sha **必然错**
> （本轮第一次重算得 `cae9dd73…`，改成 `40000` 后立刻等于真值）。
> 另注：API 的**返回顺序不是 git 顺序**（GitLab 先列 tree 再列 blob），必须按 name 字节序重排。

### 2.3 n8n 容器的网络能力（实测全通）

| 目标 | 解析结果 |
|---|---|
| `gitlab.local` | `172.19.0.3`（devops_devops-net 别名） |
| `n8n.local` | `172.19.0.5` |
| `atomgit.com` | `116.205.2.91` |
| `cnb.cool` / `api.cnb.cool` | `159.75.173.90` |
| `github.com` | `20.205.243.166` |

⇒ 容器**同时具备内网（GitLab）与公网（AtomGit/CNB）出口**。

### 2.4 节点可用性（`/types/nodes.json`，999 种）

- **可用**：`n8n-nodes-base.git`、`.ssh`、`.gitlab`、`.executeWorkflow`。
- **`n8n-nodes-base.executeCommand` 在镜像内存在**
  （`/usr/local/lib/node_modules/n8n/node_modules/n8n-nodes-base/dist/nodes/ExecuteCommand`），
  且 **`NODES_EXCLUDE` 未设置**，但**未出现在节点目录列表中** ⇒ 能否以类型引用直接用，**待实测**（§6 P1 前置）。

### 2.5 服务端写路径齐备（存活探针，无副作用）

| 端点 | 结果 |
|---|---|
| `POST /projects/5/repository/commits` | `400 {"message":"branch is required"}` |
| `POST /projects/5/repository/branches` | `400 {"error":"分支 is missing … ref is missing"}` |
| `POST /projects/5/repository/tags` | `400 {"error":"tag_name is missing, ref is missing"}` |

⇒ **服务端建提交 / 建分支 / 打标签三条写路径都可用** ⇒ 宿主 git **可以从链路中彻底移除**。

---

## §3 目标架构：三层严格边界

```
┌─ 宿主（Windows）─────── 只做「文件 I/O + HTTP」────────────────┐
│  WorkBuddy: 读/写 E:\data\gitCode\** 的**文件**                  │
│             调 GitLab API / n8n webhook（HTTP 出站）             │
│  ✗ 不执行 git / python / node / docker / wsl                    │
└────────────────────────────────────────────────────────────────┘
             │ HTTP（提交=服务端建提交；触发=webhook）
             ▼
┌─ 平台容器（WSL2 docker，唯一执行域）───────────────────────────┐
│  GitLab   = 代码真源（Commits/Branches/Tags API）+ CI 门禁 + Registry │
│  n8n      = 编排与执行大脑                                      │
│    wf-15  晋升编排（已有 37 节点）                              │
│      ＋ 树校验节点（纯 REST 重算，§2.2）                        │
│      ＋ 镜像同步节点（git 节点 或 三端 Git Data API）            │
│    wf-08  审批闸门（已有，不变）                                │
│    wf-13  svc-release 执行器（已有，不变）                      │
│  runner   = CI 作业执行域（已有，不变）                         │
└────────────────────────────────────────────────────────────────┘
```

### 职责表

| 层 | 职责 | 明确不做 |
|---|---|---|
| 宿主 | 文件编辑、HTTP 调用、结果核对（只读对拍） | 任何进程执行 |
| GitLab | 代码真源、服务端提交、CI 门禁、制品 Registry | 编排业务时序 |
| n8n | 全部编排与写动作（建单/流水线/闸门/合并/树校验/收敛/关单/打标） | 读宿主文件系统 |

---

## §4 动作迁移矩阵

| # | 动作 | 现在 | 目标 | 承载 |
|---|---|---|---|---|
| 1 | 建功能分支 | 宿主 `git checkout -b` + push | 服务端 | `POST /repository/branches {branch, ref}` |
| 2 | 提交改动 | 宿主 `git add/commit` | 服务端 | `POST /repository/commits`（一次多 `actions[]`，**天然原子**） |
| 3 | push 到 GitLab | 宿主 `git push` | 不需要 | 服务端提交即落库 |
| 4 | push 到 AtomGit/CNB | 宿主 `git push <remote>` | 平台内 | **见 §5（唯一硬骨头）** |
| 5 | 建三端合并请求 | py `open_pr` | n8n | wf-15（已有） |
| 6 | 等流水线 | py `wait_pipeline` | n8n | wf-15（已有） |
| 7 | 审批闸门 | wf-08（已有） | 不变 | — |
| 8 | 合并 MR/PR | wf-13（已有） | 不变 | `merged_by=svc-release` 守恒 |
| 9 | 镜像端合并 | py `converge_mirrors` | n8n | wf-15 节点 23–28（已有） |
| 10 | **三端树校验** | py `git rev-parse ^{tree}` | **n8n 纯 REST 重算** | wf-15 **新增节点**（§2.2 已验证） |
| 11 | 分支清理 prune | py `prune` | n8n REST | `DELETE /repository/branches/:b` + 三端各自 API |
| 12 | 打发布 tag | py `tag` | n8n REST | `POST /repository/tags`（经 wf-08 闸门） |
| 13 | CI 门禁复跑 | 宿主 `ci_lint.py --tier` | 平台 | CI 作业 / n8n 触发 pipeline |
| 14 | 三级串联 | py `full` | n8n | wf-15 逐级触发（宿主最多只发 3 次 webhook） |

---

## §5 唯一硬骨头：镜像端（AtomGit / CNB）的「推送」

固定分支（develop/test/main）**不需要跨端 push** —— 每端各自开 PR 并**在自己端内合并**，天然同步。
真正需要「推」的只有**功能分支**：它必须出现在三端，才能各自开 PR。

### 候选

| 方案 | 做法 | 优点 | 风险/代价 |
|---|---|---|---|
| **M1 n8n `git` 节点容器内推** | wf-15 用官方 `git` 节点 clone/fetch → push 三端 | 官方节点、已确认存在；容器有 git 2.55.0 且三端可达（§2.1/2.3）；**改动最小** | 三端凭据必须落进 n8n 凭据（AtomGit 走 query PAT / CNB 走 headers）；需实测 `git` 节点的 push 认证姿势 |
| **M2 三端 Git Data API 服务端建提交** | 各端用 blob→tree→commit API 重建同一棵树 | **纯 REST，零 git**；终局最干净 | 3 端 × N 文件次调用；需逐端实现；commit SHA 三端仍不同（**tree 相同**，与铁律一致） |
| **M3 GitLab push mirror** | GitLab 服务端 push 到 AtomGit/CNB | 零 n8n 改动 | **会撞镜像端的固定分支保护**（AtomGit `no_one_can_push` / CNB `required_must_push_via_pull_request`）⇒ 对三分支必然失败、告警噪声大 |

**建议**：**P1 用 M1 打通**（最短路径、可立即验证），**终局评估 M2**。M3 否决。

---

## §6 分阶段实施（每阶段都有独立验收判据，可停在任一层）

| 阶段 | 内容 | 验收判据（**必须实测，非口头**） |
|---|---|---|
| **P0** | wf-15 新增「树校验」节点（纯 REST 重算三端 root tree sha，含 `40000` 归一） | 与既有 `release_promote.py verify` 输出**逐位一致**（`82e556c7c9f4…`） |
| **P1** | wf-15 新增「镜像同步」节点（先实测 `executeCommand` 可用性 → 否则用 `git` 节点） | 一个功能分支在**三端同时出现**且 `tree` 全等 |
| **P2** | 宿主改走 Commits API；**删除 py 写路径**（`promote`/`full`/`tag`），py 只留 `status`/`verify` 作为只读对拍锚点 | **一次真实端到端**（编辑文件 → 服务端提交 → 三级晋升 → tag）**全程零宿主执行**（宿主侧只出现 HTTP 调用） |
| **P3** | wf-15 纳 intake（`src=<功能分支>`，§2 已证其 `归一化参数` 本就通用）；文档更正 | `feature→develop` 由 wf-15 完成，`merged_by=svc-release`；E54/E55 定论更正入 EXPERIENCE-LOG；README 补 wf-15 行 |

**保留的宿主只读辅助**（不违反原则）：`verify`/`status` —— 它们**只读不写**，且作为**对拍锚点**
（n8n 说成功、宿主核对也说成功，才算数）。P2 验收后它们仍保留为审计工具。

---

## §7 风险与回退

| # | 风险 | 缓解 |
|---|---|---|
| 1 | Commits API **不走 `.gitignore`**（服务端只写你发的） | 宿主侧自行过滤忽略项；提交前用 `actions` 白名单 |
| 2 | 大文件/二进制经 base64 后的体积与 API 限制 | 大文件仍走平台内 git（M1 通道）或 LFS |
| 3 | **本地工作区与远端漂移**（真源改为服务端提交） | 本地降级为「编辑区 + 只读镜像」；对拍以服务端 tree sha 为准（§2.2） |
| 4 | `executeCommand` 可用性未定 | P1 前置实测；不可用则用官方 `git` 节点（已确认存在） |
| 5 | CNB API 凭据悬案（`.secrets/cnb_pat.txt` 与 n8n 内 `CNB PAT (n8n)` 不一致） | 迁移前先补真 CNB API PAT，否则 P1 会在 CNB 段静默 404 |
| 6 | 迁移期「双实现」并存 | **每阶段只允许一条写路径**：新路径验收通过后立刻删旧路径，不留半死状态 |

**回退**：每阶段保留 py 只读辅助与 git 仓库本体；任一级失败可回退到「宿主 py 驱动」（现状），
因为写路径互不破坏。

---

## §8 待拍板项

1. **§5 镜像同步选 M1（n8n `git` 节点，先打通）还是直接做 M2（三端 Git Data API，终局）？**
2. **P2 的「删 py 写路径」是否接受**？（保留 `verify`/`status` 只读对拍）
3. **本地工作区形态**：保持现有 git 工作树（但不再执行 git），还是转为纯文件区？
