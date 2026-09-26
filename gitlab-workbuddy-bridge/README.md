# GitLab × WorkBuddy 全流程自动化桥接

把「本地 GitLab 新建 / 操作项目」自动接管，并让 **GitLab 上的一切页面操作（建/关 Issue、
评论、MR、改 Wiki、里程碑、push 等）都触发 WorkBuddy 自动分析并写回结果**，实现真正的
双向互通。计划的设计/方案/结果同步进 GitLab 的 Issue / Wiki / Milestone / Label / MR。

> ★ **读架构前先澄清一句**（2026-09-25 补）：下面的「无 n8n」只描述**本桥取事件的方式**
> （纯轮询），**不是**「n8n 不参与平台」。n8n 走**旁路**：探测后写带 `wb::n8n` 标签的
> GitLab issue，再由本桥的轮询消费（见下方「本目录文件」末注 + `n8n-workflows/README.md`）。
> 另：本桥依赖的端点已随平台换代更新为 `gitlab.local:8080` / `n8n.local:5678`。

## 架构（2026-09-11 · bridge_cli 唯一驱动核心版）
```
【bridge 的唯一通道 = 轮询，无 n8n / 无 Agent Mail / 无 webhook】

GitLab 新建项目
   │  bridge_cli.py sync 每小时轮询 GET /projects，与注册表 diff
   ▼
onboard：标签 / 里程碑 / Wiki(中文) / 任务卡 Issue + 写注册表
   + 读 README 与文件结构 → 写《项目接管与执行计划》(中文) 到 Issue+Wiki   ← 这就是「新任务」

GitLab 任意页面操作（issue / note / MR / wiki / milestone / push）
   │  含「页面手动维护」——人在网页上直接建/改/评论，同样被覆盖
   │  GitLab Events API 产生活动事件（id 单调递增）
   ▼
bridge_cli.py sync 按需轮询 GET /projects/:id/events，检测 id > last_event_id 的新事件
   │  无 wb 标签 → 判定 provenance=intake（手动来源）
   │  WorkBuddy 读对象内容 + AI 分析 → 中文写回（respond 到 Issue/MR / Wiki 摘要）
   ▼
结果回到 GitLab（带审计脚注 + 「wb::intake」橙标签）→ 用户在 GitLab 直接看到 WB 的处理结果

对话里整理结论回写（Flow A）：wb_issue_create → 带「wb::auto」蓝标签 + issue_type 分类
   → sync 因已带 wb::auto 自动跳过，不会重复处理 WB 自己建的项

所有 GitLab I/O 走 bridge_cli.py（Bash 调用，读 .secrets PAT，UTF-8 安全），
不依赖 gitlab MCP 是否在自动化上下文加载。n8n / Agent Mail / webhook 链路已彻底废弃。
```
GitLab 是系统记录（system of record），WorkBuddy 是执行引擎。

## 关于「新任务」的平台现实（重要）
WorkBuddy 本环境**不会把收到的 Agent Mail 自动实例化成独立任务**，也没有供 agent
程序化「新建任务」的 API。因此「新建项目 → 新任务」落地为 **GitLab 侧每项目的专属任务面**：
- **任务卡 Issue**：标题 `🤖 WorkBuddy 任务：<key>`，带 `wb::managed`，正文含接管清单 + 反向定位；
- **Wiki 设计页**：标题 `GitLab × WorkBuddy 桥接设计`，承载设计/计划/结果（中文）。
用户在 WorkBuddy 想与某项目「对话」时，打开任意任务说 **「继续 <key> 的处理」** 即可聚焦。

## Provenance（来源）区分：页面一眼看清「谁创建的 / 谁在处理」

> ★ **2026-09-25 重要更正（本节前提变了）**：本节原先写着「本环境 **GitLab CE Free 没有
> Service Account / Project Access Token（Premium+ 才有）**，无法用独立 bot 账号区分作者身份」
> —— 该前提**已被实测推翻**：极狐 JH 19.3.1 的 `POST /service_accounts` 返回 **201**，
> 平台现有 **7 个 `svc-*` 实例级服务身份**（见 [../docs/ROLE-IDENTITY-DESIGN.md](../docs/ROLE-IDENTITY-DESIGN.md) §5）。
> 因此来源判据从「只能靠标签」升级为**三重判据**（正文机读块 > 标签 > 作者名）。
> 完整设计见 **[../docs/WORKITEM-PROVENANCE-DESIGN.md](../docs/WORKITEM-PROVENANCE-DESIGN.md)**。

### 规范层：`src::*`（推荐，机器可判定）

| 标签 | 颜色 | 含义 | 谁打 |
|---|---|---|---|
| `src::human` | 紫 `#5319E7` | 人类在页面手动创建 —— **需模型判定内容** | `wf-14` 自动（无来源线索时的默认） |
| `src::bot` | 灰 `#8A8A8A` | 平台机器人（n8n 工作流）创建 | `wf-14` 自动（作者 `svc-*` 或带 `wb::n8n`） |
| `src::agent` | 蓝 `#1F75CB` | AI 模型侧（WorkBuddy）创建 | `wb_issue_create` / `respond(provenance=auto)` |

配套的分诊状态层与逃生口：

| 标签 | 含义 |
|---|---|
| `triage::pending` | **待模型判定** —— 就是「模型分诊队列」的凭据（用 `triage` op 消费） |
| `triage::needs-model` | 规则判不了，明确排队等模型 |
| `triage::done` | 已判定（结论由 `wb-type::*` 表达） |
| `automation::off` | **逃生口**：人声明「这条不要自动化处理」，一切自动打标/路由立即停止（**优先于队列**） |

### 兼容层：`wb::*`（既有，**保留并继续识别**）

| 标签 | 颜色 | 含义 | 何时打 |
|---|---|---|---|
| `wb::managed` | 蓝 `#428BCA` | 项目级：本项目已被 WorkBuddy 桥接接管 | `onboard` 建脚手架时 |
| `wb::auto` | 蓝 `#1F75CB` | **WorkBuddy 对话自动整理创建/回写**（Flow A）—— 等价 `src::agent` | `wb_issue_create` / `respond(provenance=auto)` |
| `wb::intake` | 橙 `#FC6D26` | **页面手动创建，交由 WorkBuddy 处理**（Flow B）—— 等价 `src::human` | `respond(provenance=intake)` / `triage` 收口 |
| `wb-type::question` 等 | 分诊色 | 意图分类（question/plan/action/bug/discussion/noop） | `respond(classify=…)` / `mark` / `triage` |
| `wb-scope::mismatch` | 深红 `#8B1A1A` | 归属**另一个项目**，已自动迁移 | `reroute` |
| `wb-scope::ambiguous` | 琥珀 `#C97D0C` | 同时匹配**多个**项目，已询问（未迁移） | `respond(scope="ambiguous")` |
| `wb-scope::unknown` | 灰 `#8A8A8A` | 无法判定归属，已询问 | `respond(scope="unknown")` |

★ 新写的代码**同时打**规范层与兼容层（`src::*` + `wb::*`）—— 新旧判据都成立，
存量看板与脚本不受影响。判据实现是**单一函数**：本文件的 `detect_src(labels, author)`，
n8n 侧 `wf-14` 用同一口径。

**为什么不能只看作者名**（三条实测理由）：① 管理员共用 `root`；② `cnb` / `atomgit`
镜像端**不认识**任何 `svc-*` 身份（见 ROLE-IDENTITY §8）；③ GitLab 会产出合成身份（如
`Administrator`）。所以作者名只作第三层辅助。

两条来源链路（最终都由 WB 处理并写回，但页面按标签区分）：
- **Flow A / `wb::auto`**：WB 对话里整理结论 → `wb_issue_create`（可带 `issue_type`）→ 蓝标签 +
  描述脚注 `🔵 provenance: auto`。sync 因目标已带 `wb::auto` 自动跳过，不重复处理自己建的项。
- **Flow B / `wb::intake`**：人在页面手动建/改 → sync 检测到**无 wb 标签** → 判定 `provenance=intake`
  → WB 分析后 `respond(provenance=intake)` 写回 → 打橙标签 + 脚注 `🟠 provenance: intake`。

**评论（note）不按标签跳过**（否则人类在已接管项上的追问会被吞），只按审计脚注跳过 WB 自己写的；
Issue/MR 的创建/更新事件才按标签跳过。

## 分诊（Triage）：先判定意图，再决定处置 —— 不是关键词匹配
手动页面维护的内容**形态千差万别**（可能是提问、需求、故障、讨论、纯信息通知……），靠关键词
硬匹配必然漏判。因此对齐 **GitLab Duo 分诊 flow** 的最佳实践：对每个入站项先做一次**语义意图判定**，
归入且仅归入一类，再按类处置；分类结果用**作用域标签**落到页面，肉眼可见。

| `wb-type::` 标签 | 判定特征 | WB 处置 |
|---|---|---|
| `question` | 提问、求解释/建议/对比（像聊天） | 像对话一样给详细中文回答 |
| `plan` | 规划、需求、拆分、里程碑、路线图 | 拆解为子 Issue/Milestone/Label + 写计划 |
| `action` | 要求执行动作：提交/push/部署/构建/跑测试/发布 | 安全约束内**真正执行**（git 提交/推送） |
| `bug` | 报错/崩溃/坏了/异常/回归 | 根因分析 + 修复建议 + 严重度 |
| `discussion` | 征求观点、方案评审、对比 | 给结构化观点/评审意见 |
| `noop` | 无需 WB 处理：纯信息、测试占位、WB 自身操作、内容较上次未变化 | **静默**：只打标签、**不评论**（Duo「Take NO action」原则） |

处置落点：`respond(classify=<类>)` 会同时打 provenance 标签（来源）+ wb-type 标签（类别）；
`noop` 走 `mark`（只打标签，不写评论），避免刷屏。

> ★ **2026-09-25 起，分诊有了「队列」形态**：n8n 侧 `wf-14` 会自动把**人类手建的工作项**
> 标成 `src::human` + `triage::pending` 并留一条受理说明（**不再要求人手工打 `new` 标签**）；
> 模型侧用 `triage` op 取队列、判定、收口：
>
> ```bash
> # 取队列（跨项目；automation::off 的项自动跳过）
> {"op":"triage"}
> # 收口（原子：打 wb-type::C + triage::done，同时撤 triage::pending）
> {"op":"triage","project":5,"iid":45,"classify":"plan"}
> ```
>
> 需要写评论的场景仍用 `respond`（它自带 classify 与同样的收口）。设计见
> [../docs/WORKITEM-PROVENANCE-DESIGN.md](../docs/WORKITEM-PROVENANCE-DESIGN.md)。

## 项目归属校验（Project Scope）：提错项目 → 重新分派（不是只看内容类别）
分诊解决「这是什么内容」，归属校验解决「它该待在哪个项目」。手动提交的工作项**很可能提错了
项目**（尤其多人多项目时），或同时匹配多个项目。对齐 **GitLab 官方 triage 手册**：不属于本项目域
→ **move 到对应 tracker**；**无法判定时不猜，向相关方询问**。

对每个 `intake` 项，在分诊**之前**先跑一次归属判定（依据 `catalog` 的项目 about/aliases/topics +
工作项标题/描述/**评论历史**）：

| 情形 | 处置 | 页面标签 |
|---|---|---|
| 归属本项目 | 不迁移，正常分诊 | 无 scope 标签 |
| **归属另一个项目（唯一）** | `reroute` 官方跨项目迁移（源关闭+目标复制，双向留痕） | `wb-scope::mismatch` |
| **多项目歧义（≥2）** | **不迁移**，回写列出候选请人确认 | `wb-scope::ambiguous` |
| **无法判定** | **不迁移**，回写请人补充归属 | `wb-scope::unknown` |
| 测试/垃圾内容 | `mark` 静默标记 | `wb-type::noop` |

`reroute` 的执行序列（`bridge_cli` 内已固化，顺序重要）：
1. 源/目标双方确保 wb 标签存在（同名标签才随迁移跟随）；
2. 源 issue 打 `wb::intake` + `wb-scope::mismatch`（让源侧关闭事件被防回环跳过）；
3. 调官方 `POST /projects/:id/issues/:iid/move` 迁移；
4. **迁移后**再回源侧留说明（迁移会连同评论复制，故必须后置，避免目标项目出现困惑留言）；
5. 目标新 issue 打同名标签 + 回写来源反链说明（含审计脚注）。

**安全铁律**：仅 `provenance=intake` 可迁移；归属必须**唯一确定**；MR 无迁移 API → 只回写说明。

## 三网合一：如何保证「页面任何需要处理的项都被及时发现」
| 网 | 机制 | 覆盖 |
|---|---|---|
| ①事件流 | `sync` 轮询 Events API（id 游标增量） | 桥接运行期间的**一切页面操作**（issue/note/MR/wiki/milestone/push） |
| ②补扫 | `sweep` 列「open 且无任何 wb 标签」的 Issue（可选 MR） | **事件流漏掉的**：接入前的历史遗留、游标断档 |
| ③归属路由 | `catalog` + `reroute`：先判归属再处理 | **提错项目**的工作项被重新分派到匹配项目 |
| ④分诊闸门 | 每项先判「如何处置」（含 noop 静默） | 避免对无需处理的操作误动作/刷屏 |

②是**与事件流正交**的判据（状态快照 vs 增量事件），③④是处理正确性保障——四者互补。

## 防回环要点（本环境特有）
GitLab 本环境**只有一个 root 用户，PAT 即 root** → 所有事件 `author_id` 都 == bot，**不能按
作者跳过**（否则误杀全部人类操作）。防回环靠三层：`bridge_cli` 的 `sync` 已过滤掉「WB 自己带
审计脚注的 note」与「WB 自己的任务卡 Issue」；**provenance 标签判据**（`wb::auto` / `wb::intake` 的
对象跳过其创建/更新事件）；`respond` 写回时自动附加审计脚注 + 打来源标签。闭环不会死循环。

## 本目录文件
| 文件 | 作用 |
|---|---|
| `gitlab_mcp_server.py` | 纯标准库 GitLab REST 实现（被 bridge_cli 复用的单一事实源：gl_api + t_* 函数） |
| `bridge_cli.py` | **唯一驱动核心**：`python bridge_cli.py --json-file <op.json>`（Bash 调用）。高层 op：`sync` / `sweep` / `onboard` / `respond`（带 provenance+classify）/ `wb_issue_create` / `mark` / **`triage`**（分诊队列 + 原子收口）/ `selfcheck`；低层 op 透传 REST。自动化全部 GitLab 读写走它 |
| `registry.json` | **稳定配置（入库）**：项目↔任务 映射 + 归属线索（about/aliases/topics/local_repo）。跨机复用靠它 |
| `registry.state.json` | **运行时状态（gitignore）**：`last_event_id` 事件游标 + `_last_run` 每轮审计。本机态，不入库——使 registry.json 不会因每轮 sync 而变动 |
| `PROJECT.md.template` | 每项目对接卡模板 |
| `~/.workbuddy/skills/gitlab-project-agent/SKILL.md` | 处理规范（本技能） |

> 历史遗留的 `n8n-wf1*.json` / `n8n-wf2*.json` / `activation-receipt.json` 已废弃移除
> （Agent Mail 邮件中继链路整体退出，改由纯轮询）。
> **2026-09-12 更新**：n8n 以**新分层**复出 —— 旧的"webhook → Agent Mail"链路确实不通，
> 现在的形态是「n8n 只做探测/编排/通知 + 写 GitLab issue（`wb::n8n`）→ bridge 轮询消费」，
> 工作流在仓库的 `n8n-workflows/`（本目录的 `n8n-wf*.json` 不再使用）。

## 凭据速查（本地基础设施）

> ★ **本表自 2026-09-25 起不含明文**。权威清单（含明文）在
> `devops-infra/.secrets/PLATFORM-CREDENTIALS.md`（已 gitignore、不入库）。
> 历史版本曾把 GitLab / n8n 的登录口令直接写在这里，且**写错了**——把 n8n 的口令当成了
> GitLab root 的；另列了两条**已不存在**的 VM SSH 通道。三项已一并纠正。

| 系统 | 访问地址 | 登录账号 | 凭据来源 |
|---|---|---|---|
| GitLab（root 管理员） | `http://gitlab.local:8080`（★ 必须带 `:8080`，80 无监听） | `root` | `.secrets/gitlab_root.txt`（或凭据总表 §2） |
| n8n（owner） | `http://n8n.local:5678` | `2552639936@qq.com` | `.secrets/n8n_account.txt`（或凭据总表 §3） |
| ~~VM SSH（gitlab-ce / n8n）~~ | **已退役** —— 现役平台没有「SSH 到 guest」这条通道 | — | 操作用 `wsl.exe -d Ubuntu -u root --exec /usr/bin/bash -lc '<cmd>'`，见 `devops-ops-runbook` §4 |

> PAT / API Key 位置：GitLab PAT `.secrets/gitlab_pat.txt`；**角色身份 7 枚**
> `.secrets/role-identities.env`；n8n Public API Key `.secrets/n8n_api_key.txt`；
> Atomgit `.secrets/atomgit.env`；CNB `.secrets/cnb_pat.txt`（均不入 git），CLI 自动读取。
> 另：n8n 侧**不再内联任何 token**，统一走 n8n Credential
> （`GitLab PAT (n8n)` / `Atomgit PAT (n8n)` / `CNB PAT (n8n)`），见 `n8n-workflows/README.md`。

## 当前落地状态（2026-09-11）
| 组件 | 状态 | 说明 |
|---|---|---|
| **bridge_cli.py（唯一核心）** | ✅ 已实测 | 高层 `sync`/`onboard`/`respond`/`selfcheck` 全部验证；读 `.secrets/gitlab_pat.txt`，UTF-8 安全，不依赖 MCP 加载 |
| **事件驱动双向同步（sync）** | ✅ 端到端实证 | 轮询 Events API：`新建 Issue → WB 自动读内容 → respond 写回中文分析（wb-loop-test#3 实测 note id=7，带审计脚注）→ last_event_id 推进 → 重跑 sync 事件消失（去重）` |
| **新项目接管（onboard）** | ✅ 已实证 | 新建项目被检测 → 建标签/里程碑/Wiki/任务卡 + 写注册表（历史上 wb-loop-test 全流程 201） |
| **中文写回** | ✅ 已实测 | REST 传中文 UTF-8 无丢失（旧「中文无法传输」为误判已纠正） |
| **防回环** | ✅ 已验证 | 三层：脚注判据 + provenance 标签判据 + 任务卡前缀；WB 自身 note 带脚注，下次轮询跳过，无死循环 |
| **Provenance 来源区分（2026-09-11 新增）** | ✅ 已实测 | `wb::auto`(蓝,对话自动) / `wb::intake`(橙,页面手动→WB) 双标签 + 结构化脚注；页面标签栏一眼区分。实测：Flow A 建 `#4`(task+wb::auto)；Flow B 手动 `#6`→sync 识别 intake→respond 打 wb::intake→重跑 sync 归零无回环；已接管项上的人类追问仍被处理 |
| **`wb_issue_create` + `issue_type`** | ✅ 已实测 | 对话回写自动带 `wb::auto`；`issue_type` 透传生效（实测 `task` 返回 `type: TASK`）；支持 incident/task/test_case 分类 |
| **动作执行（Action Execution）** | ✅ 已实测 + 自动化已启用 | 对 `intake` 来源且含「提交/push/部署/构建/test/发布」等动作词的 issue，自动化**真正执行** git 提交/推送（逐远端：gitlab.local → atomgit → cnb），再回写结果。安全约束：禁 force push / reset / 删分支 / 改保护分支；模糊或破坏性动作只回写询问不执行。实证：AstrologAsStar #4「提交一次代码到仓库中」→ 对话中按 `provenance=intake` 执行三端推送并打 `wb::intake` 回写 |
| **分诊（Triage）机制** | ✅ 已实测 | 对每个入站项做**语义意图判定**（question/plan/action/bug/discussion/noop），分类落到 `wb-type::*` 标签。实证：`#7` 手动提问 → `sync` 识别 intake → `respond(classify=question)` → 标签 `[wb-type::question, wb::intake]`；`ZM#2` 测试占位 → `mark` 静默处置 `[wb-type::noop, wb::intake]`，**无评论**，重跑 sync/sweep 归零 |
| **补扫 sweep（防漏）** | ✅ 已实测 | `sweep` 列「open 且无任何 wb 标签」的 Issue（可选 MR）。实证：捞到**接入前历史遗留**的 `ZM#2`（事件游标 seed 时跳过、事件流永不覆盖）→ 分诊处置后再 sweep 归 0。与事件流正交，是「及时发现」的最后一道网。每项附带 `context.notes`（评论历史）供 AI 理解上下文 |
| **项目归属路由（2026-09-12 新增）** | ✅ 已实测 | `catalog`（项目路由表：about/aliases/topics/local_repo）+ `reroute`（官方跨项目迁移）。实证：`wb-loop-test#8`（误提）→ `reroute` → 源侧 `closed` + `[wb-scope::mismatch, wb::intake]` + 迁移后说明；目标 `AstrologAsStar#5` 新建 + 同名标签 + 来源反链说明；重跑 sync/sweep 归 0。歧义路径实证：`#9`（跨两项目）→ `respond(scope=ambiguous, classify=question)` → `[wb-scope::ambiguous, wb-type::question, wb::intake]`，**未迁移** |
| **`issue_notes`（评论历史）** | ✅ 新增 | 读 Issue 非系统评论（升序，排除 WB 自身回写），供 AI 理解「对话历史」语境；已并入 sync/sweep 的 `context.notes` |
| WorkBuddy 自动化 | ✅ **ACTIVE（每小时轻轮询）** | id `703a894d-4b0b-44b8-9235-77517fd98e5c`。薄驱动：调 `sync` → （空则再 `sweep`）→ **① 项目归属校验**（catalog → 唯一归属则 `reroute`；歧义/未知则 `respond(scope=…)` 询问不迁移）→ **② 语义分诊 rubric** 处置（含页面手动项）：action 类真正执行 git、question/plan/bug/discussion 类中文回写、noop 类静默标记 → `respond`/`mark`/`wiki_upsert`。**三源皆空时只输出一行即结束**；游标由 `sync` 自动推进 |
| **n8n 事件流（2026-09-12 重新启用）** | ✅ 已实测 | n8n 不再"整体退出"，而是**分层复出**为第 0 层**加速/通知通道**（轮询仍是兜底，双轨制）。工作流见 `n8n-workflows/`：`wf-01` 健康巡检、`wf-02` GitLab 事件网关（只接管 pipeline 终态）、`wf-04` 三端镜像漂移、`wf-05` VM 电源守卫、`wf-06` 晨报、`wf-07` 存储巡检、`wf-08` 审批闸门、`wf-10` 运维面板。实证：ZM 流水线 77 失败 → webhook → `wf-02` 建 issue `#12`（含流水线链接）。**注意**：`wf-02` 只做 CI 告警，issue/note/MR 类事件显式丢弃，不与 bridge 轮询双写 |

## 「新任务」在哪里 / 如何对话 / 双向互通如何发生
- 新项目被接管后，在 GitLab 出现两张可见物：**任务卡 Issue**（标题 `🤖 WorkBuddy 任务：<key>`）+ **Wiki 设计页**。这就是自动化的「新任务」载体。
- **双向互通（核心）**：你在 GitLab 上做任何页面操作（提 Issue、评论、开 MR、改 Wiki、建里程碑、push）→ 下一轮自动化（每小时）轮询 Events API 检测到新事件 → WorkBuddy 读对象内容并 AI 分析 → 把中文结果**自动写回**对应 Issue/MR/任务卡（带审计脚注）。你在 GitLab 直接看到 WB 的自动回应，形成闭环。
- **动作类 issue 真正执行**：若手动 issue 是「提交/推送/部署/构建/测试」等**动作请求**（非纯讨论），自动化会判定为动作类 → 在本地仓库**真实执行** git 提交/推送（按远端顺序，CNB 已取代 github 作第三镜像端）→ 回写执行结果。分析类（提问/讨论/bug）则只回写分析。这样你人不在对话时，这类手动需求也能无人值守闭环。
- **提错项目会自动重新分派**：若工作项内容不属于其所在项目（且唯一匹配另一个项目），自动化会按官方迁移 API 把它**迁移到正确项目**（源关闭、目标复制、双向留痕，打 `wb-scope::mismatch`）；若同时匹配多个项目则**不猜**，回写列出候选请你确认（`wb-scope::ambiguous`）。
- 想和某项目**主动**对话：在 WorkBuddy 任意任务输入 **「继续 <key> 的处理」**（如 `继续 wb-loop-test 的处理`），本 Skill 读注册表定位、拉 GitLab 状态后接着干。

## 重要：GitLab CE 现实
本地是 **GitLab CE（free）**，没有 Epic / Roadmap（Premium 才开放）。规划面用
**Issue 层级（主计划 Issue + 子 Issue `Part of #iid`）+ Milestone + Label + Wiki + Issue Board**
替代，功能等价。

## 验证清单
- [x] `bridge_cli.py` 经 Bash 调通：`selfcheck` / `sync` / `onboard` / `respond` / `registry_patch` 全实测
- [x] 中文写回经 REST UTF-8 正常（Wiki/Issue 标题与正文中文均 201）
- [x] **事件驱动双向同步实证**：GitLab 新建 Issue → sync 检测 → respond 写回中文分析 note（带脚注）→ 游标推进 → 重跑 sync 事件消失
- [x] 防回环已验证：WB 自身 note 带脚注，下次轮询跳过，无死循环
- [x] 注册表 seed 逻辑正确：首次接入项目自动设水位=当前最大事件 id，不回放历史
- [x] **Provenance 双流闭环实证**（2026-09-11）：Flow A `wb_issue_create` → `wb::auto`+`type:TASK`；
      页面手动新建 → `sync` 返回 `provenance=intake` → `respond(intake)` 打 `wb::intake`+橙脚注 →
      重跑 `sync` 归 0（无回环）；已接管项上的人类追问（note）仍被正常返回处理
- [ ] 待观察：新建一个真实项目 → WB 对话中调 `sync` 自动接管（无需系统钩子/webhook）
- [ ] 待观察：在任一已接入项目提 Issue/评论/改 Wiki → WB 调 `sync` 后自动出现中文回写 + 来源标签

## 安全
- `GITLAB_TOKEN` 只放本地 `.secrets/gitlab_pat.txt`，绝不进 git。
- 写回带审计注脚；删/强推/改保护分支/关仓库等危险动作不自动执行，需人工确认。
