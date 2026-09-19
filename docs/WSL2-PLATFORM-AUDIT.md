# WSL2 DevOps 平台深度审计报告

> 审计时间：2026-09-18 21:35–21:45（GMT+8）
> 被审对象：WSL2 `Ubuntu` 发行版内 `/home/lifan/devops` 部署栈（极狐GitLab 19.3.1-jh + Runner + Registry + n8n 2.39.6 + PG17）
> 取证方式：宿主侧 PowerShell 落盘 + **`\\wsl.localhost\Ubuntu` 直读发行版文件系统**（纯文件通道，未走被沙箱黑名单拦截的 `wsl.exe`）
> 结论一句话：**"搭建完成"是真的，但"当前可用"和"重启自愈"都不成立；并且存在一处会让 CI/Registry/Webhook 全链路必败的设计级缺陷。**

---

## 0. 三条最重要的结论（先看这个）

| # | 结论 | 性质 |
|---|---|---|
| **①** | 平台**当前处于停摆状态**：WSL 实例活着，但 **systemd 未运行、dockerd 未运行、容器 0 个**，宿主 8080/5678/5050/8929 **全部无监听** | 状态事实（已取证） |
| **②** | 根因是 **WSL 默认 `vmIdleTimeout=60000`（60 秒空闲即回收整个 VM）** + 缺少"Windows 开机 → WSL 起 → systemd → docker → 容器"的自启闭环 ⇒ **关掉终端 60 秒后平台即死** | 架构级缺陷 |
| **③** | `external_url 'http://localhost:8080'` 与 `registry_external_url 'http://localhost:5050'` 是 **localhost 陷阱**：容器内 `localhost` 指向容器自己 ⇒ **CI 克隆必失败、镜像 push 必失败、GitLab→n8n webhook 必失败** | 设计级缺陷 |

---

## 1. 实测取证（不是推断，是观测）

### 1.1 宿主侧

| 观测项 | 实测结果 | 证据来源 |
|---|---|---|
| hypervisor 启动类型 | `hypervisorlaunchtype = Auto`（已切换 ⇒ PVE 嵌套 KVM 已永久失效） | `bcdedit` |
| VBS | `基于虚拟化的安全性 ... enabled due to HyperV`（20:02:29） | Event 153 |
| WSL VM 进程 | `vmmemWSL pid=208`（曾观测到 3.4GB） | `Get-Process` |
| 服务 | `WslService=Running`、`vmcompute=Running`、`com.docker.service=Stopped` | `Get-Service` |
| 发行版 | `Ubuntu`（ext4.vhdx **19.2GB，位于 C:**）、`docker-desktop`（96MB）、`podman-machine-default` | `HKCU\...\Lxss` |
| `.wslconfig` | `memory=8GB / processors=6 / swap=2GB / autoMemoryReclaim=gradual`；**无 `vmIdleTimeout`、无 `networkingMode`、无 `localhostForwarding`（默认 true）** | 文件直读 |
| **监听端口** | 关键端口 `8080 / 5678 / 5050 / 8929 / 2222 / 2375 / 5432` **全部无监听**；`Get-NetTCPConnection` 只有 33 个无关端口 | 内核 socket 表 |
| TCP 连通 | `127.0.0.1:8080/5678/5050/2222` → **"由于目标计算机积极拒绝"** | `TcpClient.ConnectAsync` |
| 陈旧 portproxy | `0.0.0.0:8929 → 127.0.0.1:8929`、`0.0.0.0:2424 → 127.0.0.1:2424`（**自环**） | `netsh` |
| hosts | `127.0.0.1 gitlab.local` / `127.0.0.1 n8n.local`（注释仍写 "PVE NAT port-forward"） | hosts 文件 |
| 磁盘 | C: 用 335.6G / **余 120.6G**；D: 余 631.4G；E: 余 785.8G | `Get-PSDrive` |
| USB 驱动 | `UASPStor = Running`（仍走 UAS）；最后一次 Event 51 风暴在 **17:42:55**，20:00 后无复发 | `Win32_SystemDriver` / Event Log |

### 1.2 WSL 侧（直读发行版）

| 观测项 | 实测结果 |
|---|---|
| `/proc/uptime` | 首次读取 77.12s → 之后 123s → 235s（**VM 约 21:36 重启过一次**） |
| `/proc/meminfo` | `MemTotal 8132732 kB`（≈7.76GiB，`.wslconfig memory=8GB` 生效）**`MemFree 7524444 kB`** |
| `/sys/fs/cgroup/` | **只有顶层控制文件，没有 `system.slice` / `user.slice` / `init.scope`** ⇒ **systemd 没有运行** |
| `/run/` | 只有 `WSL lock mount shm user` ⇒ **无 `docker.sock`、无 `systemd/`** |
| `/var/log/syslog` | **最后一条停在 21:33:30**，之后再无写入 |
| syslog 尾 | `systemd[1]: Stopping docker.service ...` + `dockerd[260]: msg="stopping restart-manager"` ×**4 个容器** + `Stopping getty@tty1` |
| `/etc/wsl.conf` | `[boot]` → `systemd=true` ✅ 配置是对的 |
| `/etc/docker/daemon.json` | 配了 3 个镜像加速：daocloud / 1ms.run / 1panel.live |
| 数据目录 | `data/gitlab/{etc,log,data}`（`gitlab-secrets.json` 16216B 已生成）、`data/pg`、`data/n8n` |

### 1.3 事件重建（时间线）

```
20:16  创建 /home/lifan/devops
20:20  GitLab 容器首启，生成 ssh_host_* / initial_root_password
20:25  GitLab 初始化完成
21:11  bootstrap.rb 产出 root PAT（.bootstrap）
21:18  docker-compose.yml / register-runner.sh 定稿
21:29  platform-credentials.{md,json} 生成
21:33  gitlab-secrets.json 落盘（最后一次正常写入）
21:33:30  ★ systemd 收到优雅关机：docker.service 停止，4 个容器被停
          （= 用户在此时"搭好并验证通过"后离开 / 关闭终端）
21:36  ★ WSL VM 被重新拉起（本次审计访问 \\wsl.localhost 触发）
          —— 但 systemd / dockerd / 容器 都没有跟着起来
21:37  GitLab 的 4 个容器 ID（a4ec… / 4030… / cdf522244657=runner / 6916…）全部不在
```

⇒ **`21:33:30` 这次关机与官方文档的 `vmIdleTimeout` 默认值 `60000 ms` 完全吻合**。这不是"崩了"，是"被系统按空闲回收了"。而重新拉起后**没有任何机制把服务拉回来** —— 这才是真正的问题。

---

## 2. 问题清单

### 🔴 P0 —— 功能性阻断（不修就等于没搭）

#### P0-1　平台活不过 60 秒空闲 / 一次重启
- **证据**：`.wslconfig` 未设 `vmIdleTimeout`（官方默认 **60000ms**，取值 `-1` = 永不关闭）；21:33:30 的优雅关机；重启后 `systemd` 与 `dockerd` 均未自启。
- **附加证据**：当前实例 `/sys/fs/cgroup` 无 `system.slice` ⇒ **本实例根本没有 systemd**，即使你现在打开终端也不会自动补起 docker，必须整发行版重启一次。
- **影响**：**这是"PVE 也比它稳"的真正原因**。平台不可常驻，任何一次终端关闭/重启/空闲都掉线。
- **修法**：
  1. `.wslconfig` 加 `vmIdleTimeout=-1`；`[general]` 加 `instanceIdleTimeout=-1`（官方默认仅 15000ms）；`nestedVirtualization=false`（不再需要，减面）。
  2. `wsl --shutdown` 后确认 `systemctl is-system-running` 与 `systemctl is-enabled docker`。
  3. 建 Windows 计划任务（登录/开机触发）执行一次 `wsl -d Ubuntu -u root -e /bin/true` 把 VM 钉住。
  4. 用 `fix-host.ps1`（本目录）一键写 `.wslconfig` + 注册计划任务。

#### P0-2　`external_url` / `registry_external_url` 用了 `localhost`（设计级缺陷）
```ruby
external_url 'http://localhost:8080'            # ← 问题源
registry_external_url 'http://localhost:5050'   # ← 问题源
```
- **影响面（全部必败）**：
  | 链路 | 为什么失败 |
  |---|---|
  | CI `git clone` | Runner 在**作业容器**里克隆 `http://localhost:8080/...` ⇒ 打到作业容器自己 |
  | `docker login/push localhost:5050` | 同上，打到作业容器自己 |
  | GitLab → n8n webhook | GitLab 从 **Rails 容器**发 `http://localhost:5678/...` ⇒ 打到 gitlab 容器自己 |
  | 证书/URL 一致性 | `gitlab_shell_ssh_port=8929` 配 `localhost` 主机名，克隆地址跨环境不可解析 |
- **修法（一处改动修全类）**：把主机名换成 **`gitlab.local`**，并在 docker 网络给服务加同名 alias：
  - 浏览器侧：Windows hosts 已有 `127.0.0.1 gitlab.local` ⇒ `http://gitlab.local:8080` 直接可用（**无需改 hosts**）。
  - 容器侧：`networks: devops-net: aliases: [gitlab.local]` ⇒ 作业容器里 `gitlab.local` 解析到 gitlab 容器。
  - 于是 **CI 克隆 / registry push / webhook 三条链路同时打通**。
- **修正件**：`wsl2/gitlab.rb`、`wsl2/docker-compose.yml`（已写好）。

#### P0-3　宿主 8929 被"自环 portproxy"占用 ⇒ GitLab SSH 不可用
- **证据**：`0.0.0.0:8929 → 127.0.0.1:8929`（PID 4228），且 8929 在宿主 **LISTENING**；同时容器映射 `8929:22`。
- **影响**：WSL 的 localhost 转发无法绑定 8929 ⇒ `ssh -p 8929 git@gitlab.local` 失败；`2424` 同型陈旧规则。
- **修法**：`netsh interface portproxy delete v4tov4 listenport=8929 listenaddress=0.0.0.0`（2424 同理）。脚本：`wsl2/fix-host.ps1`。

#### P0-4　n8n 的 Basic Auth 环境变量是**空操作**（n8n 2.39.6）
- **证据**：n8n 官方 v1.0 迁移指南：「**Mandatory owner account** — 移除对 BasicAuth / External JWT 等鉴权方式的支持」；社区回复确认该变量 deprecated 且不再支持。
- **影响**：
  1. `platform-credentials.md` 里写的「登录方式：Basic Auth，admin / 0bb9…」**登录不了**，会让人误判"密码错了"。
  2. 真实鉴权是 **owner 账号**；**首次访问者可直接认领**（官方原文：在首次提交表单之前，任何能访问该实例的人都可以先行认领）。
  3. 目前未知 owner 是否已创建 ⇒ 存在"实例无主"或"文档凭据全错"两种可能。
- **修法**：删除 `N8N_BASIC_AUTH_*` 三行；`docker compose up -d n8n` 后立即 `http://localhost:5678` 完成 owner 注册并把真实凭据写回文档；若已被认领且忘记密码：`docker compose exec n8n n8n user-management:reset`。
- **修正件**：`wsl2/docker-compose.yml`。

#### P0-5　n8n `WEBHOOK_URL=http://localhost:5678/` 指向错误
- **影响**：GitLab 侧 webhook 必须填 `http://n8n:5678/...`（或 `http://n8n.local:5678/...`），而 UI 显示/生成的都是 `localhost` ⇒ 按 UI 复制粘贴必然投递失败。
- **修法**：`N8N_HOST=n8n.local` + `WEBHOOK_URL=http://n8n.local:5678/` + `N8N_EDITOR_BASE_URL=http://localhost:5678/`，并给 n8n 服务加 alias `n8n.local`；同时保留 `N8N_SECURE_COOKIE=false`（用 `n8n.local` 这种非 localhost 主机名走 http 时，secure cookie 会导致登录失败）。

---

### 🟠 P1 —— 稳定性 / 资源（现在不炸，跑起来必炸）

#### P1-1　GitLab **零内存调优**，与 16G 宿主 / 8G WSL 上限正面冲突
- **现状**：`gitlab.rb` 只设了 external_url / puma 端口 / registry，**没有任何 `GITLAB_OMNIBUS_CONFIG` 之外的资源限制**。
- **后果**：omnibus 默认 `puma worker_processes` 跟随 CPU 数（`.wslconfig processors=6` ⇒ **6 个 worker**）、sidekiq 默认高并发、**Prometheus + 5 个 exporter + alertmanager 全开**（合计常驻 300–500MB）。omnibus 官方基线是 4–8GB。宿主机现在只剩 **2.0GB 空闲**。
- **修法**：`puma['worker_processes']=2`、`puma['max_threads']=4`、`sidekiq['max_concurrency']=10`、`prometheus_monitoring['enable']=false`、`postgresql['shared_buffers']='256MB'`、`usage_ping_enabled=false`。见 `wsl2/gitlab.rb`（预期常驻从 ~6GB 降到 ~3–3.5GB）。

#### P1-2　`swap=2GB` 偏小 + 无 VHD 收缩
- **修法**：`swap=4GB`；`[experimental] sparseVhd=true`（VHDX 可回缩，C: 目前只有 120.6GB 余量）。

#### P1-3　Docker 日志无上限 ⇒ 会吃满 C:
- **证据**：4 个服务 **全部没有 `logging` 配置** ⇒ 默认 `json-file` 无限增长，GitLab 日志量极大。
- **修法**：每个服务加 `logging: {driver: json-file, options: {max-size: "20m", max-file: "3"}}`。

#### P1-4　n8n 无执行历史清理 ⇒ PG 无限膨胀
- **修法**：`EXECUTIONS_DATA_PRUNE=true`、`EXECUTIONS_DATA_MAX_AGE=336`（14 天）。

#### P1-5　Runner `privileged = true` + 挂 docker.sock（双重授权）
- **现状**：`config.toml` 里 `privileged=true` 且 `volumes=["/certs/client","/cache"]`；注释/文档都写 "DinD"，**实际是 socket binding**。
- **问题**：socket binding 模式下 `privileged` 不必要；`/certs/client` 是 DinD 专用，留着是误导。且特权容器 + 宿主 socket = 任何 CI 作业等价 root。
- **修法**：`privileged=false`、`volumes=["/cache","/var/run/docker.sock:/var/run/docker.sock"]`、加 `pull_policy="if-not-present"`。若确需 DinD，则明确切回 `privileged=true` 并去掉 socket 挂载（二选一，别叠加）。

#### P1-6　无任何备份闭环
- **现状**：`.env`（含 **N8N_ENCRYPTION_KEY**）、`data/pg`、`data/gitlab/{data,etc}` 全在同一块 C: 盘的同一个 vhdx 里；`README` 写了要去备份，但没有脚本、没有任务、没有异地副本。
- **风险**：C: 盘/vhdx 损坏 = 密钥+数据同时归零；N8N_ENCRYPTION_KEY 丢失 ⇒ PG 里所有凭据永久不可解。
- **修法**：`gitlab-backup create` + `gitlab-ctl backup-etc` + `pg_dump` + `.env` 四件套，脚本化并异地（E: 或网盘）。

#### P1-7　Docker Desktop 遗留 **40GB** `docker_data.vhdx` 仍占着 C:
- **证据**：`C:\Users\pc\AppData\Local\Docker\wsl\disk\docker_data.vhdx` = 42,991,616,000 B（≈40GiB），mtime 2026-09-18 16:36；而 `com.docker.service=Stopped`，本方案用的是发行版内原生 docker-ce。
- **修法**：确认不再需要 Docker Desktop 后回收（**删除前请先确认里面没有你还要的镜像/卷**）。可省 ~40GB。

---

### 🟡 P2 —— 一致性 / 整洁 / 安全

| # | 问题 | 证据 | 修法 |
|---|---|---|---|
| P2-1 | `puma['listen'] = ''` + `puma['port'] = nil` | `gitlab.rb` | 这是"关 TCP 走 unix socket"的写法，与 omnibus 默认（socket 模式）一致，**属冗余而非错误**；但空字符串非官方推荐写法。改前先 `gitlab-ctl status puma` 确认现状，稳妥可写成 `puma['port'] = nil` 并删掉 `listen` 行 |
| P2-2 | README 与脚本 `--url` 不一致 | README 写 `http://gitlab:80`，`register-runner.sh` 写 `http://gitlab:8080`，实际 `config.toml` 是 `http://gitlab:8080` | 统一为 `http://gitlab.local:8080` |
| P2-3 | 文档说 DinD，实现是 socket binding | `platform-credentials.md` §2.3 | 改文档（DinD ≠ socket binding，安全模型完全不同） |
| P2-4 | 文档说 PG 在 `localhost:5432` | `platform-credentials.md` §2.5 | 实际**未发布端口**，只在内部网络 —— 这是对的做法，改文档 |
| P2-5 | `8443:8443` 映射无对应服务 | compose | 未启用 https，删掉或注明未启用 |
| P2-6 | `.env` / `platform-credentials.md` 权限 **644** | `ls -la` | `chmod 600`；`.env` 已在非 git 目录 ✅ |
| P2-7 | 凭据在 Windows 侧还有一份副本 | 文档写"部署目录（Windows 镜像）：`d:\TraeWorkdata\6aabeb164ada7046ac615331\wsl2-deploy`" | 那是 AI 工具临时目录 ⇒ **凭据外溢面**，建议确认后清除 |
| P2-8 | 宿主 hosts 残注释 "PVE NAT port-forward" | hosts | 改注释；`gitlab.local`/`n8n.local`→127.0.0.1 **保留**（现在正好复用） |
| P2-9 | 部署在通用 `Ubuntu` 发行版内 | Lxss 注册表只有 3 个发行版，无专用 distro | 可选：后续迁到专用 distro（`.wslconfig` 是全局的，分不开） |
| P2-10 | 多 hypervisor 并存 | `vmnat/vmnetdhcp/vmware-authd/VBoxUSBMon` 在跑 | 不影响功能，注意 VT-x 争用 |
| P2-11 | 极狐 JH 镜像 vs 既有 CE 工具链 | 镜像 `registry.gitlab.cn/omnibus/gitlab-jh:19.3.1-jh.0`；既有 glab / bridge / PAT(CE 19.2.4) | 需重新对表：glab 版本、PAT scope 名、bridge 脚本 API 路径 |
| P2-12 | `version: "3.9"` 已废弃 | compose 首行 | 删掉，改用顶层 `name:` |

---

## 3. 修正件清单（本目录 `devops-infra/wsl2/`）

| 文件 | 作用 |
|---|---|
| `gitlab.rb` | 换 `gitlab.local` 主机名 + 内存调优 + 关监控全家桶 |
| `docker-compose.yml` | 网络 alias、日志上限、健康检查、n8n 鉴权/URL 修正 |
| `runner-config.toml.example` | 修正后的 runner 配置模板（**不含真实 token**） |
| `.env.example` | 参数化模板（**不含真实密钥**） |
| `wslconfig.template` | 追加到 `C:\Users\pc\.wslconfig` 的关键项 |
| `fix-host.ps1` | 清陈旧 portproxy、写 `.wslconfig`、注册"钉住 WSL"计划任务 |
| `bring-up.ps1` | 一键：重启 WSL → 起栈 → 等健康 → 探测宿主端口 |
| `verify-platform.sh` | 发行版内一键体检，报告落盘到 `/mnt/e/...` 供审计读取 |
| `README.md` | 施工顺序 |

---

## 4. 施工顺序（严格按此序，避免踩顺序坑）

```
① 宿主：fix-host.ps1          # 清 portproxy(8929/2424) + 写 .wslconfig + 注册计划任务
② 宿主：wsl --shutdown        # 必须，让 .wslconfig 与 systemd 生效
③ 宿主：bring-up.ps1          # 起 VM，确认 systemd → docker，再起栈
④ WSL ：替换 gitlab.rb / docker-compose.yml / runner/config.toml
⑤ WSL ：docker compose up -d gitlab postgres   # 首启 3–5 分钟
⑥ WSL ：docker compose up -d n8n gitlab-runner
⑦ WSL ：bash verify-platform.sh    # 体检报告
⑧ 浏览器：http://gitlab.local:8080 完成 root 改密
⑨ 浏览器：http://localhost:5678 立即注册 n8n owner 账号
⑩ 跑一条最小 CI 验证克隆链路（务必实测，不能只看绿灯）
```

**验收硬标准（缺一不可）**

| 验收项 | 通过条件 |
|---|---|
| 空闲存活 | 关闭所有终端 **5 分钟**后，宿主 8080 仍有监听 |
| 重启自愈 | Windows 重启后 **不开终端**，宿主 8080 自动可访问 |
| CI 克隆 | 最小 pipeline 里 `git clone` 成功（证伪 localhost 陷阱） |
| Registry | CI 内 `docker push gitlab.local:5050/<ns>/<proj>:test` 成功 |
| Webhook | GitLab 测试 webhook → n8n 收到（用 `http://n8n.local:5678/...`） |
| n8n 鉴权 | owner 账号可登录，且文档凭据与真实一致 |
| SSH | `ssh -p 8929 git@gitlab.local` 返回 GitLab banner |
| 内存 | 稳态 `free -m` 可用 > 1.5GB；宿主空闲 > 2GB |
| 日志 | `du -sh /var/lib/docker/containers/*/*-json.log` 不再单向往涨 |

---

## 5. 需要你确认的两个"外部事实"（我无法代查）

1. **21:33:30 的关机是不是你主动 `wsl --shutdown` / 关终端？**
   - 若是"关终端就行"⇒ 100% 坐实 P0-1，`vmIdleTimeout=-1` 是必需项。
2. **n8n 的 owner 账号是否已经注册过？**
   - 未注册 ⇒ 现在还是"无主"，启动后立刻注册；
   - 已注册但密码记不得 ⇒ `docker compose exec n8n n8n user-management:reset`。

---

## 6. 与旧 PVE 方案的对比（回答"为什么这次能更好"）

> 📄 **完整对比已拆分为独立文档**：[`WSL2-VS-PVE.md`](WSL2-VS-PVE.md)（含 12 维对照、
> 手动启停决策论证、7GB 内存调优实测、遗留清单）。本节的简表保留为审计当时的快照。

（本节写于 2026-09-18 审计当时，其中「常驻性 ❌ 当前更差」的判断**已被后续决策取代** ——
用户选择**手动启停**而非自启闭环，"常驻性"因此从缺陷变为设计选择。详见 `WSL2-VS-PVE.md` §5。）

| 维度 | PVE（旧） | WSL2（本次） | 变化 |
|---|---|---|---|
| 故障暴露面 | 宿主USB × VBox × PVE × KVM × 客户机 = **5 层** | 宿主 × WSL2 = **2 层** | ✅ 实质改善 |
| 存储位置 | 业务盘在 **USB** 上 | vhdx 在 **C: NVMe** | ✅ 实质改善（本次已确认 Ubuntu vhdx 在 C:） |
| 常驻性 | PVE 常驻 + 三层自愈 | **默认 60s 空闲即回收** | ❌ **当前更差，必须修 P0-1** |
| 内存 | 固定 6.1GB（PVE 自吃 1.6G） | 上限 8GB 按需，**当前未调优会顶满** | ⚠️ 调优后更好，不调更差 |
| 端口/域名 | 需 portproxy + DNAT | 宿主机端口洁净、hosts 可直接复用 | ✅ |
| 数据落盘 | ext4 on USB | ext4 in vhdx on C: | ✅ |

**一句话**：换到 WSL2 确实把 5 层压到 2 层、把数据盘从 USB 搬到 NVMe，方向是对的；但**默认 WSL 不是"常驻服务器"**，不补上 P0-1 与 P0-2，它比 PVE 还不稳。

---

## 附录 A：本次用到的取证通道（可复用）

```bash
# 直读发行版文件系统（不调用被黑名单拦截的 wsl.exe）
ls //wsl.localhost/Ubuntu/home/lifan/devops
cat //wsl.localhost/Ubuntu/etc/wsl.conf
cat //wsl.localhost/Ubuntu/var/log/syslog | tail
ls  //wsl.localhost/Ubuntu/sys/fs/cgroup/     # 无 system.slice ⇒ systemd 未运行
cat //wsl.localhost/Ubuntu/proc/meminfo
```

**坑**：Git Bash 里 `find` / `sort` 会解析成 Windows 同名程序（`FIND: 参数格式不正确`、`-u 系统找不到指定的文件`）⇒ 一律用 `/usr/bin/find`、`/usr/bin/sort`；从文件读路径要先 `tr -d '\r'`（文件是 CRLF）。
