# AUTOFIX 首单验收案例（统一项目代理设计 §12.4）

> 状态：**验收进行中**（2026-10-01 21:30 起批）
> 关联设计：[UNIFIED-PROJECT-AGENT-DESIGN.md](UNIFIED-PROJECT-AGENT-DESIGN.md) §12（P2 propose 档）

## 本文档的双重身份

本文档既是一条**真实平台知识**（记录 autofix 首单验收的判据与流程），同时是
**§12.4 首单验收的受控案例本体**：它被合入 `develop` 时**故意未登记进
[docs/README.md](README.md) 索引**，从而构成一个真实的「文档索引未登记 =
C5 登记类」事件，用于端到端验证 propose 档的自动开臂链路。

## 预期链路

```
push docs/autofix-smoke-case（本文档，未登 README）
  → wf-02 自动建 MR → 平台链自动合并进 develop（HITL_MODE=auto）
  → merge 事件经 sync 入队
  → 平台任务 automation（propose 档）整点轮分诊
  → 判定 C5 登记类（docs/README.md 未登记本文档）
  → op=open_fix_mr 开 fix/autofix-* 分支补登索引
  → wf-02 以 requireApproval=true 触发 wf-15 → wf-08 审批卡
  → 人类 /wb-approve → wf-13 以 svc-release 合并
```

## 验收判据

| # | 判据 | 通过标准 |
|---|------|----------|
| 1 | 分类正确 | automation 将本事件判为 C5 登记类（非 C1-C4/C6/C7） |
| 2 | 开臂合规 | fix/autofix-* 分支 + MR 带 `wb::autofix` 标签 + 审计块 |
| 3 | 补登内容 | autofix MR 仅改 docs/README.md 索引一行，不夹带其他变更 |
| 4 | 不自合 | MR 以 requireApproval=true 进入 wf-08 审批卡，等人工放行 |
| 5 | 人工闭环 | `/wb-approve` 后由 wf-13 以 svc-release 身份合并（`merged_by==svc-release`） |
| 6 | 防回环 | autofix MR 自身的 push/MR 事件不入队、不再触发任何自动化响应 |

## 验收完成后

- 在原事件卡回写验收结论（六判据逐条打钩/存疑）；
- 本文档状态行改为「验收完成 YYYY-MM-DD」；
- 本行下方追加实际 autofix MR 链接：**（待补：!MR 链接）**
