# 角色身份层设计（Role Identity Layer）

> 状态：**P0 已落地并实测验收**；**P1（编排内移）已落地并端到端验收**（2026-09-25）
> 供给：`config/role-identities.yaml`（目录单一事实源）+ `scripts/provision-role-identities.py`（幂等）
> 编排：`n8n-workflows/`（`wf-11` 角色路由 + `wf-12` 轮询兜底）+ `n8n-workflows/deploy.py`（角色凭据）
> 验收：P0 能力矩阵（见 §6）+ 受保护分支探针（见 §5.3）+ P1 端到端（见 §14）
> 关联：`docs/COMMIT-IDENTITY-DESIGN.md`（提交身份契约）、`docs/N8N-INTEGRATION-PLAN.md`（编排接线）

---

## 0. 结论先行：两个正交病灶

用户指出的「用 root 一个超级账号干完所有事 + 依赖宿主机本地环境」不合理，成立。而且它其实是
**两个必须分开治的病灶**：

| 病灶 | 现状（实测取证） | 为什么不合理 |
|---|---|---|
| **① 身份层：单一把梭** | 实例只有 `root` 一个可用身份（另有 GitLab 自动建的 `GitLabDuo`）；AAS 项目成员只有 `root@Owner`；所有自动化/脚本/桥接共用 root 的全权 PAT | 无角色区分 ⇒ ① 最小权限无从谈起；② 审计无法归因（页面上「谁干的」永远是 root）；③ 一枚 token 泄露 = 实例沦陷 |
| **② 环境层：执行扎在宿主** | `bridge_cli.py` 跑在 Windows 宿主，依赖宿主 Python、宿主路径 `E:\…`、宿主 `.secrets/`，游标存在宿主 `registry.state.json`；而平台内 n8n 的 8 个工作流虽 **实测 8/8 active**，却与 GitLab **一根线都没接上**（项目 hooks = 0，且实例禁止本地 webhook） | 平台能力（n8n / Runner）闲置，真实自动化却绑死在宿主：换机 / 重装 / 宿主关机即失效，且宿主态是「隐形的第二事实源」 |

**最佳方案一句话**：引入一层 **角色身份层** —— 7 个角色级 Service Account（实例级、各持最小 scope 的 PAT）
+ **三层权限叠加**（成员角色 ∩ 分支保护 ∩ CI 门禁）治病灶 ①；把确定性编排与执行**整体搬进平台内**
（n8n + 栈内 GitLab Runner）治病灶 ②；再把角色目录与项目接入抽象成
**配置 + 幂等脚本 + CI 模板**，让「下一个项目」零手工复用。

---

## 1. 被证伪的前提（本方案的立论基础）

一份既有技能文档写着：**「本环境 CE Free 没有 Service Account / Project Access Token，所以只能用标签代替账号」**。
这条结论**已被实测与官方文档双重证伪**，而它正是当年退回「单账号 + 标签」的根因。

| 断言 | 实测 / 文档结论 |
|---|---|
| 「这是 CE，所以没有 Service Account」 | 实例 `/version` → `"enterprise":true`，版本 `19.3.1-jh`（极狐 JH = **EE 代码线**，非 CE 二进制）；`GET /license` → `null` 只说明**能力等同 Free 档**，**「CE 例外」条款不适用** |
| 「Free 档不能用 Service Account」 | Service Account 自 18.11 起在 Free 档 GA（原先的 feature flag 已移除）；`POST /service_accounts` **实测返回 201** |
| 「自管理实例不能用 Project Access Token」 | 自管理实例的 PAT 任意档位可用（Premium+ 的限制只在 GitLab.com/SaaS） |
| 「机器人身份会吃掉许可证席位」 | 实测 SA 的 `using_license_seat = false`、`projects_limit = 0` ⇒ **7 个机器人不消耗任何席位** |

> 配额：Free + Self-Managed = **全实例 100 个 Service Account**（含实例/群组/项目级）。本目录占 7/100。

---

## 2. 目标模型：四层解耦

原来的设计把「职责角色 / 执行身份 / 成员权限 / 工作项归属」揉在一个 root 上。新模型拆成四层，每层各自可替换：

```
① 职责角色  D1  分诊/开发/评审/QA/文档/安全/发布   —— 业务语义，人写的
② 执行身份  D2  svc-<role>  Service Account        —— 机器身份，实例级
③ 成员权限  D3  access_level + 分支保护 + CI 门禁  —— 三层叠加，缺一层就漏
④ 工作项绑定 D4 issue/MR 的标签与指派               —— 标签串联角色与工作项
```

**关键可扩展性决策**：角色身份建在**实例级**（7 个），而不是**每个项目各建一套**（项目 × 角色）。
理由：① 配额可预测（7 vs 项目数×7）；② 审计口径统一（`svc-dev` 就是「开发」这一个机器身份）；
③ 新项目接入只需「把已有的 7 个身份按需加进项目成员」这一步，见 §7。

---

## 3. 角色目录（Role Catalog）

`access_level` 采用 GitLab 新版语义：Guest 10 / Planner 15 / Reporter 20 /
Security Manager 25 / Developer 30 / Maintainer 40 / Owner 50。

| key | 用户名 | 成员角色 | PAT scope | 关键能力 | 标签 | 可全自动 | HITL |
|---|---|---|---|---|---|---|---|
| triage | `svc-triage` | Planner(15) | `api` | 管 issue/里程碑，**不含 push** | `~triage` `~plan` | 是 | — |
| dev | `svc-dev` | Developer(30) | `api` + `write_repository` | 推 `issue-<iid>` 特征分支、建 MR、触发 CI；**受保护分支除外** | `~dev` | 是 | — |
| review | `svc-review` | Reporter(20) | `api` | 读 diff、写评审意见、打 `~needs-review`；**任何分支都推不了** | `~needs-review` | 半自动 | — |
| qa | `svc-qa` | Developer(30) | `api` | 跑/重跑 CI、评论、建子 Issue | `~qa` | 是 | — |
| docs | `svc-docs` | Developer(30) | `api` | Wiki、文档 MR、评论 | `~docs` | 是 | — |
| sec | `svc-sec` | Security Manager(25) | **`read_api`** | 漏洞/审计视图、标合规；**纯只读** | `~sec` | 是 | — |
| release | `svc-release` | **Maintainer(40)** | `api` + `write_repository` | merge MR、打 tag、动保护分支 | `~ops` `~ready-release` | **否** | **是** |

### 3.1 `svc-release` 是全目录唯一高危节点

Maintainer 意味着它能**绕过「main 只收 test 合并」的约定直接推 main**。三重设防：

1. 只对少数确实需要发布的项目授予；
2. **任何 merge / tag / 写 main 的动作一律走既有 `wf-08` HITL 审批闸门**后才由它执行；
3. 保留 `root`（人）作为最后兜底。

若希望更保守，可不建 release SA，main 的合并永远由人手动完成。

### 3.2 `svc-sec` 为什么是纯只读（职责分离）

审计员如果**能写**，就能篡改被审计对象 —— 这是职责分离的基本要求。所以 `svc-sec` 同时被
`read_api`（令牌层）**和** Reporter(20)（成员层）夹住：它发现问题后，**由 `svc-triage` 代开单**。

---

## 4. 权限落地：三层叠加，缺一层就漏

**权限 ≠ 一个 access_level**。实际可执行动作 = 三层交集：

| 层 | 载体 | 管什么 | 本仓库的期望态 |
|---|---|---|---|
| ① 成员角色 | `access_level` | 能碰哪些资源（push / issue / wiki …） | 见 §3 目录 |
| ② 分支保护 | `allowed_to_push` / `allowed_to_merge` | 能碰哪些分支 | develop / test / main 全部 `[40]` |
| ③ CI 门禁 | 项目设置 | 合并能否绕过流水线 | `only_allow_merge_if_pipeline_succeeds = true`、`allow_merge_on_skipped_pipeline = false`、`only_allow_merge_if_all_discussions_are_resolved = true` |

### 4.1 ★ 分支保护白名单必须按「等级」而非「用户名」

GitLab 的 protected branch 白名单按**等级数值**比较，`Maintainer(40)` 白名单会自动包含 `Owner(50)`。
若写成**具体用户列表**，会把 `root` 自己排除 ⇒ **直接锁死三级晋升闭环**（root 再也推不动 develop/test/main）。
本目录统一用 `allowed_to_push: [40]` 这种等级写法。

### 4.2 ★ 收敛某个等级必须用 `_destroy` 定点销毁 + JSON 体

`allowed_to_push[]` / `allowed_to_merge[]` 是**追加**语义：

- 把已存在的等级再提交一次 ⇒ `422 {'message': ['Push access levels access level已经被使用']}`；
- 要**移除**某个等级，必须带该记录的 `id` + `_destroy: true`，且**必须用 JSON 请求体**
  （表单编码表达不了 `{id, _destroy}` 这种嵌套 hash）：

```bash
curl -X PATCH -H "PRIVATE-TOKEN: $PAT" -H "Content-Type: application/json" \
  "$H/api/v4/projects/1/protected_branches/develop" \
  -d '{"allowed_to_push":[{"id":12,"_destroy":true}]}'
```

`scripts/provision-role-identities.py` 的 `harden_branches()` 已按此实现（GET 现状 → 算差集 → 定点销毁增量新增），
所以可以反复执行、结果收敛。

---

## 5. P0 实施记录（2026-09-25，全部为真实 API 操作）

### 5.1 身份与令牌

| 步骤 | 动作 | 结果 |
|---|---|---|
| 1 | `GET /service_accounts` | `200 []`（端点可用） |
| 2 | `POST /service_accounts {name,username}` | **`201`** ⇒ A1 主方案成立，**无需降级到 Project Access Token** |
| 3 | 供给脚本 `--apply --project 1` | 7 个 SA（id 3–9）+ 7 枚 PAT + 7 条项目成员关系全部落地 |
| 4 | 幂等复跑（第 2 次） | 全部 `EXISTS`，**未重复签发令牌**（令牌明文只在创建时返回一次，故已存在的有效令牌不重建） |

实例能力实测：SA 的 `bot=true`、`external=true`、`using_license_seat=false`；
`commit_email` 形如 `service_account_<md5>@noreply.gitlab.local` —— 这是 §8 提交身份契约的 join key。
`Security Manager(25)` **实测被实例接受**，原设计预留的「Free 档降级到 Reporter」路径未触发。

### 5.2 受保护分支收敛

| 分支 | 收敛前 | 收敛后 |
|---|---|---|
| develop | push `[30,40]` merge `[30,40]` | **push `[40]` merge `[40]`** |
| test | push `[30,40]` merge `[30,40]` | **push `[40]` merge `[40]`** |
| main | push `[40]` merge `[40]` | 不变（原已正确） |

> 收敛前 Developer(30) 能绕过 MR 直接推 develop/test ⇒ 特征分支模型形同虚设。
> 收敛前已确认 **CI 中无任何 `git push`** ⇒ 收紧不会打断流水线。

### 5.3 ★ 权限边界的实测证据（零副作用探针）

**第一版探针是错的**，记录在此以免重蹈：用「把非后裔提交推到受保护分支」探测时，看到的是
`! [rejected] (non-fast-forward)` —— 那是 **git 客户端本地判定**，根本没发到服务端，
受保护分支检查压根没被触发，于是所有人都显示「ALLOW」。

**正确的探针**：建一个**一次性受保护分支**（保护规则与 develop 完全相同），让各身份尝试一次
**合法快进推送** —— 被拒则返回服务端 `not allowed to push` 且无副作用；被允许最多推进这个随即删除的分支。

实测结果（`rbac-probe`，push 白名单 = Maintainers/40）：

| 身份 | 受保护分支 push | 结论 |
|---|---|---|
| `root` (Owner 50) | **ALLOW** | Owner ⊆ Maintainer(40) 白名单 ⇒ **root 未被锁死**（另用分支 sha 精确比对二次确证） |
| `svc-release` (Maintainer 40) | **ALLOW** | 发布角色确实能动保护分支 |
| `svc-dev` / `svc-qa` / `svc-docs` (Developer 30) | **DENY** | ★ 第 ② 层生效 |
| `svc-review` (Reporter 20) | **DENY** | |
| `svc-triage` (Planner 15) | **DENY** | |
| `svc-sec` (SecMgr 25) | **403** `You are not allowed to upload code` | 在**更早的令牌层**就被 `read_api` 挡住 |

**再用非保护分支隔离出第 ① 层**（把分支保护这个变量排除掉）：

| 身份 | 非保护分支 push | 含义 |
|---|---|---|
| `svc-dev` / `svc-qa` (Developer 30) | **ALLOW** | 特征分支流程可用 ⇒ 开发角色没被废 |
| `svc-review` (Reporter 20) | **DENY** | ★ 第 ① 层生效 |
| `svc-triage` (Planner 15) | **DENY** | |
| `svc-sec` (SecMgr 25) | **DENY** | |

**两层各自独立生效**，这正好是「缺一层就漏」的反证：
少了分支保护，Developer 就能直推 develop；少了成员角色，Reporter 就能推特征分支。

### 5.4 ★ 切断一道真实旁门（群组共享）

排查中发现 AAS **被群组共享**给 `aas-developers(12)` 与 `aas-testers(13)`，**等级都是 Developer(30)**：

```
"shared_with_groups": [
  {"group_id": 12, "group_full_path": "aas-developers", "group_access_level": 30},
  {"group_id": 13, "group_full_path": "aas-testers",    "group_access_level": 30}
]
```

含义：**任何人被加进这两个群组就立即获得 AAS 的 Developer 权限，完全绕过项目成员名单**。
这是「单账号 + 标签」时代半成品角色群组的遗留。

处置：unshare 两个群组（`DELETE /projects/1/share/{12,13}` → `204`，复核 `shared_with_groups: []`）
⇒ 再删除两个空壳群组（已核实成员仅 root、无自有项目、无子群）。

> ★ 值得记住的一点：**正因为第 ② 层已先收敛到 `[40]`，这道旁门最多只能推特征分支，无法直推 develop/test。**
> 如果先没做分支保护收敛，这道旁门就是一条直通 develop 的后门 —— 这是三层叠加价值的现场证明。

### 5.5 收尾：校正文档与配置漂移

| 对象 | 漂移 | 处置 |
|---|---|---|
| `gitlab-workbuddy-bridge/registry.json` | 5 个项目的 `gitlab_project_id` 全是**退役世代**的值（AAS 9→1、swisseph 10→2、ZM 12→3、devops-infra 11→5）；`web_url` 带已不存在的 `/o/default/` 前缀；保留了 2 个当前实例上**不存在**的测试项目却仍标 `active`；★ 旧值 `id=9` 在当前世代已是**用户 `svc-release`** 的 id（非项目），按旧值路由会打到非预期对象 | 按运行实例逐条校正；移除 2 条幽灵条目；写入 `_meta.project_id_remap` 留痕 |
| `.secrets/PLATFORM-CREDENTIALS.md` | root PAT 的 scope 只记了 `api`（实为 4 项）；n8n 工作流记「均未激活」（实测 **8/8 active**） | 校正，并新增 §2.4 角色身份层总表 |
| 实例群组 | `aas-developers(12)` / `aas-testers(13)` 空壳 + 旁门共享 | unshare + 删除（见 §5.4） |

---

## 6. 可复跑的验收矩阵

`provision-role-identities.py` 是**幂等供给器**；验收靠两张表（§5.3 的推送矩阵 + 下表的能力矩阵）。
能力矩阵实测（`GET /projects/1/repository/...` 等真实调用）：

| 身份 | 读仓库 | 评论 | 建 Issue | 写操作 |
|---|---|---|---|---|
| `root` | OK | OK | OK | OK |
| `svc-triage` | OK | OK | OK | 受成员层限制 |
| `svc-dev` | OK | OK | OK | 可推非保护分支 |
| `svc-review` | OK | OK | OK | **不能 push** |
| `svc-qa` | OK | OK | OK | 可推非保护分支 |
| `svc-docs` | OK | OK | OK | 可推非保护分支 |
| `svc-sec` | OK | **403** | **403** | **全 403（只读）** |
| `svc-release` | OK | OK | OK | Maintainer 全权 |

> 注：本轮 Planner(15) **实测可以读仓库** —— 与「Planner 看不到代码」的理论预期不同。
> 这是该版本的行为事实，若将来要求分诊角色不可读代码，需改用 Guest(10) 或另设约束。
>
> ★ **P1 补充实测（能力边界，2026-09-25）**：所有角色都能读仓库 / branches / pipelines /
> issues / MRs；但 **`GET /projects/:id?statistics=true` 要求成员等级 ≥ Reporter(20)** ——
> `svc-triage`(Planner 15) 的响应**根本没有 `statistics` 键**（不是零值，是缺键）；
> 仓库的 `storage_size` / `job_artifacts_size` 还需更高等级。故 `wf-07` 存储巡检的
> `statistics=true` 取数**必须走 ops 凭据（`svc-qa`，Developer 30）**，不能用分诊身份。
> 写侧边界同 §5.3：`svc-triage` 实测可建 issue(`201`) / 评论(`201`) / 加标签(`200`)，author 回显 `svc-triage`。

---

## 7. 通用化：让「下一个项目」零手工

新增项目接入只做三件事（都可脚本化）：

1. `config/role-identities.yaml` 里**不需要改** —— 角色目录是实例级、跨项目复用的；
2. 跑 `python scripts/provision-role-identities.py --apply --project <id> [--harden-branches]`
   ⇒ 按需把已存在的 7 个身份加入新项目，并收敛其受保护分支；
3. 若该项目需要 CI 门禁，套用共享 CI 模板（`ci-templates`）而不是各写一份。

设计上刻意**不为每个项目新建身份**，因此接入成本是「加成员 + 收敛分支」这两个幂等动作，
而不是「再建 7 个账号 + 再签 7 枚令牌」。

---

## 8. 与提交身份契约的衔接

`docs/COMMIT-IDENTITY-DESIGN.md` 定了 L3 归因口径：**邮箱是唯一的 join key**。
本次落地的 7 个 SA 各自带一个系统生成的 noreply 邮箱（见 `.secrets/role-identities.env` 的
`SVC_*_COMMIT_EMAIL`），机器人提交时用对应邮箱，即可把「谁提交的」精确归因到角色。

★ 但要注意两条**结构性限制**：

1. 机器人身份只在 **GitLab** 上有邮箱 ⇒ **cnb / atomgit 两个镜像端不认识这些身份**，
   三端镜像推送仍必须用各自的独立凭据（不走角色身份层）。
2. 因此「角色身份层」的适用范围是 **GitLab 侧的工作项与代码操作**，
   三端镜像同步属于**平台管理面**，继续用管理凭据。

---

## 9. 落地路线（建议分四期）

| 期 | 内容 | 状态 |
|---|---|---|
| **P0** | **身份与权限**：7 个 SA + 最小 scope PAT + 三层权限叠加 + 旁门清理 | ✅ **已完成并验收**（§5、§6） |
| **P1** | **编排内移**：n8n 与 GitLab 接线（webhook 加速 + 轮询兜底双轨），角色 PAT 按角色分设凭据；把宿主 `bridge_cli.py` 的**确定性部分**搬进平台内 | ✅ **已完成并验收**（§14） |
| P2 | **通用化**：`roles.yaml` + 幂等接入脚本 + `ci-templates`，新项目零手工；补齐 registry 未登记项目 | 部分（供给器已可复用） |
| **P3** | **发布角色自动化**：`svc-release` 接 `wf-08` HITL 闸门后承担 merge/tag | ✅ **已完成并验收**（§15） |

---

## 10. 风险与挂账

| # | 风险 | 说明 / 缓解 |
|---|---|---|
| R1 | **经典 PAT scope 粒度粗** | `api` 几乎等于「该用户在其成员身份内的一切读写」。细粒度令牌自 19.2 起 GA 但 **REST API 无创建入口**（`user_tokens` 不接受 `granular`，4 条候选路由全 404），只能走 UI ⇒ 当前**只能靠成员层 + 分支层**做最小权限。若日后开放 API，可把 6 枚 `api` 收窄到资源级 |
| R2 | **Free 档无 Approval Rules** | 所以 `svc-release` 的 merge 没有平台内第二道门 ⇒ 必须靠外部 HITL（`wf-08`）兜。`approvals_before_merge = null` 已实测确认。**P3 已把这道门落地成机制**（§15）：只有**人类审批人**评论 `/wb-approve` 后，`wf-13` 才以 `svc-release` 执行 merge/tag；机器人身份（`svc-*`）一律无审批权 |
| R3 | **`svc-release` 权限过大** | 缓解见 §3.1：限项目、必经 HITL、root 兜底；或干脆不建（见 §9 P3 可暂缓）。**P3 已把「必经 HITL」变成可机读的约束**：`__CRED_GITLAB_RELEASE__` 在**全仓只出现在 `wf-13` 的 2 个节点**（`合并 MR` / `打标签`），其余一律走 triage 最小权限（§15.3） |
| R4 | **宿主态仍是第二事实源** | **P1 已消除确定性编排的宿主依赖**（§14）：issue 分诊 / 角色路由 / CI 失败建单 / 轮询补漏均在 n8n 内闭环。**残留**：`bridge_cli.py` 仍承担「非确定性」部分（LLM 分诊、WorkBuddy 消费待处理态）与 registry 游标 ⇒ 宿主仍存在，但不再是唯一执行路径 |
| R5 | **Planner 实测可读仓库** | 见 §6 注。若需更严，改用 Guest(10) 或加约束 |
| R6 | **SA 是 `external: true`** | 服务账号不占席位、也不能建项目/群组（`projects_limit=0`）⇒ 不能用它们做「项目创建」类操作，那属平台管理面 |
| R7 | **DELETE 分支的返回码回显不一致（低）** | 清理探针时曾观察到「回显 404 但实际生效」。受控重测中 204/404 与文档一致，未能复现 ⇒ 判定为回显异常而非平台行为；已用分支全表 + Events API 双重确认终态 |

---

## 11. 待拍板的决策点（记录当时的选项）

| # | 决策 | 选定 | 依据 |
|---|---|---|---|
| A | 身份载体 | **A1 角色级 Service Account ×7（实例级）** | `POST /service_accounts` 实测 201，主方案成立；配额 7/100 |
| B | 入站通道 | **B1 webhook 加速 + 轮询兜底（双轨）** | 与既有 S7 决议一致；属 P1 |
| C | 发布自动化程度 | **C1 建 `svc-release`，但 merge/tag 一律经 HITL** | Free 档无 Approval Rules，不能给全自动 |
| D | 首期范围 | **D1 先做 P0，验收后再谈 P1** | 变更面最小，收益最直接 |

---

## 12. 变更记录

| 时间 | 变更 |
|---|---|
| 2026-09-25 | P0 落地并验收：7 个 SA + 7 枚 PAT；三层权限叠加；受保护分支收敛 `[30,40]`→`[40]`；切断群组旁门；校正 registry.json / PLATFORM-CREDENTIALS.md 漂移；新增 `config/role-identities.yaml` 与 `scripts/provision-role-identities.py` |
| 2026-09-25 | 补齐 §4 第 ③ 层在本仓的落点：`devops-infra` 原先无 `.gitlab-ci.yml` ⇒ 新建晋升门禁（见 §13 与 OPS-GUIDE §4.31）；顺带修掉两处 git 层面缺陷（孤立 CR 致文档变二进制、本地/CI 行尾判据不齐），并新增口令指纹棘轮 |
| 2026-09-25 | **首次走完三级晋升**：`develop`(#125 dev) → `test`(#126 test) → MR !1 (#127 prod) → `main`(#128 prod) 四段全绿；`merge_commit_sha=af11eeb4`；三端逐位一致。§13 新增 13.6/13.7 记录实证与可复制性（见 EXPERIENCE-LOG E47） |
| 2026-09-25 | **P1 编排内移落地并端到端验收**：n8n 8 工作流凭据由 root 全权 PAT 切换为 **按角色分设的角色 PAT**；新增 `wf-11`（Issue 角色路由）+ `wf-12`（轮询兜底双轨）；GitLab 入站接线（`allow_local_requests...=true` + 项目 hooks ×2）；`deploy.py` 增角色凭据体系与 `--prune-legacy-cred`。新增 §14 实施记录（含 4 类陷阱与实测证据） |
| 2026-09-25 | **P3 发布角色自动化落地并端到端验收**：`wf-08` 审批单写入**机读动作块**；新增 `wf-13`（审批消费与发布执行器，21 节点）——人类 `/wb-approve` 后由 `svc-release` 执行 `merge_mr` / `create_tag`；GitLab 增第 3 条 hook（`note_events`）；`deploy.py` 增 release 凭据与 `__APPROVERS__` 白名单占位。§9 P3 → ✅；新增 §15 实施记录（含 5 类陷阱与 8/8 验收证据） |
| 2026-09-25 | **P3 判据对齐完成**：以 P3 自身功能分支走完整三级晋升，GitLab 侧 MR `!31`/`!32`/`!33` 的 `merged_by` **全为 `svc-release`**（非 root）；每级两条流水线全绿（MR `#194`/`#196`/`#198` + 合并后分支 `#195`/`#197`/`#199`）；三端 `develop`/`test`/`main` **树全等 `b2936412`**（commit SHA 三端各异 ⇒ 保真判据统一为树一致）。§15.6 回填实测证据（见 EXPERIENCE-LOG E52） |
| 2026-09-25 | **P3 可复制性验证 + 验收产物清理**：P3 取证文档的回填本身再走一遍同样流程（`docs/p3-evidence-backfill` → MR `!34`/`!35`/`!36`，均 `merged_by=svc-release`；流水线 `#201`–`#206` 全绿；三端树 `de004755`）。删除测试 tag `v0.0.0-p3test`；10 张审批单关单归档（不删除，作审计痕迹）。新增残留：审批单执行后不自动关单（v2 一行可修） |

---

## 13. 晋升门禁：devops-infra 的 CI（2026-09-25）

### 13.1 为什么必须补

本仓原先**只有 `main` 一个分支、没有 `.gitlab-ci.yml`**。直接后果是：§4 里第 ③ 层
「CI 门禁」在 `devops-infra` 上是**空转**的，「develop→test→main 每级流水线必过」这条
发布铁律在此仓无门禁可依。故 P0 收尾时补齐 —— 否则「三层叠加」的说法在本仓只成立两层。

### 13.2 三段流水线：档位 = 检查强度（逐级包含）

| job | 适用分支 | 档位 | 检查内容 |
|---|---|---|---|
| `lint_syntax` | 所有分支 | dev | 行尾 / YAML / JSON / Python / Shell / PowerShell |
| `govern_standard` | `test`、`main`（及以二者为目标的 MR） | test | + 敏感信息 / 角色目录 schema / 条目编号唯一性 / 必需文件完整性 |
| `strict_release` | `main`（及以 `main` 为目标的 MR） | prod | + 文档相对链接；非 soft 告警升级为失败 |

### 13.3 三条设计原则

1. **纯离线、零凭据**。门禁不调 GitLab API、不读 CI 变量里的令牌。若把 admin PAT 放进
   项目 CI 变量，任何一个 job（包括未来由自动化提交触发的 job）都能读到它 —— 那等于把
   §3、§4 刚挣来的最小权限成果原样还回去。实盘验收（`verify-role-identities.py`）继续
   留在宿主侧按需执行。
2. **判据必须与 CI 对齐，否则本地结论不可信**。本仓实测过一类「本地红 / CI 绿」：8 个
   `.sh` 在本地 `bash -n` 报 `$'do\r'`，但索引 blob 是干净的 LF（Windows 工作区残留 CRLF，
   git 的 clean filter 会归一化，故 `git status` 也显示干净）。修法是对**归一化后的副本**
   跑判据，使本机复跑与 CI 同结论 —— 「本机可复跑」是 trust-but-verify 的前提。
3. **对存量只可见化，对新增才硬挡（棘轮 / ratchet）**。全硬挡会因历史欠账让门禁永久红，
   全软挡又失去「堵住扩散」的意义，两者都会让门禁失去公信力。故：既有的明文口令只以
   `sha256[:16] + 长度` 入库（`config/ci-lint-secret-fingerprints.txt`），存量位置由
   `config/ci-lint-secret-baseline.txt` 冻结为 WARN；**同一口令出现在新位置则 FAIL**。

### 13.4 一次「测量后决定不做」

曾考虑把「文档里反引号路径是否存在」也做成门禁（本仓文档习惯用反引号而非 markdown 链接，
markdown 相对链接全仓只有 4 条，该检查近乎装饰）。实测 135 条反引号路径引用：117 条可解析、
18 条不可解析。逐条判读后确认那 18 条绝大多数是**历史档案里的旧路径**（EXPERIENCE-LOG
记录当时的脚本，本就该保留）、**通配符**（`n8n-workflows/wf-0*.json`）、或**跨仓库引用**
（`scripts/gen-gitlab-ci.py` 属 AAS、`config/targets.yml` 属 ZZM）。把它做成门禁会产生
18 条**错误的**红灯。结论：**不做**，并把测量与理由留档 —— 一条错误的门禁比没有门禁更糟，
因为它会训练出「红灯先绕过」的习惯。

### 13.5 门禁建立时抓出的真实缺陷

| 缺陷 | 判据 | 处置 |
|---|---|---|
| `docs/EXPERIENCE-LOG.md`(28) 与 `docs/OPS-GUIDE.md`(1) 混入**孤立 CR** ⇒ 被 git 判为二进制，**无法 diff / 无法合并**；其中 2 处系转义 `\r` 吃掉了 `run_in_background` 的前导 `r`（语义已错） | 孤立 CR / CRLF ⇒ FAIL | 按语义分派修复（27 删 + 2 还原 r）；`.gitattributes` 补齐 `*.md/*.yml/*.yaml/*.json/*.rb eol=lf`、`*.ps1 eol=crlf` |
| 11 处**明文口令**散布在 `README.md` / `bootstrap.ps1` / `docs/*.md` / `provisioning/*.sh` / `gitlab-workbuddy-bridge/README.md` | 指纹命中 + 棘轮 | 全部登记为存量（WARN）；**P1 治理项**，收敛方式见下 |
| `docs/EXPERIENCE-LOG.md` 条目编号 **E31 重复** | 条目编号唯一性 | 保留原样（历史档案不做破坏性重编），由门禁持续可见化 |

**P1 收敛方式**（口令类存量）：把这几处改为「引用 `.secrets/` 里的值」或「从环境变量读、
不设默认值」，而不是把口令写进文档与脚本。以 `provisioning/gitlab.sh` 为例，现状形如
`ROOT_PW="${GITLAB_ROOT_PASSWORD:-<硬编码默认口令>}"` —— **默认值本身就是泄漏面**，应改为
「缺变量即报错退出」。每修一处，从基线清单删掉对应行；**清单删空即代表本仓零明文口令存量**。

> 注：本节的示例已刻意写成占位符。第一版草稿把该行原样照抄，结果**门禁当场把这次修改
> 判为「新增明文位置」而 FAIL** —— 棘轮机制按预期工作了（见 §13.3 第 3 条）。

### 13.6 首次正式晋升的实测证据（2026-09-25）

本仓此前只有 `main` 单分支，第 ③ 层（合并门禁）虽在项目设置里开着，但严格说**唯一分支上的
合并门禁是半装饰性的** —— 没有任何一条 MR 会经过它。补齐 develop/test 后，「每级流水线必过」
才第一次真正生效。四段流水线全部 success：

| 流水线 | ref | 档位 | job | 结果 |
|---|---|---|---|---|
| #125 | `develop` | dev | `lint_syntax` | success |
| #126 | `test` | test | `lint_syntax` + `govern_standard` | success |
| #127 | `refs/merge-requests/1/head` | **prod**（MR 按**目标**分支取档） | 三 job | success |
| #128 | `main` | prod | 12.2s / 13.7s / 9.7s | success |

MR !1（`test → main`）以 `sha=671f1ea1...` 合并，产出 `merge_commit_sha=af11eeb4...`。
三端 `ls-remote` 终态完全一致：

| 变体 | `develop` | `test` | `main` |
|---|---|---|---|
| gitlab | `671f1ea1ca11` | `671f1ea1ca11` | `af11eeb48df5` |
| cnb | `671f1ea1ca11` | `671f1ea1ca11` | `af11eeb48df5` |
| atomgit | `671f1ea1ca11` | `671f1ea1ca11` | `af11eeb48df5` |

两处流程细节值得记：

1. **MR 标题带 `Draft:` 前缀会导致合并被拒**（`detailed_merge_status=draft_status`）。我第一版
   标题写了 `Draft: 晋升 test -> main`，PUT merge 直接被挡；去掉前缀后一次通过。Draft 是「防误合」
   闸门，与 CI 门禁叠加 —— 这不是故障，是设计。
2. **推送 `main` 前必须先 `git fetch gitlab main:main`**。本地 `main` 停在合并前的 `a945c41`，
   若直接 `git push cnb main` 会把 cnb 的 `main` **回退**到旧提交。这正是「合并发生在服务端、
   本地工作区不知情」的典型陷阱 —— 服务端合并类操作之后，第一件事永远是**回本地同步**。

### 13.7 门禁的可复制性

`scripts/tools/ci_lint.py` 是**纯标准库**实现（`python3` 即可跑，pyyaml 缺失时自动降级为结构
校验），`.gitlab-ci.yml` 只依赖共享底座 `base-ubuntu-22.04`。因此「下一个新仓要门禁」的动作是：
复制这两个文件 → 按需裁剪检查段 → 把仓位名称表改掉。已按此模式服务于本仓（管理面仓）与
AAS（业务仓）两条不同性质的仓。

---

## 14. P1 实施记录：编排内移（2026-09-25，全部为真实 API 操作）

P1 解决的是 §0 的**病灶 ②**：确定性编排扎在宿主 `bridge_cli.py`，平台内 n8n 与 GitLab 一根线
都没接。目标（§9 P1）原话：「n8n 与 GitLab 接线（webhook 加速 + 轮询兜底双轨），把宿主
`bridge_cli.py` 的确定性部分搬进平台内」。

### 14.1 改动前状态（侦察结论，2026-09-25）

| 项 | 实测 |
|---|---|
| n8n 工作流 | 8/8 **active**，但 3 枚凭据（`GitLab PAT (n8n)` 等）**全部指向 root 全权 PAT**，且被 8 个工作流**全部引用** |
| GitLab 入站 | `allow_local_requests_from_web_hooks_and_services=false`（本地 webhook 被禁）；**项目 5 hooks = 0** ⇒ 一根线都没接 |
| 角色 PAT | 7 枚全存活（`GET /user` 逐枚 200，`bot=true`） |
| 项目成员 | 项目 1/5 均已挂全部 7 个 SA |

### 14.2 四步落地

| 步 | 动作 | 结果 |
|---|---|---|
| **① 角色凭据入 n8n** | `deploy.py` 新增 `ROLE_CREDENTIALS`（4 枚）：`triage`/`dev`/`review`/`ops`（ops 复用 `svc-qa` 令牌）+ `webhook`（`X-Gitlab-Token` 校验） | 5 枚新凭据创建；原 root 凭据 `GitLab PAT (n8n)` 从 `CREDENTIALS` 字典**移除**，`__CRED_GITLAB_HEADER__` 占位符改为 `SystemExit`（漏改即报错） |
| **② 工作流凭据按角色归位** | 8 个 JSON 的 `"httpHeaderAuth"` 占位符全量迁移（27 处）：**分诊类 → triage**（wf-01/02/06/08/10）、**ops 类 → ops**（wf-04/05/07） | 0 处 root 残留；分诊以 `svc-triage` 身份建单，运维取数以 `svc-qa` 身份 |
| **③ GitLab 侧接线** | 实例设 `allow_local_requests_from_web_hooks_and_services=true`；项目 5 建 2 条 hook（`n8n-issue-router` issues_events、`n8n-pipeline-relay` pipeline_events），均 `token_present=true`、`alert_status=executable` | GitLab 测试投递 → n8n 执行 `905`(wf-11)/`906`(wf-02) 均 `mode=webhook` success 且零副作用 |
| **④ 双轨工作流** | 新增 `wf-11`（webhook 加速，13 节点）+ `wf-12`（轮询兜底，9 节点） | 均 HTTP 200 + 已发布；见 §14.3 |

### 14.3 双轨设计：webhook 加速 + 轮询兜底

**webhook 轨（`wf-11`，事件驱动，秒级）**：`GitLab Issue 事件`(headerAuth 校验) →
`归一化`(Code 判定 `shouldRoute`) → `需要路由?`(IF) → 顺序链：

```
分诊打标(PUT add wb::n8n,triage,wb::n8n-routed + remove new)   ← TRIAGE 凭据
 → 分诊评论(POST note)                                          ← TRIAGE
 → 查分支/建分支(ref=develop)                                    ← DEV
 → 查 MR/建 MR(Draft:, labels=dev,needs-review, remove_source_branch=true) ← DEV
 → 评审评论(POST MR note)                                        ← REVIEW
 → 推进标签(PUT add dev)                                         ← TRIAGE
```

`归一化` 的 `shouldRoute` 判定（防误触 / 防回环）：
`!iid → no-iid` / `action ∉ {open,reopen,update} → action=X` / `labels 不含 new → missing-label:new` /
`labels 含 wb::n8n-routed → already-routed`。

**轮询轨（`wf-12`，兜底，10 分钟）**：两分支并行 ——
分支 A 查 `labels=new` 的 issue（跳过已 `wb::n8n-routed`）→ 合成 Event Hook body → POST 回 `wf-11` 的 webhook；
分支 B 查近 11 分钟 `status=failed` 的流水线 → 合成 Pipeline Hook body → 查重 → POST 回 `wf-02` 的 webhook。
**关键设计**：轮询不重写业务逻辑，只**合成与真实 webhook 同形的事件体再投喂**——两条轨道共用同一套下游链路，
不存在「webhook 版逻辑」与「轮询版逻辑」两份真相。

### 14.4 ★ 四类陷阱（都是真金白银换来的）

**陷阱 1：n8n 2.39.6 是「版本化发布」，PUT 只写草稿。**

`PUT /api/v1/workflows/:id` 写入的是**草稿**（`versionId`），**运行中的是 `activeVersionId`**。
只 PUT 不发布 ⇒ 库里看到新 JSON、跑起来还是旧版。Public API 的 `POST /:id/activate` 需
`workflow:activate` scope（旧 key 缺 ⇒ `403 insufficient_api_key_scope`，提示 "saved as a draft"）。
**真正的发布入口**是内部 REST：`POST /rest/workflows/:id/activate` body `{"versionId":"<新versionId>"}`
→ 200，`versionId` 追平 `activeVersionId`。（`/{id}/publish` 端点**不存在**，404。）
**自查**：部署后必须核对每个工作流 `versionId == activeVersionId`。

**陷阱 2：n8n API Key 的 scope 可改，且**明文值不变**。**

补 scope 走内部 `PATCH /rest/api-keys/<id>` body `{label, scopes:[...]}` → 200，**key 的明文值不变**
（只需改 scope，不必换 key、不必改 `.secrets/n8n_api_key.txt`）。原 `workbuddy-deploy`
（id `HHFu0zegsjqSr7Nj`）缺 `workflow:activate`，已补齐。

**陷阱 3：GitLab webhook 事件字段名是复数。**

是 **`issues_events`**，**不是** `issue_events`。同理 `pipeline_events` / `push_events` /
`merge_requests_events` / `confidential_issues_events`。写单数会**静默不生效**（PUT 返回 200 但事件不投递）。
修法：`PUT /projects/5/hooks/1 {"issues_events":"true","confidential_issues_events":"true"}`。

**陷阱 4：分诊链路的「撤回触发标签」必须**前置**，否则自激循环。**

第一版 `wf-11` 把「撤 `new` 标签」放在链路**末端**（分诊评论之后）。后果：`new` 标签在整个链路跑完
才被撤销，而每一次标签更新又会**再触发一次** issue webhook ⇒ 实测 **#19 收到 4 条重复分诊评论**。
修法：把 `分诊打标` 提到 `分诊评论` **之前**，并**同一步**同时 `remove_labels:"new"` +
`add_labels`（含 `wb::n8n-routed`，幂等哨兵）。重测后评论**恰好 1 条**。

### 14.5 端到端验收（三条路径全绿）

| 验收 | 路径 | 证据 |
|---|---|---|
| **Test W** | webhook 路径 | 建 #20（带 `new`）→ 自动闭环：分诊评论**恰好 1 条**（author=`svc-triage`）、标签 → `['dev','triage','wb::n8n','wb::n8n-routed']`（`new` 已撤）、MR !23（author=`svc-dev`） |
| **Test P1** | 轮询补漏 | 临时关 issue hook → 建 #21 → 14s **零动作**（labels 仅 `['new']`，证明 webhook 确已断）→ 手动跑 `wf-12`(exec 928) → #21 闭环补齐；hook 已恢复 |
| **Test P2** | 轮询 CI 建单 | 关 #18 → 手动跑 `wf-12`(exec 932) → 新单 **#22**（author=`svc-triage`，labels `wb-type::bug,wb::n8n`），正文指向 **pipeline 177 / probe/mr-empty** ⇒ **决定性证明由轮询数据驱动**（非人工写入） |

**身份链证据（一条完整闭环的四个角色）**：
`#19`(author=root 建单) → 分诊评论(author=**svc-triage**) → 分支 `issue-19`(commit `98dc4b7`) →
MR **!22**(author=**svc-dev**, draft, labels `dev,needs-review,wb::n8n`) →
评审评论(author=**svc-review**) → pipeline 178 success；另 `#18` 由 `wf-02` 以 **svc-triage** 身份建。

> 清理：验收产物（#18/#20/#21/#22、MR !23/!24、分支 issue-20/issue-21）已删；
> 保留 **#19 + !22 + branch issue-19** 作代表性证据链，另留真实漂移告警 #16。

### 14.6 验收通过判据（§9 P1 原文）

> 「真实建一条 Issue → 自动分诊（author=svc-triage）→ 产生 MR（author=svc-dev）→ 评论（svc-review）；
> pipeline 失败时 n8n 仍能建单（webhook 与轮询各验证一次）」

| 判据 | 结果 |
|---|---|
| 真实 Issue → 自动分诊 author=svc-triage | ✅ Test W / Test P1 |
| 产生 MR author=svc-dev | ✅ !22 / !23 |
| 评论 author=svc-review（且分诊评论 svc-triage） | ✅ |
| pipeline 失败时仍能建单（webhook 一次 + 轮询一次） | ✅ `wf-02` 建 #18（webhook）；`wf-12` 建 #22（轮询） |

### 14.7 收尾与挂账

- `deploy.py` 新增 `--prune-legacy-cred`：**扫全部工作流的节点引用后再决定删除** root 凭据
  （有引用即拒绝，无则删除）—— 这是「确认无工作流再引用」的机读化落实，避免手动漏判。
  ★ 实测发现它必须走**内部 REST**（`/rest/credentials/:id`）：n8n **Public API 不支持 DELETE 凭据**
  （`DELETE /api/v1/credentials/:id` → `405 DELETE method not allowed`）；登录凭据读
  `.secrets/n8n_account.txt`。且该动作是**独立短路**动作，不再顺带全量重部署工作流。
  执行结果：旧 root 凭据已删，复核仅剩 **7 枚**（triage/dev/review/ops + webhook + atomgit + cnb）。
- 残留（非本轮）：`bridge_cli.py` 的**非确定性**部分（LLM 分诊 / registry 游标）仍留在宿主（R4）；
  P2 通用化未启动。（P3 见 §15。）

---

## 15. P3 实施记录：发布角色自动化（2026-09-25，全部为真实 API 操作）

> 目标（§9 P3 原文）：**`svc-release` 接 `wf-08` HITL 闸门后承担 merge / tag**。
> 判据：merge / tag 这类高危动作**不经人批准绝不发生**，且执行身份可归因到 `svc-release`。

### 15.1 改动前的结构性缺口

`wf-08` 建成时只承担「建审批工单 + 挂起 30 分钟 + 超时催办」，其节点注释明写
「真正的执行由 WorkBuddy 承担」—— **它从不检测批准、也从不执行**。所以 P0 里
`svc-release` 只是个「建好了但没人用」的身份，§3.1 的「必经 HITL」停留在**纪律层**。
P3 补的就是这一段：把「放行 → 执行」的**确定性部分**搬进平台内。

### 15.2 设计：两条工作流分工

| 工作流 | 触发 | 职责 |
|---|---|---|
| `wf-08`（改造） | webhook `wb-approval` | 建审批工单；把 `{kind,target,remove_source}` 以 **HTML 注释机读块** `<!-- wb-action: {...} -->` 写进描述（渲染后不可见）；挂起 30 分钟 + 超时催办 |
| `wf-13`（新建，21 节点） | webhook `gitlab-release-approval` ← GitLab **Note Hook** | 解析人类审批意见 → 幂等守卫 → 分支到 拒绝 / 合并 MR / 打 tag → 结果与终态标签写回工单 |

主链：`审批意见事件 → 归一化审批意见 → 可用审批? → 读审批单 → 判定与计划 → 应处理?
→ 是拒绝? →〔标记已拒绝 → 汇总：已拒绝〕/〔标记已批准 → 动作类型=merge_mr?
→〔查 MR → 可合并? → 合并 MR → 汇总：合并〕/〔动作类型=create_tag? → 打标签 → 汇总：已打标〕
/〔汇总：不支持〕〕→ 结果落库`。

**授权模型（HITL 的核心）**：只有 `.secrets/approvers.txt` 白名单内**人类账号**
（本平台 = `root`）的评论算数；`svc-*` 机器人身份**一律无审批权** —— 否则 n8n 自己的
回评就能批准自己的动作，HITL 沦为摆设。

**幂等闸 = `approval::pending` 标签**：批准/拒绝的瞬间该标签被替换，故 GitLab 重投、
n8n 重放、人工重复评论都被自然挡住，发布动作不会重复执行。若前置校验未过
（MR 非 `opened` / 流水线未绿 / 有未决讨论），标签**退回 `approval::pending`** 并记
`release::blocked` ⇒ 解决后重新 `/wb-approve` 即可重试。

**★ 删源由「源分支性质」派生，不盲信请求参数**：
`should_remove_source_branch = ['develop','test','main'].indexOf(source_branch) === -1`
—— 固定分支（晋升 MR 的源）永远 `false`。这是 OPS-GUIDE「删源必须按源分支性质区分」的
机读化：把「本轮会不会删掉 develop/test/main」从人的记忆变成代码。

### 15.3 最小权限：RELEASE 凭据只出现在 2 个节点

`__CRED_GITLAB_RELEASE__`（Maintainer 40）在全仓的分布：

| 节点 | 用途 |
|---|---|
| `wf-13 / 合并 MR（svc-release）` | 全仓唯一能做 merge 的地方 |
| `wf-13 / 打标签（svc-release）` | 全仓唯一能打 tag 的地方 |

其余读操作与工单写（标签/描述）全部走 `__CRED_GITLAB_TRIAGE__`(Planner 15) —— 实测
Planner **可读 MR / branch / issue**（HTTP 200），故"读"不需要更高权限。这条不变量已
固化为离线校验项（见 15.5）。

### 15.4 ★ 五类陷阱（都是实测撞出来的）

| # | 陷阱 | 现象 | 修法 |
|---|---|---|---|
| ① | **`/approve` 是 GitLab 内置 quick action** | POST 评论返回 `202` + `{"summary":["无法应用 approve 命令。"]}`；评论**既不落库也不触发 note hook**。更隐蔽的是 `/approve\n\n正文`：指令被剥离，只发布余下正文 | 改用 GitLab **不认识**的命名空间指令 `/wb-approve` / `/wb-reject`（实测原样保留、201、正常触发 hook） |
| ② | **Note Hook 不含 `noteable_iid`** | `object_attributes.noteable_iid = None`（实测）⇒ 每条意见都判 `no-iid` 被静默丢弃，表现为「工作流 success 却什么都不发生」 | 工单 iid 取顶层 `issue.iid`（MR 讨论取 `merge_request.iid`），保留 `noteable_iid` 作首选回退 |
| ③ | **IF 节点读 `$json` 会读到「上游 HTTP 响应」** | `标记已批准` 是 PUT 工单，其输出是**工单 JSON**；后续 `动作类型=?` 用 `$json.kind` 永远 `undefined` ⇒ 静默走错分支（全落到「不支持」） | 跨节点引用 `$('判定与计划').first().json.kind` |
| ④ | **守卫不能与回执耦合** | 白名单外的 kind 若被幂等守卫拦下，则「回执节点不可达」⇒ 审批人遇到"批了却没动静"的黑箱 | 守卫只管「是否已处理 / 目标能否解析」；白名单判定交给下游分支并写 `release::unsupported` 回执 |
| ⑤ | **`__APPROVERS__` 注入必须用单引号** | 占位符替换发生在 `json.loads` **之前**的纯文本阶段；注入 `["root"]` 的裸双引号撑破 JSON 字符串层级 ⇒ `JSONDecodeError` | 注入 **JS 数组字面量** `['root']`（单引号在 JSON 与 JS 两侧都合法）；名单含引号/反斜杠直接报错拒绝 |

### 15.5 端到端验收（8/8 全绿）

| 项 | 手段 | 证据 |
|---|---|---|
| 越权被忽略 | 合成 Note Hook 直投（`user.username=svc-triage`）+ `/wb-approve` | 标签零变化 |
| 人类放行生效 | 同工单改用 `root` 投递 | `approval::approved` 出现 |
| 不可合并分支落库 | 目标 MR `!999` 不存在 | `release::blocked` + 标签**退回** `approval::pending` |
| 拒绝生效 | **真实 GitLab 评论** `/wb-reject` | `approval::rejected`，且 tag 查询 404（**未执行**） |
| 白名单外回执 | 真实评论 `/wb-approve`，kind=`promote` | `release::unsupported` |
| **真打 tag** | 真实评论 `/wb-approve`，kind=`create_tag` → `v0.0.0-p3test@main` | tag 存在（200）；项目事件 `author=svc-release / action=created / ref=v0.0.0-p3test` |
| 幂等 | 批准后重复投递 `/wb-approve` | 标签与评论数均不变（`pending` 已撤 ⇒ 不再动作） |
| **真实合并 MR** | 用 P3 功能分支 MR 走完整闸门 | 见 §15.6 |

配套**离线校验**（不触网，`verify_p3_local.py`）：占位符零残留 + **RELEASE 凭据分布**
（必须恰好是 15.3 那 2 个节点）+ 全部 Code 节点过 `node --check`。

### 15.6 判据对齐：真实发布由 `svc-release` 完成（2026-09-25 实测）

P3 的最终判据不是「工作流能跑」，而是「**真实晋升的合并动作由 `svc-release` 完成**」。为此用
P3 自身的功能分支做了一次完整的三级晋升，每一级都在三端各自开合并请求、且 GitLab 侧的合并**一律
经 `wf-08` HITL 闸门放行后由 `wf-13` 以 `svc-release` 身份执行**：

每级都有**两条**流水线且都必须绿：**MR 流水线**（`ref=refs/merge-requests/<iid>/head`，按**目标**分支取档）
与**合并后目标分支的 push 流水线**。

| 级 | 源 → 目标 | GitLab MR | MR 流水线（档=目标） | 合并后分支流水线 | 合并者 | merge_commit | 删源 | 审批单 |
|---|---|---|---|---|---|---|---|---|
| ① | `feat/p3-release-role-automation-2026-09-25` → `develop` | !31 | #194（dev） | #195 `develop`（dev） | **svc-release** | `2eea68f9` | 是（功能分支） | #36 |
| ② | `develop` → `test` | !32 | #196（test） | #197 `test`（test） | **svc-release** | `72f80c89` | 否（固定分支） | #37 |
| ③ | `test` → `main` | !33 | #198（**prod**） | #199 `main`（**prod**） | **svc-release** | `c3508fdc` | 否（固定分支） | #38 |

> ★ 上表刻意把「MR 流水线」与「合并后分支流水线」**分列**：两者是不同 ref、不同触发源的两条流水线
> （`merge_request_event` vs `push`），编号相邻但语义不同。只写「#196」这类单号会让读者把
> 「develop→test 的 MR 流水线」误读成「①级的流水线」—— 这正是本文档首版回填时踩的坑。

三张审批单均为 `author=svc-triage`，描述内嵌机读块（如 `{"kind":"merge_mr","target":"!33",...}`），
终态标签统一为 `['approval::approved','release::done','wb-type::action','wb::n8n']` —— 即
「已批准」+「发布已执行完毕」，中间态 `approval::pending` 已被节点显式撤销（幂等闸生效）。

**合并者归因**是本节的核心证据：三个 MR 的 `merged_by.username` 全部为 `svc-release`，
而非 `root`。对照 §13.6 首次晋升（当时由 `root` 手动合并），P3 之后这条路径已经**由平台内的
发布角色自动接管**。

`main` 的 prod 档流水线 #199 三 job 全绿：

| job | stage | 结果 |
|---|---|---|
| `strict_release` | strict | success |
| `govern_standard` | govern | success |
| `lint_syntax` | lint | success |

**三端保真判据 = 树一致**（本轮采用的口径，替代 §13.6 的 SHA 逐位一致）：

| 变体 | `develop` | `test` | `main` |
|---|---|---|---|
| gitlab | `b2936412` | `b2936412` | `b2936412` |
| cnb | `b2936412` | `b2936412` | `b2936412` |
| atomgit | `b2936412` | `b2936412` | `b2936412` |

三端目标分支 **commit SHA 各不相同**（gitlab `c3508fdc` / cnb `7666460c` / atomgit `2a41103b`
—— 每端各产自己的 merge commit），但 **tree 全等 `b2936412`**。这正是「各端走自己的合并请求」
之后唯一正确的判据：SHA 天然发散，内容必须同树。

两条流程细节：

1. **功能分支合并即删源**：MR !31 合并后 `feat/p3-release-role-automation-2026-09-25` 在三端
   全部消失（0 残留）；而固定分支的 !32/!33 源分支 `develop`/`test` 合并后仍在（HTTP 200）。
   删源与否由 `wf-13` 的 `合并 MR` 节点按 `['develop','test','main'].indexOf(source_branch) === -1`
   自动派生，不由人手填。
2. **`develop`/`test`/`main` 三级树必须逐位相同**（本轮实测全为 `b2936412`）。换言之，
   一次晋升只把「已合并的同一棵树」在不同分支间搬运，**任何一级不应引入新内容**。

**可复制性（第二轮实测）**：本节这份证据本身（即文档回填）也是**用同一套流程**进主线的 ——
`docs/p3-evidence-backfill` → MR `!34`(svc-release) → `develop` → MR `!35`(svc-release) → `test`
→ MR `!36`(svc-release) → `main`；对应流水线：MR #201(dev) /分支 #202、MR #203(test)/分支 #204、
MR #205(prod)/分支 #206，**六条全绿**。三端 `develop`/`test`/`main` 树全等 `de004755`，
功能分支三端 0 残留。⇒ 这条晋升路径**不是一次性演示，而是可重复的日常动作**。

### 15.7 收尾与挂账

- GitLab 项目钩子增到 **3 条**：`gitlab-issue-router`(issues)、`gitlab-event-relay`(pipeline)、
  `gitlab-release-approval`(**note**；`note_events` + `confidential_note_events`，与前者共用 webhook token)。
- n8n 凭据增到 **8 枚**：triage / dev / review / ops / **release** / webhook / atomgit / cnb。
- **验收产物清理**：测试 tag `v0.0.0-p3test` 已删除（不留脏发布标签）；10 张审批单
  （#32–#35 验收产物 + #36–#41 真实晋升）**不删除**，改为**关单 + 归档说明** ——
  它们是 HITL 闸门的审计痕迹，且 §15.6 的取证依赖它们。
- **残留（非本轮）**：
  1. `kind=promote`（跨流水线等待类，如 develop→test 全自动晋升）**未自动化** —— 它需要
     「等流水线转绿」的状态机，v1 刻意不做。当前晋升的每一级仍由人发起一条 `merge_mr` 审批，
     但**合并动作本身已由 `svc-release` 承担**。
  2. 审批意见只有 **webhook 单轨**（不像 P1 的 issue 路由有轮询兜底）。Note Hook 万一丢失，
     审批人重发一次即可（幂等闸允许重试）；如将来确有需要，可仿 `wf-12` 加轮询补扫。
  3. `bridge_cli.py` 的非确定性部分仍在宿主（R4）；P2 通用化未启动。
  4. **审批单执行完毕后不会自动关单**（`结果落库` 只改标签 `approval::approved`/`release::done`
     与描述，未置 `state_event=close`）⇒ 每次审批都在 issue 列表里留一张永久 `opened` 卡。
     本轮是**人工关单**兜底；v2 修法：在 `结果落库` 节点 body 加 `state_event=close`（一行改动）。
     在此之前，审批人看到「标签已 released::done 但单还开着」属**预期行为**，不是卡住。

## 16. 工作项来源分层（provenance，2026-09-26）

与角色身份层**正交**：角色身份解决「**谁有权做动作**」，provenance 解决「**工作项是谁创造的、需不需要模型看一眼**」。

- **标签层**：`src::human / bot / agent`（与既有 `wb::intake / auto / n8n` 别名共存不废）+ `triage::pending / done` + 逃生口 `automation::off`。
- **三重判据（降序）**：正文机读块 `<!-- wb-provenance: {...} -->` > `src::*` 标签 > 作者名 `svc-*` 前缀；三项全缺 ⇒ **默认 human**（人建项才是要模型判定的那类）。
- **闭环**：`wf-14`（第 4 条 hook，`issues_events`）自动判 human/bot 并打标 → `bridge_cli.py` 的 `triage` op 队列 `src::human + triage::pending` → 模型判定 → 原子收口为 `wb-type::*` + `triage::done`。
- **人—机边界**：`wf-11` 入口仍是 `new` 标签 ⇒ 人建 issue 不会自动变为开发任务，必须先经模型判定（保留 human-in-loop）。
- 设计见 `docs/WORKITEM-PROVENANCE-DESIGN.md` §4–§7；叙事见 `docs/EXPERIENCE-LOG.md` E53。

与 §4 权限层、`§15` P3 HITL 的关系：provenance 决定「是否进模型分诊队列」，HITL（§15 / `wf-08`→`wf-13`）决定「高危动作是否过人工审批」——两者**解耦、各管一段**。

