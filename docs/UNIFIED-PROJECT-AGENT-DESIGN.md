# 统一项目代理设计（v3，全流程闭环 · 每项目一个 WorkBuddy 任务）

> 状态：**已拍板，P0+P1 实施中（2026-10-01）** ｜ 日期：2026-10-01 ｜ 取代 v2（`PIPELINE-FAILURE-HANDLING-DESIGN.md` 吸收为 §4 子集）
> 定调（用户）：**自动修复的本质与开发相同**——需要平台信息 + 项目信息 + 历史操作/记忆；不只流水线，
> 而是设计→开发→测试→问题修复→发布**全流程闭环**；**每个项目一个 WorkBuddy 统一任务**；
> **DevOps 平台类问题单独一个专门任务处理**。

---

## 1. 为什么 v2 不够（升维理由）

v2 把「故障处理」做成 n8n 里的一个分诊工作流——但它缺三样开发必需的东西：
①**项目上下文**（REFACTOR-ALIGN-PLAN、代码、golden 样本语义）；②**记忆**（历史处置、E90–E95 经验、
偏好与判据）；③**全生命周期视角**（修复=开发：分支→MR→CI→晋升是同一条链）。
这三样 WorkBuddy 任务天然具备（模型在环 + 记忆分层 + 全工具面），n8n 只有 HTTP 与编排。
**结论：大脑搬进 WorkBuddy，n8n 收窄为「事件总线 + 动作执行器」。**

## 2. 业界最佳实践（本轮联网调研，方案吸收处标注）

| 来源 | 核心做法 | 本方案吸收 |
|---|---|---|
| GitLab+MCP 分诊 agent（Iteration Technology，300 微服务实测） | 失败分类学、每动作置信度阈值、有界重试、每事件成本上限、**ghost mode 两周后才实动**、评估集（800 历史失败测精度/召回） | §6 护栏、§8 分期（ghost→propose→act）、§7 度量 |
| Semaphore 自愈流水线 | 失败触发修复管线→agent 修→`selfheal-*` 分支→CI 重跑→PR；**按分支名排除防环** | §5 修复闭环、防环铁律 |
| Copilot Agents 模式 | 失败 job 上下文+测试报告打包成 issue 指派给 agent | §3 事件入队格式 |
| **Sentry Seer Autofix** | **四步 RCA：根因分析→方案→代码生成→PR 迭代（CI 失败自动回灌 PR，有界迭代）**；fixability 置信度决定自动化深度；可移交外部编码 agent；实测根因准确率 94.5% | §5 四步修复法、§6 自动化深度配置 |
| Sidecar→Policy→Central 渐进模型 | 先只读建议→策略驱动→平台化 | §8 分期 |

**行业实证数据**（直接引用作预期值）：62% 失败可全自动解决（多为 flaky/瞬态/已知基础设施）、22% 人审 agent 的 MR 后解决、16% 真新颖需人带全上下文处理；分诊时间 18min→90s。

## 3. 架构总览（1+8 统一任务矩阵）

```
                    ┌──────────── WorkBuddy（大脑面）────────────┐
                    │  8 个常驻「统一项目任务」（每项目 1 个 automation）  │
                    │  AAS / ZM / ZSK / ci-images / AutoCADAI /   │
                    │  swisseph / isolated-vm / ★平台任务(devops-infra) │
                    │  每任务拥有：registry.json + PROJECT.md +      │
                    │  项目计划文档 + 工作区记忆 + EXPERIENCE-LOG +    │
                    │  代码仓（本地 source of truth）+ 全工具面        │
                    └──────▲──────────────────────┬──────────────┘
                           │ 队列(读)               │ 动作(写)
┌───────── 事件面(n8n+bridge) ──────┐   ┌──────── 动作面 ─────────┐
│ bridge sync/sweep（issue/note/MR）│   │ bridge_cli（GitLab 读写）  │
│ wf-02 改造：CI 失败→归属项目        │   │ git（feature 分支→MR）     │
│   incident issue（带指纹元数据）    │   │ _ssh.py（宿主只读取证）     │
│ wf-15 晋升编排（保持执行器角色）      │   │ 危险动作→wf-08 HITL 闸门   │
│ wf-12 扩展：runner/stuck/stale 巡检│   └─────────────────────────┘
└───────────────────────────────────┘
```

**任务职责统一模板**（每个项目任务都一样，只是上下文不同）：
1. **收队**：读本项目队列（bridge sync 事件 + CI incident issues + 巡检产物）；
2. **分诊**：意图分类（question/plan/action/bug/discussion/noop，沿用 bridge 判据）+ 故障分类（C1–C7，v2 表）；
3. **处置**：按类执行 §5 全生命周期闭环；平台类 → 路由给平台任务；
4. **回写**：respond/wb_issue_create 带审计脚注（防回环，沿用 bridge 机制）；
5. **记忆**：处置结果沉淀到项目记忆 + 处置档案。

**★ 平台任务（devops-infra，独立专门任务）**：
- 输入：①本项目自身队列；②**各项目任务路由来的平台类工作项**（C3 权限/C4 基础设施/C7 连锁/runner/stuck，经 bridge `reroute` 官方迁移，判据=唯一确定归属）；
- 特权：宿主 SSH 取证与修复（E91–E93 模式）、runner/网关/存储治理、**平台级指纹表与经验库的唯一维护者**（各项目任务只读引用）；
- 升级面：L2 宿主动作一律建 wf-08 HITL 卡由用户批准。

## 4. 故障分类学（吸收 v2，全项目共用）

C1 瞬态（retry≤2）｜C2 竞态（补 MWPS）｜C3 权限（授角色，L1 审批）｜C4 基础设施（宿主修复，L2 人工）｜
C5 业务-确定性（编译错/golden diff，绝不 retry）｜C6 业务-待判（模型 RCA）｜C7 连锁（ci-images 上游→聚合根因）。
**铁律：重试仅限 C1/C2；C4/C5 重试是灾难。**

## 5. 全生命周期闭环（每任务的工作面）

| 阶段 | 触发 | 任务行为 | 沿用机制 |
|---|---|---|---|
| 设计 | 对话/Wiki/plan issue | 拆子 Issue+Milestone，写计划到 Wiki | bridge Flow A/C |
| 开发 | plan/task 派生 | feature 分支写码→push→MR（**绝不直推三固定分支**） | 既有推送铁律 |
| CI | 失败事件 | §4 分类 → **Seer 四步 RCA**：根因分析→方案→修复生成（fix 分支）→MR；**CI 再失败自动回灌同一 MR（有界 ≤3 次迭代）** | §5 修复闭环 |
| 测试 | test 档结果 | 结果回队列；失败=C 类处置 | 同上 |
| 修复验证 | fix MR 的 CI | **绿=唯一成功判据**（行业教训：无验证的自愈=自动化技术债） | 流水线判据 |
| 晋升/发布 | develop→test→main | wf-15 执行器保持；任务只监控+异常接管 | wf-15/wf-13 |
| 复盘 | 修复关闭后 | 处置档案 + EXPERIENCE-LOG 候选 + 记忆回写 | 存量档案体系 |

**防环铁律**：修复分支统一前缀 `fix/autofix-<pipeline>-<n>`；任务对自己的产物（`wb::auto`/审计脚注/fix 分支）不再响应；每事件成本上限与每 pipeline 迭代 ≤3。

## 6. 护栏（吸收行业实证，逐条落地）

1. **自动化深度可配**（Seer 模式）：每项目 `AUTOMATION_DEPTH` 三档——`rca`（止于根因分析）→`plan`（止于修复方案）→`pr`（允许开 fix MR）；默认 `rca`，按项目逐级放开。
2. **每动作置信度**：C1 retry ≥0.7；开 fix MR ≥0.9 且 fix 分支 CI 必须绿；不足→HITL。
3. **有界重试**：同 pipeline 自动重试 ≤2、同 MR 迭代 ≤3、每 incident 成本/时长上限。
4. **审计为一等公民**：每次感知-决策-动作在 issue 留痕（respond 脚注机制现成）。
5. **禁产线写入**：不 merge main、不动保护分支（provision 脚本唯一例外）、不碰生产数据。
6. **通知降噪**：报告结果不报告活动（「#542 已修复待合」而非「agent 做了 7 步」）。

## 7. 度量（对齐行业基准线）

MTTR、自动解决率（对标 62%）、人审通过率（对标 22%）、新颖率（对标 16%）、误修复率、每 incident 成本。
→ wf-06 晨报新增「统一任务周报」节。

## 8. 分期实施（ghost mode 渐进，行业验证的上线路径）

| 期 | 内容 | 风险 | 验收 |
|---|---|---|---|
| **P0 事件面改造** | wf-02 CI 失败→归属项目 incident issue（E83 穿链带 project_id+指纹元数据）；wf-12 三巡检扩展 | 低 | #542 重演时 incident issue 落在 AAS 项目 |
| **P1 ghost mode（只读）** | AAS + 平台任务先行：只分诊+根因分析+回写建议，**零写动作**；人审每条产出测一致性 | 零 | 连续 N 条处置与人工判断一致（评估集=历史 E90–E95 + #542） |
| **P2 propose（开臂不动合）** | 放开 `plan`/`pr` 档：自动开 fix 分支+MR，**人工合并**；C1/C2 仍不自动 retry | 低 | 首个 fix MR 人审通过 |
| **P3 act-with-leash** | C1/C2 自动 retry、stale 告警自动关、fix MR 达标后挂 MWPS（svc-release 判据不变）；度量入晨报 | 中 | 周报首次产出 |
| **P4 全量铺开** | 其余 6 项目任务按 P1→P3 路径逐个放开；连锁抑制（C7 聚合） | 中 | 模拟 p2 挂→聚合 1 告警 |

## 9. 与既有设施的复用清单（零重建）

bridge_cli（sync/sweep/onboard/respond/reroute/wb_issue_create）✔ ｜ registry.json+任务卡 Issue+PROJECT.md ✔ ｜
wf-02 webhook 全覆盖 ✔ ｜ wf-15/wf-13/wf-08 ✔ ｜ v2 指纹表与故障学 ✔ ｜ E90–E95 经验库 ✔ ｜
_svc-* 身份层（svc-triage 新增）✔ ｜ 推送铁律与三端晋升 ✔

## 10. 拍板结果（2026-10-01 用户定案）

1. **任务驱动方式＝事件及时触发**（用户原话：任务驱动采用事件及时触发）。落地两层：
   - **事件面（真·实时）**：GitLab webhook → n8n（wf-02 事件网关）秒级入队——CI 失败等事件实时写归属项目 incident issue（指纹元数据），不等任何轮询；
   - **大脑面（WorkBuddy 侧现实约束）**：WorkBuddy automation 仅支持定时触发（无外部 webhook 唤醒 API），ghost 期以 **15 分钟高频轮询出队**逼近及时性（bridge sync 增量拉取，空转成本≈一次 API 调用）；WorkBuddy 平台若开放事件触发能力即切换真事件驱动。
2. `AUTOMATION_DEPTH` 初始档：**全平台 `rca` 起步**（止于根因分析+建议回写，零写动作）。
3. svc-triage 账号：**P2 前置建立**（进入 propose 期之前完成）。
4. P1 双试点：**AAS（业务代表，#542 现成案例）+ devops-infra（平台代表）——已同意**。

## 11. P0 实施记录（2026-10-01）

| 项 | 内容 |
|---|---|
| 注册表世代校正 | registry.json 从 WSL2 备机世代（gitlab.local:8080，id=1/2/3/5）校正到 FreeBSD 主世代（192.168.10.10:80，id=7/3/5/6）；旧世代任务卡/脚手架未随 Export/Import 迁移，4 项目全部重新 onboard（AAS 任务卡=!9、平台=!149、ZM=!1、swisseph=!1，事件水位播种防历史回放） |
| 桥接寻址修正 | gitlab_mcp_server.py 默认 GITLAB_URL `:8080`→`http://gitlab.local`（主世代 :80，failover DNS 跟随活跃节点）；bridge_cli.py N8N_BASE `127.0.0.1:5679`→`http://192.168.10.10:5678`（生产） |
| wf-02 改造 | CI 失败→归属项目 incident issue（指纹元数据+hub 索引），事件面真·实时入队 |
| ghost 双任务 | AAS + devops-infra 两个 WorkBuddy automation（**HOURLY 出队轮询**——WorkBuddy automation rrule 最低粒度为小时，事件面已由 n8n webhook 实时入队，出队取平台允许的最高频；AUTOMATION_DEPTH=rca，零写动作） |

## 12. P2 propose 档实施方案（2026-10-01 设计）

### 12.1 前置条件核验（全部满足）

| 前置 | 状态 |
|---|---|
| svc-triage 账号 | ✅ 已存在且有效（id=3，PAT scope=api，2027-09-01 到期） |
| wf-02 归属项目实时落卡 | ✅ 已发布（versionId 815d0d4c） |
| ghost 双任务运行 + 首轮验收 | ✅ E100：#151 RCA 分类/证据/护栏全达标 |
| wf-15 自愈 + 防重 | ✅ E100：8s 复查防重已发布（a9051200） |

### 12.2 动作面（相对 ghost 的增量）

| 类别 | propose 期允许 | 执行身份 | 约束 |
|---|---|---|---|
| C1 瞬态 | 单 job retry（≤2 次，指纹匹配） | svc-triage | 同 commit retry 前必须读取原 job trace 确认非 C5 指纹 |
| C2 竞态 | 补挂 MWPS / 补触发 MR 流水线 | svc-triage | 仅限 head_pipeline None / detailed=ci_must_pass 场景 |
| C5 机械性修复 | 开 `fix/autofix-*` 分支 + 提交 + MR | svc-triage | 仅限登记类/回显类低风险项（如 docs/README.md 补登记）；**MR 绝不自合** |
| 其余（C3/C4/C6/C7） | 维持 ghost 行为（只 RCA+回写） | — | — |

### 12.3 关键设计点

1. **autofix MR 禁止自动合并**：项目 `HITL_MODE=auto` 会让 wf-15 自动合并一切达标 MR——propose 期 autofix MR 必须带 `requireApproval=true` 显式覆盖（wf-15 已支持触发方指定，E89 判据链第 1 优先级），走人工审批卡放行。这是「开臂不动合」的闸门。
2. **防回环三闸**：①`fix/autofix-*` 分支产生的 MR 事件不入队（sync 按 source_branch 前缀过滤，需在 bridge_cli sync 增加）；②MR 带 `wb::autofix` 标签 + 描述审计块；③单项目单日 propose 上限 5、MR 迭代 ≤3，超限即降回 ghost 并告警。
3. **svc-triage 权限面**：7 项目 Reporter(20) + retry/MR 所需 API scope（已有）；不授 Maintainer、不动保护分支、不给子模块外的写权限。
4. **P0′ 实现**：P2 前 ghost 的 automation prompt 从 `AUTOMATION_DEPTH=rca` 升级为 `propose`（automation_update 改 prompt），同时在 **bridge_cli 新增 3 个 ops**（当前 15 个 ops 均无此能力）：
   - `retry_job`：POST /projects/:id/jobs/:job_id/retry（token=svc-triage，写 .secrets/role-identities.env 已有）；
   - `open_fix_mr`：从目标分支切 `fix/autofix-<slug>` → 提交 → MR（带标签+审计块+`wb-ci-fingerprint` 回链）；
   - `set_mwps`：PUT /merge 端点设 MWPS（E90 实证只能走该端点）。

### 12.4 灰度与验收

- **灰度**：devops-infra 平台任务先开 propose（范围限定 C5 机械修复类），AAS 保持 ghost ≥1 周；
- **验收**：首个 autofix MR 人工放行合并 + 合并后流水线全绿 + 无回环事件；
- **度量**（wf-06 晨报）：propose 命中率、人工放行率、autofix MR 合并后回归率、防回环触发次数。

### 12.5 落地记录（2026-10-01 实施）

| 项 | 状态 |
|---|---|
| bridge_cli 3 ops（`retry_job`/`set_mwps`/`open_fix_mr`） | ✅ 已落地，dry_run 与护栏（404/非 failed/已合并 MR/分支占用）实测通过；执行身份 svc-triage（`_svc_token` 读 role-identities.env） |
| 防回环闸①（sync 前缀过滤） | ✅ `_build_event_item` 对 `fix/autofix-*` source_branch 的 MR 事件不入队 |
| 防回环闸②（标签+审计块） | ✅ MR 带 `wb::autofix` 标签 + 描述 provenance/回链/放行说明 |
| 防回环闸③（单日上限） | ✅ STATE 计数（`propose_daily`），单项目单日 5，超限拒绝即自动降级 |
| wf-02 闸门补丁（versionId `bafcba82`） | ✅ push 路径跳过 autofix 分支（MR-open 单路触发，防双审批卡）；MR-open 对 autofix 输出 `requireApprovalJson='true'`；触发体透传 `requireApproval` |
| 开臂→合并全链 | ✅ 闭环设计：open_fix_mr 只建 MR → wf-02 MR-open 事件 → wf-15（requireApproval=true → 判据链第 1 优先级人工分支）→ wf-08 审批卡 → 人 `/wb-approve` → wf-13 以 svc-release 合并。wf-15 归一化参数本就接受三态 requireApproval，**零改动** |
| 平台任务 prompt 升级 | ✅ devops-infra 任务 `AUTOMATION_DEPTH=propose`（白名单三动作），AAS 保持 ghost |
| 附加护栏（实现期新增） | `set_mwps` 拒绝 head_pipeline 缺失的 MR（盲挂必 400 静默吞，E95）；`open_fix_mr` 拒绝已存在分支（迭代纪律 ≤3） |
