# GitLab × WorkBuddy 全流程自动化桥接

把「本地 GitLab 新建/操作项目」自动接管，并让 **GitLab 上的一切页面操作（建/关 Issue、
评论、MR、改 Wiki、里程碑、push 等）都触发 WorkBuddy 自动分析并写回结果**，实现真正的
双向互通。计划的设计/方案/结果同步进 GitLab 的 Issue / Wiki / Milestone / Label / MR。

## 关于「新任务」的平台现实（重要）
WorkBuddy 本环境**不会把收到的 Agent Mail 自动实例化成独立任务**，也没有供 agent
程序化「新建任务」的 API。因此「新建项目 → 新任务」落地为 **GitLab 侧每项目的专属
任务面**：
- **任务卡 Issue**：标题 `🤖 WorkBuddy 任务：<key>`，带 `wb::managed`，正文含接管清单 + 反向定位；
- **Wiki 设计页**：标题 `GitLab × WorkBuddy 桥接设计`，承载设计/计划/结果（中文）。
用户在 WorkBuddy 想与某项目「对话」时，打开任意任务说 **「继续 <key> 的处理」** 即可聚焦。

## 架构（2026-09-11 事件驱动版）
```
【新项目】GitLab 新建项目
   │  WorkBuddy 自动化每小时轮询 project_list（系统钩子被 admin 模式限制不可用，轮询功能等价）
   ▼
dispatcher 自动接管：标签/里程碑/Wiki(中文)/任务卡 Issue/webhook
   + 读 README 与文件结构 → 写《项目接管与执行计划》(中文) 到 Issue+Wiki   ← 这就是「新任务」

【事件·双向互通核心】GitLab 任意页面操作（issue/note/MR/wiki/milestone/push）
   │  GitLab Events API 产生活动事件（id 单调递增）
   ▼
WorkBuddy 自动化每小时轮询 Events API → 检测 id > last_event_id 的新事件
   │  WorkBuddy 读对象内容 + AI 分析 → 中文写回（issue_note / mr_note / wiki 摘要）
   ▼
结果回到 GitLab（带审计脚注「由 WorkBuddy 自动处理」）→ 用户在 GitLab 看到 WB 的自动回应

所有 GitLab I/O 走 bridge_cli.py（Bash 调用，不依赖 gitlab MCP 是否在自动化上下文加载）。
n8n WF2 → Agent Mail 为次要入站通道（可选）。
```
GitLab 是系统记录（system of record），WorkBuddy 是执行引擎。

## 防回环要点（本环境特有）
GitLab 本环境**只有一个 root 用户，PAT 即 root** → 所有事件 `author_id` 都 == bot，**不能按
作者跳过**（否则误杀全部人类操作）。防回环靠：WB 自己写的 note 带审计脚注，遇到 `Note` 事件且
body 含脚注 → 跳过；`Issue` 事件标题以「🤖 WorkBuddy 任务」开头 → 跳过。

## 本目录文件
| 文件 | 作用 |
|---|---|
| `gitlab_mcp_server.py` | 纯标准库实现的 GitLab MCP stdio server（19 个 gl_* 工具，含 events/issue_get/mr_get/repo_tree/file_get 等） |
| `bridge_cli.py` | **自动化主用**：把 GitLab I/O 封装为 `python bridge_cli.py --json-file <op.json>`（Bash 调用，读 .secrets PAT，UTF-8 安全）。自动化全部 GitLab 读写走它，避免依赖 gitlab MCP 是否在自动化上下文加载 |
| `n8n-wf1-new-project.json` | n8n：接收 project_create → 发 Agent Mail（**当前无触发器，新项目改由轮询**） |
| `n8n-wf2-event-relay.json` | n8n：接收项目 webhook 事件 → 发 Agent Mail（**已激活，live**；事件驱动主通道不依赖它） |
| `registry.json` | 项目↔任务 映射 + `last_event_id` 事件游标（运行时由技能/自动化写入） |
| `PROJECT.md.template` | 每项目对接卡模板 |
| `activation-receipt.json` | 本环境实际落地回执（工作流 ID / webhook / 凭据占位 ID） |
| `../.skills` 之外：`~/.workbuddy/skills/gitlab-project-agent/SKILL.md` | 处理规范 |

## 凭据速查（本地基础设施）
| 系统 | 访问地址 | 登录账号 | 密码 |
|---|---|---|---|
| **n8n**（admin/owner） | `http://n8n.local:5678`（或 `192.168.56.11:5678` / `127.0.0.1:5678`） | `2552639936@qq.com` | `DevOps@2026`（已实登录确认，2026-09-11） |
| GitLab（root） | `http://gitlab.local` | `2552639936@qq.com`（root） | `DevOps@2026` |
| **Agent Mail** | `iyxsh00@agent.qq.com`（已连接，桥接收件箱） | — | — |
| n8n VM（SSH） | `vagrant@192.168.56.11` / `127.0.0.1 -p 2222` | `vagrant` | `vagrant` |
| GitLab VM（SSH） | `root@192.168.56.10` / `127.0.0.1 -p 1922` | `root` | 见 `gitlab_access` 私钥 |

> n8n 登录字段用 `emailOrLdapLoginId`（填邮箱）。`DevOps@2026` 为弱口令，仅限本地自用。
> 本表不含任何 PAT/token；GitLab PAT 已写入 `~/.workbuddy/mcp.json`（用户级，不进 git）。

## 当前落地状态（2026-09-11 事件驱动版）
| 组件 | 状态 | 说明 |
|---|---|---|
| **事件驱动双向同步（PRIMARY）** | ✅ 已端到端实证 | GitLab Events API 轮询 + bridge_cli.py：新建 Issue→WB 自动读内容→写回中文分析（wb-loop-test#2/#3 实测 note id=5/6；AstrologAsStar#2 实测 note id=4） |
| **中文写回** | ✅ 已实测正常 | 经 stdio / REST 传中文 UTF-8 无丢失；旧「中文无法传输」记录为误判已纠正 |
| gitlab MCP server | ✅ 已实现（19 工具） | 交互式对话可用；**但自动化上下文可能不加载** → 自动化改走 bridge_cli.py 兜底 |
| **bridge_cli.py（自动化主用）** | ✅ 已实测 | `python bridge_cli.py --json-file` 封装全部 GitLab I/O；读 `.secrets/gitlab_pat.txt`，UTF-8 安全；不依赖 MCP 加载状态 |
| **出站写回（新项目接管）** | ✅ 已端到端实证 | 新建 `root/wb-loop-test`(15) 被自动接管：标签/里程碑/Wiki(中文)/任务卡 Issue/webhook 全 201，并读 README 写《接管计划》 |
| n8n WF2（事件中继） | ✅ 已导入并激活（次要通道） | id `diH6HPkeZxv0XU1X`；项目 webhook → 发 Agent Mail；事件驱动主通道不依赖它 |
| n8n WF1（新项目） | ⚠️ 已导入 / 无触发器 | id `5JmXKYs0YlY1CuUM`；系统钩子被堵，**新项目改由自动化轮询**（WF1 仅作备用） |
| GitLab 项目 webhook | ✅ 已注册且 live | AstrologAsStar(9)/devops-infra(11)/wb-loop-test(15) 均指向 WF2 `http://192.168.77.11:5678/webhook/gitlab-event-relay` |
| GitLab 设置 | ✅ 已开私网 webhook | `allow_local_requests_from_web_hooks_and_services=True`（SSRF 放行内网 IP） |
| GitLab 系统钩子 | ❌ 本环境不可用 | root PAT `admin_mode=False` 无法管理 `/system_hooks`（404）→ 已被轮询方案替代 |
| WorkBuddy 自动化 | ✅ ACTIVE（每小时） | id `703a894d-4b0b-44b8-9235-77517fd98e5c`，已升级为「事件驱动双向同步中继（Bash+CLI）」：轮询新项目接管 + 轮询 Events API 写回 + 防回环 + 限流 |

## 「新任务」在哪里 / 如何对话 / 双向互通如何发生
- 新项目被接管后，在 GitLab 出现两张可见物：**任务卡 Issue**（标题 `🤖 WorkBuddy 任务：<key>`）+ **Wiki 设计页**。这就是自动化的「新任务」载体。
- **双向互通（核心）**：你在 GitLab 上做任何页面操作（提 Issue、评论、开 MR、改 Wiki、建里程碑、push）→ 下一轮自动化（每小时）轮询 Events API 检测到新事件 → WorkBuddy 读对象内容并 AI 分析 → 把中文结果**自动写回**对应 Issue/MR/任务卡（带审计脚注）。你在 GitLab 直接看到 WB 的自动回应，形成闭环。
- 想和某项目**主动**对话：在 WorkBuddy 任意任务输入 **「继续 <key> 的处理」**（如 `继续 wb-loop-test 的处理`），本 Skill 读注册表定位、拉 GitLab 状态后接着干。

## 激活步骤（已执行 / 待用户，对照上表）
- [x] **GitLab 机器人 PAT**：用 `devops-infra/.secrets/gitlab_pat.txt`（名 `workbuddy-push`，scope=`api`，root，2027-09-01 到期）。
- [x] **接 gitlab MCP**：已合并进 `~/.workbuddy/mcp.json`（用户级），WorkBuddy 侧信任启用即绿。
- [x] **Agent Mail**：地址 `iyxsh00@agent.qq.com`（已连接）。
- [x] **n8n 导入 + 激活**：WF1/WF2 已程序化导入并激活（见上表 ID）；fromEmail/toEmail 已硬编码。
- [x] **GitLab 私网 webhook 放行** + **项目 webhook 注册**（9/11 → WF2）。
- [x] **n8n SMTP 凭据**（在 Send Email 节点内填 host/user/pass）—— 已填且生效（用户已收到事件邮件）。
- [x] **启用 WorkBuddy 自动化** —— 已 ACTIVE（每小时轮询；事件驱动走 Bash+CLI，不依赖 MCP 加载）。
- [ ] **（可选）信任 gitlab MCP server**：在 WorkBuddy 连接器管理 → 自定义连接器 → `gitlab` → 点「信任」，使交互式对话也能用 gl_* 工具（自动化已用 bridge_cli.py 兜底，不强制）。

## 重要：GitLab CE 现实
本地是 **GitLab CE（free）**，没有 Epic / Roadmap（Premium 才开放）。规划面用
**Issue 层级（主计划 Issue + 子 Issue `Part of #iid`）+ Milestone + Label + Wiki + Issue Board**
替代，功能等价。MCP server 已不依赖 Epic。

## 验证清单
- [x] `gitlab_mcp_server.py` `tools/list` 返回 19 个 gl_* 工具（含 events/issue_get/mr_get）
- [x] `bridge_cli.py` 经 Bash 调通：events / issue_get / issue_note / wiki_upsert / registry_patch 全实测
- [x] 中文写回经 stdio/REST UTF-8 正常（Wiki/Issue 标题与正文中文均 201）
- [x] **事件驱动双向同步实证**：在 GitLab 新建 Issue → 自动化逻辑检测到 → 写回中文分析 note（wb-loop-test #2/#3、AstrologAsStar #2 均成功）
- [x] n8n WF1/WF2 已激活；项目 webhook(9/11/15) 已注册并指向 WF2
- [x] 自动化已升级为「Bash+CLI 事件驱动」，不依赖 gitlab MCP 是否在上下文加载
- [x] 防回环已验证：WB 自身 note 带脚注，下次轮询跳过，无死循环
- [ ] 待用户观察：新建一个项目 → 下一轮自动化轮询检测到 → 自动建脚手架+注册（无需系统钩子）
- [ ] 待用户观察：在任一已接入项目提 Issue/评论/改 Wiki → 下一小时内自动出现 WB 中文回写

## 安全
- `GITLAB_TOKEN` 只放本地 env / MCP 配置，绝不进 git。
- 写回带审计注脚；删/强推/改保护分支/关仓库等危险动作不自动执行，需人工确认。
- n8n webhook 已带 Secret Token（`wb-bridge-2026`）校验（X-Gitlab-Token）。
