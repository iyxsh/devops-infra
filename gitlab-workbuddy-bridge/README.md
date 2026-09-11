# GitLab × WorkBuddy 全流程自动化桥接

把「本地 GitLab 新建/操作项目」自动接管，并让计划的设计/方案/结果双向同步进
GitLab 的 Issue / Wiki / Milestone / Label / MR；事件再经 Agent Mail 回流写回。

## 关于「新任务」的平台现实（重要）
WorkBuddy 本环境**不会把收到的 Agent Mail 自动实例化成独立任务**，也没有供 agent
程序化「新建任务」的 API。因此「新建项目 → 新任务」落地为 **GitLab 侧每项目的专属
任务面**：
- **任务卡 Issue**：标题 `🤖 WorkBuddy 任务：<key>`，带 `wb::managed`，正文含接管清单 + 反向定位；
- **Wiki 设计页**：标题 `GitLab × WorkBuddy 桥接设计`，承载设计/计划/结果（中文）。
用户在 WorkBuddy 想与某项目「对话」时，打开任意任务说 **「继续 <key> 的处理」** 即可聚焦。

## 架构（2026-09-11 实落地版）
```
【新项目】GitLab 新建项目
   │  WorkBuddy 自动化每小时轮询 gl_project_list（系统钩子被 admin 模式限制不可用，轮询功能等价）
   ▼
dispatcher 自动接管：标签/里程碑/Wiki(中文)/任务卡 Issue/webhook
   + 读 README 与文件结构 → 写《项目接管与执行计划》(中文) 到 Issue+Wiki   ← 这就是「新任务」
   │
【事件】GitLab issue/note/MR/wiki/push
   │  HTTP POST → n8n WF2 (diH6HPkeZxv0XU1X, 已激活) → 发 Agent Mail (iyxsh00@agent.qq.com)
   ▼
WorkBuddy 自动化读 [WB-EVENT] 邮件 → gitlab MCP (gl_*) 写回 Issue/MR/Wiki/Note（双向反馈）
```
GitLab 是系统记录（system of record），WorkBuddy 是执行引擎。

## 本目录文件
| 文件 | 作用 |
|---|---|
| `gitlab_mcp_server.py` | 纯标准库实现的 GitLab MCP stdio server（16 个 gl_* 工具，含 `gl_project_list`/`gl_repo_tree`/`gl_file_get`） |
| `n8n-wf1-new-project.json` | n8n：接收 project_create → 发 Agent Mail（**当前无触发器，新项目改由轮询**） |
| `n8n-wf2-event-relay.json` | n8n：接收项目 webhook 事件 → 发 Agent Mail（**已激活，live**） |
| `registry.json` | 项目↔任务 映射（运行时由技能/自动化写入） |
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

## 当前落地状态（2026-09-11 升级版）
| 组件 | 状态 | 说明 |
|---|---|---|
| gitlab MCP（16 工具） | ✅ 已启用且实证 | 在 14 工具基础上新增 `gl_repo_tree` / `gl_file_get`（读仓库内容）；对 devops-infra(11)、AstrologAsStar(9) 实测写回全 201 |
| **中文写回** | ✅ 已实测正常 | 经 stdio 传中文 UTF-8 无丢失（Wiki/Issue 标题与正文中文均 201）；旧「中文无法传输」记录为误判已纠正 |
| **出站写回（新项目接管）** | ✅ 已端到端实证 | 新建 `root/wb-loop-test`(15) 被自动接管：标签/里程碑/Wiki(中文)/任务卡 Issue/webhook 全 201，并读 README 写《接管计划》 |
| n8n WF2（事件中继） | ✅ 已导入并激活 | id `diH6HPkeZxv0XU1X`；项目 webhook → 发 Agent Mail；SMTP 已生效（用户已收到事件邮件） |
| n8n WF1（新项目） | ⚠️ 已导入 / 无触发器 | id `5JmXKYs0YlY1CuUM`；系统钩子被堵，**新项目改由自动化轮询**（WF1 仅作备用，不依赖也可） |
| GitLab 项目 webhook | ✅ 已注册且 live | AstrologAsStar(9)/devops-infra(11)/wb-loop-test(15) 均指向 WF2 `http://192.168.77.11:5678/webhook/gitlab-event-relay` |
| GitLab 设置 | ✅ 已开私网 webhook | `allow_local_requests_from_web_hooks_and_services=True`（SSRF 放行内网 IP） |
| GitLab 系统钩子 | ❌ 本环境不可用 | root PAT `admin_mode=False` 无法管理 `/system_hooks`（404）→ 已被轮询方案替代 |
| n8n SMTP 凭据 | ✅ 已填且生效 | 事件邮件已能发到 `iyxsh00@agent.qq.com`（用户已确认收到） |
| WorkBuddy 自动化 | ✅ ACTIVE（每小时） | id `703a894d-4b0b-44b8-9235-77517fd98e5c`，已升级为「接管 dispatcher」：轮询新项目→读内容→写中文计划→建任务面；事件邮件尽力写回 |

## 「新任务」在哪里 / 如何对话
- 新项目被接管后，在 GitLab 出现两张可见物：**任务卡 Issue**（标题 `🤖 WorkBuddy 任务：<key>`）+ **Wiki 设计页**。这就是自动化的「新任务」载体，且天然双向反馈。
- 想和某项目对话：在 WorkBuddy 任意任务输入 **「继续 <key> 的处理」**（如 `继续 wb-loop-test 的处理`），本 Skill 读注册表定位、拉 GitLab 状态后接着干。
- 若你坚持要「一个项目 = 一个独立 WorkBuddy 任务」的视觉形态：当前平台不支持邮件自动建任务；可行替代是手动开新任务说「继续 <key>」，或在 WorkBuddy 设置里探查「Agent Mail → 自动生成任务」开关（如存在可开启，届时每封 `[WB-]` 邮件会实例化为任务）。

## 激活步骤（已执行 / 待用户，对照上表）
- [x] **GitLab 机器人 PAT**：用 `devops-infra/.secrets/gitlab_pat.txt`（名 `workbuddy-push`，scope=`api`，root，2027-09-01 到期）。
- [x] **接 gitlab MCP**：已合并进 `~/.workbuddy/mcp.json`（用户级），WorkBuddy 侧信任启用即绿。
- [x] **Agent Mail**：地址 `iyxsh00@agent.qq.com`（已连接）。
- [x] **n8n 导入 + 激活**：WF1/WF2 已程序化导入并激活（见上表 ID）；fromEmail/toEmail 已硬编码。
- [x] **GitLab 私网 webhook 放行** + **项目 webhook 注册**（9/11 → WF2）。
- [ ] **n8n SMTP 凭据**（在 Send Email 节点内填 host/user/pass）—— 用户填。
- [ ] **启用 WorkBuddy 自动化** —— 用户启用（推荐连接器触发）。

## 重要：GitLab CE 现实
本地是 **GitLab CE（free）**，没有 Epic / Roadmap（Premium 才开放）。规划面用
**Issue 层级（主计划 Issue + 子 Issue `Part of #iid`）+ Milestone + Label + Wiki + Issue Board**
替代，功能等价。MCP server 已不依赖 Epic。

## 验证清单
- [x] `gitlab_mcp_server.py` 启动后 `tools/list` 返回 14 个 gl_* 工具
- [x] WorkBuddy 侧 `gitlab` MCP 绿，能 `gl_user_me` 看到 bot 身份
- [x] 对 devops-infra(11) / AstrologAsStar(9) 实测写回 Label/Milestone/Wiki/Issue 全 201
- [x] n8n WF1/WF2 已激活；项目 webhook(9/11) 已注册并指向 WF2
- [ ] 用户填 SMTP 后，在某项目提 Issue → 收到 [WB-EVENT] 邮件 → 任务回写注释并打 `wb::managed`
- [ ] 新建一个项目 → 下一轮自动化轮询检测到 → 自动建脚手架 + 注册（无需系统钩子）

## 安全
- `GITLAB_TOKEN` 只放本地 env / MCP 配置，绝不进 git。
- 写回带审计注脚；删/强推/改保护分支/关仓库等危险动作不自动执行，需人工确认。
- n8n webhook 已带 Secret Token（`wb-bridge-2026`）校验（X-Gitlab-Token）。
