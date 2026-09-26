# 工作项来源分层与模型分诊（Work Item Provenance & Triage）

> 状态：**已落地并端到端验收**（2026-09-25）
> 落地物：`wf-14` 工作流 + GitLab 第 4 条 hook + `bridge_cli.py` 的 `triage` op + 分层标签表
> 相关文档：[ROLE-IDENTITY-DESIGN.md](ROLE-IDENTITY-DESIGN.md)（角色身份层）·
> [../gitlab-workbuddy-bridge/README.md](../gitlab-workbuddy-bridge/README.md)（桥接）·
> [../n8n-workflows/README.md](../n8n-workflows/README.md)（工作流库）

## 0. 一句话

平台里同时躺着两类工作项 —— **机器人自动建的**（告警单 / 审批单 / 晨报 / 巡检单）与
**人手建的**（需求 / 提问 / 故障 / 讨论）。本设计用**来源分层标签 + 机读块 + 分诊队列**
把二者在页面上分开，并给「人类工作项」补上一条**先由模型判定内容、再决定要不要动手**的通路。

---

## 1. 改之前到底哪里不对

| # | 缺口 | 后果 |
|---|---|---|
| ① | **人类直接建的 issue 平台完全不管** | `wf-11` 的入口判据是「必须带 `new` 标签」；而人建 issue 时**不会**打 `new` ⇒ 该 issue 在 n8n 侧**零动作**，只能等宿主侧 `bridge_cli sweep` 兜底（而且 sweep 的判据是「无任何 wb 标签」，同样靠不住） |
| ② | **两类工作项在页面上分不出来** | 告警单、审批单、需求单混在同一个 issue 列表里，只能靠标题前缀（`[n8n]`、`[审批]`）肉眼区分 —— 标题是人写的，不可靠 |
| ③ | **来源判据只有一层** | 旧桥接（2026-09-11）留下 `wb::auto` / `wb::intake` / `wb::n8n` 三个标签，**且文档里写着「Free 档没有 Service Account，无法按作者区分，只能靠标签」** —— 这个论断在 2026-09-25 被实测推翻（见 §3），旧判据没跟上新事实 |
| ④ | **没有「拒绝被自动化」的出口** | 人类一旦被自动打标/自动分诊，没有任何方式说「这条别动」 |

## 2. 依据的最佳实践（不是自创）

| 来源 | 采纳的做法 |
|---|---|
| **GitLab 官方 [issue triage](https://handbook.gitlab.com/handbook/product-development/how-we-work/issue-triage)** | 用**作用域标签**（`type::` / `priority::` / `status::`）表达分类而不是靠评论；分类落到标签栏/看板/筛选器上肉眼可辨 |
| **GitLab [triage-ops](https://handbook.gitlab.com/handbook/engineering/infrastructure-platforms/developer-experience/triage-operations/)** | ① 机器人自动打标后**要解释自己的推理逻辑**；② 提供**退出开关**（`automation:devops-mapping-disable`）；③ **优先用标签而非评论做分诊，避免刷屏** |
| **NHI 的 [provenance labeling](https://nhimg.org/glossary/provenance-labeling)** | provenance 的价值是「**下游机器可判定**」而不只是给人看；标记必须**能在复制/迁移/重排后存活**（⇒ 机读块放在**正文里**，而不是只放标签） |
| **machine-readable marking** | 可见标签（人看）与机读标记（机器判定）**要同时存在**，二者不能互相替代 |

## 3. 被推翻的旧前提（本设计的立论基础）

旧桥接 README §47 写着：

> 「本环境 **GitLab CE Free 没有 Service Account / Project Access Token（Premium+ 才有）**，
> 无法用独立 bot 账号区分作者身份；因此…**用标签标记 provenance**」

**2026-09-25 实测推翻**：极狐 JH 19.3.1 的 `POST /service_accounts` 返回 **201**，平台现有
**7 个 `svc-*` 实例级服务身份**（见 [ROLE-IDENTITY-DESIGN.md](ROLE-IDENTITY-DESIGN.md) §5）。
⇒ **作者名重新成为可用判据**。

但本设计**刻意不把作者名当唯一判据**，理由三条（都是本项目踩过的）：

1. **管理员共用 root** —— 页面操作与平台脚本可能都是同一个账号；
2. **镜像端不认角色身份** —— `cnb` / `atomgit` 两端没有任何 `svc-*`（见 ROLE-IDENTITY §8）；
3. **GitLab 会产出合成身份** —— 历史上有 `Administrator` 这种非人非角色的作者名。

于是判据升级为**三重**（见 §4）。

## 4. 三层标签体系

### 4.1 来源层 `src::*`（回答「谁创造的」）

| 标签 | 含义 | 谁会命中 |
|---|---|---|
| `src::human` | 人类在页面手动创建 | 无任何来源线索时的**默认**（人建是常态入口） |
| `src::bot` | 平台机器人创建 | `author=svc-*` 或带 `wb::n8n` |
| `src::agent` | AI 模型侧创建 | `wb::auto`（WorkBuddy 对话整理回写） |

### 4.2 分诊状态层 `triage::*`（回答「判了没有」）

| 标签 | 含义 |
|---|---|
| `triage::pending` | **待模型判定** —— 这就是「模型处理队列」的凭据（标签即队列） |
| `triage::needs-model` | 规则判不了，明确排队等模型（保留给后续细化） |
| `triage::done` | 已判定（结论由 `wb-type::*` 表达） |

### 4.3 逃生口 `automation::off`

对齐 GitLab triage-ops 的 `automation:devops-mapping-disable`。人类给任何工作项打上它，
**一切自动打标与路由立即停止**（`wf-14` 跳过、`triage` 队列跳过）。**逃生口优先于队列**。

### 4.4 与既有别名的映射（**不废别名**）

历史标签在既有脚本、看板、存量工单里都在用，**一律保留并继续识别**：

| 规范层 | 旧别名 | 语义 |
|---|---|---|
| `src::agent` | `wb::auto` | 对话自动创建/回写 |
| `src::human` | `wb::intake` | 页面手动创建 → 交 WB 处理 |
| `src::bot` | `wb::n8n` | n8n 工作流创建 |

新写的一律**同时打**规范层与别名（两个都打，新旧判据都成立）。

## 5. 三重判据（可靠性降序）

```
① 正文机读块  <!-- wb-provenance: {"src": "human", "via": "web"} -->
      ↓ 最强：随正文复制 / 迁移 / 重排存活（NHI 的判据要求）
② src::* 标签（含旧别名）
      ↓ 人可读、可在看板与筛选器上直接分辨
③ 作者名 svc-* 前缀
      ↓ 仅辅助 —— 不可单独依赖（§3 的三条理由）
   全缺 ⇒ human（默认；且 human 恰是「需要模型看一眼」的那一类）
```

判据实现是**单一函数**：`bridge_cli.py` 的 `detect_src(labels, author)`，
n8n 侧（`wf-14` 的 Code 节点）用同一口径 —— 两侧不能各有各的判法。

## 6. 数据流

```
  人类在页面建 issue（无标签）
        │
        ├─ GitLab Issue Hook ─→ wf-14 工作项来源分层
        │                          ├─ 判 src（三重判据）
        │                          ├─ 打 src::human + triage::pending
        │                          └─ 留一条「已受理」说明（解释推理逻辑）
        │                                    ↓
        │                        （标签即队列）triage::pending
        │                                    ↓
        └────────────────────→ bridge_cli `triage` op（宿主/模型侧）
                                   ├─ 取队列（含正文 + 近期评论 + suggested_src）
                                   ├─ 模型判定内容（question/plan/action/bug/discussion）
                                   └─ 收口：wb-type::* + triage::done，**原子撤** pending
                                              │
                                              └─ 若判为「要动手」→ 打 `new` → wf-11 角色路由
                                                          （建分支 → Draft MR → 评审）

  机器人建 issue（author=svc-* / wb::n8n）
        └─→ wf-14 判 src::bot → **只打标、不排队、不评论**（静默）
```

要点：
* **n8n 只做确定性部分**（认来源、打标、排队）；**语义判定不在 n8n 里做** —— n8n 无 shell、
  Code 节点拿不到凭据、平台离线，这属于既有的 R4 边界（ROLE-IDENTITY §10）。
* **`wf-11` 保持原样**（入口仍是 `new` 标签）—— 人建 issue **不会**被自动变成开发任务，
  必须先经模型判定。这是刻意设的「人—机边界」。

## 7. 落地物

| 物 | 位置 | 说明 |
|---|---|---|
| 工作流 `wf-14` | [../n8n-workflows/wf-14-workitem-provenance.json](../n8n-workflows/wf-14-workitem-provenance.json) | 6 节点；hook `/webhook/gitlab-workitem`；**用事件里的 `project.id`** ⇒ 服务任意项目（不写死运维工单项目 id） |
| GitLab hook #4 | 项目 5 | `issues_events` + `confidential_issues_events` → `/webhook/gitlab-workitem` |
| `triage` op | [../gitlab-workbuddy-bridge/bridge_cli.py](../gitlab-workbuddy-bridge/bridge_cli.py) | 队列读取 + 原子收口；`_apply_labels` 保证「加 done / 撤 pending」是**一次**写 |
| 标签常量与判据 | 同上 | `WB_SRCS` / `WB_TRIAGES` / `WB_AUTOMATION_OFF` / `detect_src` / `label_meta_for` |
| 通用发布工具 | [../scripts/tools/release_promote.py](../scripts/tools/release_promote.py) | 与本设计同期产出的三端发布工具（见同目录 README） |

## 8. 端到端验收（2026-09-25，全部真实 API）

| # | 场景 | 期望 | 实测结果 |
|---|---|---|---|
| T1 | **人类手建、零标签**（issue #45，author=root） | 自动得 `src::human` + `triage::pending` + 受理说明 | `labels=['src::human','triage::pending']`；1 条 `svc-triage` 受理评论；判据 `basis=default` ✅ |
| T2 | **`wf-11` 不越权** | 无 `new` ⇒ 不建分支、不建 MR | `issue-45` 分支 **404**、MR **无** ✅ |
| T3 | **模型侧队列** | `triage` op 取到 #45，带 `suggested_src=human` | `count=1`，`src_basis=label:src::human` ✅ |
| T4 | **模型收口（原子）** | 打 `wb-type::noop` + `triage::done`，撤 `triage::pending` | 一次 PUT：`added=[wb-type::noop, triage::done, wb::intake]`，`removed=[triage::pending]` ✅ |
| T5 | **队列清空** | 收口后不再出现在队列 | `count=0` ✅ |
| T6 | **平台自建项**（issue #46，author=`svc-triage` + `wb::n8n`） | 判 `src::bot`、**不排队**、**零评论**（静默） | `labels=['src::bot','triage','wb::n8n']`；`triage::pending` 不存在；评论数 **0** ✅ |
| T7 | **逃生口** `automation::off` | 带它 ⇒ 队列跳过；撤它 ⇒ 重新入队 | 带 ⇒ `count=0`；撤 ⇒ `count=1`（#46 回队）✅ |
| T8 | **幂等** | 已带 `src::*` ⇒ 不重复分层 | 后续所有标签变更事件均被判 `already-classified` 丢弃（#45/#46 均只打了一次）✅ |
| T9 | **发布态** | `wf-14` 部署即发布 | `versionId == activeVersionId`（部署日志 `激活 -> HTTP 200`）✅ |

## 9. 陷阱（都是实测撞出来的）

| # | 陷阱 | 现象 | 修法 |
|---|---|---|---|
| ① | **GitLab 端点缺端口 ⇒ 502 静默失败** | `bridge_cli.load_server()` 缺了 `GITLAB_URL` 的端口回退（`http://gitlab.local`，宿主 80 无监听），请求被本机代理接走返回 **502 + HTML**；`_gl` 只看到 `ok=False`，业务代码把它当「没有数据」⇒ **队列永远为空**、极难排查 | 端点解析改为「环境变量 > `.secrets/devops.env` > 默认」，且**默认必须带端口**；`gitlab_mcp_server.py` 的默认同步修 |
| ② | **收口必须原子** | 若先加 `triage::done` 再撤 `triage::pending`，中间被中断/重放会留下「既 pending 又 done」脏态 ⇒ 重复分诊 | `_apply_labels` 在**同一 PUT** 内 add+remove |
| ③ | **逃生口必须优先于队列** | 队列若先取后过滤，人已声明「别动」的项仍会被处理 | 过滤在**取数之后立即**做（`op_triage` 队列模式第一件事） |
| ④ | **人类项与机器人项的评论策略不同** | 若 bot 项也留「已受理」说明 ⇒ 平台自己给自己刷屏 | 只有 `src::human` 留说明；`bot`/`agent` 静默（对齐 triage-ops「优先用标签」） |
| ⑤ | **旧别名不能删** | 删 `wb::auto`/`wb::intake` 会让既有看板与存量逻辑失效 | 规范层与别名**同时打**，识别时规范层优先、别名兜底 |

## 10. 怎么用（日常）

```bash
# ① 看队列（模型处理的入口；宿主侧）
python gitlab-workbuddy-bridge/bridge_cli.py --json-file op.json   # {"op":"triage"}

# ② 收口（判定后）
#    {"op":"triage","project":5,"iid":45,"classify":"plan"}
#    需要写评论的场景改用 respond（自带 classify 与同样的收口）

# ③ 页面上怎么区分两类工作项
#    筛选器：src::human        → 人提的（待分诊 / 已分诊）
#            src::bot          → 平台自动建的（告警/审批/晨报）
#            triage::pending   → 还没判的
#            automation::off   → 人声明不要自动化的
```

**看板建议**：按 `src::` 分列（`human` / `bot` / `agent`），`triage::pending` 作为「待处理」
泳道 —— 这样「当前的工作项」（平台自建）与「人的工作项」一眼分开。

## 11. 挂账

| # | 项 | 说明 |
|---|---|---|
| 1 | `triage::needs-model` 尚未实际使用 | 当前规则层能判的只有来源；「需模型」与「待模型」在实践中等价，故先只用 `pending`。等出现「规则能判一部分、剩下的必须模型」的场景再启用 |
| 2 | 既有平台单的 `src::bot` 靠 `wf-14` 兜底补齐 | 存量单（#32–#44 等）只在**再次产生事件**时才会被打上 `src::bot`。若要一次性回填，需跑一次批量脚本（低价值，未做） |
| 3 | 新工作流建单**未**直接带 `src::bot` | 目前靠 `wf-14` 在事件到达时补打（多一次事件往返）。后续新工作流建议建单时直接带 `src::bot` |
| 4 | 分诊队列无优先级排序 | 目前按项目 + 创建时间倒序。若要按「人提的优先于机器人」排序，需在 `triage` op 增加排序键 |
