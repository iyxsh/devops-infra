# 流水线故障自动处理机制设计（v2）

> 状态：设计稿待评审 ｜ 提案日期：2026-10-01 ｜ 依据：E95 现场侦察（详见 EXPERIENCE-LOG E95）
> 定调（用户）：**平台级通用 + 项目级策略结合；按实际情况分流处置；模型（AI）在环**。

---

## 1. 问题陈述

平台 13 个 n8n 工作流对「流水线失败」的全部处置 = wf-02 建告警 issue / 追加评论。
**从失败发生到失败恢复之间完全空白**：无重试、无分类、无修复、无闭环。

实证（近 24h）：
- AAS #529–#533（E93 cache 死锁）、#538（E94 子模块 403）、**#542（main 档 golden_diff_prod 业务失败，挂 1h+ 无处理）**；
- **devops-infra 自身 #526/#536/#541 failed 且全平台无人察觉**——元平台仓库的失败同样裸奔；
- 告警 issue #139–#144 流水线早已修复转绿，**issue 永不自动关闭**。

## 2. 故障类别学（七类，决定分流）

| # | 类别 | 指纹样例 | 正确处置 | 自动化层级 |
|---|---|---|---|---|
| C1 | 瞬态 | 偶发网络/runner 抖动、stale job | retry（预算 ≤2） | L0 全自动 |
| C2 | 竞态 | E90 405 / MWPS 丢失 | 补挂 MWPS PUT | L0 全自动 |
| C3 | 权限 | E94 子模块 403 | 授角色（幂等） | L1 审批后自动 |
| C4 | 基础设施 | E93 cache 卷死锁、E91 pf、OOM(exit 137) | 宿主/配置修复 | L2 仅人工（自动给出 runbook 步骤） |
| C5 | 业务-确定性 | 编译错、golden diff 9 位小数 | 代码/数据分析 | 模型分诊 + HITL |
| C6 | 业务-待判 | 非 C1–C5 的 exit 1 | 模型分诊 | 模型 + 置信度闸门 |
| C7 | 连锁 | ci-images 上游挂 → 下游齐挂 | 聚合根因，只修上游 | 模型/规则聚合 |

**铁律：C4/C5 重试是灾难**（E93 重试十次也过不了），自动重试仅限 C1/C2。

## 3. 架构（三工作流分工，不重复建设）

```
触发面
  wf-02 (webhook, 已全覆盖 p1–p7)
    CI 失败分支改造：建告警 issue（现有逻辑保留）+ 调 wf-16
  wf-12 兜底扫描扩展（新增三巡检项）
    ① runner online 巡检（/api/v4/runners，offline 即告警）
    ② stuck 检测（pending>30min / running>2h 的流水线）
    ③ stale 告警清扫（open CI 告警对应 pipeline 已绿 → 自动关闭 issue）
分诊面  wf-16 故障分诊处理器（平台级单实例，服务全项目）
  ① 聚合：按 pipeline 聚合失败 job（非逐 job）；webhook 幂等锁
  ② 规则层：确定性指纹表分类（C1–C5 快判，0 token）
  ③ 模型层：规则定不了 → LLM 分诊（输入=裁剪 trace+平台经验库+项目策略）
     输出 JSON：{class, root_cause, action, confidence, needs_human}
     schema 校验失败 / 置信度不足 → 降级 HITL
  ④ 策略闸门：项目策略 ∩ 动作白名单 ∩ 置信度阈值 ∩ 重试预算 ∩ 熔断器
  ⑤ 执行（身份 svc-triage，最小权限）
  ⑥ 闭环：pipeline 转绿 → 关 issue + 处置档案回写
动作面
  L0（全自动）：retry job/pipeline、补挂 MWPS、关 issue、追加处置评论
  L1（wf-08 审批后自动）：授角色、清缓存重建、重触发 MR pipeline
  L2（仅人工+runbook）：runner config、pf、宿主服务、回滚
```

**边界划分**：wf-15 晋升链内部失败（含 405 补挂）由 wf-15 自理；wf-16 对晋升 MR 失败先查 wf-15 是否已接管，防双触发。cnb/atomgit 端不进 wf-16（GitLab 主控面，两端经 wf-15 轮询兜底）。

## 4. 项目级策略（每仓库一份 `.ci-autofix.yml`，无则用平台保守默认）

```yaml
version: 1
enabled: true
auto_retry: {max: 2, classes: [C1, C2]}        # 业务类永不重试
model_triage: {enabled: true, min_confidence: 0.85}
allowed_actions: [retry_job, retry_pipeline, close_alert, escalate_hitl]
priority: main > test > develop > mr            # main 红最高优先级（且阻断 tag 资格）
escalation: {hitl_whitelist: ["iyxsh"]}
```

各项目默认差异：
- **AAS**：C5 含 golden diff 9 位小数指纹 → 绝不重试，模型输出差异定位报告；
- **ZM**：OOM/内存敏感（exit 137 → 建 C4 卡，建议查 concurrent 占用而非重试）；Android 构建长任务超时指纹；
- **ci-images（p2）**：最高优先级 + 连锁抑制源（其失败触发「下游影响面扫描」）；
- **swisseph/isolated-vm**：子模块 403 指纹直连 C3 runbook；
- **ZSK**：轻 CI，默认策略即可。

## 5. 模型分诊细则

- **输入裁剪**：trace 取尾部 200 行 + error 正则窗口（±20 行），上限 8KB；trace 是数 MB 的编译日志绝不整喂。
- **知识注入**：E90–E95 判据摘要 + 指纹表作为 system context（版本化在 devops-infra，n8n 启动/定时拉取）。
- **判定缓存**：同指纹 24h 内有人工处置记录 → 直接复用处置，不重复调模型。
- **降级链**：LLM 不可达/超时/schema 不合法 → 全部走 HITL，绝不盲动。
- **前置依赖**：n8n 容器出网（E91 pf 已修复）；LLM 通道用云服务免密钥接口，凭据零落盘。

## 6. 防失控护栏

1. 重试预算：每 pipeline 自动 retry ≤2；每项目每小时自动处置 ≥3 次仍失败 → **熔断**（停止自动，纯 HITL + 晨报置顶）。
2. 幂等：retry 前查 job 状态（防 stale）、授角色前查现有成员、关 issue 前查 pipeline 终态。
3. 身份隔离：分诊器动作走专用 `svc-triage`（新，最小 scope），与 svc-release（合并判据）分离，可独立审计与吊销。
4. 告警 issue 建在 hub(3) 但必须携带业务项目元数据（复用 E83 project_id 穿链判据），处置上下文不散落。
5. webhook secret token 校验加固（现状未验证，实施时补）。

## 7. 度量与学习闭环

- 指标（wf-06 晨报新增节）：MTTR、自动处置成功率、误处置率、重试命中率、模型分诊命中率。
- 学习：HITL 审批卡带「处置方式」选项（retry/授权/改配置/修代码），人工选择后自动回填指纹表与经验库候选 → 越用越准。
- 处置档案：每次处置在原告警 issue 留痕（谁/何类/何动作/结果），月度归档 EXPERIENCE-LOG。

## 8. 分期实施

| 期 | 内容 | 模型 | 验收 |
|---|---|---|---|
| **P1 最小闭环** | 指纹表 + C1/C2 自动 retry + 补挂 MWPS + 闭环关 issue + wf-12 三巡检扩展 + 优先级 | 无 | 以 #542 与下一条真实失败实测：告警自动关、瞬态自动过 |
| **P2 模型分诊** | LLM 节点 + trace 裁剪 + 策略闸门 + HITL 卡处置回填 + `.ci-autofix.yml` 解析 | 是 | C6 类失败给 out 根因假设且动作全在白名单内 |
| **P3 学习闭环** | 连锁抑制（p2 影响面扫描）+ 熔断 + 度量入晨报 + 经验库自动回填 | 是 | 模拟 ci-images 挂 → 下游聚合为 1 告警 |

## 9. 待拍板项

1. svc-triage 账号建立与最小 scope 界定（api+reporter 级？）。
2. `.ci-autofix.yml` 放仓库根 vs GitLab 项目变量（推荐仓库，版本化走晋升）。
3. P1 验收是否直接用 #542（main 档业务失败）作为首个 HITL 卡案例。
