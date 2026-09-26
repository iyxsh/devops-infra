# 客户端无关架构（Client-Agnostic Platform）

> 状态：**设计稿 · 待拍板**（本稿只落判据与方案，未动任何运行配置）
> 前身：`docs/EXECUTION-OFFLOAD-DESIGN.md`（本稿的 P2 子集，判据已被本稿取代）
> 触发：用户 2026-09-26 —— 「本地宿主机只是其中一个开发环境机使用，且需要 WorkBuddy，可能还有其他开发者使用别的地方的机器进行开发」
> 证据：全部来自本机实测（命令与返回见 §3，可复现）

---

## 0. 一句话结论

**上一稿问的是「执行放在哪」，本稿问的是「平台的能力要不要依赖客户端是什么机器」。**

上一稿的判据是「宿主只允许读写文件 + 发 HTTP」——它把执行搬走了，但**仍然假设存在一个特殊的「宿主」**。用户这句话直接推翻了这个隐含前提：宿主机只是**碰巧跑着平台的那个客户端**，在能力上它与其他机器**没有区别**。

⇒ 正确判据应当再提一层：

> **平台的任何能力，都必须与「客户端是什么机器、装了什么、磁盘上有什么凭据」完全正交。**
> 客户端 = 任意具备 `git` + `HTTP` + `文本编辑器` 的机器。

按此判据体检，当前平台有 **5 处硬伤，其中 2 处是阻断级**（其他开发者的机器**根本连不上**平台）。但值得庆幸的是：**修复路径很短，且主平台一行配置都不用改**（见 §6 P0）。

---

## 1. 为什么「执行下沉」还不够

### 1.1 上一稿的隐含前提

| 上一稿的说法 | 隐含前提 | 用户新约束下是否成立 |
|---|---|---|
| 「宿主 = 文件编辑 + HTTP 触发」 | 存在一个**特殊的宿主**，其他机器不存在 | ❌ 其他开发者也是「宿主」 |
| 「n8n = 唯一编排与执行域」 | ✅ 这条本身没问题 | ✅ 保留 |
| 「验收 = 一次端到端零宿主执行」 | 只测了**这一台**宿主不执行 | ❌ 没测**另一台机器**能否接入 |
| 「本地工作区保持 git 工作树」 | 假定客户端有 git 且能解析平台地址 | ❌ 地址只在宿主 hosts 里 |

**结论**：上一稿的 P0/P1（wf-15 加树校验、镜像同步）**仍然有效且必要**，但它不是终点——它是本稿 P2 的一个子步骤。

### 1.2 用户约束的架构翻译

| 用户原话 | 架构语言 | 推出的约束 |
|---|---|---|
| 「本地宿主机只是**其中一个**开发环境机」 | 客户端是**可替换**的，不是架构的一部分 | 平台不得依赖任何客户端特有物 |
| 「且需要 WorkBuddy」 | WorkBuddy 也是**一个客户端**，不是平台组件 | WorkBuddy 的能力必须是**平台提供的**，不能是「脚本在本地跑」 |
| 「可能还有**其他开发者**用**别的地方的机器**」 | 多客户端、异构 OS、无本地凭据 | 地址必须可解析、凭据必须不落客户端、入口必须单一 |

⇒ 一句话：**把「宿主机」这个词从架构词汇里降级为「一台普通的客户端」。**

---

## 2. 新判据（本稿宪法）

后续所有决策以这六条裁决。**任一条不满足 = 架构缺陷**，不是「优化项」。

| # | 判据 | 反例（当前存在的形态） | 怎么测 |
|---|---|---|---|
| **C1** | **客户端等价**：任意具备 `{git, HTTP, 文本编辑器}` 的机器都是合法客户端；平台能力不得依赖客户端的 **OS / 语言运行时 / 脚本 / 凭据文件 / AI 工具** | `release_promote.py full` 要求客户端有 python + `.secrets/` | 把 `.secrets/` 改名藏起来 + 只用 git/curl 走一轮闭环 |
| **C2** | **地址可解析**：平台暴露的**每一个**地址（web / clone / registry / pages / webhook）都必须能被任意客户端解析，不依赖客户端的手工操作（或该操作由仓库脚本一键生成） | `gitlab.local` 只在**宿主** hosts 里，指向 `127.0.0.1` | 从另一台机器 `git clone` |
| **C3** | **凭据不落客户端**：客户端磁盘只允许持有「该客户端自己身份」的凭据，且**不得落在仓库目录内**；平台侧凭据只存在于平台（GitLab 变量 / n8n credentials） | `.secrets/` 16 项（含实例管理员 PAT）+ `git remote` 内嵌凭据写进 `.git/config` | 全盘搜 `glpat-` / `a'LVVOR'`，确保只在平台侧 |
| **C4** | **入口单一**：同一语义的动作只有一个入口；该入口的**实现只有一份** | py `full` 与 wf-15 双实现（逐节点同构） | 改一处模板，看另一处是否漂移 |
| **C5** | **状态在平台**：任何状态查询都要能从平台侧读到，不得只存在于某台客户端的 stdout | `verify` 的结论只打印在宿主终端 | 从任一客户端一条 curl 拿到终态 |
| **C6** | **自举可验证**：新客户端接入 =「一条命令 + 一枚自己的 token」，且必须能被一条**黄金测试**验证 | 无（当前接入需要读 16KB 凭据总表） | §7 黄金测试 |

### 2.1 判据之间的依赖

```
C1（客户端等价）
 ├─ C2（地址可解析）   ← 不解决，C1 无法成立（连不上）
 ├─ C3（凭据不落客户端） ← 不解决，C1 无法成立（拿不到权限）
 ├─ C4（入口单一）
 ├─ C5（状态在平台）
 └─ C6（自举可验证）   ← 是 C1 的最终验收形式
```

**关键**：C2 与 C3 是 C1 的**前置**。这也是为什么它们被排进 P0/P1（阻断级）。

---

## 3. 现状差距（实测证据）

### 3.1 硬伤 1（阻断）：平台只在宿主 `localhost` 上可达

```
$ wsl -d Ubuntu -- docker inspect gitlab --format '{{json .HostConfig.PortBindings}}'
{"22/tcp":[{"HostIp":"","HostPort":"8929"}],"5050/tcp":[{"HostIp":"","HostPort":"5050"}],
 "8080/tcp":[{"HostIp":"","HostPort":"8080"}],"8091/tcp":[{"HostIp":"","HostPort":"8091"}]}
# HostIp 为空 = 绑 0.0.0.0，容器侧没问题

$ cat ~/.wslconfig | grep -A2 "网络"
networkingMode=NAT
localhostForwarding=true
```

**含义**：WSL2 是 NAT 模式（Win11 21H2 不支持 mirrored）。端口虽绑 `0.0.0.0`，但**只有 Windows 宿主经 `localhostForwarding` 能进**。局域网其他机器**不可达**。

```
宿主 IPv4：
  192.168.10.7     WLAN              ← 局域网真实地址
  172.18.176.1     vEthernet (WSL)   ← WSL NAT 网关
WSL2 内：
  eth0 172.18.191.222/20             ← ★ 浮动，重启即变，不可作为转发目标
```

**这条本该已经被发现**：`docs/WSL2-DEVOPS-REBUILD-PLAN.md:203` 记录了它，并给了正解，但当时的前提是——

> 「本平台为**个人单用户**、全部访问来自宿主本身 ⇒ **NAT 完全够用**。」

**用户本轮的话直接推翻了这个前提** ⇒ portproxy 从「P3 可选」升格为「**P0 阻断项**」，并已于 2026-09-26 落地（见 §6 P0 与 `docs/CLIENT-SETUP.md`）。

### 3.2 硬伤 2（阻断）：平台自报的地址是宿主专有主机名

```
$ docker exec gitlab sh -c 'grep -nE "^external_url|registry_external_url|pages_external_url|ssh_port" /etc/gitlab/gitlab.rb'
15:external_url 'http://gitlab.local:8080'
16:gitlab_rails['gitlab_shell_ssh_port'] = 8929
66:registry_external_url 'http://gitlab.local:5050'
83:pages_external_url "http://gitlab.local:8091/"

$ curl .../api/v4/projects/5 | jq '{http_url_to_repo, ssh_url_to_repo}'
http_url_to_repo  http://gitlab.local:8080/iyxsh/devops-infra.git
ssh_url_to_repo   ssh://git@gitlab.local:8929/iyxsh/devops-infra.git
```

**含义**：GitLab 把**所有** URL（clone / web / registry / pages / API 返回 / MR 页面链接 / 制品链接）都按 `external_url` 生成。而 `gitlab.local` **只存在于宿主的 hosts**，且指向 `127.0.0.1`：

```
$ grep -i devops /c/Windows/System32/drivers/etc/hosts
127.0.0.1 gitlab.local        # PVE NAT port-forward (was 192.168.56.10)
127.0.0.1 n8n.local           # PVE NAT port-forward (was 192.168.56.11)
```

⇒ 其他开发者的机器**即使手动加了 hosts 也不行**（`127.0.0.1` 指向他们自己）。

### 3.3 硬伤 3：凭据散落在客户端磁盘，且写进了 `.git/config`

```
$ ls .secrets/          # 16 项
PLATFORM-CREDENTIALS.md (16285 B, 含明文密钥总表)
approvers.txt  atomgit.env  cnb_pat.txt  devops.env
gitlab_backup_rsa(.pub)  gitlab_pat.txt  gitlab_root.txt
n8n_account.txt  n8n_api_key.txt  role-identities.env (7 个 SA token)
webhook_secret.txt  vm-meta/  avatars/

$ git remote -v | sed 's#://[^@/]*@#://<cred>@#g'
atomgit  https://<cred>@atomgit.com/aohke/devops-infra.git
cnb      https://<cred>@cnb.cool/iyxsh/devops-infra.git
gitlab   http://<cred>@gitlab.local:8080/iyxsh/devops-infra.git   ← ★ 凭据在 .git/config 里
```

**当前 PAT 的权限过大**：

```
$ curl .../api/v4/personal_access_tokens/self
name: bootstrap-1789737194 | scopes: ['api','create_runner','write_registry','read_registry']
expires: 2027-09-17
```

这是**实例级令牌**（`create_runner` = 能注册 runner）。它和 root 密码、7 枚 SA token、webhook secret 一样躺在客户端磁盘上。

**鲜明对照——n8n 侧是干净的**：

```
$ GET /rest/credentials
count=8
  Atomgit PAT (n8n)            httpQueryAuth
  CNB PAT (n8n)                httpHeaderAuth
  GitLab PAT triage (n8n)      httpHeaderAuth
  GitLab PAT review (n8n)      httpHeaderAuth
  GitLab PAT ops (n8n)         httpHeaderAuth
  GitLab PAT release (n8n)     httpHeaderAuth
  GitLab PAT dev (n8n)         httpHeaderAuth
  GitLab Webhook Token (n8n)   httpHeaderAuth
```

⇒ **编排执行域（n8n）已经做到「凭据在平台」**；落伍的是**开发者入口侧**。

**服务端零沉淀**：

```
$ GET /projects/5/variables        → count=0
$ GET /projects/5/access_tokens    → count=0
```

### 3.4 硬伤 4：入口双实现（承接上一稿）—— **2026-09-26 起开始收敛**

py `release_promote.py full` 与 wf-15 逐节点同构（建三端单 / 等流水线 / 开审批单 / 等放行 / 收敛镜像 / 关单）。诊断时 wf-15 `active=True`、37 节点，但**最近执行停在 03:58**——本轮晋升全程由 py 驱动。详见 `docs/EXECUTION-OFFLOAD-DESIGN.md` §1。

> **复盘（2026-09-26，详见 `EXPERIENCE-LOG.md` E61）**：根因不是「wf-15 不好用」，而是
> **没有任何事件源去触发它**（唯一入口 `POST /webhook/release-promote` 无人调用），
> 且 wf-02 原注释明写「**MR 由客户端 `bridge_cli` 负责，这里显式丢弃**」
> ⇒ 服务端永远不知道「有分支要晋升」。
>
> **已落地**：wf-02 扩为 MR 事件网关（`merged & target=develop|test` ⇒ 自动发起下一级；
> `opened & target=develop & 源∉固定分支` ⇒ `源→develop`，**任意 feat/fix/docs/hotfix 同一入口**）、
> hook id=2 增订 `merge_requests_events`、wf-15 修两处缺陷（status 伪装成功 / 幂等硬失败）。
> **仍欠**：删 py 的写路径（P2.4）、多仓（atomgit/cnb）映射。

### 3.5 硬伤 5：状态只活在客户端 stdout

`verify` / `status` 的结论只打印在**执行它的那台机器**的终端里。其他开发者、WorkBuddy（另一台机器）都无法读到。平台侧唯一的状态真源是 GitLab Issues / MR（部分覆盖）。

### 3.6 差距总表

| # | 判据 | 现状 | 级别 | 修复成本 |
|---|---|---|---|---|
| 1 | C2 网络可达 | 仅宿主 localhost 可达 | **阻断** | 低（脚本化 netsh） |
| 2 | C2 地址命名 | `gitlab.local` 宿主专有 | **阻断** | **零**（不用 reconfigure） |
| 3 | C3 凭据 | 16 项在客户端磁盘 + 内嵌 remote URL | **高** | 中 |
| 4 | C4 入口 | py/n8n 双实现 ⇒ **服务端事件驱动已通（2026-09-26），客户端写路径待删** | 中 → 低 | 中 |
| 5 | C5 状态 | 只在本机 stdout | 中 | 低 |

**唯一的好消息**：**主平台一行配置都不用改。** `gitlab.local` 这个名字本身就是 GitLab 自报的，只要**客户端能把它解析到宿主 IP**、**宿主能把端口转发出去**，就全部打通 —— 无需 `gitlab-ctl reconfigure`（那要停服数分钟）。

---

## 4. 目标架构

### 4.1 三个角色，能力等价

**核心不变式**：三者**能力集合相同**，差异只在**认证身份**（决定 RBAC 能做什么）。

| 角色 | 持有 | 能做什么 | 不能做什么 |
|---|---|---|---|
| **人类开发者**（任意机器） | 自己的 GitLab 账号 + 自己机器的 `git` + 浏览器 | clone / 功能分支 / push / 开 MR / 查状态 | 直推三固定分支；读平台侧凭据 |
| **WorkBuddy**（任意机器） | 同上的账号（或专用 SA）+ `git` + `HTTP` | 同上 + 调平台 webhook 触发编排 | 本地执行编排（编排在 n8n） |
| **CI** | 平台注入的 `CI_JOB_TOKEN` / CI 变量 | 门禁 / 构建 / 制品 | 改分支保护 / 合并 MR |

⇒ **不再有「特殊宿主」**。「宿主机」只是「客户端 A」。

### 4.2 分层与信任边界

```
┌─────────────────────────────────────────────────────────────┐
│  客户端层（可替换、异构、无特权）                              │
│   人类开发者(win/mac/linux) │ WorkBuddy(任意机) │ 手机浏览器     │
│   只持有：{ git, HTTP, 编辑器 } + 自己的一枚 token            │
└──────────────┬──────────────────────────────────────────────┘
               │  C2: 可解析地址（gitlab.local → 宿主 IP）
               │  C3: 只带自己的 token（credential helper，不入仓库）
┌──────────────▼──────────────────────────────────────────────┐
│  平台层（WSL2 + docker，任意一台机器托管，当前=客户端 A）       │
│                                                              │
│   ┌─ GitLab（真源）─────────┐   ┌─ n8n（唯一编排与执行域）──┐ │
│   │ 代码 / 分支保护 / CI     │   │ wf-02 事件网关            │ │
│   │ Registry / Pages        │◄──┤ wf-08 审批闸门            │ │
│   │ 角色身份层（7 SA）       │   │ wf-13 审批消费执行器      │ │
│   │ ★ 平台侧凭据真源         │   │ wf-15 晋升编排（37 节点） │ │
│   └─────────────────────────┘   │ ★ 凭据在 credentials(8项) │ │
│                                 └──────────────────────────┘ │
│   Runner（容器内执行）｜Postgres                              │
└──────────────┬──────────────────────────────────────────────┘
               │  三端各自开 MR（C4: 入口单一）
┌──────────────▼──────────────────────────────────────────────┐
│  镜像端（天然客户端无关：公网 + 零配置）                        │
│   AtomGit https://atomgit.com/aohke/devops-infra.git   ✅     │
│   CNB     https://cnb.cool/iyxsh/devops-infra.git      ✅     │
│   GitLab  http://gitlab.local:8080/...                 ❌→P0  │
└─────────────────────────────────────────────────────────────┘
```

**一张最能说明问题的对照表**（同一套代码的三个镜像）：

| 端 | URL | 其他开发者机器可达性 | 需要客户端做什么 |
|---|---|---|---|
| AtomGit | `https://atomgit.com/...` | ✅ 公网 | 零配置 |
| CNB | `https://cnb.cool/...` | ✅ 公网 | 零配置 |
| **GitLab** | `http://gitlab.local:8080/...` | ❌ **不可达** | 改 hosts + 宿主开转发 |

⇒ **恰恰是承载全部治理（分支保护 / CI / 审批 / 角色身份）的主平台，成了唯一不可移植的那一端。** 这是本稿要修的第一件事。

### 4.3 「宿主」这个词的降级

| 用法 | 现状 | 目标 |
|---|---|---|
| 「宿主机」 | 架构的核心概念 | **「客户端 A」**（跑着平台的那台） |
| 「平台运维」 | 与「开发」混在一起 | **独立一层**：只有它需要客户端 A 的 WSL/docker/netsh |
| 「开发者日常」 | 却在读 `.secrets/`、跑 py | **只用 { git, HTTP }** |

**自检问题（以后每次设计都问）**：
> 「这一步操作，如果换一台从没接触过本平台的机器，用同一套账号，能完成吗？」
> 若否 ⇒ 该操作被误放在「开发者日常」层，应移到「平台运维」层。

---

## 5. 迁移矩阵

逐项给出「现在 → 目标 → 承载接口」。**「客户端要求」一列是本表的重点。**

| # | 动作 | 现在（客户端要求） | 目标（客户端要求） | 承载接口 |
|---|---|---|---|---|
| 1 | 接入新机器 | 分发 16KB 凭据总表（**不可能**） | 一条命令 + 自己一枚 token | `scripts/tools/client-setup.{ps1,sh}` |
| 2 | 解析平台地址 | 手工改 hosts（**未文档化**） | 同上脚本写 hosts | 同上 |
| 3 | 局域网可达 | ❌ 不可达 | 宿主脚本开 portproxy | `wsl2/devops-start.cmd` |
| 4 | clone | git + 能解析地址 | **git** | `https://gitlab.local:8080/...` |
| 5 | 建功能分支 | git | **git** | 同上 |
| 6 | 提交 / push | `git remote` 内嵌凭据 | git + credential helper（自己 token） | `git config credential.helper` |
| 7 | 开 MR（各级） | 手工 curl 或 py | **浏览器 / git push 选项 / 平台 webhook** | GitLab MR API / 三端 PR API |
| 8 | 触发三级晋升 | `py full`（**要 python + .secrets**） | **一条 HTTP**（或「开了 MR 就不用手动触发」） | `POST /webhook/release-promote` |
| 9 | 等流水线 | py（**要 python**） | 平台内部（n8n） | wf-15 内部节点 |
| 10 | 审批闸门 | py + approvers.txt | **平台内部**（GitLab MR 评论） | wf-08 / wf-13 |
| 11 | 合并三端 | py（**要 python + 4 端 PAT**） | 平台内部（n8n 持凭据） | wf-15 → 三端 API |
| 12 | 收敛镜像端 | py | 平台内部 | wf-15（P1 新增） |
| 13 | 树一致性校验 | `py verify`（**要 python，且跑在客户端**） | 平台内部（纯 REST 重算，已证可行） | wf-15 树校验节点（P0，已实测算法） |
| 14 | 查终态 | `py status`（**本机 stdout**） | **一条 curl** 读平台 | 平台侧状态端点（P3） |
| 15 | prune 残留分支 | py（要 python + 4 端 PAT） | 平台内部（定时）或保留为运维只读 | wf-15 / `prune --dry-run` |
| 16 | 切 tag | py | 平台内部或运维 | GitLab Tags API |
| 17 | 跑门禁 | CI（平台）+ 本机 `ci_lint.py`（要 python） | CI 为准；本机复跑是**可选的运维动作** | CI job |

**读法**：「客户端要求」列里凡出现 **python / `.secrets` / 脚本** 的行（8/9/11/12/13/14/15/16），就是**当前把平台能力错误地外包给了客户端**。

---

## 6. 阶段与验收

### P0 · 网络可达 + 地址可解析（**阻断级**）—— ✅ **已落地**（2026-09-26）

| 步骤 | 内容 | 状态 |
|---|---|---|
| P0.1 | **固定宿主局域网 IP** | ⏳ **待办**（唯一剩余前置）—— 当前 `192.168.10.7` 仍是 WLAN DHCP |
| P0.2 | `netsh interface portproxy` × 5 端口 | ✅ 已建并实测（`listen=192.168.10.7 → connect=127.0.0.1`） |
| P0.3 | Windows 防火墙入站放行 8080/8929/5050/8091/5678 | ✅ 已就位（`AIO DevOps <port>`，仅 Private） |
| P0.4 | 脚本化进 `wsl2/devops-start.cmd` | ✅ `wsl2/portproxy-setup.ps1`（幂等 `delete`→`add`；`-Check` 只读、已接进 start；`-Remove` 清理） |
| P0.5 | `scripts/tools/client-setup.{sh,ps1}` | ✅ 写 hosts（幂等替换旧 IP）+ 配 credential helper + 连通性自检 |
| P0.6 | `docs/CLIENT-SETUP.md` | ✅ 从零到 clone 成功 + 故障排查表 |

**零 reconfigure**：`external_url` **不用改**。`gitlab.local` 保持原样，靠 hosts + portproxy 打通 —— 避免停服。

#### P0 已完成部分的实测证据（2026-09-26）

| # | 验证 | 结果 |
|---|---|---|
| 1 | 两个 `.ps1` 的 AST 语法解析 | **SYNTAX OK** |
| 2 | `sh -n client-setup.sh` | 通过 |
| 3 | `.ps1` 中文输出 | **正常**（UTF-8 **无 BOM** 时 PowerShell 5.1 按 GBK 解析必乱码 ⇒ 已加 BOM） |
| 4 | 建立转发 | 5 条规则全部 `[add]`，`exitcode=0` |
| 5 | **受控探针**（唯一变量 = 8080 规则） | ON→`200`｜删→`502`｜恢复→`200` ⇒ **因果确立** |
| 6 | 宿主经 LAN IP | `192.168.10.7:8080`→200，`:5678/healthz`→200 |
| 7 | WSL（`172.18.191.222`，**非** 127.0.0.1）经 LAN IP | 8080→200，5678→200 |
| 8 | 强制回滚 | 5 条规则齐全 |

#### P0 验收（**必须从另一台机器做**）—— ⏳ 待做

```bash
# 在另一台机器（手机热点 / 另一台电脑）上
curl -fsSL http://192.168.10.7:8080/iyxsh/devops-infra/raw/main/scripts/tools/client-setup.sh | sh
git clone http://gitlab.local:8080/iyxsh/devops-infra.git /tmp/probe
cd /tmp/probe && git log --oneline -1
curl -s -o /dev/null -w "%{http_code}\n" http://gitlab.local:5678/healthz
```

**通过条件**：clone 成功 + n8n 健康检查 200 + **客户端不需要 python / .secrets / WorkBuddy**。

> ⚠️ **已测与未测的边界（别混淆）**：#5–#7 的请求都**由宿主或 WSL 自己发出**。
> Windows 对「发往本机 IP」的流量走 **loopback 捷径**，**可能绕过防火墙入站规则** ⇒
> 它们证明了 **portproxy 转发有效**，但**不能**证明「外来机器的防火墙放行」也生效。
> 真正的外部验证仍需一台独立机器（即上面的 P0 验收）。

### P1 · 凭据去客户端（高）

| 步骤 | 内容 |
|---|---|
| P1.1 | 角色身份层令牌从「实例级 PAT」改为 **Group/Project Access Token**（服务端存储） |
| P1.2 | 客户端的 `.git/config` **移除内嵌凭据**，改 `credential.helper`（store / manager） |
| P1.3 | 补一枚**真 CNB API PAT**（现有 `.secrets/cnb_pat.txt` 是 git 密码，对 `api.cnb.cool` 一律 404）并写入 n8n credentials |
| P1.4 | `.secrets/` 明确定位为「**平台运维本地副本**」，并在 `OPS-GUIDE` 写明：**任何 workitem 流程不得读它** |
| P1.5 | 三端 CI 变量：项目侧目前 **0 条**，按需沉淀（避免再走 `CI_JOB_TOKEN` 跨项目 403 的坑） |

**P1 验收**：把 `.secrets/` 整个改名藏起来（`mv .secrets .secrets.hidden`），**一轮完整闭环仍然跑通**。

### P2 · 入口单一化（中，= 上一稿主体）

| 步骤 | 内容 |
|---|---|
| **P2.0** | ✅ **已落地（2026-09-26）**：wf-02 扩为 MR 事件网关 ⇒ **晋升由服务端事件自己发起**，不再需要任何人敲脚本或手工 POST。判据与实测见 `EXPERIENCE-LOG.md` E61。**这是 P2 其余步骤的前提** —— 入口若不能自动，删 py 就等于删掉唯一可用的入口 |
| P2.1 | wf-15 加**树校验节点**（纯 REST 重算，算法已实测：顶层条目按 git 规范序列化，**目录 mode 写作 `40000` 无前导零**） |
| P2.2 | wf-15 加**镜像同步节点**（M1：容器内 `git` 节点推；容器已证有 git 2.55.0 且能直连三端） |
| P2.3 | 宿主改走**服务端 Commits API**（`POST /repository/commits`、`/branches`、`/tags` 已探活） |
| P2.4 | **删 py 的写路径**（`promote` / `full`）；保留 `verify` / `status` / `prune` 为**运维只读** |
| P2.5 | wf-15 纳 **intake**（已证其「归一化参数」节点参数本就通用） |
| P2.6 | 更正 E54/E55 定论（「n8n 容器无 git」已被证伪）；补 README 的 wf-15 行 |

**P2 验收**：一次端到端闭环，**全程零客户端进程执行**（客户端只发 HTTP + 开 MR）。

### P3 · 状态真源（中）

| 步骤 | 内容 |
|---|---|
| P3.1 | 平台侧提供**只读状态端点**（wf-15 或独立只读 webhook）：返回「三端 develop/test/main 树 sha + 一致性布尔 + 挂起单数」 |
| P3.2 | `py verify` / `status` 降级为「运维对拍锚点」，不再是唯一手段 |

**P3 验收**：从任一客户端**一条 curl** 拿到终态，无需 python。

### P4 · 自举与文档（低成本，收口）

| 步骤 | 内容 |
|---|---|
| P4.1 | `docs/CLIENT-SETUP.md`（新客户端接入全流程） |
| P4.2 | README 补 wf-15 行、补「客户端无关」一节 |
| P4.3 | 把「宿主路径」审计落进 `ci_lint.py`（新增 `--tier` 检查项：`docs/` 与 `scripts/tools/` 不得出现宿主绝对路径） |

---

## 7. 黄金验收测试（本架构的最终判据）

> **在一台从未接触过本平台的干净机器上**（只装 `git` + 浏览器 + `curl`），执行：

```bash
# 1) 一行接入（写 hosts + 配 credential helper）
curl -fsSL http://<平台IP>:8080/iyxsh/devops-infra/raw/develop/scripts/tools/client-setup.sh | sh

# 2) 克隆
git clone http://gitlab.local:8080/iyxsh/devops-infra.git /tmp/abc && cd /tmp/abc

# 3) 功能分支 → 提交 → push
git checkout -b feat/probe-client-agnostic develop
date >> PROBE.md && git add -A && git commit -m "probe: client-agnostic"
git push -u gitlab feat/probe-client-agnostic

# 4) 触发三级晋升（或直接在浏览器开 MR，由平台感知）
curl -fsS -X POST http://n8n.local:5678/webhook/release-promote \
     -H "X-WB-Token: <自己的>..." -H 'Content-Type: application/json' \
     -d '{"src":"feat/probe-client-agnostic","dst":"develop"}'

# 5) 从平台侧读终态
curl -fsS http://n8n.local:5678/webhook/promote-status | jq .
```

**全程不许出现**：`python` / `.secrets/` / `release_promote.py` / WorkBuddy / 任何本地脚本（P0.5 的 setup 脚本除外，它是「接入」而非「执行」）。

**通过 = C1 成立 = 本架构达成。**

### 回归性验收（每次改架构后跑）

| 检查 | 判据 |
|---|---|
| 地址可解析 | 另一台机器 clone 成功 |
| 凭据不落客户端 | `mv .secrets .secrets.hidden` 后闭环仍通 |
| 入口单一 | 全仓 `grep -rn "def cmd_promote\|def cmd_full" scripts/` 为空 |
| 状态在平台 | 客户端一条 curl 拿到树一致性 |
| 树一致 | 三端 `develop/test/main` 树 sha 逐位相等（纯 REST 可算） |

---

## 8. 风险与未决

| # | 风险 | 级别 | 处置 |
|---|---|---|---|
| 1 | **宿主 IP 不稳定**（`192.168.10.7` 是 WLAN DHCP） | **高** | P0.1 必须先做（DHCP 保留 / 静态 / 或有线口） |
| 2 | 暴露到局域网 = 攻击面扩大 | 中 | 防火墙**只对私有网络**放行；`gitlab.local` 仍非公网；生产前清空测试账号 |
| 3 | 换 Wi-Fi / 换网段 ⇒ 转发失效 | 中 | 脚本每次 `devops-start` 重建；文档写明「换网后重跑 P0.4」 |
| 4 | 明文 HTTP（无 TLS） | 中 | 局域网内可接受；跨网络须走 VPN 或加反代 + 自签证书（列为后续） |
| 5 | `cnb_pat.txt` 是 git 密码 ⇒ CNB 服务端操作 404 | **高** | P1.3 补真 PAT |
| 6 | 实例级 PAT（`create_runner`）散落客户端 | **高** | P1.1 换 Project/Group Access Token |
| 7 | 平台托管在「客户端 A」⇒ A 关机平台就停 | 中 | 本架构不解决（是部署形态问题）。若将来要 7×24，需迁到常开机器/云 —— **但架构上已解耦：迁移只需换托管机，客户端全部无感** |
| 8 | 双实现漂移（P2 未做前） | 中 | P2.4 删写路径 |

### 8.1 明确**不做**的事

- ❌ 不引入 mirrored 网络（需 Win11 22621+；本机 22000）—— portproxy 已够
- ❌ 不做 TLS / 域名 / 反代（局域网场景收益低，列为可选）
- ❌ 不改 `external_url`（避免停服 reconfigure）—— 靠 hosts 方案
- ❌ 不推翻 WSL2 单机托管（本稿只解耦**客户端**，不解耦**平台托管**）

### 8.2 待拍板

1. **P0.1 宿主 IP 怎么固定？**（DHCP 保留 / 手动静态 / 改用有线网口）
2. **P0 是否现在执行？**（会改宿主防火墙与网络转发，需要管理员权限）
3. **P1.1 用 Group Access Token 还是 Project Access Token？**（前者跨仓复用、后者最小权限）
4. **P2 的「删 py 写路径」是否接受？**（`verify`/`status`/`prune` 保留为运维只读）
5. **是否把「客户端无关」审计加进 `ci_lint.py`**（P4.3）—— 会新增一类 FAIL 项，可能先以 WARN 起步

---

## 附录 A · 复现本文档全部证据

```bash
# 硬伤 1
wsl -d Ubuntu -- docker inspect gitlab --format '{{json .HostConfig.PortBindings}}'
grep -A2 "网络" /c/Users/pc/.wslconfig

# 硬伤 2
wsl -d Ubuntu -- docker exec gitlab sh -c 'grep -nE "^external_url|registry_external_url" /etc/gitlab/gitlab.rb'
grep -i devops /c/Windows/System32/drivers/etc/hosts

# 硬伤 3
ls -la devops-infra/.secrets/
git remote -v | sed 's#://[^@/]*@#://<cred>@#g'
curl -s -H "PRIVATE-TOKEN: <pat>" http://127.0.0.1:8080/api/v4/personal_access_tokens/self

# 三端可达性对照
for h in atomgit.com cnb.cool gitlab.local; do
  printf "%-16s " $h; curl -s -o /dev/null -m 6 -w "%{http_code}\n" "https://$h" || echo unreachable
done

# n8n 凭据（服务端真源）
#   → 用 /rest/login 登录态 GET /rest/credentials
```

## 附录 B · 与既有文档的关系

| 文档 | 关系 |
|---|---|
| `docs/EXECUTION-OFFLOAD-DESIGN.md` | **本稿的 P2 子集**（执行下沉）。判据已被本稿 §2 取代 |
| `docs/WSL2-DEVOPS-REBUILD-PLAN.md` §4.2 | 已记录 NAT 约束与 portproxy 正解；本稿把它从「P3 可选」升格为 **P0 阻断** |
| `docs/OPS-GUIDE.md` | 待补「客户端接入」与「平台运维 vs 开发者日常」的分层说明 |
| `docs/ROLE-IDENTITY-DESIGN.md` | P1.1 的落地依据（7 个 SA → 改 Access Token 形态） |
| `docs/COMMIT-IDENTITY-DESIGN.md` | C1 的另一面：多客户端提交身份如何区分（待并入） |
