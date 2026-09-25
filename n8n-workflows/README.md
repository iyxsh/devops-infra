# n8n 工作流库

本目录是 n8n 工作流的**唯一事实源**（JSON 版本化）。工作流经 `deploy.py` 部署到
n8n 容器（现役 **WSL2 平台**：`http://n8n.local:5678`，compose 网络 alias）。

> ⚠️ **2026-09-18 平台换代（PVE → WSL2）**：旧文档里的 `192.168.77.10`（gitlab-ce VM）/
> `192.168.77.11:5678`（n8n VM）/ 宿主端口转发 `127.0.0.1:5679` **全部作废**。
> 工作流 JSON 里也已不再写死端点 —— 见 §3.1。

设计总纲见 [`../docs/N8N-INTEGRATION-PLAN.md`](../docs/N8N-INTEGRATION-PLAN.md)。
本 README 只讲**怎么部署**与**边界铁律**。

---

## 1. 三条铁律（改工作流前必读）

**① n8n 只能 HTTP，不能执行。**
n8n 跑在容器里，没有 shell、没有 git、没有 docker、够不到宿主 `devops-stop.cmd`。
所以 n8n 的职责被限定为 **探测 / 编排 / 通知 / 建单 / 跨执行挂起**；
一切"执行"（推镜像、停栈、清 registry、跑脚本）都由 **WorkBuddy / 宿主** 承担。
工作流因此统一采用「**探测 → 建单（`wb::n8n` 标签）→ WorkBuddy 消费**」的形状。

**② 工作流 JSON 里不得出现任何密钥。**
n8n 只对 **Credentials** 做加密（`N8N_ENCRYPTION_KEY`），节点参数是**明文**落库的。
因此：
- 需要鉴权的 HTTP 一律走 HTTP Request 节点 + n8n Credential；
- JSON 里写占位字符串 `"__CRED_GITLAB_HEADER__"` / `"__CRED_ATOMGIT_QUERY__"`，
  `deploy.py` 部署时替换为真实凭据引用；
- **Code 节点拿不到凭据**（本版本 `getCredentials` / `$credentials` 均不可用、
  `$env` 被拒），所以 Code 节点只做纯计算，绝不发带鉴权的请求。

**③ 容器内跨服务调用必须用 compose 网络 alias（服务名），不能用 `localhost`。**
n8n 访 GitLab 写 `http://gitlab.local:8080`，探 registry 写 `http://gitlab.local:5050`。
`localhost` 在容器里指向**容器自己** —— 这是 PVE 时代 CI/registry/webhook 三条链路
集体失败的头号根因。宿主侧则用 hosts 里的 `127.0.0.1 gitlab.local|n8n.local` 复用同一批
域名（注意宿主访问要带 `:8080` / `:5678`，因为 80 无监听）。

---

## 2. 凭据（n8n Credentials）

| 名称 | 类型 | 用途 | 注入方式 |
|---|---|---|---|
| `GitLab PAT (n8n)` | `httpHeaderAuth` | GitLab REST API（`PRIVATE-TOKEN` 头） | `authentication=genericCredentialType` |
| `Atomgit PAT (n8n)` | `httpQueryAuth` | Atomgit v5 API（`?access_token=`） | 同上，`genericAuthType=httpQueryAuth` |
| `CNB PAT (n8n)` | `httpHeaderAuth` | CNB（cnb.cool）API（`Authorization: Bearer`） | 同上，`genericAuthType=httpHeaderAuth` |

三者由 `deploy.py` **幂等自动创建**（不存在则建，存在则复用），密钥来源：
`.secrets/gitlab_pat.txt`、`.secrets/atomgit.env`、`.secrets/cnb_pat.txt`（均已 gitignore）。

> **三端镜像的真实拓扑（2026-09-12 用户定论 → 当晚切换）**：`gitlab.local` + `atomgit`（国内）
> + `CNB`（cnb.cool，国内）。**`gitcode` 经核实不是真实 remote，已移除**；**`github` 被墙不可达，已由 CNB 取代，不进 n8n 探测**。故 `wf-04`
> 校验 **gitlab.local + atomgit + CNB** 三端，CNB 走 `Authorization: Bearer` 鉴权且需
> `Accept: application/json` 头（否则端点返回 406）。

> ⚠️ 凭据由 `N8N_ENCRYPTION_KEY` 加密。该 key 现由 **`wsl2/docker-compose.yml` 的 env**
> 从 `wsl2/.env` 注入（**不入库**，务必与备份一起留存）。**key 丢失 = 凭据不可解密。**
> （旧记载指向 `provisioning/n8n.sh` 与 guest `/opt/n8n/.env` —— 均随 VM 世代退役。）

---

## 3. 部署

```bash
cd n8n-workflows
python deploy.py                 # 部署全部 wf-*.json（按 name 幂等：存在则 PUT，否则 POST）
python deploy.py --activate      # 部署并激活
python deploy.py --dry-run       # 只看计划
python deploy.py wf-04-mirror-verify.json    # 只部署一个
```

`deploy.py` 会先确保三个 Credential 存在，再替换 JSON 中的占位符。
API Key 取自 `.secrets/n8n_api_key.txt`（需含 `workflow:*` / `credential:*` / `execution:*`）。

> **注意**：`n8n_api_key.txt` 是**实例绑定**的。WSL2 的 n8n 是全新实例，
> 旧 key 无效 —— 需先在 n8n UI 用 owner 账号登录后 `Settings → API → Create API Key`
> 重新生成，覆盖该文件。

### 3.1 端点占位符（2026-09-18 引入，消灭写死 IP）

PVE 时代 9 个工作流把 `192.168.77.10` / `192.168.77.11` 与数字项目 id `11` 写死在
节点参数里，一共 58 处 —— 换一次平台就要手改 58 处。现在 JSON 里只留占位符：

| 占位符 | 默认值 | 含义 |
|---|---|---|
| `__GITLAB_HOST__` | `gitlab.local:8080` | GitLab 主机（HTTP） |
| `__REGISTRY_HOST__` | `gitlab.local:5050` | Container Registry 主机 |
| `__N8N_HOST__` | `n8n.local:5678` | n8n 自身对外地址（webhook / Form 展示） |
| `__GITLAB_PROJECT_ID__` | `1` | 运维工单项目 id |

> ⚠️ 占位符**只代表 `host[:port]`，不含 scheme**。源里已是 `http://<占位符>/...`，
> 若占位符含 `http://` 会拼成 `http://http://...`。

解析优先级：**环境变量 > `.secrets/devops.env` > 内置默认**。
换平台只改一处：

```bash
# .secrets/devops.env
GITLAB_HOST=gitlab.local:8080
REGISTRY_HOST=gitlab.local:5050
N8N_HOST=n8n.local:5678
GITLAB_PROJECT_ID=1        # 实际 id 用 GET /api/v4/projects?search=ops 查
```

另外 `wf-05` 的「项目清单」不再用数字 id，改为 **URL 编码的仓库路径**
（`/projects/iyxsh%2FAstrologAsStar/pipelines`）—— 路径跨实例稳定，id 不稳定。

---

## 4. 工作流清单

### 已实现并激活

| 文件 | 工作流 | 触发 | 职责 | 产出 |
|---|---|---|---|---|
| `wf-01-health-check.json` | 平台健康巡检 v2 | 每 5 分钟 | HTTP 探 GitLab / n8n / registry | 故障建单 `wb::n8n,wb-type::bug`；恢复自动关单（状态跃迁，不刷屏） |
| `wf-02-gitlab-event-gateway.json` | GitLab 事件网关 | GitLab webhook `gitlab-event-relay` | 只接管 **pipeline 终态**；issue/note/MR/wiki 显式丢弃（防双写回环） | CI 失败建单（含流水线链接），同项目再失败追加评论不重复建单 |
| `wf-04-mirror-verify.json` | 三端镜像漂移探测 | 每小时 + webhook `mirror-verify` | 比 GitLab / Atomgit / CNB 的 HEAD SHA（CNB 由 cnb.cool 云端校验，不进 n8n） | 漂移建单 `wb-type::action` 请 WorkBuddy 补推；同步后自动关单 |
| `wf-05-vm-power-guard.json` | 栈停机守卫（原「VM 电源守卫」） | webhook `wb-vm-power-guard` | 按**仓库路径**查 GitLab running/pending 流水线 | **同步 JSON 应答** `{safe_to_stop, active_pipelines, ...}`；只做决策，停栈仍由宿主 `devops-stop.cmd` 执行 |
| `wf-06-daily-brief.json` | 每日晨报 | 每日 08:00 | 汇总开放工作项 | 追加到滚动晨报线程 issue |
| `wf-07-storage-audit.json` | 存储巡检 | 每日 07:30 + webhook `storage-audit` | GitLab `statistics=true` 制品/仓库/存储体积 + registry 仓库数 | 超阈值建单 `wb-type::action`（建议 GC）；回落自动关单 |
| `wf-08-approval-gate.json` | 高风险动作审批闸门 | webhook `wb-approval` | 建审批工单 → **Wait 挂起 30 分钟** → 未决催办 | 审批工单（`approval::pending`），人工 `/approve` 由 WorkBuddy 推进 |
| `wf-10-ops-panel.json` | 运维请求面板 | n8n Form `/form/wb-ops-form` | 人工一键提交运维请求 | 运维工单 |

### 已停用的历史工作流（保留在 `legacy/`）

| 文件 | 说明 |
|---|---|
| `platform-health-monitor` | 初版坏骨架，被 `wf-01` 取代 |
| `GitLab 新项目 → WorkBuddy` / `GitLab 事件 → WorkBuddy` | 依赖已废弃的 Agent Mail（SMTP）中继，被 `wf-02` + bridge 轮询取代 |

---

## 5. 关键设计点（踩过的坑，别改回去）

- **多上游 Code 节点会按分支各跑一次**，只有最后一次拿到完整输入。
  所以 `wf-04` 的「比对」有 2 个上游（GitLab / Atomgit）时会跑 2 次 —— 判定逻辑必须让**残缺运行无害**：
  `close` 的条件是「无 drift **且** 无 unknown」，否则中间那几次会把仍有效的告警误关。
- **`neverError` + `fullResponse`**：探测类 HTTP 节点统一开这两项，保证非 2xx 也产出
  一项（下标与上游清单 1:1 对齐，用下标回连项目名）。
- **Item 不携带身份时靠下标对齐**：故 `wf-04` 对"没有该镜像端"的项目填一个占位 URL
  （本机 healthz），而不是用 IF 过滤 —— 过滤会让下标错位。
- **防回环三层**：n8n 建的对象都带 `wb::n8n`；n8n 不监听带 wb 标签的对象；
  WorkBuddy 按其待处理态消费。
- **`responseMode`**：需要同步返回用 `responseNode` + `respondToWebhook`
  （`wf-05`）；Form Trigger 工作流**不能**用 `respondToWebhook`，要用 Form 节点的
  `operation:completion`（`wf-10` 的教训）。
- **端点走占位符，项目走路径**（2026-09-18 平台换代时确立）：不要把
  `gitlab.local:8080` / `n8n.local:5678` / 数字 project id 写进节点参数。
  数字 id 会随 GitLab 实例重建而变（旧平台运维工单项目是 **#11**，新平台根本不存在），
  而仓库路径 `/projects/iyxsh%2FAstrologAsStar/...` 跨实例稳定 —— 已全量改造（58 处）。

---

## 6. 验收记录

> 下表是 **PVE 时代**的实测证据，保留作为「这些工作流确实跑通过」的历史凭据。
> 平台迁到 WSL2 后端点 / project id 全变，**需在新平台重跑一遍**（见 §3.1）。

| 项 | 证据（PVE 期） |
|---|---|
| 凭据化读 | `wf-04` 读出 devops-infra `a5a04314` / AstrologAsStar `cb365a6d`，两端 `in_sync` |
| 凭据化写 | `wf-01` 自建/自闭告警；`wf-02` 自动建 **#12 `[n8n] CI 失败: iyxsh/ZM`**（真实流水线 77 失败）；`wf-08` 建审批工单 #13 |
| 同步应答 | `POST /webhook/wb-vm-power-guard {"vm":"gitlab-ce"}` → `safe_to_stop:false`（捕获真实运行中的 ZM #77） |
| 存储盘点 | `wf-07` → 制品 283 MB / 存储 704 MB / registry 9 个仓库，未超阈值 |
| 密钥零残留 | 全仓 `grep` 无 PAT 字面量；Code 节点无密钥；JSON 仅剩 `__CRED_*` / `__*_HOST__` 占位符 |
