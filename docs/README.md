# 文档地图（docs/）

本目录的**唯一索引**。新增、改名、删除任何文档时都要同步维护本表 ——
这一条由 CI 门禁 [`.gitlab-ci.yml`](../.gitlab-ci.yml) 的「文档索引」段落强制
（`scripts/tools/ci_lint.py --tier test`）：**未登记在本文档的 `.md` 会直接让流水线红**。

> 为什么要有这张表：2026-09-25 实测发现，顶层 `README.md` 仍停留在三代以前的
> VirtualBox/FreeBSD 栈，而现役 WSL2 平台的内容散落各处、**没有任何索引指过去**。
> 问题不是「没写文档」，而是「写了但不可发现」。索引是结构性解法，故做成门禁。

平台现役形态见 [../README.md](../README.md)。**平台本体代码在 [`../wsl2/`](../wsl2/)。**

## 状态图例

| 标记 | 含义 |
|---|---|
| **现役** | 描述当前 WSL2 + docker-ce 平台，可直接照做 |
| **设计** | 现役的设计依据（决策与契约），不是操作手册 |
| **档案** | 历史世代的过程记录。**保留作证据与排障参考，其中的操作大多已不适用** |

---

## 一、现役（可直接照做）

| 文档 | 内容 | 什么时候读 |
|---|---|---|
| [OPS-GUIDE.md](OPS-GUIDE.md) | **运维手册**：架构总览 §1、平台生命周期 §2、网络与端口 §3、**故障速查 §4**、备份与恢复 §5、脚本铁律 §6、关键文件索引 §7、**待办/已知问题 §8** | 平台出任何问题的第一站；**现役 = §1–§3、§5–§8**；§4 是跨世代档案，退役条目带 📜 标记 |
| [EXPERIENCE-LOG.md](EXPERIENCE-LOG.md) | **过程档案 E01~E61**：每条的根因、命令、验证证据、结论 | 想查「这件事以前踩过什么坑」；写新档案前先看编号风格 |
| [CLIENT-SETUP.md](CLIENT-SETUP.md) | **客户端接入手册**：宿主侧固定 IP / `netsh portproxy` / 防火墙，任意开发机的 hosts + git 凭据，黄金验收测试与故障排查表 | 让「第二台机器」接入平台时；排查「别的机器连不上平台」时 |
| [ROLE-IDENTITY-DESIGN.md](ROLE-IDENTITY-DESIGN.md) | **角色身份层**：两个病灶、四层解耦、7 个 Service Account 目录、三层权限叠加、晋升门禁 §13 | 改权限 / 加身份 / 建新仓门禁之前 |
| [COMMIT-IDENTITY-DESIGN.md](COMMIT-IDENTITY-DESIGN.md) | **提交身份契约**：谁以什么身份提交、三端镜像的身份限制 | 涉及提交归因、bot 身份时 |
| [N8N-INTEGRATION-PLAN.md](N8N-INTEGRATION-PLAN.md) | **n8n 集成设计**：职责边界（探测/编排/通知，**不执行**）、工作流清单、端点占位符机制 | 改 n8n 工作流之前 |

## 二、设计（现役的决策依据）

| 文档 | 内容 |
|---|---|
| [WSL2-DEVOPS-REBUILD-PLAN.md](WSL2-DEVOPS-REBUILD-PLAN.md) | WSL2 平台重建规划：约束、选型、分阶段施工与验收标准 |
| [WSL2-PLATFORM-AUDIT.md](WSL2-PLATFORM-AUDIT.md) | 迁移期的平台审计：P0/P1/P2 问题清单与判据 |
| [WSL2-VS-PVE.md](WSL2-VS-PVE.md) | 选型对比：WSL2 原生 docker-ce vs Proxmox VE（为何弃 PVE） |
| [WORKITEM-PROVENANCE-DESIGN.md](WORKITEM-PROVENANCE-DESIGN.md) | **工作项来源分层（provenance）**：机读判据（机读块>标签>作者前缀）、标签体系、wf-14 第4条hook 闭环、与角色身份层正交关系 | 改工作项分诊 / 来源判定逻辑之前 |
| [CLIENT-AGNOSTIC-ARCHITECTURE.md](CLIENT-AGNOSTIC-ARCHITECTURE.md) | **客户端无关架构总纲**：判据 C1–C6、五处硬伤的实测证据、「宿主 = 客户端 A」的定位降级、P0–P4 收敛阶段 | 讨论「某项能力该放在客户端还是服务端」时；新增任何依赖客户端 OS/脚本/凭据的机制之前 |
| [EXECUTION-OFFLOAD-DESIGN.md](EXECUTION-OFFLOAD-DESIGN.md) | **执行下沉设计**：编排/执行从客户端迁到服务端的分层契约（谁触发、谁执行、谁验收） | 决定某能力放客户端还是服务端时 |
| [FREEBSD-PRIMARY-MIGRATION-PLAN.md](FREEBSD-PRIMARY-MIGRATION-PLAN.md) | **FreeBSD 主 / WSL2 备 主备化方案（v2 · 原生安装路线）**：bhyve 否决依据、国内源包索引实测、极狐 JH 不支持 FreeBSD 的结论、分层数据一致性（push mirror + Project Export/Import + PG 逻辑复制）、8GB 内存预算、实施阶段 P0–P8 | 讨论平台主备化 / FreeBSD 迁移时；**注意 v1 的 bhyve 路线已否决** |
| [PIPELINE-FAILURE-HANDLING-DESIGN.md](PIPELINE-FAILURE-HANDLING-DESIGN.md) | **流水线故障处置设计（v2）**：七类故障学（C1–C7）、平台+项目分流、护栏与度量（已被 v3 吸收为故障学子集）；**§10 统一任务卡恢复链（E106 已落地）** | 设计故障自动处置 / 调整故障分类 / 改统一卡恢复逻辑时 |
| [UNIFIED-PROJECT-AGENT-DESIGN.md](UNIFIED-PROJECT-AGENT-DESIGN.md) | **统一项目代理设计（v3，已拍板 P0+P1 实施中）**
| [AUTOFIX-SMOKE-CASE.md](AUTOFIX-SMOKE-CASE.md) | **AUTOFIX 首单验收案例（§12.4）**：受控案例本体 + 六判据 + 预期链路；同时是真实平台知识 | 追查 propose 档自动开臂 / autofix MR 闭环时 |：1+8 任务矩阵、全生命周期闭环、Seer 四步 RCA、ghost 分期（P0 事件面→P4 全量）、事件及时触发拍板 | 新增/调整 WorkBuddy 项目任务、放自动化深度（rca→plan→pr）之前 |

> 「二、设计」里带 **2026-09-18** 的三份是平台换代（PVE → WSL2）的决策留档，其中
> 「待确认」「待办」类条目多数已完成；**2026-09-26** 新增的两份是**客户端无关架构**的
> 决策依据。现状一律以 [OPS-GUIDE.md](OPS-GUIDE.md) 与 [../wsl2/README.md](../wsl2/README.md) 为准。

## 三、档案（历史世代，操作多已失效）

| 文档 | 时代 | 说明 |
|---|---|---|
| [PLATFORM-DESIGN-v1.0-2026-08-27.md](PLATFORM-DESIGN-v1.0-2026-08-27.md) | Hyper-V + Vagrant | 最初的整体设计：2 常驻 VM + 6 台环境机 |
| [VM-USAGE-GUIDE.md](VM-USAGE-GUIDE.md) | VirtualBox | 两台 VM（gitlab-ce / n8n）的使用说明、双网卡寻址规则 |

---

## 其它位置的文档

各子树有自己的 README，各自负责其索引（本表的门禁不覆盖它们）：

| 位置 | 内容 |
|---|---|
| [../README.md](../README.md) | 项目总入口：现役架构、快速开始、平台规约、目录 |
| [../wsl2/README.md](../wsl2/README.md) | 平台本体目录：`wsl2/` 内各文件的作用与施工顺序 |
| [../wsl2/BACKUP-RESTORE.md](../wsl2/BACKUP-RESTORE.md) | 整发行版备份与恢复（`wsl --export` / `--import`） |
| [../skills/README.md](../skills/README.md) | WorkBuddy 技能库备份：技能地图、知识点 Owner、安装/恢复 |
| [../n8n-workflows/README.md](../n8n-workflows/README.md) | n8n 工作流库：三条铁律、部署方式 |
| [../gitlab-workbuddy-bridge/README.md](../gitlab-workbuddy-bridge/README.md) | GitLab × WorkBuddy 桥接：`bridge_cli.py` 用法与分诊 rubic |
| [../ci-images/README.md](../ci-images/README.md) | CI 共享底座镜像：层次设计、重建方式 |
| [../config/vm-meta/README.md](../config/vm-meta/README.md) | **档案**：VirtualBox VM Description 的 VM-META 结构化凭证机制 |
