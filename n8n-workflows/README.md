# n8n 工作流库

本目录是 n8n 工作流的**唯一事实源**（JSON 版本化）。工作流经 `deploy.py` 部署到
n8n 容器（现役 **WSL2 平台**：`http://n8n.local:5678`，compose 网络 alias）。

> ⚠️ **2026-09-18 平台换代（PVE → WSL2）**：旧文档里的 `192.168.77.10`（gitlab-ce VM）/
> `192.168.77.11:5678`（n8n VM）/ 宿主端口转发 `127.0.0.1:5679` **全部作废**。
> 工作流 JSON 里也已不再写死端点 —— 见 §3.1。

设计总纲见 [`../docs/N8N-INTEGRATION-PLAN.md`](../docs/N8N-INTEGRATION-PLAN.md)。
本 README 只讲**怎么部署**与**边界铁律**。

---

## 1. 四条铁律（改工作流前必读）

**① n8n 只能 HTTP，不能执行 shell。**
n8n 跑在容器里，没有 shell、没有 git、没有 docker、够不到宿主 `devops-stop.cmd`。
所以需要**主机侧动作**的一切（推镜像、停栈、清 registry、跑脚本）仍由 **WorkBuddy / 宿主** 承担，
工作流统一采用「**探测 → 建单（`wb::n8n` 标签）→ WorkBuddy 消费**」的形状。

> ★ **例外：「平台内 API 动作」已被 P3 收编**（2026-09-25）。`wf-13` 在**人类审批放行后**
> 以 `svc-release`(Maintainer 40) 身份直接调 GitLab API 执行 **merge MR / 打 tag**
> —— 这是全仓唯一一段「平台内执行」。两条硬约束：**不经人批准绝不发生**（HITL 闸门），
> 且 `__CRED_GITLAB_RELEASE__` 全仓只出现在 `wf-13` 的 **2 个节点**里。
> 详见 §4 与 `../docs/ROLE-IDENTITY-DESIGN.md` §15。

**② 工作流 JSON 里不得出现任何密钥。**
n8n 只对 **Credentials** 做加密（`N8N_ENCRYPTION_KEY`），节点参数是**明文**落库的。
因此：
- 需要鉴权的 HTTP 一律走 HTTP Request 节点 + n8n Credential；
- JSON 里写占位字符串 `"__CRED_GITLAB_TRIAGE__"` / `"__CRED_GITLAB_DEV__"` /
  `"__CRED_GITLAB_REVIEW__"` / `"__CRED_GITLAB_OPS__"` / `"__CRED_GITLAB_RELEASE__"` /
  `"__CRED_WEBHOOK_TOKEN__"` / `"__CRED_ATOMGIT_QUERY__"` / `"__CRED_CNB_HEADER__"`，
  `deploy.py` 部署时替换为真实凭据引用；
- **Code 节点拿不到凭据**（本版本 `getCredentials` / `$credentials` 均不可用、
  `$env` 被拒），所以 Code 节点只做纯计算，绝不发带鉴权的请求。
- 非密钥类配置用不带引号的 `__APPROVERS__`（审批人白名单，替换为 **JS 数组字面量**
  `['root']` —— 必须单引号，见 §5 陷阱 ⑤）。

**③ 容器内跨服务调用必须用 compose 网络 alias（服务名），不能用 `localhost`。**
n8n 访 GitLab 写 `http://gitlab.local:8080`，探 registry 写 `http://gitlab.local:5050`。
`localhost` 在容器里指向**容器自己** —— 这是 PVE 时代 CI/registry/webhook 三条链路
集体失败的头号根因。宿主侧则用 hosts 里的 `127.0.0.1 gitlab.local|n8n.local` 复用同一批
域名（注意宿主访问要带 `:8080` / `:5678`，因为 80 无监听）。

**④ GitLab 要投事件给 n8n，实例必须放开本地 webhook。**
`allow_local_requests_from_web_hooks_and_services` **默认为 false** ⇒ 指向 `n8n.local` 的
webhook 会被拒（本地地址被当 SSRF 拦），表现为「hook 显示 `executable` 但事件从不投递」。
需实例管理员开启（本项目已开）。**项目 5 现有 4 条 hook**，均 `token_present=true`：

| hook | 端点 | 事件 |
|---|---|---|
| `n8n-issue-router` | `/webhook/gitlab-issue-router` | `issues_events` (+ `confidential_issues_events`) — P1，`wf-11` |
| `n8n-event-relay` | `/webhook/gitlab-event-relay` | `pipeline_events` + **`merge_requests_events`** + **`push_events`**（后两者 2026-09-26 新增：`push` 任意分支 ⇒ 自动发起晋升；`MR merged` ⇒ 级联下一级）— `wf-02` |
| `n8n-release-approval` | `/webhook/gitlab-release-approval` | **`note_events`** + `push_events`（实测订阅了 push，正文只消费 note）— **P3，`wf-13`** |
| `n8n-workitem` | `/webhook/gitlab-workitem` | `issues_events` (+ `confidential_issues_events`) — **`wf-14`** |

> ★ 两条 hook 同时订阅 `issues_events`（`wf-11` 与 `wf-14`）是**刻意的**：职责不重叠 ——
> `wf-14` 只判来源与排队（不建分支、不建 MR），`wf-11` 只在带 `new` 标签时做开发路由。
> 二者都幂等（`wf-14` 以「已带 `src::*`」为哨兵），故重复投递无害。

★ GitLab hook 事件字段名是**复数**：`issues_events`（**不是** `issue_events`）、
`pipeline_events`、`merge_requests_events`、`note_events`、`confidential_issues_events`
—— 写单数会**静默不生效**。

---

## 2. 凭据（n8n Credentials）

★ **2026-09-25 P1 起，凭据按「角色身份」分设**（P3 追加 `release`；见 `docs/ROLE-IDENTITY-DESIGN.md` §14/§15）：
原 root 全权 `GitLab PAT (n8n)` **已从部署字典移除**，工作流一律用角色 PAT —— 分诊用 `triage`、
写代码用 `dev`、评审用 `review`、运维取数用 `ops`（复用 `svc-qa` 令牌，因 `statistics=true` 需 ≥ Reporter）、
高危发布动作才用 `release`。

| 名称 | 类型 | 用途 | 注入方式 |
|---|---|---|---|
| `GitLab PAT triage (n8n)` | `httpHeaderAuth` | GitLab REST（分诊：建单/评论/打标） | `SVC_TRIAGE_TOKEN`（`.secrets/role-identities.env`） |
| `GitLab PAT dev (n8n)` | `httpHeaderAuth` | GitLab REST（建分支 / 建 MR） | `SVC_DEV_TOKEN` |
| `GitLab PAT review (n8n)` | `httpHeaderAuth` | GitLab REST（MR 评审评论） | `SVC_REVIEW_TOKEN` |
| `GitLab PAT ops (n8n)` | `httpHeaderAuth` | GitLab REST（**ops 取数**：statistics / pipelines / storage） | `SVC_QA_TOKEN` |
| `GitLab PAT release (n8n)` | `httpHeaderAuth` | ★ **Maintainer 40**：merge MR / 打 tag | `SVC_RELEASE_TOKEN` |
| `GitLab Webhook Token (n8n)` | `httpHeaderAuth` | 入站 webhook 校验头 `X-Gitlab-Token` | `.secrets/webhook_secret.txt` |
| `Atomgit PAT (n8n)` | `httpQueryAuth` | Atomgit v5 API（`?access_token=`） | `.secrets/atomgit.env` |
| `CNB PAT (n8n)` | `httpHeaderAuth` | CNB（cnb.cool）API（`Authorization: Bearer`） | `.secrets/cnb_pat.txt` |

> ★ **`release` 是唯一高危凭据**：它的**全部**用法就是 `wf-13` 的 `合并 MR（svc-release）`
> 与 `打标签（svc-release）` 两个节点，且都在 HITL 批准分支之后。**若将来发现它在别处出现，
> 就是缺陷。**（离线校验脚本把这条不变量固化成检查项。）

八者由 `deploy.py` **幂等自动创建**（不存在则建，存在则复用），密钥来源见上表右列（均 gitignore）。
工作流 JSON 里只写占位符（`"__CRED_GITLAB_TRIAGE__"` / `"__CRED_GITLAB_DEV__"` /
`"__CRED_GITLAB_REVIEW__"` / `"__CRED_GITLAB_OPS__"` / `"__CRED_GITLAB_RELEASE__"` /
`"__CRED_WEBHOOK_TOKEN__"` / `"__CRED_ATOMGIT_QUERY__"` / `"__CRED_CNB_HEADER__"`），
部署时替换为真实凭据引用。

> **审批人白名单（P3）**：`.secrets/approvers.txt`（每行一个 GitLab username，`#` 注释；
> 环境变量 `WB_APPROVERS`（逗号分隔）优先；缺省回退 `['root']`）由 `deploy.py` 注入 `wf-13`
> 的 `__APPROVERS__`。**只有表内人类账号**的 `/wb-approve` 才算放行 —— 机器人（`svc-*`）
> 一律无审批权，否则 n8n 的回评能批准自己的动作，HITL 退化成自问自答。

> ⚠️ 占位符 `"__CRED_GITLAB_HEADER__"`（root）**已废弃**：`deploy.py` 若在任何 JSON 里见到它
> 会直接 `SystemExit`（防漏改），而不是静默替换。旧 root 凭据 `GitLab PAT (n8n)` 用
> `python deploy.py --prune-legacy-cred` 收编（**先扫引用，有引用则拒绝删除**）。
> ★ 该动作是**独立收尾**（不部署工作流），且**走内部 REST**（`/rest/credentials/:id`）—— 因为
> n8n **Public API 不支持 DELETE 凭据**（`DELETE /api/v1/credentials/:id` → `405 DELETE method not allowed`），
> 登录凭据读 `../.secrets/n8n_account.txt`（第 1 行邮箱、第 2 行密码）。

> **三端镜像的真实拓扑（2026-09-12 用户定论 → 当晚切换）**：`gitlab.local` + `atomgit`（国内）
> + `CNB`（cnb.cool，国内）。**`gitcode` 经核实不是真实 remote，已移除**；**`github` 被墙不可达，已由 CNB 取代，不进 n8n 探测**。故 `wf-04`
> 校验 **gitlab.local + atomgit + CNB** 三端，CNB 走 `Authorization: Bearer` 鉴权且需
> `Accept: application/json` 头（否则端点返回 406）。

> ⚠️ 凭据由 `N8N_ENCRYPTION_KEY` 加密。该 key 现由 **`wsl2/docker-compose.yml` 的 env**
> 从 `wsl2/.env` 注入（**不入库**，务必与备份一起留存）。**key 丢失 = 凭据不可解密。**
> （旧记载指向 `provisioning/n8n.sh` 与 guest `/opt/n8n/.env` —— 均随 VM 世代退役。）

---

## 3. 部署

```bash
cd n8n-workflows
python deploy.py                 # 部署全部 wf-*.json（按 name 幂等：存在则 PUT，否则 POST）
python deploy.py --activate      # 部署并激活（发布，见下方「版本化发布」）
python deploy.py --dry-run       # 只看计划
python deploy.py wf-11-issue-role-router.json       # 只部署一个
python deploy.py --prune-legacy-cred   # 收编旧 root 凭据（独立动作；先扫引用，有引用则拒绝删）
```

`deploy.py` 会先确保八个凭据（§2）存在，再替换 JSON 中的占位符。
API Key 取自 `.secrets/n8n_api_key.txt`（需含 `workflow:*` / `credential:*` / `execution:*` **+ `workflow:activate`**）。

> **★ 版本化发布（n8n 2.39.6 陷阱，2026-09-25 实测）**：`PUT /api/v1/workflows/:id` 只写**草稿**
> （`versionId`），**运行中的是 `activeVersionId`** —— 只 PUT 不发布 = 库里新、跑起来旧。
> Public API 的 `POST /:id/activate` 需 `workflow:activate` scope；**真正的发布入口**是内部
> `POST /rest/workflows/:id/activate` body `{"versionId":"<新versionId>"}`（200）。部署后**必须核对**
> 每个工作流 `versionId == activeVersionId`。补 scope 走内部 `PATCH /rest/api-keys/<id>`（**key 明文值不变**）。

> **注意**：`n8n_api_key.txt` 是**实例绑定**的。WSL2 的 n8n 是全新实例，
> 旧 key 无效 —— 需先在 n8n UI 用 owner 账号登录后 `Settings → API → Create API Key`
> 重新生成，覆盖该文件。

### 3.1 端点占位符（2026-09-18 引入，消灭写死 IP）

PVE 时代 9 个工作流把 `192.168.77.10` / `192.168.77.11` 与数字项目 id `11` 写死在
节点参数里，一共 58 处 —— 换一次平台就要手改 58 处。现在 JSON 里只留占位符：

| 占位符 | 默认值 | 含义 |
|---|---|---|
| `__GITLAB_HOST__` | `gitlab.local:8080` | GitLab 主机（HTTP） |
| `__REGISTRY_HOST__` | `gitlab.local:5050` | Container Registry 主机 |
| `__N8N_HOST__` | `n8n.local:5678` | n8n 自身对外地址（webhook / Form 展示） |
| `__GITLAB_PROJECT_ID__` | `1` | 运维工单项目 id |

> ⚠️ 占位符**只代表 `host[:port]`，不含 scheme**。源里已是 `http://<占位符>/...`，
> 若占位符含 `http://` 会拼成 `http://http://...`。

解析优先级：**环境变量 > `.secrets/devops.env` > 内置默认**。
换平台只改一处：

```bash
# .secrets/devops.env
GITLAB_HOST=gitlab.local:8080
REGISTRY_HOST=gitlab.local:5050
N8N_HOST=n8n.local:5678
GITLAB_PROJECT_ID=5        # 现役运维工单项目 = devops-infra(5)；内置默认是 1，靠此文件覆盖
```

> `deploy.py` 内置默认 `__GITLAB_PROJECT_ID__=1`，但**现役实跑值是 `5`**（由 `.secrets/devops.env` 覆盖）
> —— 换实例后用 `GET /api/v4/projects?search=<name>` 复核，不要相信内置默认。

另外 `wf-05` 的「项目清单」不再用数字 id，改为 **URL 编码的仓库路径**
（`/projects/iyxsh%2FAstrologAsStar/pipelines`）—— 路径跨实例稳定，id 不稳定。

---

## 4. 工作流清单

### 已实现并激活

| 文件 | 工作流 | 触发 | 职责 | 产出 |
|---|---|---|---|---|
| `wf-01-health-check.json` | 平台健康巡检 v2 | 每 5 分钟 | HTTP 探 GitLab / n8n / registry | 故障建单 `wb::n8n,wb-type::bug`；恢复自动关单（状态跃迁，不刷屏） |
| `wf-02-gitlab-event-gateway.json` | GitLab 事件网关 | GitLab webhook `gitlab-event-relay`（`push` / `merge_requests` / `pipeline`） | **① pipeline 终态 ⇒ CI 失败告警**；**② push 事件 ⇒ 自动发起晋升**（2026-09-26 新增）：`push refs/heads/<任意分支>` 且分支 ∉ {develop,test,main}、非 `_` 草稿、非删除（`after` 全 0）、同 tip 未投递过 ⇒ `<分支>→develop`；**③ MR 事件 ⇒ 级联**：`merged & target=develop` ⇒ `develop→test`；`merged & target=test` ⇒ `test→main`；`opened & target=develop & 源∉固定分支` ⇒ `<源>→develop`；**其余一律不触发并写明理由**（含 `svc-*` 机器人自建 MR 回环保护）。issue/note/wiki 仍显式丢弃（防双写回环） | ① **CI 失败建单/追加评论**（v3 P0.1 起为「一项目一常驻统一卡」find-or-create，labels wb::n8n,wb-type::unified-task，失败追加评论不另开单；**E106 起新增恢复链**：status∈{success,canceled,skipped,manual} 时追加 ✅ 已恢复评论 + 打 ci::resolved 标签，幂等闸=wb-ci-resolved 指纹，卡不存在则丢弃）；**去重键 = 项目 + pipeline id** ⇒ 同一 pipeline 不重复评论；② 判据命中则 POST `wf-15` 的 `/webhook/release-promote`（一条 HTTP，`onReceived` 不阻塞本网关） |
| `wf-04-mirror-verify.json` | 三端镜像漂移探测 | 每小时 + webhook `mirror-verify` | 比 GitLab / Atomgit / CNB 的 HEAD SHA（CNB 由 cnb.cool 云端校验，不进 n8n） | 漂移建单 `wb-type::action` 请 WorkBuddy 补推；同步后自动关单 |
| `wf-05-vm-power-guard.json` | 栈停机守卫（原「VM 电源守卫」） | webhook `wb-vm-power-guard` | 按**仓库路径**查 GitLab running/pending 流水线 | **同步 JSON 应答** `{safe_to_stop, active_pipelines, ...}`；只做决策，停栈仍由宿主 `devops-stop.cmd` 执行 |
| `wf-06-daily-brief.json` | 每日晨报 | 每日 08:00 | 汇总开放工作项 | 追加到滚动晨报线程 issue |
| `wf-07-storage-audit.json` | 存储巡检 | 每日 07:30 + webhook `storage-audit` | GitLab `statistics=true` 制品/仓库/存储体积 + registry 仓库数 | 超阈值建单 `wb-type::action`（建议 GC）；回落自动关单 |
| `wf-08-approval-gate.json` | 高风险动作审批闸门 | webhook `wb-approval` | 建审批工单（描述内嵌**机读动作块** `<!-- wb-action: {...} -->`）→ **Wait 挂起 30 分钟** → 未决催办 | 审批工单（`approval::pending`）。放行后：**平台内动作**由 `wf-13` 执行；其余交 WorkBuddy 推进 |
| `wf-10-ops-panel.json` | 运维请求面板 | n8n Form `/form/wb-ops-form` | 人工一键提交运维请求 | 运维工单 |
| `wf-11-issue-role-router.json` | **Issue 角色路由器**（P1） | GitLab webhook `gitlab-issue-router`（`X-Gitlab-Token` 校验） | 新 issue（`new` 标签）→ **按角色分派**：分诊打标+评论(triage) → 建分支/建 Draft MR(dev) → 评审评论(review) → 推进标签(triage) | 分诊评论（svc-triage）、特征分支 `issue-N`、Draft MR（svc-dev）、评审评论（svc-review） |
| `wf-12-poll-fallback.json` | **轮询兜底**（P1） | 每 10 分钟 | 双分支：① 查 `labels=new` 未路由 issue → 合成事件投回 `wf-11`；② 查近 11min 失败流水线 → **逐条**合成事件投回 `wf-02`（先按同款标题查重） | webhook 漏掉的事件由轮询补齐（**与 webhook 轨共用同一套下游链路**） |
| `wf-13-approval-release-executor.json` | **审批消费与发布执行器**（P3） | GitLab webhook `gitlab-release-approval`（**Note Hook**，`X-Gitlab-Token` 校验） | 审批意见 `/wb-approve`、`/wb-reject` → **人类白名单校验** → 幂等守卫（`approval::pending`）→ 拒绝 / `merge_mr` / `create_tag` → 结果写回工单 | 以 **`svc-release`(Maintainer 40)** 身份执行发布；工单追加「执行结果」章节 + `release::done` / `release::blocked` / `release::unsupported` |
| `wf-14-workitem-provenance.json` | **工作项来源分层与分诊队列** | GitLab webhook `gitlab-workitem`（Issue Hook，`X-Gitlab-Token` 校验） | 判工作项**来源**（三重判据：正文机读块 > `src::*` 标签 > 作者名 `svc-*`）→ 打 `src::human/bot/agent`；人类手建的加 `triage::pending`（**模型分诊队列**）并留一条受理说明；`automation::off` 逃生口优先跳过 | 标签即队列：宿主侧 `bridge_cli` 的 `triage` op 消费 `triage::pending` → 模型判定 → 收口为 `wb-type::*` + `triage::done`。详见 `../docs/WORKITEM-PROVENANCE-DESIGN.md` |

| `wf-16-pipeline-fallback-sweep.json` | **失败流水线兜底巡检**（E106 Gap1 C5） | cron `*/45`（2026-10-02 由 `*/15` 降频） | 列项目(membership) → 造 20min 窗口 failed 流水线查询 → 合成事件 POST 回 `wf-02` relay（`X-Gitlab-Event` 真实 HTTP 头 + webhook token，retry×3） | webhook 漏投的 CI 失败兜底。**定位：纯兜底，非主链路** —— 主链路是 GitLab `pipeline_events` webhook（实测建卡延迟 ~11s、mode=webhook，job retry 场景必然覆盖）；去重闸（`wb-ci-fingerprint`）使重发幂等，故降频不损正确性 |
| `wf-15-release-promote.json` | **发布晋升编排**（48 节点，三端并行） | webhook `/webhook/release-promote`（`X-Gitlab-Token` 校验）；**2026-09-26 起由 `wf-02` 事件驱动自动触发**（也可手工 POST） | **三端并行、但每端各自走完整流程**：① 三条 lane 并行 →「查 MR 流水线」「开 AtomGit PR」「开 CNB PR」（建单幂等，重复建单 409 被容忍后复用）→ **显式 `Merge(append,3)` 汇合**；② 查项目审批配置（`GET /approvals`，需 RELEASE 凭据）⇒ **配置驱动闸门 + fail-safe**：`approvals_before_merge>0` 或读不到 ⇒ 保留人工审批；`=0` ⇒ 全自动。③ 自动路径：**先并行合并 AtomGit/CNB 镜像端 → `Merge(append,2)` 汇合 → 标记已收敛 → 最后合并 GitLab**（GitLab 是级联触发器，放最后可保证镜像端先收敛）；人工路径：`wf-13` 以 `svc-release` 合并 GitLab 后 wf-15 再收敛镜像端。④ 收尾：删 CNB 源分支（`DELETE /-/git/branches/<b>`，AtomGit 由 `prune_source_branch` 自删）、关审批单。**幂等**：已有 MR/PR 复用；两端已无差异时走「已同步」早退（`status=already-synced`）。**级联顺序闸已移除（E62）**：收敛改由「GitLab 先合（唯一门禁持有者）+ 每级镜像端独立收敛」事件驱动，不再依赖跨执行 staticData 协调（不可靠，E62 已证）。 | 三端 develop/test/main 逐级推进 + 审批工单收口。**硬断言**：任一镜像端查不到开启中 PR 即整级失败（E58：不做静默跳过）。**精确三端树一致性仍由宿主侧 `release_promote.py verify` 复核**（n8n 容器内无本地 git） |

### 已停用的历史工作流（保留在 `legacy/`）

| 文件 | 说明 |
|---|---|
| `platform-health-monitor` | 初版坏骨架，被 `wf-01` 取代 |
| `GitLab 新项目 → WorkBuddy` / `GitLab 事件 → WorkBuddy` | 依赖已废弃的 Agent Mail（SMTP）中继，被 `wf-02` + bridge 轮询取代 |

---

## 5. 关键设计点（踩过的坑，别改回去）

- **多上游 Code 节点会按分支各跑一次**，只有最后一次拿到完整输入。
  所以 `wf-04` 的「比对」有 2 个上游（GitLab / Atomgit）时会跑 2 次 —— 判定逻辑必须让**残缺运行无害**：
  `close` 的条件是「无 drift **且** 无 unknown」，否则中间那几次会把仍有效的告警误关。
- **`neverError` + `fullResponse`**：探测类 HTTP 节点统一开这两项，保证非 2xx 也产出
  一项（下标与上游清单 1:1 对齐，用下标回连项目名）。
- **Item 不携带身份时靠下标对齐**：故 `wf-04` 对"没有该镜像端"的项目填一个占位 URL
  （本机 healthz），而不是用 IF 过滤 —— 过滤会让下标错位。
- **防回环三层**：n8n 建的对象都带 `wb::n8n`；n8n 不监听带 wb 标签的对象；
  WorkBuddy 按其待处理态消费。
- **`responseMode`**：需要同步返回用 `responseNode` + `respondToWebhook`
  （`wf-05`）；Form Trigger 工作流**不能**用 `respondToWebhook`，要用 Form 节点的
  `operation:completion`（`wf-10` 的教训）。
- **端点走占位符，项目走路径**（2026-09-18 平台换代时确立）：不要把
  `gitlab.local:8080` / `n8n.local:5678` / 数字 project id 写进节点参数。
  数字 id 会随 GitLab 实例重建而变（旧平台运维工单项目是 **#11**，新平台根本不存在），
  而仓库路径 `/projects/iyxsh%2FAstrologAsStar/...` 跨实例稳定 —— 已全量改造（58 处）。
- **★ 撤「触发标签」必须前置，否则自激循环**（2026-09-25 `wf-11` 实测）：
  「撤 `new` 标签」若放在链路**末端**，则整个链路跑完才撤标 —— 而每次标签更新又**再触发**一次
  issue webhook ⇒ 实测 **#19 收到 4 条重复分诊评论**。修法：撤标节点**提到评论之前**，
  且**同一步**同时 `remove_labels:"new"` + `add_labels`（含幂等哨兵 `wb::n8n-routed`）。
  一般判据：**任何会改变「触发条件」的写操作，都要在链路里尽早完成，并带幂等哨兵防空转**。
- **★ Code 节点判 `shouldRoute` 的四个短路**（`wf-11`）：`no-iid` / `action=X`（非
  open/reopen/update）/ `missing-label:new` / `already-routed`。webhook 与轮询共用这一判定 ⇒
  两轨行为一致，不会「webhook 版逻辑」与「轮询版逻辑」各一套。
- **★ 轮询轨不重写业务逻辑，只合成事件**：`wf-12` 不自己建单/建 MR，而是把查到的对象**合成与真实
  webhook 同形的事件体**（`X-Gitlab-Event: Issue Hook` / `Pipeline Hook`）POST 回 `wf-11` / `wf-02`
 的 webhook 入口 ⇒ 下游链路单一真相。
- **★ P3 五类「静默失效」陷阱**（详见 `../docs/ROLE-IDENTITY-DESIGN.md` §15.4）：
  ① **`/approve` 是 GitLab 内置 quick action** —— 评论返回 202 且**不落库不投递**，必须用
  `/wb-approve` 这类**平台不认识**的前缀；② **Note Hook 不含 `noteable_iid`**（取 `issue.iid`）；
  ③ **IF 节点读 `$json` 读到的是上游 HTTP 响应**（PUT 工单后 `$json.kind` 必为 undefined，
  要写 `$('判定与计划').first().json.kind`）；④ **守卫与回执不能耦合**（否则「不支持」回执不可达，
  审批人只看到黑箱）；⑤ **占位符注入要与宿主文件同层**（`__APPROVERS__` 必须注入单引号
  JS 数组 `['root']`，双引号会撑破 JSON）。
- **★ 幂等闸做成标签**：`wf-13` 用 `approval::pending` 作为「尚未处理」的唯一凭据 —— 批准/拒绝
  即换终态标签，于是 GitLab 重投、n8n 重放、人工重复评论都被自然挡住。**前置校验未过时把标签
  退回 `pending`**（而非置失败终态），让审批人修正后可重试。
- **★ `wf-14` 三条设计约束**（详见 `../docs/WORKITEM-PROVENANCE-DESIGN.md` §9）：
  ① **判据不以作者为唯一依据** —— 管理员共用 root、镜像端不认角色身份、GitLab 会产合成身份，
     所以用「正文机读块 > `src::*` 标签 > 作者名」三重降序；三项全缺时**默认 human**
     （因为人建工作项才是「需要模型看一眼」的那一类）。
  ② **逃生口优先于队列** —— `automation::off` 的判定必须在**取数之后立即**做，人已声明「别动」
     的项绝不能被后续流程处理到。
  ③ **人类项与机器人项的评论策略不同** —— 只有 `src::human` 留「已受理」说明（对齐 triage-ops
     「机器人要解释自己的推理逻辑」）；`bot`/`agent` 静默，避免平台自己给自己刷屏。
- **★ 端点必须带端口**（2026-09-25 实测的静默失败）：宿主 80 端口无监听，缺端口的
  `http://gitlab.local` 会被本机沙箱/系统代理接走并返回 **502 + HTML** —— 业务层只看到
  `ok=False`，会把它误判成「没有数据」，表现是「队列永远为空」这种极难排查的症状。
  `bridge_cli.load_server()` 已改为「环境变量 > `.secrets/devops.env` > 默认（**带端口**）」。

---

## 6. 验收记录

> 下表是 **PVE 时代**的实测证据，保留作为「这些工作流确实跑通过」的历史凭据。
> 平台迁到 WSL2 后端点 / project id 全变，**需在新平台重跑一遍**（见 §3.1）。

| 项 | 证据（PVE 期） |
|---|---|
| 凭据化读 | `wf-04` 读出 devops-infra `a5a04314` / AstrologAsStar `cb365a6d`，两端 `in_sync` |
| 凭据化写 | `wf-01` 自建/自闭告警；`wf-02` 自动建 **#12 `[n8n] CI 失败: iyxsh/ZM`**（真实流水线 77 失败）；`wf-08` 建审批工单 #13 |
| 同步应答 | `POST /webhook/wb-vm-power-guard {"vm":"gitlab-ce"}` → `safe_to_stop:false`（捕获真实运行中的 ZM #77） |
| 存储盘点 | `wf-07` → 制品 283 MB / 存储 704 MB / registry 9 个仓库，未超阈值 |
| 密钥零残留 | 全仓 `grep` 无 PAT 字面量；Code 节点无密钥；JSON 仅剩 `__CRED_*` / `__*_HOST__` 占位符 |

### P1 角色编排验收（WSL2 现役，2026-09-25）

> 详细陷阱与设计见 `docs/ROLE-IDENTITY-DESIGN.md` §14 与 `docs/EXPERIENCE-LOG.md` E51。

| 验收 | 触发方式 | 结果 |
|---|---|---|
| **webhook 轨** | 建 issue #20（带 `new` 标签，真实事件） | 自动闭环：分诊评论**恰好 1 条**（author=`svc-triage`）、标签推进到 `['dev','triage','wb::n8n','wb::n8n-routed']`、MR !23（author=`svc-dev`） |
| **轮询补漏** | 临时关 issue hook → 建 #21 → 14s 零动作 → 手动跑 `wf-12`(exec 928) | #21 由轮询补齐闭环（分诊评论 author=`svc-triage`）；hook 已恢复 |
| **轮询 CI 建单** | 关 #18 → 手动跑 `wf-12`(exec 932) | 新单 **#22**（author=`svc-triage`），正文指向 **pipeline 177 / probe/mr-empty** ⇒ 数据驱动非人工 |
| **身份链** | #19 → 分诊 → 分支 → MR → 评审 | `#19`(root) → 评论(`svc-triage`) → 分支 `issue-19` → MR **!22**(`svc-dev`) → 评审评论(`svc-review`) → pipeline 178 success |
| **凭据归位** | 13 个工作流 27 处占位符 | 分诊类 → triage（wf-01/02/06/08/10）、ops 类 → ops（wf-04/05/07）；**0 处 root 残留** |
| **发布态** | 部署后逐工作流核对 | 13 个工作流 `versionId == activeVersionId`（**已发布**，非草稿） |

### P3 发布角色自动化验收（WSL2 现役，2026-09-25）

> 详细陷阱与设计见 `docs/ROLE-IDENTITY-DESIGN.md` §15 与 `docs/EXPERIENCE-LOG.md` E52。
> 指令：**`/wb-approve`** 放行 / **`/wb-reject`** 拒绝（★ 不能用 `/approve` —— 见 §5 陷阱 ①）。

| 验收 | 触发方式 | 结果 |
|---|---|---|
| **越权被忽略** | 合成 Note Hook（`user.username=svc-triage`）+ `/wb-approve` | 标签零变化（机器人无审批权） |
| **人类放行生效** | 同工单改用 `root` 投递 | `approval::approved` 出现 |
| **不可合并落库** | 目标 MR `!999` 不存在 | `release::blocked` + 标签**退回** `approval::pending`（可重试） |
| **拒绝生效** | **真实** GitLab 评论 `/wb-reject` | `approval::rejected`；tag 查询 404（**未执行**） |
| **白名单外回执** | 真实评论 `/wb-approve`，kind=`promote` | `release::unsupported`（放了但不执行） |
| **真打 tag** | 真实评论 `/wb-approve`，kind=`create_tag` → `v0.0.0-p3test@main` | tag HTTP 200；项目事件 `author=svc-release / action=created` |
| **幂等** | 批准后重复投递 `/wb-approve` | 标签与评论数均不变（`pending` 已撤 ⇒ 不再动作） |
| **真实合并 MR** | P3 自身功能分支走**完整三级晋升**（三端各开 MR） | MR `!31`/`!32`/`!33` `merged_by` **全为 `svc-release`**（非 root）；merge_commit `2eea68f9`/`72f80c89`/`c3508fdc`；功能分支删源、固定分支不删 |
| **三级晋升全绿** | `feat/... → develop → test → main`，每级三端各开合并请求 | 每级**两条**流水线均 success：MR 流水线 `#194`(dev)/`#196`(test)/`#198`(**prod**) + 合并后分支流水线 `#195`/`#197`/`#199`；三端 `develop`/`test`/`main` **树全等 `b2936412`**（commit SHA 三端各异） |
| **可复制性** | 文档回填本身再走一遍同样流程 | MR `!34`/`!35`/`!36` 均 `merged_by=svc-release`；流水线 `#201`–`#206` 六条全绿；三端树全等 `de004755`；功能分支 0 残留 |
| **凭据分布** | 离线校验 `__CRED_GITLAB_RELEASE__` | 恰好 2 个节点（`合并 MR` / `打标签`） |
| **发布态** | 部署后核对 | `wf-13` `versionId == activeVersionId`（**已发布**） |

### 工作项来源分层与模型分诊验收（2026-09-25）

> 设计见 `../docs/WORKITEM-PROVENANCE-DESIGN.md`（含 9 项验收与 5 类陷阱）。

| 验收 | 触发方式 | 结果 |
|---|---|---|
| **人类手建零标签** | 真实建 issue #45（author=`root`，**不打任何标签**） | 自动得 `['src::human','triage::pending']` + `svc-triage` 受理说明（判据 `basis=default`） |
| **`wf-11` 不越权** | 同上，查 `issue-45` 分支/MR | 分支 **404**、MR **无** ⇒ 人建项**不会**被自动变成开发任务 |
| **平台自建项** | 真实建 #46（`svc-triage` 身份 + `wb::n8n` 标签） | 得 `src::bot`；**不排队** `triage::pending`；评论数 **0**（静默） |
| **模型分诊队列** | 宿主 `bridge_cli` 的 `triage` op | `count=1` 取到 #45，带 `suggested_src=human` / `src_basis` |
| **收口（原子）** | `{"op":"triage","project":5,"iid":45,"classify":"noop"}` | 一次 PUT：`added=[wb-type::noop, triage::done, wb::intake]`，`removed=[triage::pending]` |
| **逃生口** | 给 #46 强加 `automation::off` | 队列 `count=0`（跳过）；撤掉后 `count=1`（回队） |
| **幂等** | 分层后再触发标签变更事件 | 判 `already-classified` 丢弃；#45/#46 均只分层一次 |
| **发布态** | 部署后核对 | `wf-14` 激活 `HTTP 200`（`versionId == activeVersionId`） |
