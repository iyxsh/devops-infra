# GitLab × WorkBuddy 全流程自动化桥接

把「本地 GitLab 新建 / 操作项目」自动接管，并让 **GitLab 上的一切页面操作（建/关 Issue、
评论、MR、改 Wiki、里程碑、push 等）都触发 WorkBuddy 自动分析并写回结果**，实现真正的
双向互通。计划的设计/方案/结果同步进 GitLab 的 Issue / Wiki / Milestone / Label / MR。

## 架构（2026-09-11 · bridge_cli 唯一驱动核心版）
```
【唯一通道 = 轮询，无 n8n / 无 Agent Mail / 无 webhook】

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
本环境 **GitLab CE Free 没有 Service Account / Project Access Token（Premium+ 才有）**，无法用独立
bot 账号区分作者身份；因此采用 GitLab 官方 triage-ops 的最佳实践（`automation:bot-authored` 体系）
——**用标签标记 provenance**，在页面标签栏 / 看板 / 筛选器上肉眼可辨。

| 标签 | 颜色 | 含义 | 何时打 |
|---|---|---|---|
| `wb::managed` | 蓝 `#428BCA` | 项目级：本项目已被 WorkBuddy 桥接接管 | `onboard` 建脚手架时 |
| `wb::auto` | 蓝 `#1F75CB` | **WorkBuddy 对话自动整理创建/回写**（Flow A） | `wb_issue_create` / `respond(provenance=auto)` |
| `wb::intake` | 橙 `#FC6D26` | **页面手动创建，交由 WorkBuddy 处理**（Flow B） | `respond(provenance=intake)` 首次接管时 |

两条来源链路（最终都由 WB 处理并写回，但页面按标签区分）：
- **Flow A / `wb::auto`**：WB 对话里整理结论 → `wb_issue_create`（可带 `issue_type`）→ 蓝标签 +
  描述脚注 `🔵 provenance: auto`。sync 因目标已带 `wb::auto` 自动跳过，不重复处理自己建的项。
- **Flow B / `wb::intake`**：人在页面手动建/改 → sync 检测到**无 wb 标签** → 判定 `provenance=intake`
  → WB 分析后 `respond(provenance=intake)` 写回 → 打橙标签 + 脚注 `🟠 provenance: intake`。

**评论（note）不按标签跳过**（否则人类在已接管项上的追问会被吞），只按审计脚注跳过 WB 自己写的；
Issue/MR 的创建/更新事件才按标签跳过。

## 防回环要点（本环境特有）
GitLab 本环境**只有一个 root 用户，PAT 即 root** → 所有事件 `author_id` 都 == bot，**不能按
作者跳过**（否则误杀全部人类操作）。防回环靠三层：`bridge_cli` 的 `sync` 已过滤掉「WB 自己带
审计脚注的 note」与「WB 自己的任务卡 Issue」；**provenance 标签判据**（`wb::auto` / `wb::intake` 的
对象跳过其创建/更新事件）；`respond` 写回时自动附加审计脚注 + 打来源标签。闭环不会死循环。

## 本目录文件
| 文件 | 作用 |
|---|---|
| `gitlab_mcp_server.py` | 纯标准库 GitLab REST 实现（被 bridge_cli 复用的单一事实源：gl_api + t_* 函数） |
| `bridge_cli.py` | **唯一驱动核心**：`python bridge_cli.py --json-file <op.json>`（Bash 调用）。高层 op：`sync` / `onboard` / `respond` / `selfcheck`；低层 op 透传 REST。自动化全部 GitLab 读写走它 |
| `registry.json` | 项目↔任务 映射 + `last_event_id` 事件游标（运行时由 CLI 写入） |
| `PROJECT.md.template` | 每项目对接卡模板 |
| `~/.workbuddy/skills/gitlab-project-agent/SKILL.md` | 处理规范（本技能） |

> 历史遗留的 `n8n-wf1*.json` / `n8n-wf2*.json` / `activation-receipt.json` 已废弃，可忽略或删除。

## 凭据速查（本地基础设施）
| 系统 | 访问地址 | 登录账号 | 密码 |
|---|---|---|---|
| GitLab（root） | `http://gitlab.local` | `2552639936@qq.com`（root） | `DevOps@2026` |
| n8n VM（SSH） | `vagrant@192.168.56.11` / `127.0.0.1 -p 2222` | `vagrant` | `vagrant` |
| GitLab VM（SSH） | `root@192.168.56.10` / `127.0.0.1 -p 1922` | `root` | 见 `gitlab_access` 私钥 |

> 本表不含任何 PAT/token；GitLab PAT 已写入 `devops-infra/.secrets/gitlab_pat.txt`（不入 git），CLI 自动读取。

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
| **动作执行（Action Execution）** | ✅ 已实测 + 自动化已启用 | 对 `intake` 来源且含「提交/push/部署/构建/test/发布」等动作词的 issue，自动化**真正执行** git 提交/推送（逐远端：gitlab.local → gitcode/atomgit → github 不可达自动挂账），再回写结果。安全约束：禁 force push / reset / 删分支 / 改保护分支；模糊或破坏性动作只回写询问不执行。实证：AstrologAsStar #4「提交一次代码到仓库中」→ 对话中按 `provenance=intake` 执行三端推送并打 `wb::intake` 回写 |
| WorkBuddy 自动化 | ✅ **ACTIVE（每小时轻轮询）** | id `703a894d-4b0b-44b8-9235-77517fd98e5c`。薄驱动：调 `sync` → 按 `context.provenance` 处理（**含页面手动维护项**）；**动作类 issue 走「动作执行」分支真正执行 git**，分析类只回写 → `respond`/`wiki_upsert`。**无新项目且无新事件时只输出一行即结束**，不建 Issue、不写 Wiki、不发空回复；游标由 `sync` 自动推进 |
| **n8n / Agent Mail / webhook** | 🗑 已废弃 | 轮询已覆盖全部操作，邮件中继与 webhook 不再需要 |

## 「新任务」在哪里 / 如何对话 / 双向互通如何发生
- 新项目被接管后，在 GitLab 出现两张可见物：**任务卡 Issue**（标题 `🤖 WorkBuddy 任务：<key>`）+ **Wiki 设计页**。这就是自动化的「新任务」载体。
- **双向互通（核心）**：你在 GitLab 上做任何页面操作（提 Issue、评论、开 MR、改 Wiki、建里程碑、push）→ 下一轮自动化（每小时）轮询 Events API 检测到新事件 → WorkBuddy 读对象内容并 AI 分析 → 把中文结果**自动写回**对应 Issue/MR/任务卡（带审计脚注）。你在 GitLab 直接看到 WB 的自动回应，形成闭环。
- **动作类 issue 真正执行**：若手动 issue 是「提交/推送/部署/构建/测试」等**动作请求**（非纯讨论），自动化会判定为动作类 → 在本地仓库**真实执行** git 提交/推送（按远端顺序，github 不可达自动挂账）→ 回写执行结果。分析类（提问/讨论/bug）则只回写分析。这样你人不在对话时，这类手动需求也能无人值守闭环。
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
