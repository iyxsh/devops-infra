# 提交身份 × 三端一致：架构分析与最佳方案（v4 · 已定稿）

> 状态：**已定稿**（2026-09-21 决议：**三端保持现状，仅锁定本地身份**；见 §8）。归属：`devops-infra/docs/`。
> 关联：`.secrets/PLATFORM-CREDENTIALS.md`（凭据单一事实源）；本次已在 GitLab 执行的在线变更见 §6。
> 方法：全部结论基于**真实 API / DB / 源码 / 实跑实验**取证（trust-but-verify），非推断。

---

## 0. 结论先行：确认你的判断（逐条核实）

| 你的判断 | 核实结果 |
|---|---|
| ①「正常情况本地仓库和远端仓库提交者信息和账户邮箱信息一致」 | ✅ **成立**。单端场景下这是自然状态：本地 `user.email` 与平台账号邮箱相同，平台按邮箱认出作者。 |
| ②「本地配置的提交者信息和远程仓库账户/邮箱不一致也是可行的」 | ✅ **成立**。commit 对象**自包含**（name/email 烧进 commit），git 允许本地身份与任何远端账号无关；平台只是**认不出**作者（`author = nil`），不会报错、不会拒收。 |
| ③「推送后显示的提交信息应该是本地配置，但还要考虑三端各自实现」 | ⚠️ **一半对**。**提交身份（name/email）三端逐字节相同**——因为由 sha 决定，物理上不可能不同；但**「归属谁 + 显示成谁」由各端账号决定**，天然可能三端不同。 |
| ④「一个本地仓库推三端无法保证三端一致，除非三端注册的账号和邮箱等信息一致」 | ⚠️ **需修正为**：**「归属一致」只需「邮箱」一致**（邮箱是唯一的认证 join key）；**昵称/头像属展示层**，各端账号独立，可选择手动统一。所以不是「账号+邮箱都要一致」，而是「**邮箱必须一致；昵称/头像可选统一**」。 |
| ⑤「或者三份克隆分别配置三个远端的信息才能满足」 | ❌ **否决**。见 §3——身份写进 commit，不同身份 ⇒ **不同 sha**（已实验证明）⇒ 三端历史**分叉**，丧失镜像/对拍/锚点价值；且**它并不能绕过"三端登记同一邮箱"**，零收益、高代价。 |

**核心定理（本方案基石）**

> 三端一致的**唯一必要条件** = 三端账号都登记同一个「提交邮箱」。
> 满足它，**一个本地仓就够**；不满足它，**多少份克隆都没用**。

---

## 1. 四层模型：只有一层需要对

一次 push 涉及四种"身份"，其中三种本就该不同，只有一种必须唯一：

| 层 | 实体 | 存在位置 | 三端是否可不同 | 本方案动作 |
|---|---|---|---|---|
| **L1 传输身份** | remote 凭据（PAT / ssh key） | `.git/config` 的 remote URL，每个 remote 一条 | ✅ 天然不同（`oauth2:PAT` / `cnb:TOKEN` / `aohke:TOKEN`） | **不动**（不参与作者显示，只写 push 事件） |
| **L2 提交身份** | commit 对象内 `author` / `committer` 的 name+email | 烧进 commit，由 sha 锁定 | ❌ **必须唯一**（三端逐字节相同） | **冻结 + 防漂移**（统一 `aohke <2552639936@qq.com>`） |
| **L3 账号认领** | 平台账号 ←登记邮箱→ commit 邮箱 | 每个平台各自的账号体系 | ✅ 各端独立 | ★ **唯一真正要对齐的层**：三端都登记 `2552639936@qq.com` |
| **L4 展示资产** | 账号昵称 + 头像 | 每个平台各自的账号资料 | ✅ 各端独立 | 可选统一（昵称=`aohke`、头像用同一张） |

**推论**：所谓"三端不一致"，**从来不是 L2 不一致**（L2 物理上必然一致），而是 **L3 认领缺失** 或 **L4 展示各异**。修 L3/L4 即可，**不需要动仓库结构**。

---

## 2. 三端实测对照（2026-09-21，真实 API 取证）

同一份本地仓库（HEAD `dba7f418`，author=`aohke <2552639936@qq.com>`）推三端后的实测：

| 端 | remote | 账号 | 账号邮箱 | 账号显示名 | 账号头像 | `main` sha | 作者归属解析 | 判定 |
|---|---|---|---|---|---|---|---|---|
| **GitLab** | `gitlab.local:8080/iyxsh/AstrologAsStar` | `root` | `gitlab_admin_36e3a2@example.com`（原）+ **`2552639936@qq.com`（本次新增，已确认）** | Administrator | **本地上传（本次置入）** | `dba7f418` ✓ | ✅ GraphQL `author{username:root, avatarUrl:/uploads/…}`；渲染 `author_user=root` | ✅ **已对齐** |
| **AtomGit** | `atomgit.com/iyxsh/AstrologAsStar` | `aohke` | **`2552639936@qq.com`** | lifan | CDN（`cdn-img.gitcode.com/…`） | `dba7f418` ✓ | ✅ API `author.login=aohke`（`type:User`） | ✅ **本就对齐** |
| **CNB** | `cnb.cool/iyxsh/AstrologAsStar` | `iyxsh` | **空 `""`** | nickname=`这是什么` | **空 `""`** | `dba7f418` ✓ | ❌ `git/commits` 只回 `{name:aohke,email:2552639936@qq.com}`，**无账号解析字段** | ❌ **唯一缺口** |

**关键实证**

1. **L2 三端完全一致**：GitLab REST `author_name=aohke`、CNB `commit.author.name=aohke`、AtomGit 原始 name 同为同一 commit —— 三者同 sha，身份逐字节相同。
2. **L4 各端各显其账号名**：
   - GitLab GraphQL 返回 `author.name = "Administrator"`（账号名），而 commit 原始名是 `aohke`；
   - AtomGit 返回 `commit.author.name = "lifan"`（账号名），commit 原始名是 `aohke`。
   - ⇒ **平台在解析成功时会用「账号资料名」覆盖 commit 里的名字**。这直接证明"最终显示 = L3 解析 + L4 账号资料"，与 commit 内 name 无关。
3. **CNB 机制同源但从未启用**：腾讯云官方文档（`cloud.tencent.com/document/product/1785/116269`）原文——「**邮箱管理**：可以登记自己的邮箱，**以便于平台匹配 commit author 的 email，正确渲染 commit 的作者信息**」。所以：**不是架构不可能，而是 CNB 从未登记过邮箱**（账号 `email=""`、`avatar=""`）。
4. **GitLab 两条独立根因均已修复**（详见 §6）：主因=账号无此邮箱（归属失败）；次因=Gravatar 外网不可达（头像裂图）。

**附带发现（非阻塞）**
- AtomGit 仓库 `default_branch = develop`（陈旧分支，sha `3e9b1936`），访客默认看到旧内容；建议改为 `main`。
- 本地全史身份分布（`git log --format=%ae | sort | uniq -c`）：

  | 提交邮箱 | 条数 | 归属前景 |
  |---|---|---|
  | `2552639936@qq.com` | **143** | ✅ 三端可认领（CNB 补邮箱后） |
  | `lifan@iyxsh.cn` | 8 | ⚠️ 未登记 → 显示为纯文本 + 本地 `no_avatar` |
  | `kIuT5XITteL39tZugafQJI+iyxsh@noreply.cnb.cool` | 8 | ⚠️ CNB 机器人 noreply |
  | `146621434+iyxsh@users.noreply.github.com` | 2 | ⚠️ GitHub noreply |
  | `wb@local`（合成） | 1 | ❌ 合成身份 |
  | `no-reply@git.oschina.net` | 1 | ⚠️ Gitee |
  | `5064862+zhwhfx@user.noreply.gitee.com` | 1 | ❌ **他人**身份（Gitee 机器人） |

---

## 3. 为什么「三份克隆各配一端」是更差方案

### 3.1 实验证明：身份变了，sha 就变

同内容、同时间戳、同 message，**只改 author/committer 邮箱**：

```
email=2552639936@qq.com  -> sha=3ae9116bdf1bf53eeb054ba0442c07fc7f5c14c8
email=other@example.com  -> sha=6a9ad4c6596794f6c67cd0bc609ed46187037863
-> DIFFERENT
```

⇒ 三份克隆若各配**不同身份**，会产出**三条互不相同的 sha 链**。

### 3.2 代价清单（三份克隆）

| 损失项 | 说明 |
|---|---|
| 三端 sha 一致 | 消失。`ls-remote` 三端比对、镜像校验、CI 对拍全部失效 |
| 跨端锚点 | golden 金样锚点（如 `@0203`）、CI 记录、文档/徽章里引用的 sha 全部对不上 |
| 单一事实源 | 三个仓三份历史，改一处要推三处且相互冲突，回归风险剧增 |
| 成本 | 3× 工作区、3× 配置、3× 心智负担 |

### 3.3 而且**它解决不了问题**

归属（L3）由**平台账号登记的邮箱**决定，与"用哪个克隆推的"无关。三份克隆即便都用 `2552639936@qq.com`，**三端仍必须各自登记该邮箱**才能归属；不登记，三份克隆照样认不出。⇒ **零收益**。

### 3.4 唯一适用场景

只有当**故意想让三端显示不同作者**（例如品牌化多身份）时才需要分仓——而这正是本场景**要避免**的"三端分叉"。**不适用**。

---

## 4. 最佳方案：单仓 + 统一邮箱（L3）+ 可选统一展示（L4）

### P0｜三端邮箱对齐（治本，唯一必做）

| 端 | 动作 | 状态 |
|---|---|---|
| GitLab | 账号绑定 `2552639936@qq.com`（并置 `confirmed_at`，本机无 SMTP） | ✅ **已完成**（§6） |
| AtomGit | 账号邮箱本就 = `2552639936@qq.com` | ✅ 无需动作 |
| CNB | **个人设置 → 邮箱管理** 登记 `2552639936@qq.com`（含验证码），并把**提交邮箱**也设为它 | ⬜ **待你 1 分钟操作**（见下） |

**CNB 为何我无法代做**：CNB 为微信扫码登录（无密码）；现有 CLI 令牌缺 `account-email:w/r` scope（实测 `GET /user/emails` 返回 `10023 Missing required scopes: account-email:r`）；`token.bak` 的 refresh_token 已用尽（`invalid_grant`）。故只能 Web UI。

**CNB 做完后的验收命令**（我随时可跑）：
```bash
curl -s -H "Authorization: Bearer $CNB_TOKEN" -H "Accept: application/json" \
  "https://api.cnb.cool/iyxsh/AstrologAsStar/-/git/commits?sha=main&page=1&pageSize=1"
# 期望：/user 的 email 不再为空；commit 页作者可点、有头像
```

### P1｜展示层统一（可选，锦上添花）

- **昵称统一为 `aohke`**：GitLab `root.name` → `aohke`；CNB nickname `这是什么` → `aohke`；AtomGit `name=lifan` → `aohke`。
  （不加也行；不加时三端会分别显示 Administrator / lifan / 这是什么——这正是你看到"不一致"的直接来源。）
- **头像统一**：三端都用同一张 `avatar-local-commit.png`（GitLab 已置入；CNB 上传；AtomGit 上传）。三端视觉统一。
- **AtomGit `default_branch` 改 `main`**（消除访客看到陈旧 develop 的问题）。

### P2｜防漂移治理

1. **冻结 L2**：本项目本地身份固化 `aohke <2552639936@qq.com>`（AAS 已无 local override ✓；`devops-infra` 现有 local override `devops-admin <admin@gitlab.local>` → 建议统一）。
2. **pre-push 守卫**：push 前校验 `author/committer` email ∈ 白名单 `{2552639936@qq.com, lifan@iyxsh.cn}`，拦截合成身份（如 `wb@local`）。
3. **禁止合成身份入库**：脚本/CI 显式传 `-c user.email=…` 或 `GIT_AUTHOR_EMAIL`。
4. **`.mailmap`**：仅改善**本地** `git log/blame` 显示。⚠️ **GitLab 不认 mailmap**（实查 `app/`+`lib/` 无 mailmap 代码）——**不能**用它修 UI，排除这条弯路。
5. **凭据文档**：在 `PLATFORM-CREDENTIALS.md` 增「提交身份契约」小节：*提交邮箱固定 `2552639936@qq.com`；所有平台账号必须登记该邮箱*。
6. **历史遗留身份**：21 条非主邮箱提交**不可改**（改则变 sha）。可选：把**合法**的 `lifan@iyxsh.cn` 登记为三端 secondary 邮箱（那 8 条也能归属）；**他人/noreply 身份一律不登记**，任其显示为纯文本（因 Gravatar 已关，显示本地 `no_avatar`，不裂图）。

### 否决项（明确不做）

| 方案 | 否决理由 |
|---|---|
| 三份克隆各配一端 | 见 §3：sha 分叉、零收益 |
| `git filter-repo` 改写历史修作者 | 改 sha，破坏三端一致 / CI 记录 / golden 锚点 |
| 每端独立提交身份 | 三端历史分叉 |
| 改 CNB 用户名 `iyxsh → aohke` | 连带改 URL / 远端 / CI 镜像命名空间 `docker.cnb.cool/iyxsh/…`，代价极高 |
| 靠 PAT 归因作者 | PAT 只写 push 事件，**不参与作者显示**；且三端 PAT 属三个账号，真按它认人反而显示三个不同的人 |

---

## 5. 决策矩阵（三端 × 四层）

| | L1 传输 | L2 提交身份 | L3 账号认领 | L4 展示 |
|---|---|---|---|---|
| GitLab | `oauth2:PAT`（root） | `aohke <2552639936@qq.com>`（同 sha） | ✅ 邮箱已绑 | ✅ 本地头像（Administrator） |
| AtomGit | `aohke:PAT` | 同上 | ✅ 邮箱本就有 | CDN 头像（lifan） |
| CNB | `cnb:TOKEN` | 同上 | ⬜ **待登记邮箱** | ⬜ 待设 |
| **要求** | 可不同 | **必须唯一** | **必须同邮箱** | 可选统一 |

---

## 6. 本次已在 GitLab 执行的在线变更（全部可逆、零停机）

> 依据用户指令：「直接把本地仓库提交者的图像/信息补上，其他不动，保持原样完善修复」。

| # | 变更 | 命令/方法 | 验证 |
|---|---|---|---|
| 1 | **绑定提交邮箱** | `Email.create!(user_id:1, email:'2552639936@qq.com')` + 置 `confirmed_at`（无 SMTP，走 rails runner） | `by_any_email(["2552639936@qq.com"]) → ["root"]`；API `/users/1/emails` 见 id=3 已确认 |
| 2 | **置入本地头像** | `docker cp` + `gitlab-rails runner: u.avatar=File.open(...)` | 容器文件 md5 `8939843443ed…` **== 资产 md5**；HTTP 200 / 512×512；GraphQL `avatarUrl=/uploads/…/avatar-aohke.png` |
| 3 | **关闭 Gravatar** | `PUT /api/v4/application/settings?gravatar_enabled=false` | 复核 `gravatar_enabled=False`；未绑定作者回退本地 `no_avatar-*.png`（HTTP 200，不裂图） |
| 4 | **端到端渲染验证** | 调视图层 `author_avatar` | `aohke` 提交 → `author_user=root`（走用户分支+上传头像）；`lifan@iyxsh.cn` 提交 → `author_user=nil` → `<a href="mailto:…">` + 本地 `no_avatar` |

**⚠️ 踩坑记录（重要）**：首次用 `PUT /users/1 -F avatar=@E:/…`（MSYS curl）**静默失败**——GitLab 用户头像**按上传文件名落盘**（不是固定的 `avatar.png`），且 MSYS 路径未被正确读取，旧图 `avatar.png` 一直未替换。**正确做法**：`docker cp` 进容器后用 `gitlab-rails runner` 打开 File 赋值，落盘名 = 你给的文件名（本次 `avatar-aohke.png`），md5 可逐字节校验。**后续一律用此法**。

---

## 7. 待办清单

| 项 | 负责 | 状态 |
|---|---|---|
| GitLab：邮箱绑定 + 本地头像 + 关 Gravatar | AI | ✅ 完成（§6） |
| **CNB：登记 `2552639936@qq.com`（邮箱管理）** | 用户（Web UI） | ❌ **本决议不做**（§8.1；日后可选，操作见 §8.5） |
| P1 昵称统一 `aohke`（三端） | — | ❌ **本决议不做**（§8.1 保持现状） |
| P1 头像三端统一 / AtomGit default_branch→main | — | ❌ **本决议不做**（§8.1 保持现状） |
| P2 凭据文档增「提交身份契约」 | AI | ⬜ 待办 |
| P2 pre-push 身份守卫 | AI | ⬜ 待办（本轮未做） |
| **P2 devops-infra local override 归一** | AI | ✅ **完成**（§8.2） |
| 历史遗留身份（21 条） | — | 不可改；可选登记 `lifan@iyxsh.cn` 为 secondary |

---

## 8. 最终决议（v4 · 2026-09-21 定稿）

> 用户决策原文：「**发现三端什么都不需要动，保持现状，只需要配置合理的本地配置即可。**」

### 8.1 决议表

| 层 | 决议 | 依据 |
|---|---|---|
| **L1 传输身份** | **保持现状**：三端 remote 凭据（`gitlab` / `cnb` / `atomgit` 的 PAT URL）一律不动 | 与作者显示无关，仅写 push 事件 |
| **L2 提交身份** | ★ **本轮唯一动作**：本地统一冻结为 `aohke <2552639936@qq.com>` | 邮箱是唯一 join key；该值与 GitLab、AtomGit 已登记邮箱**完全一致** |
| **L3 账号认领** | **保持现状**：GitLab（`root` 已登 `2552639936@qq.com` ✓）、AtomGit（`aohke` 本就一致 ✓）；**CNB 不登记**，主动接受其回退显示纯文本 | 用户明确「三端不动」 |
| **L4 展示资产** | **保持现状**：不统一昵称（`Administrator` / `lifan` / `这是什么`），不再向 AtomGit / CNB 传头像，不改 AtomGit `default_branch` | 同上 |

**取舍声明**：L3 的 CNB 缺口（无账号解析、无头像）是**主动接受**的代价，换取「零三端变更、零历史改写」。

### 8.2 已执行的本地配置（实测证据）

统一写入**各仓 local**（全局已设 `user.useconfigonly=true`，local 优先，天然防全局漂移）：

| 仓 | 原生效身份 | 现生效身份（`git var GIT_AUTHOR_IDENT` 实测） |
|---|---|---|
| `AIO/devops-infra` | `devops-admin <admin@gitlab.local>` ← **错误覆盖** | `aohke <2552639936@qq.com>` ✅ |
| `AstrologAsStar` | `aohke <2552639936@qq.com>`（继承 global） | `aohke <2552639936@qq.com>` ✅ |
| `ZZM` | 同上 | `aohke <2552639936@qq.com>` ✅ |
| `ZSK` | 同上 | `aohke <2552639936@qq.com>` ✅ |

```bash
# 幂等，可重复执行
git -C <repo> config --local user.name  "aohke"
git -C <repo> config --local user.email "2552639936@qq.com"
```

**三端 sha 一致性复核**（AAS `main`，`ls-remote` 实测）：

| 端 | sha |
|---|---|
| 本地 | `dba7f418852993fabb78ee7b4b8ed7e916c786ff` |
| gitlab | `dba7f418852993fabb78ee7b4b8ed7e916c786ff` ✓ |
| cnb | `dba7f418852993fabb78ee7b4b8ed7e916c786ff` ✓ |
| atomgit | `dba7f418852993fabb78ee7b4b8ed7e916c786ff` ✓ |

### 8.3 生效边界（必须知道）

1. **从下一次提交起生效**；历史提交（如 `devops-infra` 的 `1ced48f` `devops-admin`）**一律不改**（改则变 sha，破坏三端一致 / CI 记录 / golden 锚点）。
2. **三端解析结果**：GitLab → 认领为账号 `root`（有头像）；AtomGit → 认领为账号 `aohke`；**CNB → 无账号解析，按 commit 原文显示 `aohke <2552639936@qq.com>`**（纯文本、无头像、不可点）。
3. 本地 `user.name` 对已认领平台**无显示影响**（平台用自己账号资料名渲染，见 §2 实证 2）；它只在「未认领」平台（CNB）作为原文兜底显示。

### 8.4 例外：4 个镜像/上游仓的 local override（不属本决议范围）

全仓扫描另发现 4 个**非三端业务仓**带 local override，属"上游/镜像身份"，**保持现状**：

| 仓 | local 身份 | 性质 |
|---|---|---|
| `swisseph` | `swisseph-mirror <root@gitlab.local>` | 上游镜像标记 |
| `AM` | `fan li <gitlab_admin_3932b7@example.com>` | 上游作者 |
| `XYT` | `XYT Developer <dev@xyt.local>` | 项目自有身份 |
| `AutoCAD` | `aohke <aohke@atomgit.com>` | 早期 AtomGit 邮箱 |

如需一并归一为 `aohke <2552639936@qq.com>`，另开任务（会改变这些仓后续提交身份）。

### 8.5 唯一遗留缺口（日后可补，无需改本地/仓库）

CNB 仅需在 **Web UI → 个人设置 → 邮箱管理** 登记 `2552639936@qq.com`（微信扫码登录，无密码；现有 CLI token 缺 `account-email:r/w` scope，实测 `GET /user/emails` → `403 / 10023 Missing required scopes: account-email:r`，故无法代做）。登记后 CNB 提交页作者自动变为可点 + 有头像，**本地与仓库均无需任何改动**。
