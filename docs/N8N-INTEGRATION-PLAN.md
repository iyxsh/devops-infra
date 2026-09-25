# n8n 深度接入方案 —— DevOps 平台 × WorkBuddy 三层重构

> 状态：**已实施（P0/P1/P2 全部落地并实测通过）** ｜ 初稿日期：2026-09-12 ｜ 最后更新：2026-09-25 ｜ 作者：WorkBuddy
> 定位：本文是 n8n 接入的 **owner 文档**。实施细节落到 `n8n-workflows/`、`bridge_cli.py`、`OPS-GUIDE.md`，本文只承载「为什么这么改 + 改成分层长什么样 + 分期怎么落」。
> 关联：`gitlab-workbuddy-bridge/README.md`（桥接现状）、`docs/OPS-GUIDE.md` §4.30（n8n 运营）、`docs/EXPERIENCE-LOG.md`（过程档案）。
>
> ⚠️ **两处必须留意的时效性（2026-09-25 标注）**
> 1. **本文初稿的表头曾长期写「方案（待批准，尚未实施）」，与文末「落地状态：P0/P1/P2 全部落地」自相矛盾**
>    —— 以**文末的落地状态**为准（实盘 `GET /api/v1/workflows` 实测 **8/8 active**）。
> 2. **本文写于 2026-09-12，早于平台换代（2026-09-18 PVE → WSL2）**。文中一切「VM / guest 静态 IP /
>    `provisioning/n8n.sh` / `guest-exec.ps1` / `vm-power.ps1`」的表述都属于**旧形态**：
>    加固项已迁入 `wsl2/docker-compose.yml` 的 env，端点占位符已改为
>    `gitlab.local:8080` / `n8n.local:5678`（见 `n8n-workflows/README.md` §3.1）。
>    **设计思想（三层分工、`wb::n8n` 标签、HITL 闸门）跨世代有效，命令与路径不可照抄。**

---

## 0. 一句话结论

**用户的观察属实：n8n 软件确实完全闲置**——它所在的 VM 只被当成"跑 Docker 的机器"（CI runner + Container Registry 宿主），而 n8n 本体只有一个从未启用的坏骨架。

**但正确的解法不是"把桥接改回 webhook/n8n"**（历史已否决，见 §1.3），而是**三层分工**：让 n8n 接管它真正唯一擅长的 Those 一类工作——**确定性编排 + 实时通知 + 人工审批闸门**；WorkBuddy 继续做**语义决策与代码执行**；GitLab 继续当 **system of record + 双向消息总线**。三层通过 GitLab 解耦互通，不引入新服务器、不新增常驻宿主进程、不触碰 2GB 内存墙。

---

## 1. 背景核对：n8n 到底闲置到了什么程度

### 1.1 证据链

| # | 证据 | 位置 | 结论 |
|---|---|---|---|
| 1 | `n8n-workflows/` 目录**只有一个** `health-monitor.json` | `n8n-workflows/` | 全平台 n8n 工作流资产 = 1 个 |
| 2 | 该文件清单表自述状态为「**骨架**（P2 导入后替换告警节点）」 | `n8n-workflows/README.md` L9 | **从未导入 n8n**，P2 从未执行 |
| 3 | 骨架里两个"告警节点"类型是 `n8n-nodes-base.webhook` | `health-monitor.json` L132/L149 | **类型错误**：webhook 是**触发器**不是动作节点 → 即便导入也跑不通 |
| 4 | 桥接 README 明文：「**n8n / Agent Mail / webhook 链路已彻底废弃**」 | `gitlab-workbuddy-bridge/README.md` L31 | 桥接层已主动移除全部 n8n 依赖 |
| 5 | 桥接 README 注：「历史遗留的 `n8n-wf1*.json` / `n8n-wf2*.json` … 已废弃移除」 | 同文件 L134 | 曾经的 n8n 尝试已被清理 |
| 6 | `n8n-workflows/README.md` 列的 6 个计划工作流（镜像健康/建仓钩子/CI 部署/环境机/备份）全部是"待创建/不再创建" | 同文件 L10–14 | 计划面 6 项，落地 0 项 |
| 7 | n8n VM 的真实用途：`docker-runner-n8n`（CI）+ `gitlab-registry`（registry:2） | `OPS-GUIDE` §4.6 等 | VM 被用，**n8n 软件没被用** |

### 1.2 一句话诊断

> **n8n VM ≠ n8n 在工作。** 这台 2GB 的 Ubuntu 承担了三个角色——GitLab Runner 宿主、Container Registry 宿主、n8n 宿主——其中前两个在满负荷运转，第三个（n8n 本体）是**零负载的占用者**。

### 1.3 为什么历史会走到"废弃 n8n"

`:5678` 是通的、容器是 `unless-stopped` 自启的、E19 还专门实证过自启可靠性——**基础设施从未失败，失败的是"让 n8n 做什么"这个设计问题**。

历史路线是「**GitLab webhook → n8n → WorkBuddy**」，它有一个**结构性断点**：

- WorkBuddy 是本机桌面应用，**没有供外部程序调用的 HTTP API**，其自动化是**调度驱动**（每小时轮询），**不可被外部事件唤醒**。
- 因此 webhook 链路最多只能做到「n8n 实时收到事件 → 然后……没有然后」，**无法把事件变成 WorkBuddy 的工作**。

当年"废弃 n8n"其实是在**绕开这个断点**——改用 WorkBuddy 自己轮询 Events API。这个决策在当时是正确的（简单、可靠、无额外组件）。**但它顺手把 n8n 的另外三块价值也一起丢掉了**：

| 被一起丢掉的价值 | 说明 |
|---|---|
| 实时性（秒级通知） | 现在任何告警最多延迟 1 小时 |
| 确定性编排（不依赖 AI） | 备份/同步/启停/清理现在全靠人工或散落的脚本 |
| HITL 审批闸门 | 高风险动作没有"暂停等确认"的标准机制 |

**本方案的目标：把这三块拿回来，同时不重蹈 webhook 链路的覆辙。**

---

## 2. 平台功能面盘点：哪些工作该由 n8n 接管

把平台现有能力按「事件源 / 任务」摊开，逐项判定归属：

| # | 功能域 | 现状实现 | 事件源 | 适合 n8n？ | 理由 |
|---|---|---|---|---|---|
| A | GitLab 页面操作桥接（issue/note/MR/wiki） | bridge_cli 轮询 Events API | 轮询（1h） | **部分** | 语义分诊必须由 WorkBuddy 做；n8n 只做「实时兜底提醒 + 结果落库」 |
| B | **CI/CD 流水线终态** | 人工盯 / 重复"继续" | GitLab pipeline 事件 | **★ 强** | n8n GitLab Trigger 原生支持 pipeline/job 事件，**直接消灭用户的重复盯守** |
| C | **平台健康巡检** | `health-check.ps1`（宿主计划任务） | 定时 | **★ 强** | 骨架已存在（且坏），n8n 可做**独立第二视角**巡检 + 实时告警 |
| D | **VM 电源编排** | `vm-power.ps1`（人工调用） | 手动 | **★ 强** | 幂等 start/stop/status，天然适合定时 + 依赖编排 + 审批闸门 |
| E | **备份** | 人工 `VBoxManage exportvm` | 手动 | **★ 强** | 定时提醒 + 前置检查（VM 须 Off）+ 完成校验，n8n 教科书场景 |
| F | **三端镜像同步校验** | 每 commit 手工 `ls-remote` | 手动 | **★ 强** | 定时/触发式比对 `gitlab.local` / `atomgit` / `CNB（cnb.cool）`（`gitcode` 非真实 remote 已移除；`github` 被墙不可达已由 CNB 取代，不进 n8n） |
| G | Container Registry 维护 | 人工 `docker image prune` | 手动 | **强** | E38 事故根因之一（磁盘涨满 → ext4 ro），定时清理 + 增长率告警 |
| H | 多项目长 CI（Astrolog / ZZM） | runner 执行，人肉监控 | pipeline 事件 | **★ 强** | 同 B |
| I | **每日/每周汇总（晨报）** | 无 | 定时 | **★ 强** | 跨项目 issue + CI + 健康 + 磁盘 → 一条汇总 |
| J | 高风险动作审批 | 无（直接做） | — | **★ 强** | n8n Wait node / send-and-wait 标准 HITL |
| K | 语义分诊 / 归属路由 / 代码执行 | bridge_cli + WorkBuddy | 轮询 | **✗ 不适合** | 需要 LLM 推理 + 仓库上下文，n8n Agent 节点能力与内存都不够 |
| L | 通知渠道（邮件/IM） | 无（占位） | — | **★ 强** | n8n 聚合告警并分发 |

**划线**：n8n 拿 B/C/D/E/F/G/H/I/J/L；WorkBuddy 保留 A/K。两者通过 GitLab 交接。

---

## 3. 联网研究：n8n 最佳实践要点（含来源）

| # | 结论 | 对本方案的约束 | 来源 |
|---|---|---|---|
| R1 | **定位分工**：n8n = 确定性编排 + 事件接入 + 生产可靠性；MCP/Agent = 推理决策。二者**是不同层，不是替代关系** | 不要用 n8n 的 AI Agent 节点替代 WorkBuddy；不要用 WorkBuddy 替代 n8n 的调度 | Neural Digest《MCP vs Zapier/Make/n8n》 |
| R2 | **工作流形态三分**：linear（易维护）/ tool-agent / MCP-agent。**"稳定生产用 linear，维护成本最低"** | 本平台一律 **linear 工作流**，明确禁用 agent 形态 | AI Rockstars《n8n Workflow Patterns》 |
| R3 | GitLab Trigger 目前支持 **12 种事件**，且**独有 Pipeline / Job 两类 CI/CD 事件**（GitHub Trigger 没有） | CI 终态监控是本平台**最契合 n8n 的杀手场景** | Moksa《n8n GitLab Trigger》 |
| R4 | GitLab Trigger 无法在节点层过滤分支/MR 状态，**必须在 trigger 后接 IF/Switch 节点过滤** | 每个 webhook 工作流**第一跳就是 IF 去噪**，否则事件洪水打爆 2GB VM | 同上 |
| R5 | **HITL 三种模式**：approve-before-act / act-with-window / approve-by-exception；n8n 内置 `send and wait for response`（10 种通道）+ Wait node 自定义 webhook | 高风险动作（VM 关机、删备份、force push）走 **approve-before-act** | n8n Blog《AI Agent Architecture Patterns》/《15 best practices》 |
| R6 | **生产护栏**：幂等键、重试矩阵（429/503→退避重试；超时未知提交→先查状态再重放）、审批令牌 ≥256bit 随机 + 只存哈希 + 单次消费 + 绝对过期 | webhook 入口必须带 secret 校验；重试策略写死在工作流而非靠记忆 | AI Expert《Idempotency, retries, and human gates》 |
| R7 | **AI Agent 工作流内存消耗是普通工作流的 3–5×，建议 8GB 起步** | 本平台 n8n VM **仅 2GB** → **硬性禁用 Agent 节点**，纯 linear | 中文 n8n 实战指南 |
| R8 | **加密密钥陷阱**：`N8N_ENCRYPTION_KEY` 首次自动生成，**重建容器即丢失 → 所有凭据全部不可用**；生产必须手动设置并持久化 | 现 compose 里是硬编码字符串 → **必须改成强随机 + 持久化**（见 §7） | 同上 |
| R9 | **Queue Mode 需 Redis + PostgreSQL**（防 Agent 执行超时 + Worker 水平扩展） | 本平台内存不允许 → **单实例无队列**，用**去噪 + 限流**代替横向扩展 | 同上 / n8n Docs |
| R10 | 自托管 n8n 连自托管 GitLab：凭证填 **custom base URL**；PAT 需 `api` scope | 复用已有 `workbuddy-push` PAT 或新建专属 PAT | Osher《GitLab API integration》 |

---

## 4. 架构决策：三层分工 + GitLab 总线

### 4.1 核心设计原则

> **n8n 不"触发 WorkBuddy"，n8n "替 WorkBuddy 做完那些不需要智能的事，并把需要智能的事写进 GitLab 等 WorkBuddy 来取"。**

这条原则直接绕开了 §1.3 的结构性断点。

### 4.2 分工图（文字版）

```
┌─────────────────────────── 宿主 Windows 11 ───────────────────────────┐
│                                                                        │
│   WorkBuddy（智能层 · 不可被外部唤醒，调度驱动）                          │
│     ├─ 语义分诊 / 归属路由 / 根因分析 / 写代码                            │
│     ├─ bridge_cli.py（确定性适配器：GitLab 读写 + 分诊执行）              │
│     │    └─ 新增 op：n8n_trigger → 调用 n8n webhook/REST API             │
│     └─ 自动化 703a894d（每小时轮询 · 兜底）                               │
│                                                                        │
└───────────────┬───────────────────────────────────▲───────────────────┘
                │ (1) 轮询消费                        │ (4) bridge_cli 下令
                │                                    │     触发 n8n 工作流
                ▼                                    │
┌──────────────────────── GitLab CE 192.168.77.10 ──┴──────────────────┐
│  System of Record  +  双向消息总线                                     │
│    · Issue / Comment / Label / Milestone / Wiki / MR / Pipeline       │
│    · wb 标签族 = provenance 与状态的唯一事实源                          │
│    · 出站 Webhook ──────────────────────┐                             │
└───────────────▲─────────────────────────┼─────────────────────────────┘
                │ (3) n8n 把结果/待办写回  │ (2) GitLab 事件实时推送
                │    GitLab（带 wb::n8n）  ▼
┌────────────────────── n8n VM 192.168.77.11 ──────────────────────────┐
│  n8n（确定性编排层 · 常驻 · 实时）                                     │
│    ├─ 接收 GitLab webhook（secret 校验）→ IF 去噪                      │
│    ├─ 定时工作流：健康巡检 / 镜像校验 / 清理 / 晨报                     │
│    ├─ CI 终态监控：pipeline 事件 → 终态落库 + 告警                     │
│    ├─ HITL 闸门：Wait node 等人工在 GitLab 确认后再执行高风险动作        │
│    └─ 通知分发：邮件 / IM / 写 GitLab                                  │
│  同 VM 邻居：gitlab-runner（CI 执行）· gitlab-registry（镜像仓库）      │
└──────────────────────────────────────────────────────────────────────┘
```

### 4.3 为什么这样是"深度使用"而不是"又加一层"

| 维度 | 纯轮询（现状） | 本方案（三层） |
|---|---|---|
| 发现延迟 | 最长 1 小时 | 告警/CI 终态 **秒级**；智能处理仍 1h（可接受） |
| 确定性任务 | 人工 / 散落脚本 | n8n 统一编排、可重试、可视化审计 |
| 高风险动作 | 无闸门 | HITL 审批 + 超时升级 |
| 通知 | 无 | 聚合分发 |
| 审计 | registry.state.json 单行游标 | n8n Executions 全量可视化 + 可重放 |
| 新组件 | — | **0 个新 VM / 0 个新常驻宿主进程**（n8n 已在跑） |
| 内存 | — | 不增（linear 工作流；禁用 Agent/Queue） |

---

## 5. 双向连接设计（关键）

### 5.1 方向一：n8n → WorkBuddy（异步投递，经 GitLab）

**不能直连**（WorkBuddy 无入站 API）。因此：

```
GitLab 事件 ──webhook──▶ n8n ──IF 去噪──▶ 需要智能处理？
                                            ├─ 否 ─▶ n8n 自行处理完（通知/编排）─▶ 写 GitLab 结果（wb::n8n）
                                            └─ 是 ─▶ 立即写/标记 GitLab 项（带 wb::n8n 待处理态）
                                                      ─▶ WorkBuddy 下轮 sync/sweep 消费
```

要点：
- **GitLab 是唯一交接面**，不引入共享目录、本地端口、邮件中转。
- n8n 投递的项**必须带 `wb::n8n` 标签**（新增 provenance，配色建议紫 `#6E49CB`），否则会被误判为 `intake`。
- n8n **不监听**任何带 wb 标签的对象 → 防回环。

### 5.2 方向二：WorkBuddy → n8n（实时下令）

**可以直连**：n8n 有 REST API + Webhook。`bridge_cli.py` 新增 op：

| op | 作用 | 调用 |
|---|---|---|
| `n8n_trigger` | 触发指定 n8n webhook 工作流（传 JSON 参数） | `POST http://192.168.56.11:5678/webhook/<path>` |
| `n8n_status` | 查最近执行状态（成功/失败/进行中） | `GET .../api/v1/executions?workflowId=` |
| `n8n_list` | 列工作流与激活态 | `GET .../api/v1/workflows` |

典型用法（WorkBuddy 对话里说一句，n8n 干活）：
- 「跑 Astrolog 全量 CI 并盯到终态」→ `n8n_trigger(ci_watch, {project, ref})`
- 「同步三端镜像并校验」→ `n8n_trigger(mirror_sync, {project})`
- 「关掉 gitlab-ce 前先确认没有 running pipeline」→ `n8n_trigger(safe_vm_stop, {vm})`

> 凭据：n8n API Key 存宿主 `.secrets/n8n_api_key.txt`（不入 git）；n8n 侧 GitLab PAT 存 n8n Credential（加密）。
> 注意 host-only 地址：宿主机访问 guest 用 `192.168.56.11:5678`（`192.168.77.11` 是 NAT-only，宿主不可直达）。

---

## 6. 工作流清单（分批 · 按价值/风险排序）

### P0 —— 零 AI、零风险、立即见效

| 文件 | 工作流 | 触发 | 内容 | 价值 |
|---|---|---|---|---|
| `wf-01-health-check.json` | 平台健康巡检 v2 | 每 5 min | 修好现有坏骨架：HTTP 探 GitLab/n8n + 探 registry:5000 + 磁盘；失败 → 写 GitLab issue（项目 `devops-infra`，带 `wb::n8n` + `wb-type::bug`）+ 去重（同问题未关不重复建） | 替代"骨架"，形成**独立第二视角** |
| `wf-02-ci-watch.json` | **CI 流水线终态监控** | GitLab Trigger: pipeline events | IF 去噪（只看本平台项目 + 只看终态 status）→ 成功：写一行到「CI 日志 issue」；失败：建 issue（含 job 名/阶段/日志链接） | **★ 消灭用户"重复继续盯 pipeline"** |
| `wf-03-gitlab-event-relay.json` | GitLab 事件实时落库 | GitLab Trigger: issue/note/MR | IF 去噪（排除 wb 标签对象）→ 归档到 wiki/issue；**需要 WorkBuddy 处理的**打 `wb::n8n` 待处理标记 | 缩短智能处理与人工之间的感知延迟 |

### P1 —— 确定性编排

| 文件 | 工作流 | 触发 | 内容 |
|---|---|---|---|
| `wf-04-mirror-verify.json` | 三端镜像校验 | 每小时 / 手动 | 对每个项目比对 HEAD：GitLab API + Atomgit v5 + CNB `/-/git/branches/:b`（均带凭据）；`gitcode` 非真实 remote 已移除；`github` 被墙不可达已由 CNB 取代，不进 n8n → 不一致建 issue |
| `wf-05-vm-power-guard.json` | VM 电源编排 | 定时 / webhook | 调 `vm-power.ps1` 等价的 guest 侧逻辑前，先检查 pipeline 空闲；**关机走 HITL**（§P2） |
| `wf-06-daily-brief.json` | 每日晨报 | 每日 08:00 | 汇总：各项目 open issue / 昨日 CI 结果 / 健康巡检历史 / 磁盘增长率 → 写一条汇总 issue 或邮件 |
| `wf-07-registry-gc.json` | Registry 磁盘治理 | 每日 | `docker image prune` + n8n VM 根分区使用率与增长率监测（E38 复发预防） |

### P2 —— 治理与审批

| 文件 | 工作流 | 触发 | 内容 |
|---|---|---|---|
| `wf-08-hitl-gate.json` | 高风险动作审批闸门 | webhook（由 bridge_cli 下令） | Wait node 挂起 → 在 GitLab 建审批 issue（Approve/Reject 通过评论触发 resume）→ 超时（如 24h）自动升级或放弃。覆盖：VM 关机、删备份、force push、reset 分支 |
| `wf-09-inbox-consumer.json` | （可选）WorkBuddy 下线缓冲 | 定时 | WorkBuddy 长时间未运行时，n8n 汇总积压并预警 |
| `wf-10-manual-ops.json` | 人工运维面板 | n8n Form 触发 | 用 n8n Form 做"一键运维"（启停 VM / 跑备份 / 触发 CI），把 §2 的 D/E 变成点按钮 |

---

## 7. 安全 / 防回环 / 资源约束（硬约束，不可妥协）

| # | 约束 | 具体措施 |
|---|---|---|
| S1 | **内存墙**（n8n VM 2GB，与 runner/registry 共享） | 全部 linear 工作流；**禁用 AI Agent 节点**；**禁用 Queue Mode**；GitLab Trigger 后第一跳 IF 去噪；关闭诊断上报（`N8N_DIAGNOSTICS_ENABLED=false`） |
| S2 | **加密密钥持久化** | `N8N_ENCRYPTION_KEY` 改为**强随机 32B**，写入 `provisioning/n8n.sh` 引用的受保护文件（或宿主 `.secrets/`），**绝不硬编码、绝不随容器重建丢失** |
| S3 | **执行数据膨胀** | `EXECUTIONS_DATA_PRUNE=true` + `EXECUTIONS_DATA_MAX_AGE=168`（7 天），防止 SQLite 撑爆 2GB VM |
| S4 | **Webhook 安全** | GitLab webhook 配 secret token → n8n 校验 `x-gitlab-token`；不匹配直接 401 丢弃（R6） |
| S5 | **凭据最小权限** | n8n 侧用**独立 GitLab PAT**（只需 `api` + `read_repository`），不复用拥有全权的 `workbuddy-push`；n8n API Key 单独签发 |
| S6 | **防回环（三层）** | ① n8n 创建的对象一律带 `wb::n8n`；② n8n **不监听**任何 wb 标签对象；③ WorkBuddy 对 `wb::n8n` 的对象按其待处理态消费，不做 provenance 二次判定 |
| S7 | **单点与兜底** | n8n 挂了 → webhook 事件丢失。**轮询兜底（`sync`/`sweep`）必须永久保留**，webhook 只做"加速/通知"不做"唯一通道"（双轨制） |
| S8 | **幂等** | 定时工作流的产出（issue/通知）必须可重入：同问题未关闭时不重复建（去重键 = 问题指纹） |
| S9 | **不新增常驻进程** | 宿主侧不新开任何 HTTP 服务；所有宿主逻辑仍走 bridge_cli（按需 Bash 调用） |

---

## 8. 分期路线与验收

| 阶段 | 动作 | 验收标准 |
|---|---|---|
| **P0-a 基础修复** | 改 `provisioning/n8n.sh`：ENCRYPTION_KEY 强随机 + prune + 关闭诊断；重部署 | `docker exec n8n env` 校验；重启后凭据不丢；`:5678` 仍 200 |
| **P0-b 打通双向** | 建 n8n GitLab Credential + API Key；`bridge_cli.py` 加 `n8n_trigger/n8n_status/n8n_list`；新建 `wb::n8n` 标签 | `bridge_cli.py --json-file op.json` 能列出 n8n 工作流并触发一个 hello 工作流 |
| **P0-c 首批工作流** | 部署 wf-01/02/03；GitLab 配好 webhook（secret）+ 跑一次真实 pipeline 验证 | 真实 pipeline 结束 → GitLab 出现正确 issue/记录；health 失败能告警 |
| **P1** | wf-04~07 | 镜像不一致能报；晨报准时到；registry GC 后磁盘下降 |
| **P2** | wf-08~10 | HITL 闸门实测：下令关机 → 挂起 → GitLab 审批 → 执行/超时升级 |

**回归红线**：任一阶段结束后，**现有桥接的 `sync`/`sweep`/`respond` 行为不得变化**（trust-but-verify：重跑 sync 确认事件去重仍正常）。

---

## 9. 风险与挂账清单

| # | 风险 / 待决 | 影响 | 处置建议 |
|---|---|---|---|
| N1 | n8n 版本未锁定（镜像是 `latest`）→ 升级可能破坏工作流结构 | 中 | 上线前**固定到具体 tag**（如 `n8nio/n8n:1.x.y`），升级走显式变更 |
| N2 | GitLab Trigger 需 `WEBHOOK_URL` 正确（否则生成的 webhook 地址不对） | 中 | compose 增 `WEBHOOK_URL=http://192.168.77.11:5678/`（GitLab 从 guest 侧访问用 NAT 地址） |
| N3 | 2GB VM 上 n8n + runner 同时高峰 | 中 | 观察一周内存曲线；必要时把 n8n 动态内存上限从 2G 提到 3G（宿主 16G 可容，需停 gitlab-ce 时更宽松） |
| N4 | 事件洪水（GitLab Trigger 无节点级过滤） | 中 | 每个 webhook 工作流强制第一跳 IF；必要时 GitLab 侧 webhook 只勾选必要事件 |
| N5 | WorkBuddy 不在线时 n8n 投递的 `wb::n8n` 项积压 | 低 | 由 wf-09 汇总预警；WorkBuddy 上线 sweep 捞 |
| N6 | 凭据分散（宿主 `.secrets/` + n8n Credential + GitLab PAT） | 低 | 统一登记到 `OPS-GUIDE` 凭据速查表 + bridge README |
| N7 | 与现有 `health-check.ps1` 功能重叠 | 低 | 定位区分：宿主脚本 = 宿主视角（VM/内存/磁盘）；n8n = 服务视角（HTTP/registry/CI），**互补不替代** |
| N8 | 本方案是否覆盖"WorkBuddy 实时被唤醒"这一原始诉求 | — | **不覆盖，且明确放弃**（无入站 API 是硬约束）。收益由"n8n 自行处理 + 缩短感知"替代 |

---

## 10. 与历史决策的关系（避免翻烙饼）

| 历史决策 | 本方案的态度 |
|---|---|
| 「n8n / Agent Mail / webhook 链路整体退出」 | **不复辟 webhook→WorkBuddy 链路**（那条确实不通）。本方案是**新的分工**，不是回到 2026-08 的老路 |
| 「bridge_cli 是唯一驱动核心」 | **保持**。bridge_cli 仍是 WorkBuddy 侧唯一执行入口，只是新增 3 个 op |
| 「纯轮询」 | **降级为兜底**，不是废弃。双轨制（webhook 加速 + 轮询兜底） |
| 「三网合一」 | **扩展为四网**：webhook 事件流（n8n）作为第 0 层，排在轮询事件流之前 |
| 「n8n VM 只跑 runner/registry」 | **升级**：n8n 本体开始承担实际工作 |

---

## 附：待用户拍板的三个问题

1. **范围**：先落 P0（基础修复 + 首批 3 个工作流），还是一口气到 P1？
2. **通知渠道**：告警往哪送？① 只写 GitLab issue（零配置，推荐起步）；② 加邮件（需 SMTP）；③ 加 IM webhook（飞书/企微/钉钉）。
3. **HITL 通道**：人工审批在哪儿点？① GitLab issue 评论（复用现有，推荐）；② n8n 自带 Form 页面。

---

## 11. 实施记录（2026-09-12）

> 状态：**P0-a / P0-b / P0-c / P1 / P2 全部落地并实测通过**。
> 落地口径与原文的差异集中在 §11.3（能力边界修正）与 §11.4（凭据化）。
> ★ 后续：**§11.6（2026-09-25）P1 编排内移** —— 凭据由 root 全权收敛为**角色 PAT**，
> 并接入 GitLab webhook + 轮询双轨（见 E51）。

### 11.1 已完成

| 阶段 | 落地内容 |
|---|---|
| **P0-a 基础修复** | `provisioning/n8n.sh` 加固：`N8N_ENCRYPTION_KEY` 改 `openssl rand -hex 32` 并持久化到 guest `/opt/n8n/.env`(600)；`EXECUTIONS_DATA_PRUNE=true` + `MAX_AGE=168` + `PRUNE_MAX_COUNT=5000`；`N8N_DIAGNOSTICS_ENABLED=false`（另关版本通知/模板外发）；`WEBHOOK_URL`/`N8N_EDITOR_BASE_URL` 指 guest 静态 IP。已应用到现网容器（停→备份 DB→改→重建→校验）。 |
| **P0-b 双向通道** | bridge_cli 增 `n8n_list` / `n8n_status` / `n8n_trigger`；新增 provenance 标签 `wb::n8n`（紫）；`guest-exec.ps1` 扩 n8n 应用层 Op。 |
| **P0-c 首批工作流** | `wf-01`（健康巡检 v2，含状态跃迁去重）、`wf-02`（GitLab 事件网关，复用既有 webhook path `gitlab-event-relay`，6 项目 hook 零改动）、`wf-06`（每日晨报）。 |
| **P1 确定性编排** | `wf-04` 三端镜像漂移探测、`wf-05` VM 电源守卫（同步应答）、`wf-07` 存储巡检。 |
| **P2 治理与审批** | `wf-08` HITL 审批闸门（Wait 跨执行挂起 30 min + 超时催办）、`wf-10` Form 运维面板。 |
| **清理** | 停用 3 个历史工作流（2 个 Agent Mail 残留 + 1 个坏骨架），删除 2 个已废弃的 SMTP 占位凭据。 |

### 11.2 实测证据

- **凭据化读**：`wf-04` 三端 SHA 比对（gitlab.local + atomgit + CNB，均带凭据）→ devops-infra `f4680f58`(gitlab=atomgit)、AstrologAsStar `cb365a6d`(gitlab，atomgit 端未配→仅单端)，均 `in_sync`；**三端现含 CNB（cnb.cool，取代被墙 github，已进 n8n 探测）**。
- **凭据化写**：`wf-02` 自动建 **issue #12 `[n8n] CI 失败: iyxsh/ZM`**（真实流水线 77 失败，含流水线链接）—— 端到端真实事件闭环；`wf-08` 建审批工单 #13。
- **同步应答**：`POST /webhook/wb-vm-power-guard {"vm":"gitlab-ce"}` → `safe_to_stop=false`，捕获正在运行的 ZM #77。
- **存储盘点**：`wf-07` → 制品 283 MB / 存储 704 MB / registry 9 仓库，未超阈值（阈值 1024/1500/700 MB）。

### 11.3 能力边界修正（与原文的偏差点）

原文 P1 对 `wf-04/05/07` 的描述假设了 n8n 能 `ls-remote`、调 `vm-power.ps1`、跑
`docker image prune`。实测 **n8n 无 shell**（容器隔离），故三者按同一原则重定位：

| 工作流 | 原文设想 | 实际落地 |
|---|---|---|
| `wf-04` | `ls-remote` 比对三端 | 改走 **HTTP API**：GitLab `/repository/branches/:b`、Atomgit v5、**CNB `/-/git/branches/:b`（Bearer + `Accept: application/json`，否则 406）**；**GitCode 经核实非真实 remote，已移除**；GitHub 网络不可达（被墙，http=000）已由 CNB 取代，**不纳入 n8n 探测**。 |
| `wf-05` | 调 `vm-power.ps1` 前检查 | 改作**决策服务**：webhook 同步返回 `safe_to_stop`，关机仍由宿主 `vm-power.ps1` 执行 |
| `wf-07` | `docker image prune` + 根分区监测 | 改作**存储巡检**：读 GitLab `statistics=true` 找准膨胀点 → 建单请 WorkBuddy 执行 GC；guest 根分区仍由宿主 `guest-exec.ps1 -Op disk` 核对 |

### 11.4 凭据化改造（n8n Credentials）

**问题**：初版把 GitLab/Atomgit PAT 直接写在 HTTP 节点的头参数里。n8n 只对
**Credentials** 加密，节点参数是**明文**入 SQLite —— 等于全权 root PAT 以明文躺在库里。

**改造**（29 个节点全部收敛）：

- 建 2 个凭据：`GitLab PAT (n8n)`(`httpHeaderAuth`) / `Atomgit PAT (n8n)`(`httpQueryAuth`)；
- JSON 里只留占位符 `"__CRED_GITLAB_HEADER__"` / `"__CRED_ATOMGIT_QUERY__"`，
  `deploy.py` 幂等建凭据并替换为真实引用（新增 `ensure_credentials()` 与
  `CRED_PLACEHOLDERS`，`__ATOMGIT_PAT__` 占位符一并支持）；
- **Code 节点不发带鉴权请求**（实测本版本 Code 节点 `getCredentials`/`$credentials`
  均 `undefined`、`$env` 被拒，`helpers.httpRequestWithAuthentication` 报“not supported”），
  故 `wf-04/05/07` 重构为「HTTP Request 节点取数 → Code 节点纯计算」；
- API Key 换发为含 `credential:create/read/update/delete/list` 的 `devops-infra-deploy`
  （旧 `workbuddy-bridge` key 已吊销）。

**顺带修补**：`docs/VM-USAGE-GUIDE.md` 里的明文 PAT 改为指向 `.secrets/gitlab_pat.txt`。

### 11.5 遗留挂账

| # | 项 | 说明 |
|---|---|---|
| R1 | GitLab webhook **secret token** 未启用（原方案 S4） | 现 webhook 无 `x-gitlab-token` 校验；n8n Webhook 节点不支持凭据式头校验，需在 IF 节点手工比对或改用 env。低风险（内网），待排期 |
| R2 | 镜像端覆盖 2 个项目 | devops-infra(gitlab.local+atomgit+cnb) / AstrologAsStar(gitlab.local+cnb+github 挂名)；**github 被墙不可达已由 cnb 取代，不进 n8n**；新增镜像需更新 `wf-04` 的 `PROJECTS` |
| R3 | 文档中仍有明文口令 | `README.md` / `OPS-GUIDE.md` / `provisioning/gitlab*.sh` 等含 GitLab root / n8n 口令（项目既有约定：文档即凭据索引）。`.secrets/` 已 gitignore，但若镜像仓库转公开需一并处理 |
| R4 | 多上游 Code 节点重复执行 | `wf-01`/`wf-04` 的判定节点会按上游分支各跑一次（结果安全但多几次空转）；如需收敛可引入 Merge 节点 |
| R5 | CNB devops-infra 默认分支为 `wb-probe` | cnb.cool 建仓时生成的默认分支；需在 CNB Web UI 将默认分支改回 `main` 并删除 `wb-probe`（n8n 探测用 `/-/git/branches/main` 不受默认分支影响，但默认分支混乱需清理） |

### 11.6 ★★ P1 编排内移（角色路由 + 双轨事件，2026-09-25）

> 本条是「深度接入」从**平台内生**到**角色身份化**的关键一步，与 §11.4（凭据化）一脉相承且更进一步：
> §11.4 只把 root PAT 从「明文写死在节点里」收敛到 Credentials；**§11.6 把「共用一枚 root 凭据」
> 本身也消除** —— 每个工作流按职责用**各自的角色 PAT**。设计细节见 `docs/ROLE-IDENTITY-DESIGN.md` §14，
> 叙事与陷阱见 `docs/EXPERIENCE-LOG.md` E51。

**动机**：§11.4 之后 8 个工作流虽已「凭据化」，但**全部共用 root 全权 PAT** —— 这正是不合理之处
（§0 病灶 ①）。P1 把它换成角色 PAT，并把「宿主 `bridge_cli.py` 的确定性部分」搬进平台。

**落地**：

| 项 | 内容 |
|---|---|
| 角色凭据 | `deploy.py` 增 `ROLE_CREDENTIALS`：`triage` / `dev` / `review` / `ops`（复用 `svc-qa`，因 `statistics` 需 ≥Reporter）+ `webhook`（`X-Gitlab-Token`）；**`GitLab PAT (n8n)` root 已从字典移除** |
| 工作流归位 | 27 处占位符：分诊类（wf-01/02/06/08/10）→ triage；ops 类（wf-04/05/07）→ ops |
| GitLab 接线 | 实例开 `allow_local_requests_from_web_hooks_and_services=true`；项目 5 建 hook ×2（issues / pipeline） |
| 新工作流 | `wf-11`（Issue 角色路由，webhook 加速）、`wf-12`（轮询兜底，10 min，**合成事件投回 webhook**） |

**四类陷阱（「成功但没反应」）**：① `PUT /workflows/:id` 只写草稿，发布需
`POST /rest/workflows/:id/activate {"versionId":...}`（`versionId` vs `activeVersionId`）；
② API Key scope 可 `PATCH /rest/api-keys/<id>` 单独改（明文不变）；③ GitLab hook 字段名是复数
`issues_events`（写单数静默失效）；④ 撤「触发标签」须**前置** + 幂等哨兵，否则自激循环（#19 曾收 4 条重复）。

**验收**：webhook 轨（#20 → 分诊 1 条 author=svc-triage → MR author=svc-dev）、轮询补漏（#21，exec 928）、
轮询 CI 建单（#22 指向 pipeline 177，exec 932）三条全绿；身份链 `#19(root) → !22(svc-dev) → 评审(svc-review)`。

**§11.5 挂账收敛**：R1（webhook secret token）✅ 已启用（`token_present=true` + 节点 headerAuth 校验）。

