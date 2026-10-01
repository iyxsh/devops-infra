# DevOps 平台运维手册（OPS GUIDE）

> 本手册沉淀本项目全部关键经验与操作流程，随项目仓库（GitLab + CNB + Atomgit）迁移。
> 最后更新：**2026-09-25**
>
> ⚠️ **代际提醒**：本手册跨过一次平台换代。**§1–§3、§5 已于 2026-09-25 改写为现役
> WSL2 + 原生 docker-ce 形态**；而 **§4 故障速查是逐年累加的档案**，其中带
> *历史档案（VirtualBox/PVE/FreeBSD 平台，已退役）* 标记的条目只作排障参考，
> **不要照着在现役平台上操作**。§4.29 及之后才是现役内容。
> 平台本体的文件定义在 `wsl2/`（见其 README）；文档地图见 [README.md](README.md)。

---

## 1. 架构总览（现役＝**主备（primary/standby）**，2026-09-30 复核）

> ### ★ 当前主备态（2026-09-30 复核，取代「纯 WSL2」旧叙述）
> - **全量主（ACTIVE）＝FreeBSD gitlab-ce 19.4.1 @ `192.168.10.10:80`**：`gitlab.local` 经 failover 当前解析到 `192.168.10.10`（hosts：`192.168.10.10 gitlab.local`）；n8n 生产实例同机 `@192.168.10.10:5678`（13/13 活跃）；Container Registry `@192.168.10.10:5050`；gitlab-runner（`freebsd-shell` + `freebsd-docker-podman`）**直接跑在 FreeBSD 宿主上**（platform=freebsd，CI 构建输出打到 FreeBSD 控制台即源于此）。
> - **备机（STANDBY）＝WSL2 Ubuntu + 原生 docker-ce，GitLab 极狐 `gitlab-jh:19.3.1-jh.0` @ `localhost:8080`、n8n @ `localhost:5678`，由 `devops-start.cmd` 按需起（docker.service 刻意 disabled）。当前常关（HTTP 000）。**
> - **⚠️ 旧地址一律作废**：`192.168.56.x` / `192.168.77.x`（VirtualBox 双网段，VM 已退役）；`ssh root@192.168.56.10`、`guest-exec.ps1`、`VBoxManage` 在现役平台不存在。
> - 下表描述的是**备机（WSL2）**的容器构成；全量主（FreeBSD）是单体 gitlab-ce + 宿主 runner，无 compose 容器层。

> ### ⚠️ CI 硬依赖：FreeBSD 全量主必须启用 PF 防火墙（2026-10-01，E91）
> 全量主上的 `freebsd-docker-podman` runner 用 podman CNI bridge 给容器（含 GitLab `cache:` 卷权限容器）做 NAT，**硬性依赖 `pf` 内核模块已加载且 `pf` 服务已启用**。pf 未启用时所有 CI job 在 prepare 阶段 `system failure: ... pf kernel module must be loaded`（podman #16333）。根治（podman 官方 FreeBSD 做法）：`cp /usr/local/etc/containers/pf.conf.sample /etc/pf.conf` → 设 `v4egress_if/v6egress_if` → `service pf enable && service pf start`，并 `sysrc kld_list+="pf"` 防重启丢失。**宿主重启后若 CI 莫名全挂，先 `kldstat | grep pf` 查 pf 是否在**。详见 EXPERIENCE-LOG E91。

| 组件（备机 WSL2） | 容器名 | 镜像 | 宿主端口 | 用途 |
|---|---|---|---|---|
| 极狐 GitLab | `gitlab` | `registry.gitlab.cn/omnibus/gitlab-jh:19.3.1-jh.0` | `8080` HTTP / `8929` SSH / `5050` Registry / `8091` Pages | 代码托管 + CI 调度 + 内置 Container Registry |
| GitLab Runner | `gitlab-runner` | `registry.gitlab.cn/jihulab/gitlab-runner:alpine-v19.0.1` | — | Docker Executor + **socket binding**（非 DinD），`concurrent=1` |
| n8n | `n8n` | `n8nio/n8n:2.39.6` | `5678` | 工作流编排（探测/建单/通知，**不执行**） |
| n8n 数据库 | `n8n-postgres` | `postgres:17-alpine` | — | n8n 后端存储 |

| 项 | 值 |
|---|---|
| 宿主 | Windows 11，WSL2；`.wslconfig` = `memory=7GB` / `processors=4` / `swap=8GB` / `instanceIdleTimeout=-1`（★ 改后须 `wsl --shutdown` 生效） |
| 发行版 | **Ubuntu 24.04.1 LTS**（`wsl -d Ubuntu`），用户 `lifan`，平台目录 `/home/lifan/devops` |
| 引擎 | Docker `29.8.1` + Compose `v5.5.1`（**原生 docker-ce**，不是 Docker Desktop 的 WSL 集成） |
| ★ `docker.service` | **`disabled` 且必须保持 disabled** —— 由 `/home/lifan/devops/wsl-entry.sh` 按需拉起。开成 enabled 会与 WSL 启动顺序打架 |
| compose 网络 | `devops_devops-net`（`172.19.0.0/16`）。★ **网络名在 compose 里显式钉死**，runner 的 `network_mode` 依赖它，改名会让作业容器找不到网络 |
| 容器内互访 | 网络 alias `gitlab.local` / `n8n.local`。★ 容器内解析不到兄弟容器的 `localhost`，CI 克隆 / registry push / webhook **全靠别名** |
| 宿主访问（备机 WSL2） | hosts：`127.0.0.1 gitlab.local`、`127.0.0.1 n8n.local`（靠 `localhostForwarding=true`）。★ 现役全量主 FreeBSD 由 failover 把 `gitlab.local` 指向 `192.168.10.10`；**宿主自身不需要 portproxy** |
| ★ 局域网访问 | **其它机器默认完全不可达**（NAT 网络模式的必然结果，见 §网络）。多客户端场景需在宿主建 `netsh portproxy`（`<宿主LAN IP> → 127.0.0.1`）+ 防火墙放行；脚本 `wsl2/portproxy-setup.ps1`（已落地），接入手册 `docs/CLIENT-SETUP.md` |
| 持久数据 | 宿主路径 `\\wsl.localhost\Ubuntu\home\lifan\devops\data\{gitlab,n8n,pg,ci-cache}` |

### 端点与健康判据

| 服务 | 地址 | 宿主/WSL 侧判活的正确方式 |
|---|---|---|
| GitLab Web | http://gitlab.local:8080 | `curl -o /dev/null -w '%{http_code}' http://localhost:8080/users/sign_in` → **200** |
| GitLab SSH | `ssh -p 8929 git@gitlab.local` | 返回 SSH banner |
| Container Registry | `gitlab.local:5050` | `curl ... http://localhost:5050/v2/` → **401**（需鉴权 = 正常） |
| n8n | http://n8n.local:5678 | `curl ... http://localhost:5678/healthz` → **200** |
| 容器自身健康 | `docker compose ps` | `gitlab` / `n8n-postgres` 应显示 `(healthy)` |

> ⚠️ **健康判活的头号陷阱（2026-09-25 实测）**：**不要用 `/-/health` 从宿主判活**。
> GitLab 的 `/-/health`（及 `/-/readiness`、`/-/liveness`）受 `monitoring_whitelist`
> 限制，**只有容器内的 127.0.0.1 能访问** —— 实测同一时刻：
> 容器内 `200`（compose 的 healthcheck 走的正是这条，所以容器显示 healthy），
> 宿主/WSL 侧 **`404`**（客户端 IP 是 docker 网关，不在白名单）。
>
> 拿 `/-/health` 写宿主巡检脚本会得到**恒定 404 的假警报**。宿主侧请用上表的
> `/users/sign_in`（GitLab）与 `/healthz`（n8n）。

### 凭据

**全部凭据存 `.secrets/`（gitignore）**，权威清单 `.secrets/PLATFORM-CREDENTIALS.md`。
本手册**不复制任何口令值**（历史版本曾把 n8n 默认口令写进本文，已于 2026-09-25 清除）。

| 凭据 | 来源 |
|---|---|
| GitLab root 登录凭据 | `.secrets/gitlab_root.txt`（**勿把明文写进任何文档/脚本**） |
| GitLab Admin PAT | `.secrets/gitlab_pat.txt`（API / git remote 用） |
| 7 个角色 Service Account PAT | `.secrets/role-identities.env`（`svc-*`；目录见 `config/role-identities.yaml`） |
| n8n owner 账号 | `.secrets/n8n_account.txt`（登录字段是 `emailOrLdapLoginId`） |
| n8n API Key | `.secrets/n8n_api_key.txt`（★ 真值在响应体的 `rawApiKey`，不是 10 字符掩码） |
| Atomgit / CNB PAT | `.secrets/atomgit.env` / `.secrets/cnb_pat.txt` |
| PostgreSQL 口令、n8n 加密密钥 | WSL 内 `/home/lifan/devops/.env`（权限 `600`）。★ `N8N_ENCRYPTION_KEY` 丢失 ⇒ 库内存的连接凭据**永久解不开** |

> 文件名带 `-retired` 后缀的凭据属已退役世代，仅留档，勿再使用。

## 2. 平台生命周期（现役：容器栈，不是 VM）

### 启动 / 停止（唯一入口，手动）

```cmd
wsl2\devops-start.cmd     :: 拉起 WSL → dockerd → docker compose up -d → 轮询端点 → 打印容器/端点清单
wsl2\devops-stop.cmd      :: 优雅停容器（可保留 WSL）
```

- **平台不随 Windows 自启**（刻意设计）。`.wslconfig` 的 `instanceIdleTimeout=-1` 保证关掉
  终端后 WSL 不被回收 —— 这是「关掉终端十几秒整个平台就没了」历史故障的根治手段。
- 启动脚本把自检报告写到 `C:\Users\pc\devops-boot-report.txt`。
- GitLab cold start **3~5 分钟**；compose 里 `healthcheck.start_period=420s` 就是给它留的余量，
  期间 `(health: starting)` 属正常，**不要据此判定故障**。
- 依赖顺序由 `depends_on` 保证：`postgres` healthy 后 `n8n` 才起；`gitlab` 与 `gitlab-runner` 无强依赖。

### 容器级操作（WSL 内）

```bash
cd /home/lifan/devops
docker compose ps                       # 状态（含 health）
docker compose logs --tail=100 gitlab   # 单服务日志
docker compose restart gitlab           # 重启单服务
docker compose up -d                    # 应用 compose 改动
```

**改 `gitlab.rb` 后必须 reconfigure（约 3–6 分钟）**：
```bash
docker compose exec gitlab gitlab-ctl reconfigure
# ★ shared_buffers / max_connections 属「需重启」项：reconfigure 只标记 pending，
#   必须再执行：docker compose exec gitlab gitlab-ctl restart postgresql
```

> 旧世代的 `scripts/vm-power.ps1`（`VBoxManage ... acpipowerbutton`）与
> `scripts/health-check.ps1` + 计划任务 `DevOps Platform Health Check` 均属
> **VirtualBox 世代**，检查的是 VM 状态，**在现役平台上不适用**。

### 巡检

| 方式 | 说明 |
|---|---|
| `docker compose ps` | 4 个容器状态 + health（首选，秒级） |
| `wsl2/verify-platform.sh`（WSL 内跑） | 全量体检：端点、内存、日志体积、发行版状态 |
| 宿主侧 `curl` §1 表里的端点 | 回答「宿主这一层能不能访问」 |

## 3. 网络与端口（现役 WSL2 形态）

### 与旧世代的根本差别

| | 旧世代（VirtualBox/PVE，已退役） | **现役（WSL2）** |
|---|---|---|
| 网络 | natnetwork `DevOpsNet` 192.168.77.0/24 + host-only 192.168.56.0/24，**双网卡** | WSL2 `networkingMode=NAT` + `localhostForwarding=true`，**没有独立网段概念** |
| 宿主访问 guest | 只能走 host-only `.56.x`；natnetwork `.77.x` 宿主不可达（§4.27 铁律） | 直接 `127.0.0.1:<端口>`，WSL 自动转发 |
| 新增一个端口 | 加 VBoxManage 端口转发规则 | **宿主侧** ✗ 什么都不用做（compose publish 即生效）；★ **局域网侧要加**：给 `portproxy-setup.ps1` 的 `-Ports` 补一个 |

### 三条硬规则

1. **宿主侧 `127.0.0.1:<port>` 直连即可**，靠 `localhostForwarding`。hosts 里的
   `127.0.0.1 gitlab.local` / `127.0.0.1 n8n.local` 就是为此存在的。
2. **★ 分清「自环」与「局域网转发」**（2026-09-26 更正 —— 本条**曾**被写成
   「禁止一切 portproxy、必须为空」，那是**单人时代**的结论，在多客户端场景下
   **会把正确的转发规则指导人删掉**）：

   | 形态 | 判定 | 理由 |
   |---|---|---|
   | `listen=127.0.0.1:P → connect=127.0.0.1:P` | ❌ **错**（自环） | 转发死循环；历史上出现过，已清理 |
   | `listen=<宿主LAN IP>:P → connect=127.0.0.1:P` | ✅ **对、且多客户端必需** | NAT 模式下**其它机器没有别的路**进平台 |

   **关键**：宿主自己走 `localhostForwarding`，**不需要**这条转发 —— 所以
   **「宿主上一切正常」完全不能证明转发没问题，也不能证明局域网可达**。
   验证必须从**另一台机器**做（或至少从 WSL 内用宿主 LAN IP 而非 `127.0.0.1`）。

   落地：`wsl2/portproxy-setup.ps1`（幂等 `delete`→`add`；`-Check` 只读、不需管理员；
   `-Remove` 清理）；手册 `docs/CLIENT-SETUP.md`。
3. **端口疑似被占时先查归属**：
   ```powershell
   Get-NetTCPConnection -LocalPort 8080 -State Listen | Select-Object OwningProcess
   # 命中 wslrelay / vmmem* 属正常（WSL 端口转发进程）；命中其它应用才是真冲突
   ```

### 作业容器网络（★ 改 runner / CI 前先看）

- runner 用 **socket binding** 驱动宿主 daemon，作业容器由**宿主 daemon** 创建，
  因此也接在 `devops_devops-net` 上，**能解析 `gitlab.local`**（`/api/v4/...` 返回 401 =
  需鉴权但连通，是正常的「通」的判据）。
- 作业容器 DNS 为**显式指定**：`dns = ["172.18.176.1", "223.5.5.5"]`。
  「网关在前 + 公共 DNS 在后」是实测结论：单用公共 DNS 会**引入** apk 挂起
  （实测 107s 甚至 14min 级），单用网关则解析不了 `github.com`。
  **改 DNS 必须两侧都测**：外网解析 + 国内包源拉取。
- 网关 IP 随 WSL 重启可能变化 ⇒ `wsl2/devops-boot.sh` 每次启动按 live `ip route`
  **自动重写**该行（自愈），勿手工写死别的网段。


## 4. 常见故障速查

> ### ★ 先读：本节的世代分界（2026-09-25 标注）
>
> §4 是**逐年累加**的档案，横跨四代平台。**不是同一条时间线上循序演进的**，
> 而是「Hyper-V → VMware → VirtualBox →（PVE）→ WSL2」的层层叠加。按世代分三类：
>
> | 类别 | 条目 | 怎么用 |
> |---|---|---|
> | **现役（WSL2 + docker-ce）** | **§4.9 · 4.9b · 4.10 · 4.15 · 4.16 · 4.18 · 4.19 · 4.29 · 4.30 · 4.31** | 可直接照做 |
> | **宿主级（与平台世代无关）** | §4.1（E 盘脱机）· §4.5（git credential 弹窗）· §4.7（OpenSSH 私钥权限） | 可直接照做 |
> | **历史档案（已退役）** | §4.2 · 4.3 · 4.4 · 4.11 · 4.12 · 4.13 · 4.14 · 4.17 · 4.20 · 4.21 · 4.21b · 4.21c · 4.22–4.28 | **只作排障参考，不要照做** |
>
> 退役条目都在标题带了 `📜` 标记。
> ★ 特别提醒 **§4.27「双网卡寻址规则」曾被定稿为「全局铁律」**，但它描述的是
> VirtualBox 的 `192.168.56.x` / `192.168.77.x` 双网段——**该体系在 WSL2 平台整体作废**，
> 现役寻址见 §3。凡是按 §4.27 去找「host-only 网卡」的，都会找不到东西。
> 另：§4.28 的「业务层 / 服务层」**分层概念仍有效**（技能路由沿用），但其工具
> （`guest-exec.ps1` / VBoxManage）已随 VM 退役。

### 4.1 E 盘（D/E 同盘）脱机
- **根因**：USB 外接盘 UASP 模式 + 电源管理
- **修复**：禁用 UASP（设备管理器对应 USB 控制器）→ 重插 → 显示为 USB Attached SCSI
- **提示**：E 盘脱机时所有 VM 卡死；务必先备份（§5）

### 4.2 FreeBSD 启动卡 fsck（"UNEXPECTED SOFT UPDATE INCONSISTENCY"） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **根因**：强制关机产生 SU 不一致；已根治：`tunefs -n disable`（软更新）+ `-j disable`（journal）
- **如再发生**：救援盘（C:\Users\pc\rescue\*.vhdx 挂 IDE + gitlab VHDX 挂 SCSI + Default Switch）→
  `fsck -fy /dev/da1p2` → 切回独立启动
- **诊断启动卡死**：`scripts/tools/serial-reader.ps1 -VMName gitlab-ce`（需 VM COM1 → \\.\pipe\gitlabce-com1，Hyper-V 风格，VBox 不适用）
- **VirtualBox 环境实操（2026-09-05 验证可用，无需救援盘/ExtPack/VRDE）**：
  gitlab-ce 串口 1 = 系统控制台（`Dual Console: Serial Primary`）。headless 无 RDP 时，用串口 TCP 交互修 fsck：
  1. `VBoxManage controlvm gitlab-ce poweroff`
  2. `VBoxManage modifyvm gitlab-ce --uartmode1 tcpserver 5000` ← **语法是 `tcpserver <port>`，不带 IP！**
     写 `tcpserver 127.0.0.1:5000` 会被静默忽略、端口永不监听（netstat 查不到）。
  3. `VBoxManage startvm gitlab-ce --type headless`（启动后 `Get-NetTCPConnection -LocalPort 5000 -State Listen` 应可见）
  4. TCP 客户端连 `127.0.0.1:5000` → 到 `Enter full pathname of shell or RETURN for /bin/sh:` 回车拿 `/bin/sh`
     → `fsck -y /dev/ada0p2` → `mount -u -o rw /` → `echo fsck_y_enable="YES" >> /etc/rc.conf` → `reboot`
  5. 重启后 GitLab 自愈约 2.5min，HTTP 302 即健康。
  - ⚠️ 脚本化交互时 `fsck` 可能跑几十秒；命令可"提前排队"发送（shell 在 fsck 退出后顺序执行），但**客户端别过早断连**（断连可能导致 shell 收 EOF 退出、排队命令丢失）；最稳是等 `***** FILE SYSTEM MARKED CLEAN *****` 后再发后续命令。
  - **持久加固**：本实例已写入 `fsck_y_enable=YES`（rc.conf 第18行），此后强制关机启动会自动 `-y` fsck，不再卡单用户。
  - 修复完成后可保留 `tcpserver 5000`（方便日后远程控制台）或改回 `file,D:/vm-migrate/gitlab-serial.log`（原值，需关机才能改）。

### 4.3 GitLab NOSCRIPT 500（rate limit）— 已修复（重点） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **症状**：API 请求 500，exceptions_json 报 `RedisClient::NoScriptError`（unix socket）
- **根因**：Redis 脚本缓存清空（重启）后，gitlab-labkit 2.7.0 `lib/labkit/redis/script.rb` 的 rescue 未捕获 `RedisClient::NoScriptError`
- **修复**（已应用，升级 GitLab 会覆盖需重打）：
  ```bash
  # gitlab-labkit-2.7.0/lib/labkit/redis/script.rb
  # rescue ::Redis::CommandError, ::RedisClient::CommandError, ::RedisClient::NoScriptError => e
  rm -rf /usr/local/www/gitlab/tmp/cache/bootsnap   # 必须清 bootsnap 才生效
  service gitlab restart
  ```
- **验证**：rails runner 调 `INCR_SCRIPT.eval` 应返回结果

### 4.4 GitLab 重启后服务异常（puma 不启动 / 卡 502）— 已根治（2026-08-30） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **根因（三层叠加）**：
  1. gitlab rc 默认 `gitlab_wait=120`（等 pidfile），但每次启动 `gitlab_init` 都会 `rm Gemfile.lock` + `bundle install --local`（数十秒~分钟）再 puma 单进程预载（~35-117s），冷启动/强停恢复时合计远超 120s → rc 超时退出，puma 从未被拉起。
  2. 关机方式不可控（Hyper-V 管理器可能用"关闭电源"=强停）→ 雪上加霜。
  3. 无自愈机制：puma 起不来只能人工 SSH `service gitlab start`。
- **修复（已落地，重建自动重装见 provisioning/gitlab.sh §11）**：
  ```bash
  sysrc gitlab_wait=300                # rc 等待 5 分钟（根因修复，在 /etc/rc.conf，随 pkg 升级保留）
  sysrc gitlab_heal_enable=YES        # 开机看门狗（兜底）
  # 看门狗：/usr/local/bin/gitlab-heal-watchdog.sh + /usr/local/etc/rc.d/gitlab-heal
  # 行为：90s 宽限后轮询 http://127.0.0.1/；puma 缺失且无 gitlab 启动进程在跑时
  #       幂等 `service gitlab start`（只补拉起缺失组件），最长守护 15 分钟。
  # 日志：/var/log/gitlab-heal.log（正常结尾 "OK http=302, gitlab healthy"）
  ```
- **验证（2026-08-30 实测）**：优雅重启 → 2.5min HTTP 302（rc 自足）；`Stop-VM -Force` 强停 → 2.5min HTTP 302；kill puma 模拟故障 → 看门狗 40s 内补拉恢复。
- **人工兜底命令**：`ssh -i C:\Users\pc\.ssh\gitlab_backup_rsa root@192.168.56.10 "service gitlab start"`（幂等，只补缺失组件；宿主侧必须用 host-only .56.10，勿用 .77.10）
- 内存优化已做：puma workers=0（单进程）、threads=4；sidekiq 并发 3；PG max_connections=50

### 4.5 Git credential 弹窗（helper-selector）
- **根因**：PortableGit system gitconfig `credential.helper=helper-selector`
- **修复**：改 `etc/gitconfig` 为 `helper = store`；remote URL 内嵌 token 时不触发

### 4.6 n8n 常见问题
| 问题 | 修复 |
|---|---|
| Secure cookie 报错 | compose 加 `N8N_SECURE_COOKIE=false`（`wsl2/docker-compose.yml` 已含） |
| 容器 Restarting（权限） | `chown -R 1000:1000 /home/lifan/devops/data/n8n`（宿主侧对应 `wsl2/data/n8n`） |
| 工作流导入 | CLI：`docker exec n8n n8n import:workflow --input=...`（connections 用节点 name + 顶层 id）；★ 现役做法是 `n8n-workflows/deploy.py`，CLI 仅应急（见 §4.30） |

### 4.7 Windows OpenSSH 私钥 "too open"
- `icacls key /inheritance:r /grant:r "$env:USERNAME:R"`（PowerShell 传参给 ssh 的远程命令需 base64 编码，见 §6）

### 4.8 CI job token 签名密钥缺失（CI 全部 500 — 已修复，重点）
- **症状**：PATCH /api/v4/jobs/:id/trace 500（runner 无法回传日志 → job 卡 running）；无任何应用日志（异常在 Rack::Attack 中间件层，`action_dispatch.exception` 才有）
- **根因**：GitLab setup 时未生成 `application_settings.ci_job_token_signing_key` → Rack::Attack throttle 解码 job token JWT 抛 `RuntimeError: CI job token signing key is not set`
- **修复**：`scripts/tools/fix-gitlab-job-token-key.rb`（rails runner 生成 RSA-2048 写入设置）→ 重启 gitlab
- **排查方法**：Rack::MockRequest.env_for 模拟请求后读 `env['action_dispatch.exception']`（ShowExceptions 存入）
- **注意**：重新安装/恢复 GitLab 后若 CI 500，先跑此脚本

### 4.9 CI runner 容器 DNS（gitlab.local 解析失败）— ★ 现役解法已换（2026-09-25 更正）

- **症状**：job 失败 `fatal: Could not resolve host: gitlab.local`（git clone 阶段）
- **根因**：job 容器解析不到 GitLab —— 在旧 VM 世代是「job 容器没有 hosts 映射」。
- **★ 现役解法（WSL2）：靠 compose 网络 alias，不再用 `extra_hosts`**。
  `wsl2/docker-compose.yml` 里 `gitlab` 服务挂了 `aliases: [gitlab.local, gitlab]`，
  job 容器接在同一个 `devops_devops-net` 上即自动解析。
  若仍解析失败，检查两件事：① `networks.devops-net.name` 是否仍是 `devops_devops-net`
  （runner 的 `network_mode` 依赖它，改过名就断）；② runner 容器自身的 DNS
  （compose 网络下的外部 DNS 需可用，`devops-boot.sh` 会按两侧连通性自动改写）。
- **历史解法（VirtualBox 世代，已退役）**：`/opt/gitlab-runner/config.toml` 的
  `[runners.docker]` 加 `extra_hosts = ["gitlab.local:192.168.77.10", ...]` —— §4.27 的双网段体系作废后，
  这两个 IP 不再存在。
- **job token 获取**：`docker exec gitlab gitlab-rails runner -e production "b = Ci::Build.find(N); puts b.token"`（测 trace API 用真实 token）

### 4.9b CI job 容器外网下载超时（dl.google.com 仅解析 IPv6）— 2026-08-30 修复
- **症状**：android 构建 `wget -q https://dl.google.com/.../android-ndk-r25b-linux.zip` 卡 2-3 分钟静默后 exit 4（Job failed: exit code 4）；宿主/阿里云镜像均正常
- **根因**：job 容器默认 DNS（Docker 内嵌 → n8n resolv.conf）解析 `dl.google.com` **只返回 AAAA（IPv6）地址**，容器无 IPv6 路由 → 连接挂起超时。强制 IPv4 DNS 即正常
- **修复**：`/opt/gitlab-runner/config.toml` `[runners.docker]` 加 `dns = ["223.5.5.5", "114.114.114.114"]` + 重启 runner
- **连带**：同段加 `environment = ["TZ=Asia/Shanghai"]` 使 job 容器 `date` 为 CST（日志时间与本地对齐；runner trace 前缀仍是 UTC ISO8601，GitLab UI 会自动转换显示）

### 4.10 GitLab 19.2 CI 配置 bug（两个，均有绕过）
1. **deploy 阶段 job 带 environment/only → script 校验报错**（"script configshould be a string or a nested array"）
   - merged_yaml 正确但校验失败（GitLab 19.2 解析 bug）
   - **绕过**：deploy job **不要用 environment/only**（个人项目不需要环境页）；script 用单行
2. **runner docker pull_policy [always] 卡镜像拉取**（n8n VM 内存紧张时）
   - **绕过**：config.toml `[runners.docker] pull_policy = "if-not-present"`（本地有镜像就不拉）
- **参考**：devops-demo 的 .gitlab-ci.yml（test + deploy 两阶段，106s 跑通）

### 4.11 新建 VM 报 VirtualMachine 类型转换错误（系统性阻断，重点）📜 *历史档案（仅 Hyper-V 平台，VirtualBox 不适用）*
- **症状**：`vagrant up <新VM>` 在 import_vm.ps1 / Set-VMMemory 阶段失败：
  `Cannot convert the "Microsoft.HyperV.PowerShell.VirtualMachine" value ... to type "Microsoft.HyperV.PowerShell.VirtualMachine".`
- **根因**：**Hyper-V PowerShell 模块被重复加载**——系统里同时存在 `2.0.0.0`（正常）与残留旧版 `1.1` 两个同名模块，导致同一类型来自两个不同程序集，类型转换直接挂掉。**这会阻断所有新建 VM 的导入/修改操作**（dev-linux、runner 均中过招）。
- **修复**（一次性，永久生效）：
  ```powershell
  # 管理员 PowerShell
  $p = "C:\Windows\system32\WindowsPowerShell\v1.0\Modules\Hyper-V\1.1"
  if (Test-Path $p) { Rename-Item $p "$p.bak" }
  # 重开 PowerShell 会话生效（当前会话已加载的模块需重开窗口）
  ```
- **验证**：新建/启动任意 VM 不再报 VirtualMachine 类型冲突。

### 4.12 环境机方案决策（日常需 Linux + Windows 多环境） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **结论**：**Runner 固定在 n8n VM（docker-runner，常在线）**；**环境机按需单机启动**，不用做 CI runner。
  - 跑不同 Linux 环境不需要多台 VM——docker executor 用不同镜像（python/ubuntu/alpine/node）即可隔离；runner 常驻 n8n VM，零额外内存（n8n VM 本就常开）。
  - 若把 runner 装到环境机，关机即断 CI（且需额外 RAM），故否决。
- **环境机瘦身**（原 6×3GB=18GB ≫ 宿主 15.7GB）：
  - dev/test/prod-linux 内存 3072→2048；env-linux.sh 已含 xrdp+docker+node20+python3（RDP 图形桌面）。
  - 平时只起 dev-linux(2GB) 或 dev-win(3GB) 之一；test/prod 仅配置保留（machines.yml 为文档源），需要再做。
  - 已移除 test-linux 上残留的 `runner.sh`（避免重复注册 runner）。
- **操作**：`vagrant up dev-linux`（RDP 192.168.77.21:3389）；dev-win 同理按需起，起前先停一台腾 3GB。

### 4.13 Windows 环境机部署（dev-win）— 已跑通（重点·踩坑记录） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **现象**：`vagrant up dev-win` 在 `Waiting for the machine to report its IP address` 超时失败；同时 VM 虽 Running 但 **CPU 0%、Heartbeat 无连接、动态 VHDX 零增长、不生成 AVHDX**（"零写入"是判断是否真启动的决定性判据）。
- **真正根因（启动顺序，非 USB 盘问题）**：Vagrant 导入的 Gen2 虚拟机，固件默认启动顺序是
  `Boot#1 Drive(DVD 驱动器，空) → Boot#2 Network(PXE) → Boot#3 Drive(系统硬盘)`。
  DevOps-Switch 是**无 DHCP 的内部交换机**，PXE 会一直等 DHCP 响应而永不超时 → VM 永远走不到"从硬盘启动"这一项。
  > 早期曾误判为 E 盘（USB 外接）I/O 不稳；实测 **dev-linux 同在 E 盘可正常启动**，故排除该假设。dev-win 保持在 E 盘部署。
- **修复（关键一条）**：
  ```powershell
  $hd = Get-VMHardDiskDrive -VMName dev-win
  Set-VMFirmware -VMName dev-win -FirstBootDevice $hd      # 硬盘设为首选启动项
  Set-VMFirmware -VMName dev-win -EnableSecureBoot Off     # 关闭 Secure Boot
  ```
  已固化为脚本：**`scripts/fix-hyperv-bootorder.ps1`**（含回读验证）。任何 Windows 机 `vagrant up` 卡在此处，跑它即可。
- **PowerShell 参数名陷阱（必知）**：
  - ✅ `Set-VMFirmware -FirstBootDevice $hd`　　❌ `-BootOrder $hd`（**不报错但不生效**）
  - ✅ `Set-VMFirmware -EnableSecureBoot Off`　❌ `-SecureBoot Off`（**不报错但不生效**）
  - **务必执行后回读 `Get-VMFirmware` 验证**，否则会误判为"已修复"（本次就因此空耗大量时间）。
- **绕过无 DHCP 的配置通道（PowerShell Direct）**：VM 启动后、尚无 IP 时，用 Hyper-V 的 VM 总线通道直接注入配置，**不依赖网络**：
  ```powershell
  $cred = New-Object PSCredential('.\vagrant', (ConvertTo-SecureString 'vagrant' -AsPlainText -Force))
  Invoke-Command -VMName dev-win -ScriptBlock { 设静态 IP/hosts/RDP/OpenSSH } -Credential $cred
  ```
  - **凭据必须带 `.\` 前缀**（`'.\vagrant'`）；用 `'vagrant'` 会报 `A remote session might have ended`。
  - 前置：宿主侧启用 Guest Service Interface —— `Enable-VMIntegrationService -Name '来宾服务接口'`
    （**英文名 'Guest Service Interface' 在本机报"找不到组件"，需用中文名**）。
- **env-win.ps1 自断连接 bug（已修复）**：原脚本经 WinRM 运行时会先 `Remove-NetIPAddress` 拆掉自己正连着的 IP → 瞬间切断 WinRM 会话 → `vagrant provision` 退出码 1。
  已改为**幂等**：IP 已正确时**不拆 IP**，仅校正 DNS/默认路由。修复后 `vagrant provision dev-win` **EXIT=0**。
- **验证结果**：静态 IP 192.168.77.31/24、RDP 3389 ✅、OpenSSH 22 ✅、WinRM 5985 ✅、Heartbeat 正常。
  （ping 不通属 Windows 防火墙默认拦 ICMP，TCP 能连即三层可达，属正常。）
- **Windows 环境机标准部署流程**：
  `vagrant up <name>`（会在 IP 检测超时失败，属预期，VM 已 Running）
  → `scripts\fix-hyperv-bootorder.ps1 -VMName <name>`
  → VM 正常启动（Heartbeat 转"确定"）
  → PowerShell Direct 注入静态 IP（使 Hyper-V 上报 IP）
  → `vagrant provision <name>` 收尾（EXIT=0）

### 4.14 CI Runner 架构决策（共享 docker runner vs 每台环境机一个 runner） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **原设计（AstrologAsStar 自带 CI）**：3 台 FreeBSD 机器各装一个 runner，tag 为
  `FreeBSD14.3` + `Dev`/`ProdTest`/`Prod`，靠 tag 把 job 路由到不同机器；
  "部署"= 把产物解压到 runner 本机的 `$HOME/app/...`。
- **为什么不沿用（在本平台不可行）**：
  1. **内存墙（硬约束，2026-08-29 已缓解）**：宿主 16GB，GitLab(4G)+n8n(4G 动态) 已占 8G，空闲约 2.7G。
     **再跑 1 台环境机(2~3G)都放不下，更不可能同时跑 3~6 台**。
  2. **按需启停会挂 CI**：环境机是按需启停的，runner 挂上去后机器一关，对应 job 会
     **永久 stuck**（不是失败，是悬挂），pipeline 卡死且无明显提示。
  3. **多发行版根本不需要多台 VM**：一台 docker runner + 不同镜像即可覆盖
     ubuntu/debian/alpine/centos 等环境，**零额外内存**。
- **最终架构（已落地）**：
  **一台共享 docker runner + tag 路由 + 镜像提供构建环境；dev/test/prod 由分支规则区分；
  部署产物发布到 GitLab Package Registry 做持久化。**
  - runner id=2 `docker-runner`：tags=`docker,linux`，`run_untagged=true`
  - `concurrent = 3`（2026-08-29 n8n VM 动态内存上限由 1.5G 抬至 4G 后解除内存饥饿；实测临时分支 #46 三 job 并行 running 成功，构建整体耗时从 ~2h 降到约 40min）
  - **job 必须带 `tags: [docker]`**；若带不存在的 tag（如 `FreeBSD14.3`）会**永久 stuck 无提示**
  - 环境机（dev/test/prod × linux/win）定位为**部署目标**，不是 runner；需要时手动起一台

### 4.15 AstrologAsStar 接入：完整 DevOps 流程（已跑通）
- 项目：C++/CMake（Swiss Ephemeris 星历库），产物 `astroproject.tar.gz`（静态库 + include 树）
- **Pipeline #19 全绿**：`build(96.5s) → test(85.4s) → deploy(52.4s)` 均 success
  - 产物已发布：Package Registry `astroproject / development-6ec9f424`（generic）
  - 项目已接入：http://gitlab.local/root/AstrologAsStar （id=4，develop 分支）
- **为适配本平台对 .gitlab-ci.yml 的改造**（原 CI 跑在真实 OS 机器上，与容器差异很大）：
  1. tags `FreeBSD14.3`+`Dev`/`ProdTest`/`Prod` → `docker`（不改则全部 job 永久 stuck）
  2. 去掉 `sudo`：容器内是 root，且多数镜像根本没有 sudo
  3. 补 `default.image: gcc:12` + 依赖安装 before_script
     （test 模板自己没有 before_script，必须靠 default 继承）
  4. 部署改为发布到 Package Registry —— **原设计"解压到 runner 本机 $HOME"在 docker
     容器里没有意义（容器 job 结束即销毁，文件留不住）**
  5. 去掉 deploy job 的 `environment:`（GitLab 19.2 校验 bug，见 §4.10）
- **同时修掉的项目自身 bug（与平台无关，在原环境同样会失败）**：
  - 打包路径错：CMake 输出到 `lib/linux/Release/`，脚本却在 `build/lib/*.a` 找
  - 头文件笔误：`astro_lib.h` 全项目不存在，真名是 `include/astrolog_lib.h`
  - `unit_test_*` 实际继承的是 **coverage 模板**（不是 test 模板），其 `cd bin` 路径同样错
  - 项目 **CMakeLists 未定义任何测试目标**（无 gtest/catch，也没有 `test_astro_lib_debugd`）
    → test 改为产物冒烟校验（校验静态库生成且非空）
- **CI 脚本在容器里的两个通用坑（务必记住）**：
  - `tar -tzf x | head -20` 会让 tar 收到 **SIGPIPE(exit 141)**，runner 开了 pipefail
    → 整个 job 判失败。改成先 `tar -tzf > file` 再 `head`。
  - before_script 里按 `id -u != 0` 就用 sudo：`curlimages/curl` 等镜像**以非 root 运行
    且无 sudo** → `sudo: not found`(exit 127)。非构建类 job 用 `before_script: []` 跳过。
  - 无用依赖别装：coverage 模板装 lcov 仅 apt 索引就 8MB+，让 test 从 85s 涨到 590s+（已去掉）
- **多平台构建升级（2026-08-29，Pipeline #25 全绿）**：
  - 项目 CMake 原生支持多平台（WIN32/APPLE/Android/FreeBSD/Linux，见 CMakeLists PLATFORM_DIR），
    原 CI 却只构建单平台。改为**双平台矩阵**（docker runner 只能跑 Linux 系镜像）：
    - `linux-glibc`：`gcc:12`（Debian，glibc ABI，覆盖 Ubuntu/CentOS 等发行版）
    - `linux-musl`：`alpine:latest`（musl ABI，覆盖 Alpine/静态链接）
  - **产物/包名带平台标识**：`astroproject-<platform>-<arch>.tar.gz`
    （如 `astroproject-linux-glibc-x86_64.tar.gz`），包内附 **MANIFEST**
    （PLATFORM/ARCH/LIBC/COMMIT/REF/BUILD_DATE），用户解包即可辨识来源
  - Package Registry 分包发布：`astroproject-linux-glibc` / `astroproject-linux-musl`，
    各带 `development-<sha>` 版本 → 用户可按平台精确下载
  - **多系统矩阵升级（2026-08-29，Pipeline #39 全绿）**：
    - ABI 命名（glibc/musl）对最终用户不直观，改为**发行版名-版本**矩阵 6 平台：
      `ubuntu-22.04`(gcc11)、`ubuntu-24.04`(gcc13)、`debian-12`(gcc12)、
      `alpine-3.20`(musl gcc13)、`rockylinux-9`(gcc11)、`fedora-40`(gcc14)
    - 产物/包名/MANIFEST 全部带系统标识：`astroproject-ubuntu-22.04-x86_64.tar.gz`、
      Registry 包名 `astroproject-ubuntu-22.04` 等；MANIFEST 增加 OS_NAME/OS_VERSION/GCC 字段
    - **配置即代码**：新增 `scripts/gen-gitlab-ci.py` 生成 `.gitlab-ci.yml`，
      改平台矩阵只改 `PLATFORMS` 列表重新生成（job 由 20 → 60 个）
    - **构建警告修复（2026-08-29，全日志分析）**：
      - debconf 前端噪音（Dialog/Readline/TERM 未设置）：apt 安装加
        `DEBIAN_FRONTEND=noninteractive` 消除（ubuntu/debian 平台）
      - `-Wformat-overflow`（ubuntu 系 gcc-11/13 检出，**真实溢出风险**）：
        4 处源码 `sprintf` 改 `snprintf`——astrolog.cpp szTim[12]（时间格式）、
        szZon[10]（时区，-14:59:59+nul=11>10 真溢出）、ephemeris.cpp path
        （两个目录拼接最多 515B>257B）、fixed_stars.cpp file_name（目录+文件名拼接）
      - snprintf 后 gcc 报 `-Wformat-truncation`（截断提示）→ 加大缓冲区彻底消除：
        szTim[12]→[16]、szZon[10]→[16]、ephemeris/fixed_stars 拼接缓冲区扩到
        `2*MAX_FILE_NAME+8`
      - 遗留无害提示（接受）：`apt-utils is not installed`（info 级）、
        update-alternatives man 页链接警告（容器无 manpages）
    - **教训**：CI job 编译阶段可能长时间无 trace 输出（gmake 静默），
      **勿仅凭 trace 无输出判断"卡死"而取消 job**——fedora 曾因此被误取消
      （实为编译中，trace API 有刷新延迟）；应看容器 CPU/内存活跃度或直接等待
    - 镜像加速（实测选型）：
      - apt 系（debian/ubuntu）：清华 TUNA，**必须用 http**（基础镜像无 ca-certificates，
        https 会 update 失败）；源 URL 自带路径后缀（/debian、/ubuntu），sed 替换须吃掉，
        否则 `/ubuntu/ubuntu` 双路径；同时处理 .list 与 .sources（deb822）
      - apk（alpine）：TUNA（alpine 自带证书，https 可用）
      - dnf（rocky/fedora）：**TUNA 不镜像 Rocky**，改用**中科大 USTC**；
        rocky 的 baseurl 含 `$contentdir` 要吃掉；**fedora 改阿里云**（USTC/TUNA 的
        fedora 缺 Everything 仓库 404；aliyun 路径无 /linux/ 层：/fedora/releases/40/...；
        官方 baseurl 是 download.example 占位符，替换时吃 /pub/fedora/linux 前缀）
    - **【2026-09-04 更新】TUNA 全站 403 死亡，上述「清华 TUNA」均已失效勿回切**。
      现行活跃指引以 AstrologAsStar 内 `gen-gitlab-ci.py` 生成的 before_script 与
      `docker/Dockerfile.builder-*` 为唯一事实源：apt 系 → USTC、apk(fedora) → aliyun
      （USTC alpine 出口仅 ~7KB/s 卡死已实测）；gitlab-runner 下载 → 华为云
      `mirrors.huaweicloud.com/gitlab-runner`（见 §4.17 与 E35）。
    - **提速方向（已实施，2026-09-04）**：预构建带工具链的定制镜像（docker/Dockerfile.builder-*）
      已在 n8n VM 全量构建 8 平台，CI image 引用 builder-<id>；Pipeline #8 总耗时
      **2h36m → 12.5min（12.5x）**，build 阶段 6.4min（原 2h+）。
  - stage 重构：`prepare/build/verify/deploy/release`（原 gene_mrdesc 误在 build、
    add_mr_note 误在 deploy，已归位 prepare）；verify 不再重复编译（校验 build 制品，
    快一倍）；`workflow:rules` 防 push+MR 重复流水线；修复 tag 发布绕过质量门禁的漏洞
  - **apt/apk 镜像加速（历史注：2026-08-29 首次跑通时 aliyun 曾不可达→TUNA；TUNA 已于
    2026-09-04 全站 403，勿再用，现行源见上「【2026-09-04 更新】」）**：本网络实测 **aliyun 不可达（HTTP 000）**，改用**清华 TUNA**
    （`mirrors.tuna.tsinghua.edu.cn`）。注意 gcc:12 的源是 **deb822 格式**
    （`/etc/apt/sources.list.d/debian.sources`），sed 必须同时匹配 `.list` 与 `.sources`
  - **musl 平台踩坑（第一版修复）**：预编译 libswe.a 引用 glibc 特有符号 `fseeko64/ftello64`
    （musl 的 off_t 天生 64 位、无 *64 别名）→ 链接失败。曾用 `swe/musl_compat.c` shim 缓解，
    但**更彻底的修复是 SWE 源码构建（见下）**——官方源码用 `fseeko`（非 64 别名）天然兼容 musl，
    shim 已移除
  - 镜像加速效果：build 从 304s+（deb.debian.org）降到 **~70s**
  - **平台边界**：FreeBSD/macOS/Windows 需对应 OS 的独立 runner（内存墙内无法常驻），
    CMake 已支持，后续可在环境机挂 runner 扩展
- **SWE 源码化 + submodule（2026-08-29，Pipeline #32 全绿）**：
  - **背景**：预编译 libswe.a 是"自定义函数版"（swe_sidtime_args 直接改在 swephlib.c 里），
    与 GitHub 原版不同步、musl 不兼容。改造为：
    1. **SWE 用 GitHub 官方原版作为 git submodule**（`astroproject/swe/swisseph`），
       本地 GitLab 与 Atomgit 均建 `iyxsh/swisseph` 镜像
    2. **CMake 源码构建**（`add_library(swe STATIC)` 编译官方 9 个 SWEOBJ 源文件），
       彻底摆脱预编译库的平台/ABI 绑定
    3. **自定义函数 `swe_sidtime_args` 改为独立补丁**（`swe/swe_sidtime_args.c/.h`），
       用官方公开 API 重新实现，行为与旧版完全一致，不动 submodule 源码
  - **submodule 相对 URL**：`.gitmodules` 用 `url = ../swisseph.git`
    （**注意必须 `../` 而非 `./`**：实测 `./` 会解析成 `AstrologAsStar.git/swisseph.git`
    错误多级路径；`../` 去掉主仓库最后一级后解析为同平台 `iyxsh/swisseph.git`）。
    git 相对 URL 基于主仓库 origin 解析 → GitLab/Atomgit 自动指向各自平台的 swisseph
  - **CI 拉取 submodule**：全局 `variables: GIT_SUBMODULE_STRATEGY: recursive`（default 段不支持）
  - **GitLab 跨项目 job token 授权（关键坑）**：CI 拉 submodule 报
    `Authentication by CI/CD job token not allowed from AstrologAsStar to project #5`。
    根因：GitLab 默认禁止项目间 job token 访问。修复（rails runner）：
    ```ruby
    p5 = Project.find(5); p4 = Project.find(4); admin = User.find_by_username("root")
    Ci::JobToken::Allowlist.new(p5, direction: :inbound).add!(p4, user: admin)   # swisseph 允许 AstrologAsStar 访问
    Ci::JobToken::Allowlist.new(p4, direction: :outbound).add!(p5, user: admin)  # 反向（实测 unique 冲突时已在）
    ```
    （注意 ProjectScopeLink 必须带 direction，裸插入无效）
  - **swisseph 仓库瘦身**：ephe/（380MB 星历数据，运行时才下载）、bin/doc 从历史移除
    （git-filter-repo 在 Windows 会损坏 .git，改用：rm .git + git init 重建单提交仓库，
    19MB）。星历数据官方下载：https://www.astro.com/ftp/swisseph/
  - **组织归属**：GitLab 项目应为 **iyxsh 组**（与 Atomgit 组织一致），
    `PUT /projects/:id/transfer {"namespace":"iyxsh"}`；镜像目标 `iyxsh/<name>` 才对应
  - **GitLab→Atomgit 用 push mirror**（勿本地直推）：`POST /projects/:id/remote_mirrors`
    url=`https://user:pat@atomgit.com/iyxsh/<name>.git`；手动 `POST .../remote_mirrors/<id>/sync`。
    大仓库（数百 MB）本地直推会超时，mirror 由 GitLab 服务端异步推送
  - 验证：从 Atomgit clone → submodule 正确解析并拉取 ✅；Pipeline #32 双平台全绿，
    产物 `astroproject-linux-glibc/musl / development-76d97f01` ✅
- **功能一致性验证（新旧版本输出逐字节一致）**：
  - 方法：git worktree 检出最初版 1226d71（预编译自定义版 libswe.a）vs 当前 develop（源码构建+补丁），
    在 n8n VM（Ubuntu）本机构建后运行 `astrolog32_apichart2`（双星盘，含宫位/Midheaven/Ascendant
    ——swe_sidtime_args 直接影响）对比
  - **结果：5/5 场景输出逐字节一致**（北京/纽约夏令时/悉尼南半球/伦敦/单星盘）→ 功能零影响
  - 附带发现（与修改无关）：oldmain 有程序自身 buffer overflow bug（新旧同样崩溃）；
    apichart2 第一组星体数据被第二组覆盖（程序 bug，新旧一致）
- **tag 发布链路验证（Pipeline #37 v0.1.2 全绿）**：
  - `build_prod×2 → verify_prod×2(质量门禁) → deploy_to_prod×2 → create_release + publish_package×2`
  - Release v0.1.2 创建成功，含双平台资产链接（HTTP 200 可下载）；正式版包
    `astroproject-linux-glibc/musl / v0.1.2`
  - **create_release 两个坑**：① heredoc 在 YAML `|` 块中会因缩进导致 EOF 不闭合 →
    改用 **printf 逐行构造 JSON**（双引号使变量展开）② GitLab Release API 的 `ref` 必须
    是分支/tag 名（传 commit SHA 会报 `tag_name is missing`）→ 用 `$CI_COMMIT_TAG`
- **Atomgit 发行版自动同步（2026-08-29，v0.2.0 端到端验证）**：
  - **背景**：GitLab 的 Release 是平台元数据，push mirror 只同步 git 数据，
    Atomgit 的 Releases 页默认是空的（曾手动发现 v0.1.2 在 Atomgit 无发行版）
  - **Atomgit API 是 v5，不是 Gitea 的 v1**：`https://api.atomgit.com/api/v5/...`，
    认证用 `access_token` query（或 `Authorization: Bearer` / `PRIVATE-TOKEN` 头）。
    之前的 `atomgit.com/api/v1/...` 探测全 404 就是因为路径/域名错误
  - **Release 同步流程**（脚本 `scripts/sync-atomgit-release.sh`，CI job
    `sync_release_atomgit`，release 阶段 + tag 触发 + needs 6 平台 build artifacts）：
    1. 幂等：`GET /releases` 找 tag → 存在 `PATCH /releases/:tag`，否则 `POST /releases`
       （body: tag_name/name/body/release_status=latest）
    2. 附件上传走 **OBS 直传**：`GET /releases/:tag/upload_url?file_name=xxx` 拿到
       `url` + headers（x-obs-meta-project-id / x-obs-acl / x-obs-callback），
       然后 `PUT` 二进制到该 url（callback 头会在上传后自动回调注册附件）
    3. 幂等：同名 attach 已存在则跳过
  - **CI 变量**：项目 Settings → CI/CD → Variables 需配 `ATOMGIT_PAT`（masked，
    Atomgit 个人访问令牌，组织仓库需写权限）；脚本在 alpine:3.20 容器跑（apk add curl jq）
  - **验证结果**：v0.2.0 流水线（Pipeline #45）release 阶段 8 job（create_release +
    sync_release_atomgit + publish×6）；Atomgit `iyxsh/AstrologAsStar` Releases 页
    自动出现 v0.2.0，含 6 平台产物附件（HTTP 200 可下载）+ 4 个源码包
  - **遗留说明**：Atomgit REST API 建仓/读仓不稳定（404/500）是旧结论（v1 路径），
    v5 路径读写正常；git 通道（ls-remote）始终是最可靠的仓库状态来源

### 4.16 发行包命名规范 v2 + 分档编译优化（2026-08-30 全面优化）
- **背景**：此前 6 平台矩阵已落地（`astroproject-<os>-<version>-<arch>.tar.gz`），但
  ① **文件名不含开发/测试/生产档位**，dev 与 prod 产物同名无法区分；
  ② **三档构建用了完全相同的 `CMAKE_BUILD_TYPE=Release`**，没有体现"开发/测试/生产
  应对应不同编译优化"。本次按业界 release-asset 命名（`{product}-{version}-{os}-{arch}-{variant}`）
  与 CMake 四档构建类型（Debug/RelWithDebInfo/Release/MinSizeRel）做了端到端优化。
- **命名规范 v2**（文件 = `{product}-{platform}-{arch}-{tier}.tar.gz`）：
  - `astroproject-ubuntu-22.04-x86_64-prod.tar.gz` / `...-dev.tar.gz` / `...-test.tar.gz`
  - `product`=astroproject（固定）；`platform`=发行版名-版本（PLATFORMS.id）；
    `arch`=目标架构；**`tier`=构建档位 = dev | test | prod（区分开发/测试/生产）**
  - Registry 包名不变：`astroproject-{platform}`（按平台分组）
  - Registry 版本：`{tier 友好名}-{short_sha}`（dev=development / test=testing），
    prod 走 tag 时直接用 `vX.Y.Z`（deploy 脚本 `PACKAGE_VERSION="${CI_COMMIT_TAG:-${ENVIRONMENT}-${CI_COMMIT_SHORT_SHA}}"`）
  - 包内 **MANIFEST 新增字段**：`CHANNEL` / `BUILD_TYPE` / `OPT_FLAGS` / `LINK_FLAGS` /
    `COVERAGE` / `SANITIZE` / `HARDENING` / `STRIPPED` —— 解包即知来源与所用编译优化
- **分档编译优化矩阵**（由 `scripts/gen-gitlab-ci.py` 的 ENVS 驱动，按档位注入变量）：
  | 档位 | 分支 | CMAKE_BUILD_TYPE | 编译核心标志 | 链接 | 剥离 | 用途 |
  |---|---|---|---|---|---|---|
  | dev  | develop | Debug    | `-O0 -g3 -fno-omit-frame-pointer` | — | 否 | 零优化+完整调试符号+断言开启，编译最快，便于断点/内存排查 |
  | test | test    | RelWithDebInfo | `-O2 -g2 -fno-omit-frame-pointer --coverage` | `--coverage` | 否 | 优化+调试符号+覆盖率插桩，供 QA/覆盖率收集 |
  | prod | main/tag | Release   | `-O3 -DNDEBUG` + 原生追加 `-ffat-lto-objects -D_FORTIFY_SOURCE=2 -fstack-protector-strong -fPIE` | `-ffat-lto-objects -Wl,-z,relro,-z,now` | 是（`strip --strip-debug`） | 最高性能/最小体积，加固+fat-LTO+剥离，仅生产发布 |
  - **关键工程决策**：
    1. **fat-LTO 而非裸 `-flto`**：分布式静态库若只含 LTO 字节码，下游未开 `-flto` 链接会失败；
       `-ffat-lto-objects` 同时产出 LTO 字节码与普通目标文件，消费者"用不用 LTO 都能正常链接"。
    2. **交叉编译（mingw/android）prod 仅 `-O3 + 剥离`，不追加 LTO/ELF 加固**：
       `-Wl,-z,relro` 是 ELF 专属、musl/PE/MachO 不适用；交叉档保持 `-O3+剥离` 即可，避免下游链接不确定性。
    3. **并行构建** `cmake --build . --parallel $(nproc)` 提速（其他相关优化之一）。
    4. **输出目录随构建类型**：Debug→`lib/<dir>/Debug`、其余→`lib/<dir>/Release`，脚本按
       `CMAKE_BUILD_TYPE` 自动选 `OUT_SUBDIR`，不再硬编码 `Release`。
  - **产物校验增强**：verify 阶段除静态库/头文件外，新增 `grep CHANNEL=${TIER}` 断言，
    确保发布的包档位与流水线档位一致。
- **改法（配置即代码）**：全部集中在 `AstrologAsStar/scripts/gen-gitlab-ci.py`：
  - `ENVS` 每项增 `build_type/cflags/strip/coverage/desc`；
  - build 模板按 `TIER_CFLAGS/DO_STRIP/COVERAGE/CROSS` 在运行时组装 `EFF_CFLAGS/EFF_LDFLAGS`
    （原生 prod 追加加固+fat-LTO，交叉仅 `-O3`），再注入 cmake；
  - 文件名、MANIFEST、verify 断言、deploy 版本（tag 优先）同步新规范。
  - 重新生成：`python scripts/gen-gitlab-ci.py`（已生成 2276 行，8 平台 × 3 档 = 24 组 build/verify/deploy）。

### 4.17 GitLab 全量重置后的 CI 恢复清单（2026-09-01 实测，必读） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
> 重置（`db:migrate` 重建 schema）会清空 runner、项目、CI 变量。以下 5 项是恢复 CI 的**必做项**，
> 缺一项流水线必挂，且报错信息与根因往往不直观（本次逐条踩过）。

1. **重装 runner（官方源 0.09MB/s，务必用华为云 pool 直拉 .deb）**
   ```sh
   DEB=gitlab-runner_19.2.3-1_amd64.deb
   curl -s -o $DEB https://mirrors.huaweicloud.com/gitlab-runner/ubuntu/pool/main/g/gitlab-runner/$DEB
   dpkg-deb -x $DEB /tmp/gr_ex && sudo cp /tmp/gr_ex/usr/bin/gitlab-runner /usr/local/bin/
   sudo gitlab-runner register --non-interactive --url "http://192.168.77.10/" --token "<glrt->" \
     --executor docker --docker-image "docker:24.0.0" --description "docker-runner-n8n" \
     --docker-extra-hosts "gitlab.local:192.168.77.10"
   sudo gitlab-runner install --user vagrant && sudo usermod -aG docker vagrant
   sudo systemctl enable --now gitlab-runner
   ```
   - 镜像源选型（2026-09-04 实测）：**TUNA 已全站 403 死亡，勿回切**；华为云 gitlab-runner 是唯一国内活源——
     gpg key / apt 全结构 / pool 直拉 .deb **均 200**，含 `gitlab-runner_19.2.3-1_amd64.deb`（官方 S3 仅 0.09 MB/s）。
   - GitLab 16+ 的 `glrt-` 令牌：**`register` 不接受** `--tag-list/--run-untagged/--locked`，须在服务端
     `POST /api/v4/user/runners` 创建令牌时带 `run_untagged:true, tag_list:["docker","shared"]`。
2. **注册后 config.toml 是「默认值」，§4.9b/§4.10 的修复会全部丢失 —— 必须补回**：
   ```toml
   concurrent = 2                      # E92(2026-10-01) RAM 感知：FreeBSD 全量主实测 8GB(非 16GB；16GB 是旧 WSL2 宿主)，GitLab 原生栈 ~3.5GB ⇒ 每 CI 容器 ~1.2-1.5GB 下 concurrent=2 安全、3 临界、4 有 OOM 风险。以 `sysctl hw.physmem` 实测为准；E09 的 concurrent=3 是在独立 4GB n8n VM(仅跑 runner)测的，不可替代本机共置场景。
   [[runners]]
     request_concurrency = 4           # 否则日志刷 "Request bottleneck" 长轮询瓶颈
     [runners.docker]
       extra_hosts = ["gitlab.local:192.168.77.10", "n8n.local:192.168.77.11"]
       dns = ["223.5.5.5", "114.114.114.114"]   # 缺此项 android 的 dl.google.com 只解析 IPv6 → 下载挂起
       pull_policy = "if-not-present"           # 缺此项每个 job 都重拉 142MB helper 镜像
       environment = ["TZ=Asia/Shanghai"]
   ```
   改完**无需 restart**（runner 每 3s 热重载，正在跑的 job 不受影响，已实测验证）。
3. **子模块 403：新项目默认开启 inbound job token 限制**（最隐蔽的一条）
   - **症状**：build job 在 `get_sources` 阶段失败
     `remote: Authentication by CI/CD job token not allowed from AstrologAsStar to project #10.`
     `fatal: unable to access 'http://gitlab.local/iyxsh/swisseph.git/': 403`
   - **根因**：GitLab 19 新建项目默认 `job_token_scope.inbound_enabled = true`，父项目的 CI job token 无权克隆子模块。
   - **修复**（在**子模块项目**上加白名单，注意方向别反——是给 swisseph 加 AstrologAsStar）：
     ```sh
     curl -X POST -H "PRIVATE-TOKEN: $PAT" -H "Content-Type: application/json" \
       -d '{"target_project_id":9}' \
       "http://gitlab.local/api/v4/projects/10/job_token_scope/allowlist"   # 10=swisseph, 9=AstrologAsStar
     ```
   - 排查命令：`GET /api/v4/projects/<id>/job_token_scope` 看 `inbound_enabled`。
   - glab 通道（2026-09-04 起业务层改走 glab，见 §4.28）：
     `glab api "projects/<子模块id>/job_token_scope/allowlist" -X POST -f target_project_id=<父项目id>`
3b. **API 创建 pipeline 必 400（"would have been empty"）**：GitLab 19.2 已知 bug，
   `POST /api/v4/projects/<id>/pipeline?ref=<branch>` 即使 ref 正确也报 400。**触发流水线
   只能靠 push**：`git commit --allow-empty -m "retry: <原因>" && git push`。glab 无对应
   子命令也不建议绕，push 才是正路。
4. **Gitaly 崩溃**：缺 `/usr/local/www/gitlab/tmp/sockets/private` 时报 `bind: no such file or directory`，
   项目创建/推送全挂。`mkdir -p` + `chown git:www` + `chmod 750` 即可；**已写进 `gitlab-heal-watchdog.sh` 持久化**。
5. **CI 变量需重建**：`PERSONAL_ACCESS_TOKEN`、`ATOMGIT_PAT`（均 masked）。

- **本轮验证结果**：`build_prod_ubuntu_22_04`（prod 档，含分档优化+fat-LTO+剥离+MANIFEST）
  **success，386s**，artifact 已上传；`concurrent=1` 下 8 平台串行约需 45 分钟。
- **NDK 已优化（2026-09-01 实施）**：宿主预置 `/opt/ci-cache/ndk/android-ndk-r25b`（runner 挂
  `volumes = ["/cache", "/opt/ci-cache:/opt/ci-cache:rw"]`），job 内**优先复用宿主 NDK，缺失才下载**，
  下载源优先腾讯云 `mirrors.cloud.tencent.com/AndroidSDK`（TUNA 无 NDK，返回 404）。详见 §4.18。

### 4.18 预编译二进制入库 → 多平台链接失败（2026-09-01 修复，重点）
- **症状**：alpine-3.20 的 build job 69s 快速失败：
  ```
  ld: .../astroproject/swe/lib/linux/libswe.a(swejpl.o): in function `state':
  /home/lifan/app/swe/swisseph/swejpl.c:723: undefined reference to `fseeko64'  (及 ftello64)
  ```
  Windows(MinGW) / Android(NDK) 同理会挂。
- **根因（两层）**：
  1. **直接原因**：`libswe.a` 是 **glibc 环境编译的预编译库**，musl(Alpine) 无
     `fseeko64`/`ftello64`（glibc 的 LFS 扩展；musl 的 `off_t` 本就 64 位，只有 `fseeko`/`ftello`）。
  2. **真正原因（易漏）**：**main 分支还停留在「预编译库入库」时代，develop 早已重构为
     SWE 源码构建 + git submodule**。此前只把 `.gitlab-ci.yml` 从 develop 同步到 main，
     **代码没同步** → main 仍用旧 CMakeLists 去链接那个入库的 glibc 库。
     main 独有提交经核对仅 1 个（就是那次 CI 同步），故 `git merge -X theirs develop` 覆盖**零代码损失**。
- **快速判据（下次遇到先看这个）**：job 日志里**没有** `Building C object ...swe` 步骤，
  且报错中 `.a` 的调试路径是**别人机器的目录**（如 `/home/lifan/...`）→ 说明链接的是**仓库里入库的
  预编译库**，而非本次源码编译产物。
- **修复**：`git checkout main && git merge -X theirs develop`（冲突全取 develop），
  删除 `astroproject/swe/lib/{linux,FreeBSD,windows}` 下全部预编译二进制，SWE 改为
  `add_library(swe STATIC ${SWE_LIB_SRCS})` 源码构建 + submodule。
- **教训（通用铁律）**：
  1. **预编译二进制绝不入库** —— glibc/musl ABI 不兼容会让 musl/Android/Windows 构建全部爆炸，
     且失败信息指向"别人的路径"，极难定位。一律走**源码构建 + submodule**。
  2. **CI 与代码必须同步迁移**：只同步 `.gitlab-ci.yml` 而不同步 `CMakeLists.txt`，
     等于给旧代码配了新流水线，失败只是时间问题。

### 4.19 MinGW-w64 交叉编译产物路径错误（2026-09-01 修复，重点）
- **症状**：windows build job 编译 100% 成功（链接出 `libastrolog32.a`），但随后
  `cp: cannot stat '../lib/windows/Debug/*.a': No such file or directory` 失败。
- **根因**：CI 脚本给 mingw 只设了 `export CC=x86_64-w64-mingw32-gcc / CXX=...`，
  **没有声明目标系统**。CMake 默认按**宿主**(ubuntu:22.04 → Linux)判定平台：
  `WIN32=FALSE` → `PLATFORM_DIR="linux"` → 产物落到 `lib/linux/Debug/`，
  而 CI 按 `lib/windows/Debug/` 拷贝 → 必然失败。
- **对照**：android 分支正常，因为 NDK 的
  `android.toolchain.cmake` **内置** `CMAKE_SYSTEM_NAME=Android`。
- **修复**：mingw 分支追加
  `EXTRA_CMAKE="-DCMAKE_SYSTEM_NAME=Windows"`（生成脚本 `scripts/gen-gitlab-ci.py`）。
- **快速判据**：交叉编译产物出现在 `lib/linux/` → 几乎肯定是漏了 `CMAKE_SYSTEM_NAME`
  （或用了不含该字段的 toolchain）。
- **通用铁律**：**交叉编译必须显式声明 `CMAKE_SYSTEM_NAME`**（命令行或 toolchain 文件二选一），
  CMake 不会自动从 CC/CXX 推断目标平台；`WIN32`/`APPLE`/`CMAKE_SYSTEM_NAME` 均以该变量为准。

### 4.20 登录 422「The change you requested was rejected」（2026-09-01 修复，重点） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **症状**：登录 GitLab 报 422，页面提示
  `The change you requested was rejected / Make sure you have access to the thing you tried to change`。
- **根因（确定性 bug，非浏览器问题）**：GitLab 19.2.4 的**组织作用域登录路由** CSRF 校验失败——
  `POST /o/<org>/users/sign_in` **必然**抛 `ActionController::InvalidAuthenticityToken` → 422；
  而无前缀 `POST /users/sign_in` 正常。全新 session（零残留 cookie、token/Referer/Origin 全对）实测复现，
  排除浏览器缓存/CSRF 配置问题。
- **触发路径**：未登录访问 `GET /o/default`（org 首页）→ 302 跳转到 `/o/default/users/sign_in`
  （带 org 前缀的登录页）→ 在该页提交登录 → 必 422。
  根路径 `GET /` 未登录 302 到**无前缀** `/users/sign_in`，不受影响。
  注：浏览器残留重置前实例的旧 `_gitlab_session` cookie 会叠加此问题（清空浏览器数据后
  从根路径登录可绕过，但 org 前缀路径仍必 422——2026-09-01 双实验确认）。
- **修复（nginx rewrite，保持 method/body）**：`/usr/local/www/gitlab/lib/support/nginx/gitlab`
  中 `location /` 之前插入：
  ```nginx
  location ~ ^/o/[^/]+/users/sign_in$ {
    rewrite ^/o/[^/]+/users/sign_in$ /users/sign_in break;
    client_max_body_size 0; gzip off;
    proxy_http_version 1.1;
    proxy_read_timeout 300; proxy_connect_timeout 300; proxy_redirect off;
    proxy_set_header Host $http_host; proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $remote_addr; proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header Upgrade $http_upgrade; proxy_set_header Connection $connection_upgrade_gitlab;
    proxy_pass http://gitlab-workhorse;
  }
  ```
  改前备份 `gitlab.bak.20260901`（同目录）；`nginx -t` + `service nginx reload`（平滑，不断会话）。
  登录成功后 GitLab 照常 302 回 `/o/default`。
- **验证**：全新 session 下无前缀与 org 前缀两个路径登录均 200/302 成功；复现脚本
  `C:\Users\pc\verify_login.py`（urllib+cookiejar，场景 A/B）。
- **注意**：升级 GitLab 大版本后应复测 org 前缀登录，若官方已修复可移除该 location 块。

### 4.21 流水线日志时间与宿主机差 8 小时（2026-09-01 修复，双层根因） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **症状**：流水线/job 日志中的时间戳比宿主机慢 8 小时（UTC vs CST+8）。系统时钟本身全部正确
  （gitlab-ce/n8n/宿主机均 +0800）。
- **根因（两层独立，需分别修）**：
  1. **GitLab 应用层显示时区 = UTC**：`/usr/local/www/gitlab/config/gitlab.yml` 中 `time_zone` 被注释
     （默认 UTC）→ Web UI 的 pipeline/job 时间按 UTC 显示，差 8 小时。API 返回恒为 UTC 不受影响。
  2. **runner job 容器内时间 = UTC**：`config.toml` 虽配了 `environment=["TZ=Asia/Shanghai"]`，
     但 job 镜像（alpine/ubuntu 等基础镜像）**未装 tzdata 时区数据库**，TZ 变量无效 → 容器内 `date`
     输出 UTC（实测 alpine/ubuntu 均 +0000）。
- **修复**：
  1. GitLab 应用层：备份后改 `gitlab.yml` 为 `time_zone: 'Asia/Shanghai'`（YAML 校验：
     `ruby -ryaml -e 'YAML.load_file("...", aliases: true)'`），`service gitlab restart`。
  2. runner 容器层：`/etc/gitlab-runner/config.toml` 的 `[[runners]]` 段 volumes 增加
     `"/usr/share/zoneinfo:/usr/share/zoneinfo:ro"`（保留 `environment=["TZ=Asia/Shanghai"]`），
     `gitlab-runner restart`。改前均备份 `*.bak.20260901`。
- **验证**：① GitLab 层用**静态读取**确认配置（勿跑 rails runner，见下「警告」）：
  `grep -A3 time_zone /usr/local/www/gitlab/config/gitlab.yml` → `Asia/Shanghai`；
  ② `docker run --rm -e TZ=Asia/Shanghai -v /usr/share/zoneinfo:/usr/share/zoneinfo:ro alpine date` → `+0800`；
  ③ `gitlab-runner verify` → valid。
- **注意**：GitLab 页面时间以**用户偏好时区**优先，未设偏好才跟随全局配置。
  升级 GitLab/重装 runner 后需复测（config.toml 重装会丢自定义项，见 §4.17）。
- **2026-09-05 复核注记（E37）**：若仍见"日志时间不对/不同步"，先 `-Op clock` 做三机 epoch 对照——
  互差 ≤1s 即判定无漂移，**不要改配置/重启**。日志每行前缀如 `2026-09-05T01:47:26Z` 是 gitlab-runner
  **恒为 UTC** 的固有设计（无开关），+8h 即本地 CST；Web 头部按时区显示而每行前缀 UTC，观感"不同步"，
  属预期。判例与实测详见 EXPERIENCE-LOG E37。

### 4.21b 系统时钟漂移（gitlab-ce 无 NTP，慢 47min；2026-09-04 修复，第三层根因） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **症状**：流水线日志时间**整体偏移**（不是固定 8h，而是逐渐拉大，如本次 ~47min）；
  三机 `date` 的 **epoch 秒数不一致**（仅看 +0800 时区会误判"正常"——E28 曾因此漏检）。
- **根因**：gitlab-ce（FreeBSD）**从未启用 NTP**（`ntpd_enable="NO"`），VirtualBox 虚拟时钟
  无 guest additions 时随宿主负载/暂停漂移（2026-09-04 实测慢 47min）。
  n8n（Ubuntu systemd-timesyncd 默认开启）与宿主机（W32Time）无此问题。
- **修复（gitlab-ce VM 内，已持久化）**：
  ```sh
  cat > /etc/ntp.conf <<'EOF'      # 备份旧档 ntp.conf.bak.20260904
  server ntp.aliyun.com iburst prefer
  server ntp.tencent.com iburst
  server cn.pool.ntp.org iburst
  restrict default nomodify nopeer noquery limited kod
  restrict 127.0.0.1
  restrict ::1
  driftfile /var/db/ntpd.drift
  EOF
  sysrc ntpd_enable=YES
  sysrc ntpd_flags="-g"            # ★ 关键：允许开机大步校准（默认无 -g 时偏移>1000s 会 panic 拒绝启动）
  ntpdate -u ntp.aliyun.com        # 首次大步校准（偏差过大时 ntpd 自身会 panic 退出，须先手动校准）
  service ntpd restart
  ```
- **验证**：`ntpq -p` 首列 `*` 锁定；三机 `date +%s` 互差 ≤1s；
  `sysrc -e ntpd_enable ntpd_flags` → `YES` / `-g`（重启后仍生效）。
- **★ E40 复发记录（2026-09-05）：配置完好 ≠ 服务在跑**。sysrc 均为 YES/-g，但 ntpd 未随 boot 自启
  （疑保存态恢复不跑 rc / 启动失败），5.8h 漂 23min 再度打乱 CI 时间线。发现信号：**同一 job 在
  GitLab API 的 started_at 与 runner 端 journalctl 时间戳差 22m45s**（相对顺序一致 = 时钟漂移非挂起）。
  处置：`service ntpd restart` 大步校准；并在 `gitlab-heal-watchdog.sh`（provisioning/ + gitlab.sh heredoc
  双份）GRACE 后加 boot 窗口 ntpd 守护（未运行则拉起，幂等）。巡检看 `ps aux | grep ntpd` 非空，
  勿只看 sysrc。详见 EXPERIENCE-LOG E40。
- **★ E41 复发记录（2026-09-05，同日二次）：E40 只守 boot 窗口，ntpd 运行中自杀仍裸奔**。
  `/var/log/messages`：`16:20 no peer for too long` → `16:30 Clock offset exceeds panic threshold. Set
  system clock by hand` —— **peer 失联后偏移超默认 panic 阈值(1000s)，ntpd 主动退出**（保护机制），
  之后无人拉起 → 88min 自由漂（VirtualBox 虚拟时钟漂移异常快）。修复两层：① ntp.conf `tinker panic 0`
  （禁运行中自杀，允许大步 step 自愈）；② `/usr/local/bin/ntpd-guard.sh` cron `*/5 * * * * root`
  （长期守护，进程消失兜底拉起）——gitlab.sh 11b 段固化。**巡检信号升级**：除 `ps` 看进程外，若
  GitLab started_at 与 runner 时间差 >5min，立即 `date` 对表（宿主锚定）+ `tail /var/log/messages |
  grep ntpd` 查是否 panic 自杀。详见 EXPERIENCE-LOG E41。
- **★ OOM 事故警告（2026-09-04 实测）**：**禁止**在 gitlab-ce 上跑 `rails runner` 做时区/数据验证——
  会拉起完整 Rails 环境（~1GB+），3.5G 内存 VM 直接触发内核 OOM 杀 Puma（`was killed: failed to
  reclaim memory`）→ nginx 502、GitLab 全挂。查时区一律**静态读 gitlab.yml**；确需 rails runner 时
  先 `-Op mem` 确认内存余量。guest-exec.ps1 的 `timezone` Op 已改为静态读取（2026-09-04）。

## 5. 备份与恢复（★ 现役：整发行版导出，2026-09-25 重写）

> **本节旧版（2026-09-03 定稿）写的是「人工 VirtualBox 导出 `.ova` + `VBoxManage exportvm`」——
> 那套随 VirtualBox 平台一并退役。** 现役平台的备份对象是**承载全部 4 个容器的 WSL2 发行版**。
> 权威操作手册（含目录结构、逐步命令、凭据处置）：[`../wsl2/BACKUP-RESTORE.md`](../wsl2/BACKUP-RESTORE.md)。
> 本节只给结论、边界与判据，细则不重复。

### 5.1 一键备份（推荐）

```bash
# Windows git-bash
bash devops-infra/wsl2/backup-distro.sh
```

脚本按**顺序关键**的三步做，保证数据库一致：

1. `docker compose stop` —— 在发行版内**优雅停止** 4 个容器；
2. `wsl --shutdown` —— 关闭整个 WSL VM；
3. `wsl --export Ubuntu <OUTROOT>\<date>\ubuntu-devops-<date>.tar` —— 全量导出。

默认落 `E:\backups\wsl2\<YYYY-MM-DD>\`；可用 `DISTRO` / `OUTROOT` / `DEPLOY_DIR` / `SKIP_STOP` / `SKIP_SHUTDOWN` 覆盖。

| 项 | 值 / 说明 |
|---|---|
| 为什么用 `wsl --export` | 唯一能**一次带走**「操作系统 + docker 引擎 + 全部镜像/数据卷/构建缓存 + `/home/lifan/devops`」的形态；`wsl --import` 可在任意机器还原成等价平台 |
| 体积 / 耗时 | 本机约 **62GB**（61.74 GiB）；导出到 E: USB 盘约 **25MB/s ⇒ ~40min** |
| ★ **导出后必须再 `wsl --shutdown`** | `wsl --export` 会**自行启动 VM 并保持 Running**（WSL 2.7.14.0 实测：导出结束时 guest `uptime` 已 28 分钟）⇒ 若要「备份完保持关闭」，须再关一次并 `wsl -l -v` 确认 `Stopped` |
| 无害告警 | `pax format cannot archive sockets`（`gitlab.socket` 等 Unix socket 无法入 tar，GitLab 启动时自动重建）——**可忽略**，导出仍 `EXIT=0` |
| 不恢复先验归档 | `python3 wsl2/verify-distro-tar.py <tar>`（快速，查前 2 万成员）/ `--deep`（全量，62GB 实测 ~10min）：校验 10240 整数倍、首块 ustar 头、末尾 ≥2 个零块、逐成员头链无错位。实测 62GB / **1,255,171 成员**全程一致 PASS |
| ★ **宿主侧文件不在 tar 内** | `.wslconfig`、启停 `.cmd`、`hosts`、`.secrets/` 都在**平台定义仓（本仓，已三端同步）**。为让备份**自包含**（换机器时不必再翻 git 仓），建议导出后一并快照进备份目录的 `host-side/` |

### 5.2 恢复

```powershell
# 1) 导入发行版（同名已存在须先 wsl --unregister Ubuntu —— ★ 会删除该发行版）
wsl --import Ubuntu "D:\WSL\Ubuntu" "<备份目录>\ubuntu-devops-<date>.tar" --version 2

# 2) import 默认 root，平台用户是 lifan ⇒ 发行版内 /etc/wsl.conf 追加：
#      [user]
#      default=lifan
#    再 wsl --shutdown

# 3) 宿主侧文件（优先用备份里的 host-side/，无则从本仓取）
#    .wslconfig        <- wsl2/wslconfig.template      (C:\Users\<你>\.wslconfig)
#    devops-start/stop <- wsl2/devops-start.cmd|stop   (C:\Users\<你>\)
#    hosts 追加项      <- scripts/update-hosts.ps1     (需管理员)
#    凭据              <- .secrets/PLATFORM-CREDENTIALS.md（单一事实源）

# 4) 启动
C:\Users\<你>\devops-start.cmd
```

- **前置**：目标机 `wsl --version` 可用；目标盘 ≥70GB 空闲。
- **校验**：`wsl -l -v`=Running；`docker compose ps -a` 4 容器 Up；`docker exec gitlab gitlab-ctl status` 10 组件 `run`；宿主 8080/5050/5678/8929 LISTENING。★ GitLab 冷启动 **~10min**，勿早判失败。

### 5.3 凭据安全（备份含 `host-side/secrets/` 时）

`host-side/secrets/` 是**明文** GitLab / n8n / atomgit / cnb 凭据与 SSH 私钥；
**且即使不含该目录**，`ubuntu-devops-<date>.tar` 里的 GitLab 数据卷本身就含全部仓库内容与用户口令散列。三选一：

1. **加密存放**（推荐）：`7z a -p -mhe=on wsl2-backup-<date>.7z <备份目录>`，再删明文目录；
2. **移出备份**：`mv host-side/secrets <受控位置>`（如本仓 `.secrets/`）；
3. **接受现状**：仅当备份盘本机独占、不外借、不同步到云。

### 5.4 三端镜像（push mirror，与备份无关，保留）

- 本仓已配 push mirror（id=1），push 后 ~90s 服务端自动同步。
- **现役三端：GitLab（`gitlab.local:8080`）+ CNB + Atomgit**（旧版本节只写了 Atomgit，已按 §1 更正）。
- 新项目：`scripts/gitlab-add-mirrors.ps1 -GitLabPAT xxx`。
- **注意**：Atomgit REST API（`/api/v1/...`）建仓/读仓均不稳定（404/500），git 通道正常；
  建仓失败时先在 Atomgit 网页手动建空仓库，再重跑 mirror。
- **大仓库**：本地直推易超时 ⇒ 用 GitLab 服务端 mirror 异步推送。
- ★ **平台关闭时 `gitlab.local` 不可达**，`git push gitlab` 必返 **502**。推送本仓变更要趁平台在跑；
  否则接受「cnb/atomgit 先到」，待平台起来后 `git push gitlab <branch>` 补齐。

## 6. 脚本编写铁律（踩坑总结）

### 6.1 WSL2 时代（2026-09-25 补）

1. **在 WSL 内执行命令，必须走显式 shell**：
   `wsl.exe -d Ubuntu -u root --exec /usr/bin/bash -lc '<cmd>'`。
   裸写 `bash` 会撞上宿主侧沙箱（命令被剥离子进程环境），表现为"命令没执行/变量丢失"。
2. **行尾由 `.gitattributes` 统一，不要手工改**：仓库主体 `eol=lf`（`.sh/.py/.yml/.json/.md`），
   `.cmd`=`crlf`、`.ps1`=`crlf`。新增扩展名要同时补进 `scripts/tools/ci_lint.py` 的 `EOL_EXTS`，
   否则该类型的行尾错误不会被门禁拦住。★ 实证：本仓曾有 8 个 `.sh` 因 CRLF 在本地 `bash -n` 报错、
   在 Linux CI 却正常——**这类"本地红 / CI 绿"必须靠统一行尾消除**。
3. **`.example` / `.template` 会被拷进 Linux 容器**（如 `runner-config.toml.example`、
   `.env.example`）⇒ 行尾必须是 LF。CRLF 会给口令值尾部粘上 `\r`，症状是
   **"密码是对的但认证失败"**（极难查）。
4. **本机先跑门禁再提交**：`python3 scripts/tools/ci_lint.py --tier dev`（改文档再加 `test`/`prod`）。
   门禁保持**纯离线、零凭据**，所以本机可完全复现 CI 结论——这是 trust-but-verify 的前提（详见 §4.31）。
5. **不要在内联脚本里做脆弱的文本解析**：CI job 内 `grep`/`sed` 一旦无匹配就会让整条流水线红，
   且失败信息指向错处。判成败一律**用 HTTP 码或显式退出码**，不要靠 grep 命中与否。
6. **可选依赖缺失要优雅 skip**：硬守卫 job 之外的检查在依赖缺失时输出 `WARNING` + `exit 0`，
   不要把"环境没有这个工具"变成"代码有错"。

### 6.2 Windows / PowerShell 侧（2026-09-03 前，仍在用）

1. **PowerShell 5.1 `-File` 模式**：传参给 ssh 时**引号会被破坏**（`cd /x && cmd` 变 `pwd=/root`）→ **远程命令必须 base64 编码**：
   ```powershell
   $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($remoteCmd))
   & ssh @sshArgs "echo $b64 | base64 -d | sh"
   ```
2. 函数返回：ssh 输出会污染返回值 → `| ForEach-Object { Write-Host $_ }`，函数只 return exit code
3. **.ps1 保存 UTF-8 with BOM**（PS5.1 正确解析中文）
4. 私钥文件权限必须收紧（Windows OpenSSH 检查）
5. 改 GitLab 的 gem / 库代码后**必须清 bootsnap 缓存**再重启，否则改动不生效。

## 7. 关键文件索引（2026-09-25 重写）

> **旧版索引列的是 `config/machines.yml` / `Vagrantfile` / `provisioning/*.sh` /
> `scripts/fix-hyperv-bootorder.ps1` 等 Hyper-V·VirtualBox 世代文件——那批已整体退役。**
> 现役布局以本节为准；平台本体细节见 [`../wsl2/README.md`](../wsl2/README.md)，
> 全量文档地图见 [`README.md`](README.md)。

### 7.1 平台本体（`wsl2/`，现役唯一事实源）

| 文件 | 用途 |
|---|---|
| `wsl2/docker-compose.yml` | **4 容器唯一编排源**（gitlab / gitlab-runner / n8n / postgres）。★ `networks.devops-net.name=devops_devops-net` 是**固定值**（runner 的 `network_mode` 依赖它），勿改 |
| `wsl2/.env.example` | compose 变量模板（`PG_USER` / `PG_PASSWORD` / `N8N_ENCRYPTION_KEY`…）；真实值在 `wsl2/.env`（gitignore） |
| `wsl2/gitlab.rb` | GitLab omnibus 配置：registry(5050) / pages(8091) / 时区 / `monitoring_whitelist`（**决定 `/-/health` 能否从宿主访问**） |
| `wsl2/runner-config.toml.example` | runner 配置模板：docker executor + **socket 绑定**（非 DinD）+ `concurrent=1`；已与实盘逐项核对 |
| `wsl2/devops-start.cmd` / `devops-stop.cmd` | **手动启停唯一入口**（平台按需运行，不常驻、不自启） |
| `wsl2/wsl-entry.sh` | WSL 入口（root）：首次做一次性 root 初始化，之后每次转入 `devops-boot.sh` |
| `wsl2/wsl2-root-setup.sh` | root 一次性初始化（`/etc/wsl.conf`、`daemon.json`）；★ 刻意**不** `enable docker.service` |
| `wsl2/devops-boot.sh` | 自启闭环：补「Windows 开机 → WSL → systemd → docker → 容器」；幂等 + flock 单实例 + 自身后台化 |
| `wsl2/wslconfig.template` | 宿主 `C:\Users\<你>\.wslconfig` 模板（`memory=7GB` / `processors=4` / `swap=8GB` / `instanceIdleTimeout=-1`） |
| `wsl2/wsl.conf` | 发行版内 WSL 配置 |
| `wsl2/backup-distro.sh` · `verify-distro-tar.py` | **一键备份** + 归档完整性校验（§5） |
| `wsl2/BACKUP-RESTORE.md` | 备份与恢复权威手册 |
| `wsl2/verify-platform.sh` | 平台体检（发行版内 root）：容器 + 组件 + 端口 + 端点 |
| `wsl2/bring-up.ps1` · `fix-host.ps1` | 宿主侧：一键拉起等到健康 / 三类宿主问题的只读体检与修复（写操作需显式开关） |
| `wsl2/mem-forensics.sh` | 内存取证与主动回收（`memory.reclaim` 实验产物） |
| `wsl2/optional-autostart/` | 可选：把平台挂成开机自启（默认不用，见 §2） |

### 7.2 CI / 镜像 / 门禁

| 文件 | 用途 |
|---|---|
| `.gitlab-ci.yml` | 本仓晋升门禁：`lint_syntax`(dev) / `govern_standard`(test) / `strict_release`(prod)，见 §4.31 |
| `scripts/tools/ci_lint.py` | **门禁本体**，纯离线零凭据，本机可复跑：`--tier dev\|test\|prod` |
| `scripts/tools/ci_bootstrap.sh` | CI 侧尽力补 `python3-yaml`（失败不致命） |
| `config/ci-lint-secret-fingerprints.txt` | 明文口令**指纹**（SHA-256 前 16 位 + 长度）——同一口令出现在**新位置**立即 FAIL |
| `config/ci-lint-secret-baseline.txt` | 存量明文位置**冻结清单**（只 WARN）→ 修一处删一行，删空即零存量 |
| `ci-images/Dockerfile.base-*` | **共享 CI 底座**（L1：OS + 镜像源 + 公共工具链）⇒ N 个项目共享 1 份 blob |
| `ci-images/build.sh` · `catalog.yml` | 构建/推送底座镜像；清单 |
| `docker/Dockerfile.builder-*` | 各项目 **builder 差异层**（L2），约定 `FROM ${CI_BASE}` |
| `scripts/build-builder-images-wsl2.sh` | WSL2 下批量构建 / 推送 builder 镜像 |
| `scripts/tools/registry-storage-report.sh` | Registry 占用盘点（含去重前后对比） |
| `scripts/tools/docker-hygiene.sh` | docker 生成物卫生（**默认只读**，清理须显式开关） |
| `scripts/tools/fix-gitlab-job-token-key.rb` | 生成 CI job token 签名密钥（CI 全 500 时用） |

### 7.3 身份 / 流程 / 集成

| 文件 | 用途 |
|---|---|
| `config/role-identities.yaml` | 7 个 Service Account 的**角色目录**（唯一事实源） |
| `scripts/provision-role-identities.py` | 幂等创建 / 校正服务账号 |
| `scripts/verify-role-identities.py` | 实盘验收（**宿主侧按需执行，刻意不进 CI**，见 §4.31） |
| `docs/ROLE-IDENTITY-DESIGN.md` · `COMMIT-IDENTITY-DESIGN.md` | 角色身份层设计 / 提交身份契约 |
| `gitlab-workbuddy-bridge/` | GitLab × WorkBuddy 双向桥（`bridge_cli.py` / `registry.json`） |
| `n8n-workflows/` | n8n 工作流唯一事实源 + `deploy.py`（见各自 README） |
| `skills/` | WorkBuddy 技能库备份；`scripts/install-skills.ps1` 安装到 `~/.workbuddy/skills/` |
| `scripts/gitlab-add-mirrors.ps1` | 给新项目配 push mirror |
| `scripts/update-hosts.ps1` | 把 `gitlab.local` / `n8n.local` 写入**宿主** hosts |
| `.secrets/` | 凭据（gitignore，勿入库）；权威清单 `.secrets/PLATFORM-CREDENTIALS.md` |

> **AstrologAsStar 项目**（`E:\data\gitCode\AstrologAsStar`，本地 GitLab 项目 **id 属活数据**，
> 用 `glab repo list` 查、勿硬编码）：其 `.gitlab-ci.yml` 由 `scripts/gen-gitlab-ci.py` 生成，
> 6 平台矩阵（prepare/build/verify/deploy/release）；`astroproject/swe/swisseph` 是 SWE
> submodule（官方原版），`swe_sidtime_args.c/.h` 是**自定义函数补丁**。详见 §4.15–§4.19。

### 7.4 已退役（保留在仓内作档案，**勿按本节操作**）

| 文件 / 目录 | 世代 |
|---|---|
| `Vagrantfile` · `config/machines.yml` | Hyper-V/VirtualBox 的 VM 定义（2 常驻 VM + 6 环境机） |
| `provisioning/*.sh` · `provisioning/env-win.ps1` · `provisioning/gitlab-heal/` | guest 初始化（FreeBSD pkg 装 GitLab / runner / 环境机 / 看门狗）。★ n8n 加固项已迁入 `wsl2/docker-compose.yml` 的 env |
| `scripts/guest-exec.ps1` | 分层运维 L1 白名单通道（随 VM 一并退役，改用 `wsl2/` 脚本 + `docker compose`） |
| `scripts/health-check.ps1` · `vm-power.ps1` · `vm-meta.ps1` · `set-vm-description.ps1` | VirtualBox VM 电源 / VM-META 凭证机制 |
| `scripts/create-nat.ps1` · `create-virtualbox-net.ps1` · `create-vmware-net.ps1` · `fix-switch.ps1` · `fix-hyperv-bootorder.ps1` · `new-vmware-vm.ps1` | 历代虚拟化平台的网络与建 VM |
| `scripts/tools/serial-reader.ps1` | Hyper-V 串口诊断 |
| `config/vm-meta/` · `docs/VM-USAGE-GUIDE.md` · `docs/PLATFORM-DESIGN-v1.0-2026-08-27.md` | 旧世代说明与设计留档 |

> 例外：`scripts/fix-usb-disk-stability.ps1` 是**宿主级**磁盘稳定性修复（E 盘脱机），
> 与平台世代无关，仍可按需使用。

## 8. 待办 / 已知问题（2026-09-25 重写）

| # | 事项 | 状态 / 边界 |
|---|---|---|
| 1 | **告警通道（飞书 / 邮件）未接** | n8n 侧已有失败建单工作流（`wf-02`）；宿主侧主动推送仍缺通道。接入时优先复用 n8n（不新起巡检脚本） |
| 2 | **WorkBuddy ↔ GitLab MCP 桥接的「新项目自动接管」** | **平台侧阻塞已基本消除**：GitLab 已开 `allow_local_requests_from_web_hooks_and_services`；n8n 侧 issue 路由 webhook + 轮询双轨已落（`wf-11`/`wf-12`，P1）；高危动作的 HITL 执行链路已落（`wf-13`，P3）。剩余 = `bridge_cli.py` 的**非确定性部分**（LLM 分诊 / registry 游标）与「新项目自动接管」的编排，仍在宿主；另 `kind=promote`（跨流水线等待类自动晋升）未自动化。见 `skills/gitlab-project-agent`、`ROLE-IDENTITY-DESIGN.md` R4/§15 |
| 3 | **GitHub origin 不可达** | 沙箱内 `github.com` 不通 ⇒ 三端只保证 gitlab.local + CNB + Atomgit；需补推 GitHub 时走公网终端 |
| 4 | **runner 注册 token 随 GitLab 重置变化** | 重注册从容器内取 token，勿使用旧值 |
| 5 | **Registry 未引用 manifest 回收** | 走在线 GC（`registry.gc.Agent`），**勿用** `gitlab-ctl registry-garbage-collect`（元数据库启用后会被拒绝）。详见 §4.29 |
| 6 | **base 镜像变更纪律** | 改 `base-*` 会让所有下游 builder 的 L1 失效并连带重建 L2 ⇒ **只放真·公共项、尽量少变**（§4.29） |
| 7 | **`.wslconfig` 实盘与模板的注释漂移** | 2026-09-25 逐键核对：**有效键 10 项完全一致**（`instanceIdleTimeout=-1` / `memory=7GB` / `processors=4` / `swap=8GB` / `vmIdleTimeout=-1` / `networkingMode=NAT` / `localhostForwarding=true` / `nestedVirtualization=false` / `autoMemoryReclaim=dropCache` / `sparseVhd=true`）。差异**仅在注释**（模板多一段 vmmemWSL 历史数据）。★ 曾疑「注释写 8G、实值 7GB」——**误读**：那个 8G 指的是 `swap=8GB`，**不是** memory。**无需修改** |
| 8 | **宿主 hosts 注释陈旧 + 脚本编码 bug** | 实盘 hosts 的区块标题是 `# ---- DevOps ????????? IP?----`（乱码）、注释写「PVE NAT port-forward」、还留着 6 个已退役环境机条目（`.77.21-33`）。根因 = `scripts/update-hosts.ps1` 用 `-Encoding ASCII` 追加中文，且「见到 `gitlab.local` 就整体跳过」导致陈留无法修正。**脚本已于 2026-09-25 重写**（哨兵块删旧插新 + UTF8 no-BOM + 域名指 `127.0.0.1`）；**待用户以管理员重跑一次**以刷新实盘 hosts |
| 9 | **GitLab 19.x CI 已知 bug** | 见 §4.10；升级版本时回归验证 |
| 10 | **`docs/OPS-GUIDE.md` §4 的世代混杂** | §4 是历年档案，含 VirtualBox/PVE/FreeBSD 条目（已逐条标注「历史档案…已退役」）。**§4.29 之后的条目多为现役 WSL2**；重排章节风险大于收益，故保持原序、以标注区分 |

### 4.21c n8n 根 ext4 自动 ro 重挂 → runner runner_system_failure（E38，2026-09-05） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **症状**：连续多条流水线全部 `failure_reason=runner_system_failure`、job trace 全空；
  业务层（glab）`POST /jobs/:id/retry` 403。
- **判定**（服务层）：ssh n8n `findmnt /` → `ro,relatime`；`sudo journalctl -u gitlab-runner`
  见 `error=create job trace: open /tmp/trace*: read-only file system`；`dmesg` 链：
  `blk_update_request: I/O error, dev sda, sector … WRITE` → `EXT4-fs … async write back metadata`
  → `EXT4-fs (dm-0): Remounting filesystem read-only`。
- **修复**：**直接 ssh `sudo shutdown -r now`** —— 引导 systemd-fsck-root 自动 `e2fsck -y`
  清除 aborted journal 与 errors。~10min 启动，验证：`findmnt /` → rw；
`systemctl is-active gitlab-runner` → active；`docker ps` → n8n Up；流水线重跑 success。
- **根因**（间接）：8 平台并发 CI 拉 builder 镜像 + journal flush → VMDK 后端瞬时 write EIO →
  ext4 errors=Continue → 自动 ro。非容量（磁盘 42%）。
- **复发监测**（建议）：宿主页扩 `n8n.vmdk` 增长率；n8n VM 内 `tune2fs -l` Error count>0 / `df /` <5G 报警。
  处置：常态化 `docker image prune -af`，必要时 `VBoxManage modifyhd n8n.vmdk --compact`。
  先把 n8n VM 动态内存上限提到 4GB（宿主 16GB 下 GitLab 3.5G + n8n 4G 可行），再调 `concurrent = 2~3`
  （§4.14 曾验证 3 并发下 8 平台从 ~2h 降到 ~40min）。**需停机改 VM 配置，择机执行。**

### 4.22 Hyper-V → VMware 迁移（VHDX→VMDK，2026-09-02 起，重点） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **决策**：全面取消 Hyper-V，gitlab-ce / n8n 迁到 VMware Workstation，目标 E:\IT\VMwareVMs；网络复刻 192.168.77.0/24（IP/域名不变）。新增技能 agrant-vmware-ops 覆盖全部 vagrant 操作 VMware 流程。
- **工具链**：VMware Workstation 装在 D:\Program Files (x86)\VMware\VMware Workstation\（vmrun/vmware-vdiskmanager）；agrant plugin install vagrant-vmware-desktop + Vagrant VMware Utility；qemu-img 2.3.0（winget cloudbase.qemu-img）。
- **转换路径（保留数据）**：qemu-img convert -f vhdx -O vmdk <src.vhdx> <dst.vmdk>。因 E 盘是 USB 盘，**绝不同盘读写**（会塌到 2.4MB/s）：先 E:(VHDX) → D:(快盘中转 .vmdk)，再 robocopy 到 E:\IT\VMwareVMs\<vm>\。
- **.vmx 生成**：scripts\new-vmware-vm.ps1 -Names gitlab-ce,n8n（读 config\machines.yml），关键 irmware="bios"（原 VM 是 Gen1）、scsi0.virtualDev=lsilogic、thernet0.vnet=VMnet1+hostonly、1000。
- **网络复刻**：scripts\create-vmware-net.ps1（复用 VMnet1 host-only 适配器设 192.168.77.1 + New-NetNat DevOps-NAT-VMware）。VMware 重启可能复位 VMnet1 IP，重跑即可。
- **guest 网卡改名（必做）**：Hyper-V 下 FreeBSD=hn0/Linux=th0；VMware 下 FreeBSD=tnet0/Linux=ns33。provisioning (common-freebsd.sh/common-linux.sh) 已动态探测第一块网卡，重跑即自动适配静态 IP。
- **启动/管理**：mrun -T ws start "E:\IT\VMwareVMs\<vm>\<vm>.vmx" nogui；SSH：gitlab-ce ssh -i C:\Users\pc\.ssh\gitlab_backup_rsa root@192.168.77.10，n8n ssh -i .vagrant\machines\n8n\hyperv\private_key vagrant@192.168.77.11。
- **后台长任务坑（关键）**：PowerShell 工具的 background 任务约 2 分钟被 harness 杀掉；**Bash 工具的 background 任务可长时间存活**（实测 >9min），外部 exe 长任务用 Bash run_in_background 或 setsid 完全脱离会话。qemu-img 在 PowerShell 里勿用 2>&1 | ForEach-Object 包裹（抛 “Cannot run a document in the middle of a pipeline”）。
- **验证清单**：SSH 可达 → ping 192.168.77.1(宿主/NAT) → ping 114.114.114.114(外网) → GitLab :80 302 → n8n :5678 200。详见 EXPERIENCE-LOG E29。

### 4.23 VMware → VirtualBox 切换（2026-09-02 当天，同一天内二度迁移） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **决策**：VMware 方案落地当天即切换到 VirtualBox。理由：① qemu-img 2.3.0（winget 装）读不了部分较新 Hyper-V 动态 VHDX（报 `Invalid argument`），而 **`VBoxManage clonehd --format VMDK` 能直接读**；② VirtualBox 的 **natnetwork** 比 VMware「VMnet1 host-only + Windows New-NetNat」更干净（网关 .1 自带 NAT + 宿主可达，无需在宿主配 NAT）。
- **网络（替代 §4.22 的 create-vmware-net）**：`scripts\create-virtualbox-net.ps1`（幂等）创建 **natnetwork `DevOpsNet` = 192.168.77.0/24**（网关 192.168.77.1），并清理旧 VMware 残留（VMnet1 的 192.168.77.1 与 `DevOps-NAT-VMware` NetNat），避免地址段冲突。
- **VM 位置**：gitlab-ce → `C:\VirtualBoxVMs\gitlab-ce\gitlab-ce.vmdk`（**2026-09-03 从 E: 外接 USB 盘迁到 C: 内部 NVMe**，根除慢启动，详见 §4.24）；n8n → `C:\VirtualBoxVMs\n8n\n8n.vmdk`（**2026-09-03 晚从 E: 外接 USB 盘迁到 C: 内部 NVMe**，对称 gitlab-ce，详见 §4.25）。原 `E:\IT\VirtualBoxVMs` 目录是 Hyper-V→VMware→VirtualBox 同卷 `mv` 过来的，其中无关 VM 文件夹不动。
- **VHDX→VMDK（保留数据）**：`VBoxManage clonehd <src.vhdx> <dst.vmdk> --format VMDK --variant Standard`。两阶段：先写快盘 D: 中转，再用 **`dd` 128MB 分块**拷到 E:（robocopy `/J`/`/COPYALL`、单条 `cp` 在 E: USB 盘都会卡/预分配不落盘；必须分块 dd，且别信 Explorer「满尺寸」=完成，要 head+tail 字节比对）。
- **读源 VHDX 报 `VERR_IO_CRC`**：E: USB 盘读坏块/链路 CRC。先把 VHDX 用分块 dd（每块重试 6 次）拷到快盘 D:，再从 D: clone，再把 VMDK 分块拷回 E:。
- **创建/管理**：`VBoxManage createvm/modifyvm/storagectl/storageattach`（SATA 控制器挂 VMDK，网卡 `82540EM`=e1000 接 DevOpsNet）；启动 `VBoxManage startvm <vm> --type headless`，关机 `controlvm <vm> acpipowerbutton`。（无 Guest Additions 时 `VBoxManage guestcontrol` 不可用，首启动改网络见下。）
- **guest 网卡改名（必做）**：VirtualBox 默认 e1000 → **FreeBSD 识别为 `em0`**（不是 vtnet0，vtnet0 仅 vmxnet3 才有）、**Linux 为 `enp0s3`**（可预测命名）/ `eth0`。provisioning (common-*.sh) 动态探测首块网卡，重跑即适配。
- **首启动无网络**：转换后 guest 不会自动 DHCP（旧 rc.conf/netplan 写的是 hn0/eth0 静态），SSH 进不去。拿控制台方法：串口 `VBoxManage modifyvm <vm> --uart1 0x3F8 4 --uartmode1 tcpserver 127.0.0.1:5000` + `nc` 连；或救援 ISO（FreeBSD bootonly / Ubuntu live）进 shell 改 rc.conf/netplan。改完重跑 provisioning 永久适配。
- **技能**：`vagrant-vmware-ops` → 重写为 **`vagrant-virtualbox-ops`**（旧技能已删，双端移除）。
- **Vagrantfile**：`vmware_desktop` provider → `virtualbox` provider；环境机把 nic1 经 `vb.customize` 接 `DevOpsNet` natnetwork（生产 VM gitlab-ce/n8n 用 VBoxManage 直接管，不用 vagrant）。
- **验证清单**：同 §4.22，最终以 SSH/GitLab(:80,302)/n8n(:5678) 实测为准。详见 EXPERIENCE-LOG E30。

### 4.24 gitlab-ce VMDK 从 E: 外接 USB 盘迁到 C: 内部 NVMe（2026-09-03，根除慢启动） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **根因（VBox 日志实锤）**：gitlab-ce 的 VMDK 原本在 E: 外接 USB 盘（UASP + USB selective suspend 已禁用，但仍为慢盘）。宿主开着 Hyper-V/虚拟机平台 → VirtualBox 走 **NEM 后端** → TSC 模式锁死（`TM: NEM overrides TSCModeSwitchAllowed`，`enmTSCMode=4 NativeApi`）。磁盘 IO 慢时触发 `TM: Giving up catch-up attempt at a 420 896 014 941 ns lag`（**420 秒滞后**），正是迁移前慢启动（~7min）的总时长——它是慢盘启动的副作用，不是独立时钟缺陷。克隆 37GB 实测 39m56s（≈15MB/s）坐实 IO 瓶颈。
- **修复动作**：`VBoxManage clonehd --format VMDK` 把 E: 的 VMDK 克隆到 C:（`C:\VirtualBoxVMs\gitlab-ce\gitlab-ce.vmdk`，37G）；SATA 端口 0 用 `storageattach --port 0 --medium <C:盘>` 换挂；弹出救援 ISO、`--rtcuseutc on`。**新 VBox.log 已无 catch-up 滞后。**
- **关键纠偏（用户指出）**：D: 与 E: 是**同一块 4657GB 外接 USB 盘（Disk 1）的两个分区**，仅 C:（Disk 0 NVMe 512G）是内部盘。所以 VMDK 在 D:/E: 之间互迁毫无意义，必须迁到 C:。最初把 VMDK 从 E: 克隆到 D: 的方案已作废（中途停掉、清理半成品）。
- **DevOpsNet 端口转发（2026-09-03 补全，访问内网 guest 必须走转发，宿主直连 192.168.77.x 被 Win 防火墙/路由挡）**：
  - `ssh-gl`：`127.0.0.1:1922 → 192.168.77.10:22`（密钥 `C:\Users\pc\.ssh\gitlab_backup_rsa`，root）
  - `ssh-n8n`：`127.0.0.1:2222 → 192.168.77.11:22`（vagrant 用户）
  - `gitlab-web`：`127.0.0.1:8080 → 192.168.77.10:80`
  - `n8n-web`：`127.0.0.1:5679 → 192.168.77.11:5678`
- **验证全绿**：SSH 1922 密钥登录成功（`FreeBSD 14.0-RELEASE`，em0 inet 192.168.77.10，load 0.22，uptime 31min）；GitLab web（8080→.10:80）返回 **302**；n8n（5679）200；Python 探测 1922/8080/2222/5679 全 OPEN。启动从 ~7min 降到 ~1min。
- **遗留 / 可选**：n8n 已于 2026-09-03 晚迁 C:（见 §4.25）；可选关闭宿主 Hyper-V/虚拟机平台根除 NEM 隐患（代价 Docker/WSL2 失效）；串口 `uartmode1=file:` 诊断残留（无害，可清）。
- E: 原 gitlab-ce VMDK 保留作离线备份（`E:\IT\VirtualBoxVMs\gitlab-ce\gitlab-ce.vmdk`，37G），已做 sha256 校验归档。

### 4.25 n8n VMDK 从 E: 外接 USB 盘迁到 C: 内部 NVMe（2026-09-03 晚，对称 gitlab-ce） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **动机**：n8n 与 gitlab-ce 同源问题——VMDK 在 E: 外接 USB 盘（UASP 慢路径），NEM 后端下 IO 慢会拖慢启动、且 USB 盘有静默坏块风险。gitlab-ce 迁 C: 成功根治后，对称把 n8n 也迁到 C:，让两台 VM 都逃离 USB 盘。
- **前提**：C: 当时仅余 29G 空闲（n8n 盘 25G 迁完只剩 ~4G，偏紧）。先由用户清理 C:（清 `AppData\Local\Temp`≈11G 等）腾出 ≥35G；实测腾出后 C: 余 **48G**，足够 n8n 25G + 给同盘 gitlab-ce 留 ≥10G 余量。
- **迁移流程（非破坏性，E: 原盘留备份）**：
  1. `VBoxManage controlvm n8n acpipowerbutton` 优雅停机（~15s，仅 gitlab-ce 在跑）。
  2. 建目标目录 `C:\VirtualBoxVMs\n8n\`。
  3. `VBoxManage clonehd "E:\IT\VirtualBoxVMs\n8n\n8n.vmdk" "C:\VirtualBoxVMs\n8n\n8n.vmdk" --format VMDK`（USB 读 25G，实测 **6m18s** 完成，rc=0，新盘 UUID `ef34a1a7…`）。
  4. `VBoxManage storageattach n8n --storagectl SATA --port 0 --device 0 --medium "C:\VirtualBoxVMs\n8n\n8n.vmdk" --nonrotational on`（原 `SATA-0-0`=E: 盘，换挂 C: 盘 + SSD 提示）。
  5. `VBoxManage startvm n8n --type headless` 拉起。
- **验证全绿**：SSH 2222（vagrant 密钥）登录成功；docker `n8n Up`；VM 内 `:5678`→**200**、`/healthz`→**200**；IP=192.168.77.11（eth0，网络完好）；`gitlab-runner.service` **active (running)**（自启，CI `docker-runner-n8n` 恢复）；主机侧 5679→**200**、gitlab-ce 8080→**302**（未受影响）。C: 迁完剩 29G。
- **注意**：n8n 盘在 VM 运行中被独占，`certutil -hashfile` 会 `SHARING_VIOLATION`；如需基线 sha256，须先停机 n8n（择维护窗口补，E: 原盘哈希 `b8633145…` 已归档）。
- E: 原 n8n VMDK 保留作离线备份（`E:\IT\VirtualBoxVMs\n8n\n8n.vmdk`，25G），已做 sha256 校验归档。

### 4.26 宿主浏览器访问 + gitlab.local 直连恢复（2026-09-03，host-only 双网卡） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代，已退役）*
- **背景**：此前两台 VM 仅 natnetwork 单网卡（192.168.77.x），宿主**无法直连该网段**（被 Win 防火墙/路由挡），只能走端口转发（127.0.0.1:8080/5679）；`git push gitlab`（gitlab.local→192.168.77.10）因不可达报 `502 upstream connect failed`，临时改指 127.0.0.1:8080 绕过。
- **方案（VM 级改造，VMDK 不动）**：给两台 VM 各加 **NIC2 = host-only**（e1000/82540EM），挂在 `VirtualBox Host-Only Ethernet Adapter`（IP `192.168.56.1/24`）；guest 内 NIC2 配静态 IP 且**不设 gateway**（默认路由仍在 natnetwork NIC1）：
  - gitlab-ce：`em1 = 192.168.56.10/24`（FreeBSD，`sysrc ifconfig_em1` + `ifconfig em1 inet ...`）
  - n8n：`eth1 = 192.168.56.11/24`（Ubuntu，独立 netplan `02-eth1.yaml`，`netplan apply`）
- **宿主 hosts**：`gitlab.local → 192.168.56.10`、`n8n.local → 192.168.56.11`（原 192.168.77.x 不可达已替换）。
- **结果**：浏览器 `http://gitlab.local/`（→302 登录重定向）、`http://n8n.local:5678/`（→200，/healthz→200）**正常访问**；`gitlab` remote 改回规范 `http://oauth2:TOKEN@gitlab.local/iyxsh/devops-infra.git`，`git ls-remote` 正常（**502 根治**）。natnetwork NIC1 仍作上网出口，双网卡互不干扰。
- **C: 两份 VMDK 字节级基线 sha256（停机哈希，落 `C:\Users\pc\vmdk-sha256\`）**：
  - gitlab-ce `C:\VirtualBoxVMs\gitlab-ce\gitlab-ce.vmdk`(37G) → `78413bad5af2f4977a2efa6b837845fe84961340c0cc3f8f4c9e7f2b54f36b15`
  - n8n `C:\VirtualBoxVMs\n8n\n8n.vmdk`(25G) → `2c97d8afa4142b12528fe98ee7cc4e2eb6996f74bb6da46d0a035174b5be37c8`
  - ⚠️ **重要**：VMDK 文件内嵌唯一 UUID+时间戳，每次 `clonehd` 都生成新元数据，故 **C: 哈希 ≠ E: 原盘哈希（gitlab 8abe15fb… / n8n b8633145…）是正常现象**，不能用文件哈希比对"克隆是否一致"。克隆一致性判据只能是"VM 能否正常启动运行"（两台已从 C: 完美跑通）。C: 这两份哈希价值在于**未来检测 C: 盘自身静默坏块**的基线。

### 4.27 双网卡寻址规则（2026-09-03 定稿，★ 全局铁律） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代）——★ 该条曾被标为「全局铁律」，**已随 VirtualBox 平台整体作废，现役形态见 §3***
**疑问**：有了 host-only `192.168.56.10` 之后，`192.168.77.10` 是否还有用？两者会不会冲突（双默认网关）？

**结论：不冲突，且两张网卡都不能省。** 实测依据：

| 检查项 | gitlab-ce | n8n |
|---|---|---|
| 默认网关数量 | **1 个**（`192.168.77.1` via `em0`） | **1 个**（`192.168.77.1` via `eth0`） |
| host-only 网卡是否带网关 | 无（`em1` 仅 /24 直连） | 无（`eth1` 仅 /24 直连） |
| 宿主 → `.77.x` | **CLOSED/TIMEOUT** | **CLOSED/TIMEOUT** |
| 宿主 → `.56.x` | **OPEN**（22/80） | **OPEN**（22/5678） |

**为什么宿主连不上 `.77.x`（不是防火墙，是设计）**：
VirtualBox 的 **NAT Network 不会在宿主机侧创建任何网卡/路由**。宿主 `route print` 里只有
`192.168.56.0/24`（挂在 `以太网 2` = VirtualBox Host-Only Adapter，宿主 = `192.168.56.1`），
**完全没有 `192.168.77.0/24` 的路由项**，也没有对应适配器。NAT Network 只提供 guest→外网的
出向 NAT，宿主想主动进 guest 只能靠**端口转发**。（此前 §4.26 记的"被 Win 防火墙/路由挡"
是推测，真实根因是缺路由——防火墙无从放行。）

**两个网段的职责（不可互换）**：

| 场景 | 用哪个地址 | 说明 |
|---|---|---|
| 宿主 → guest（SSH / scp / HTTP / git push） | **`192.168.56.x`** 或端口转发 `127.0.0.1:1922/2222/8080/5679` | 宿主直连；用 `.77.x` 必超时 |
| guest → 外网（apt / pkg / git clone / NDK 下载 / CI 拉镜像） | `192.168.77.x`（网关 `.1`） | host-only 无 NAT，出不了网 |
| guest ↔ guest（n8n runner → gitlab.local） | `192.168.77.x` | 两侧都在同一 natnetwork；用 `.56.x` 也通但 `.77.x` 是规范 |
| 宿主浏览器 | `http://gitlab.local`（→.56.10）、`http://n8n.local:5678`（→.56.11） | hosts 已按此注入 |

**因此**：去掉 natnetwork → guest 断外网，CI 全挂；去掉 host-only → 宿主只能靠 4 个转发端口，
scp 类管理脚本会直接失效。**两张都要。**

**踩过的坑**：此前某宿主侧管理脚本原写 `root@192.168.77.10`，从宿主跑 SSH 必超时
（表现为"无输出 / 卡死"）。已全仓统一：宿主侧操作一律 `.56.x`。
CI runner 的 `extra_hosts=["gitlab.local:192.168.77.10"]` 属 guest 内部互访，**保持 `.77.x` 不动**。

**排查口诀**：宿主连不上先问"我是从宿主还是从 guest 发起"——宿主只用 `.56.x`，guest 出网只用 `.77.x`。

### 4.28 操作分层：业务层 vs 服务层（2026-09-04 定稿，★ 先用哪个技能） 📜 *历史档案（VirtualBox/PVE/FreeBSD 世代）——分层**概念**仍有效（见技能路由），但其中的 `guest-exec.ps1` / VBoxManage 工具已随 VM 退役*
**GitLab 相关操作按是否进 guest 系统分两层，各配一个专属技能 + 工具，禁止混用。**

| 层 | 技能 | 通道 | 覆盖范围 |
|---|---|---|---|
| **业务层**（服务健康） | `skills/gitlab-cli-skills`（用户级通用技能） | glab CLI（官方，REST API），**零 SSH**：`glab ci status/trace`、`glab mr/issue/repo`、`glab api runners/all` 等 | 项目/仓库/分支、流水线与作业日志、MR、Runner 业务、镜像、Release、用户/组/Token、子模块 403 allowlist |
| **服务层**（服务本身） | `skills/gitlab-service-ops` | `scripts/guest-exec.ps1` 白名单 Op（L1）+ `-Repair` 逃生舱（L2）+ VBoxManage | 服务安装/启停/组件状态（puma/sidekiq/workhorse/gitaly）、看门狗 gitlab-heal、登录 422 nginx、时区、runner systemd 服务、n8n 容器、VM 电源与引导故障 |
| 服务层·L3（破坏性/救援） | `gitlab-freebsd-reset` / `vagrant-virtualbox-ops` | vagrant ssh / VBoxManage 救援 | 全量清空重置、DB 损坏、孤儿仓库、VM 起不来 |

**SSH 使用铁律**（越靠前越优先，能不上 SSH 就不上 SSH）：
1. L0 宿主脚本 / Web UI / REST API —— 不需要 SSH。
2. L1 `guest-exec.ps1 -Op <白名单>` —— 常规服务运维主通道；**缺动作就补 Op，不临场拼命令**。
3. L2 `guest-exec.ps1 -Repair -Reason "<原因>" -Raw "<cmd>"` —— 白名单外修复，强制写理由，全程审计（`logs/guest-exec.log`）。
4. L3 vagrant ssh / VBoxManage 救援 —— VM 起不来、SSH 不通时。

**判定口诀**：HTTP 500 / 仓库克隆 502 / `dial unix .../gitaly.socket: connection refused` → 服务层；
其余查/改应用数据一律业务层。业务层发现服务异常 → 切服务层技能，别在 API 侧硬绕。

**runner 本体更正（2026-09-04 实证）**：gitlab-runner 是 **systemd 服务**（`/usr/local/bin/gitlab-runner run --config /etc/gitlab-runner/config.toml`），
**不是 docker 容器**。重启用 `sudo systemctl restart gitlab-runner`；日志 `sudo journalctl -u gitlab-runner`；
配置 `/etc/gitlab-runner/config.toml`（基线见 §4.17/4.21）。`docker ps` 里的 `runner-*` 只是派生的 job 容器。
旧文档若见 `/opt/gitlab-runner` + `docker restart gitlab-runner` 系重置前 Docker 版残留写法，一律以上述为准。

### 4.29 GitLab Container Registry（WSL2 内置，2026-09-19 重写；★ 改镜像/清盘前先看这条）

**拓扑（当前）**：registry 随 omnibus GitLab 容器内置，**不独立成进程**。

| 项 | 值 |
|---|---|
| 对外地址 | `registry_external_url 'http://gitlab.local:5050'`（gitlab.rb 65–67 行） |
| 内部监听 | `registry['registry_http_addr'] = "127.0.0.1:5000"`（容器内） |
| 存储 | 文件系统；`/var/opt/gitlab/gitlab-rails/shared/registry` → 宿主 `/home/lifan/devops/data/gitlab/data/gitlab-rails/shared/registry` |
| 元数据库 | `database.enabled=prefer` ⇒ **已启用**（GitLab 17.3+ GA）；registry 库在 gitlab 容器内 PG，`docker exec gitlab gitlab-psql -d registry` |
| 删除 | `storage.delete.enabled=true`；版本 registry `v4.41.0-gitlab`（GitLab 19.3.1-jh.0） |

**★★ 存储模型（理解本节的关键）**：registry 是**单一全局 blob 内容寻址存储（CAS）**。镜像层按 `sha256`
落在全局 `blobs/`，**跨仓库/跨项目同名层只存一份物理文件**，各仓库以 link 引用。

- 实测（2026-09-19）：11 仓库 / 12 manifest / 41 blob / **2.46 GB 物理**，承载约 3.2 GB 逻辑内容 ⇒ 去重省 ~23%。
- 推送时客户端做 **cross-repository blob mount**：目标 blob 若已存在于同 registry 任一仓库，
  推日志显示 `Mounted from <other-repo>` 而非 `Pushed`（实测 `20c3783cc497: Mounted from iyxsh/zm/builder-tauri-linux`）。
- **去重唯一前提 = 层字节完全相同**。各项目 builder 各自 `RUN apt-get update && install`，
  因包集合/顺序/文件时间戳不同 → digest 不同 → **无法去重**（近重复层）。这才是「多项目重复占盘」的真根因。

**★★★ 在线 GC（勿用 `gitlab-ctl registry-garbage-collect`）**：元数据库启用后该命令**会拒绝执行**
（官方明示仅 legacy 元数据可用）。GitLab 17.3+ 改用 registry 自带**在线零停机 GC**：`registry.gc.Agent` 常驻，
`BlobWorker`/`ManifestWorker` 按 `interval` 轮询，无任务时指数退避（`maxbackoff` 默认 24h）。

- 实测日志：`component=registry.gc.Agent worker=registry.gc.worker.BlobWorker` → `msg="no task available"` → `msg=sleeping duration_s≈4896`。
- **`reviewafter` 默认 24h**：blob「变为未引用」后满 24h 才回收 ⇒ 刚被覆盖 tag 的旧层不会立刻消失，属**预期**。
- 调参：`registry['gc'] = { 'disabled'=>false, 'reviewafter'=>'24h', ... }` → `gitlab-ctl reconfigure`。

**★★ 共享基础镜像架构（2026-09-19 落地，直接回应「多项目重复占盘」）**：把「OS + 镜像源 + 公共工具链」
固化为**独立项目** `iyxsh/ci-images` 的 `base-*` 镜像，所有项目 builder 只 `FROM` 它、再叠加各自差异层：

| 层 | 内容 | 归属 | 去重效果 |
|---|---|---|---|
| L0 | `ubuntu:22.04` rootfs | 发行版官方 | 全局共享 |
| L1 | `iyxsh/ci-images/base-ubuntu-22.04:latest` | ci-images 仓维护 | **N 个项目共享 1 份 blob** |
| L2 | `<项目>/builder-*` 差异层 | 各项目 | 仅差异部分 |

- 维护：`bash devops-infra/ci-images/build.sh [base-ubuntu-22.04]`；说明见 `devops-infra/ci-images/README.md`。
- 实测增量：新增 base 镜像仅 **+3 blob / +143 MB**，其余层全部 `Mounted` 复用。
- ★ **变更纪律**：改 base 会让所有下游 builder 的 L1 失效并连带重建 L2 ⇒ base 须「尽量少变、只放真·公共项」。

**镜像引用契约**：`${BUILDER_REGISTRY}/builder-<id>:latest`，默认 `BUILDER_REGISTRY=$CI_REGISTRY_IMAGE`（GitLab 自动小写项目路径）。
**推镜像铁律**：Docker 29 + containerd snapshotter 下 `docker build/push` 必须加 `--platform linux/amd64`，
否则 OCI index 含 provenance/attestation 子清单，被 registry 以 `blob unknown to registry` 拒绝（E43）。

**退役（历史）**：2026-09-08 曾用「外部 registry 跑在 n8n VM（192.168.56.11:5000）」的分离节点方案，
随平台迁移 WSL2 一并退役（对比见 `WSL2-VS-PVE.md`）。

---

### 4.30 n8n 工作流运营与凭据（2026-09-12 启用，★ 改 n8n 前先看这条）

**总纲**：`docs/N8N-INTEGRATION-PLAN.md`；工作流目录说明：`n8n-workflows/README.md`。

**能力边界（硬约束）**：n8n 跑在容器里 —— **无 shell / 无 git / 无 docker**，够不到宿主
`wsl2/devops-stop.cmd`。故 n8n 只做**探测 / 编排 / 通知 / 建单 / 跨执行挂起（Wait）**；
一切"执行"交 WorkBuddy 或宿主脚本。所有 n8n 产出的对象带 `wb::n8n` 标签（紫 `#6E49CB`）。

**部署（唯一入口）**：

```bash
cd devops-infra/n8n-workflows
python deploy.py --activate            # 幂等：按 name 匹配，存在则 PUT，否则 POST
python deploy.py wf-04-mirror-verify.json
```

宿主访问 n8n 走 `http://n8n.local:5678`（hosts 已指 `127.0.0.1`），**不用 ssh、不用端口转发**。
容器内探同栈其他服务**必须用网络 alias**（`gitlab.local:8080` / `gitlab.local:5050`），
**不能用 `localhost`** —— 容器里的 `localhost` 是容器自己（这是旧世代 CI/registry/webhook
三条链路集体失败的头号根因，见 §4.9）。

**凭据（★ 密钥不入 JSON）**：n8n 只对 **Credentials** 加密（`N8N_ENCRYPTION_KEY`），
节点参数是**明文**入库 —— 所以工作流 JSON 里只允许出现 `__CRED_*` 占位符，
由 `deploy.py` 幂等建凭据并替换。

★ **2026-09-25 P1 起按「角色身份」分设**（P3 追加 release，见「★ 第 8 条」）：原 root 全权
`GitLab PAT (n8n)` 已从部署字典移除，工作流一律用角色 PAT。

| Credential | 类型 | 内容 |
|---|---|---|
| `GitLab PAT triage (n8n)` | `httpHeaderAuth` | `SVC_TRIAGE_TOKEN`（分诊：建单/评论/打标） |
| `GitLab PAT dev (n8n)` | `httpHeaderAuth` | `SVC_DEV_TOKEN`（建分支 / 建 MR） |
| `GitLab PAT review (n8n)` | `httpHeaderAuth` | `SVC_REVIEW_TOKEN`（MR 评审评论） |
| `GitLab PAT ops (n8n)` | `httpHeaderAuth` | `SVC_QA_TOKEN`（ops 取数；`statistics=true` 需 ≥ Reporter） |
| `GitLab PAT release (n8n)` | `httpHeaderAuth` | ★ `SVC_RELEASE_TOKEN`（**Maintainer 40**）。**全仓只允许出现在 `wf-13` 的 2 个节点**（`合并 MR` / `打标签`），且必须位于 HITL 批准分支之后 |
| `GitLab Webhook Token (n8n)` | `httpHeaderAuth` | `X-Gitlab-Token` 校验头 = `.secrets/webhook_secret.txt` |
| `Atomgit PAT (n8n)` | `httpQueryAuth` | `access_token` = `.secrets/atomgit.env` |
| `CNB PAT (n8n)` | `httpHeaderAuth` | `Authorization: Bearer` = `.secrets/cnb_pat.txt`（CNB 还需 `Accept: application/json`，否则 406） |

角色令牌统一来自 `.secrets/role-identities.env`（`SVC_*_TOKEN`）。
旧 root 凭据 `GitLab PAT (n8n)` 用 `python deploy.py --prune-legacy-cred` 收编
（**先扫全部工作流引用，有引用则拒绝删除**）。

**审批人白名单**：`.secrets/approvers.txt`（每行一个 GitLab username，`#` 注释；缺省回退 `root`），
由 `deploy.py` 注入 `wf-13` 的 `__APPROVERS__` 占位符。**只有表内人类账号**的 `/wb-approve`
才放行发布动作 —— 机器人（`svc-*`）一律无审批权。

**Code 节点拿不到凭据**（实测 `getCredentials`/`$credentials` 均 `undefined`，`$env` 被拒，
`helpers.httpRequestWithAuthentication` 报 not supported）→ 需鉴权的取数一律放
**HTTP Request 节点**，Code 节点只做纯计算。

**加固项（★ 2026-09-25 更正：现役在 `wsl2/docker-compose.yml` 的 env，不再是 `provisioning/n8n.sh`）**：
`N8N_ENCRYPTION_KEY` 由 compose 从 `wsl2/.env` 注入（**丢失 = 凭据不可解密**，`wsl2/.env` 不入库，
务必与备份一起留存）；`EXECUTIONS_DATA_PRUNE=true` + `MAX_AGE=336`（14 天）+ `PRUNE_MAX_COUNT=10000`；
关诊断 / 版本通知 / 模板外发；`WEBHOOK_URL=http://n8n.local:5678/`。
★ 曾出现的两处陈旧记载（旧文档写 `/opt/n8n/.env`、`MAX_AGE=168`、`PRUNE_MAX_COUNT=5000`）**均已随换代作废**。

**API Key**：`.secrets/n8n_api_key.txt`，label `devops-infra-deploy`，需含
`workflow:*`（**含 `workflow:activate`**，见下「第 7 条」陷阱）+ `credential:create/read/update/delete/list`
+ `execution:read/list`。签发走内部 `POST /rest/api-keys`（需浏览器会话 cookie）；
**注意 `variable:*` 对当前角色无效**（会报 "Invalid scopes for user role"），别带上。
补 scope 可走内部 `PATCH /rest/api-keys/<id>`（**明文 key 值不变**，只改 scope）。

**常用巡检**：容器与工作流状态走 `docker compose ps` / `docker compose logs n8n`（WSL 内），
或 n8n UI / REST；工作流定义以 `n8n-workflows/` 为唯一事实源（`python deploy.py --dry-run` 看计划）。
（旧写法 `guest-exec.ps1 -Target n8n -Op n8n-*` 已随 VM 退役。）

**实测闭环（2026-09-12）**：ZM 流水线 77 真实失败 → GitLab webhook → `wf-02`
去噪 → 建 issue `#12 [n8n] CI 失败: iyxsh/ZM`（含流水线链接）；
`wf-05` 同步应答 `safe_to_stop=false` 捕获同一流水线；`wf-07` 盘点制品 283 MB 未超阈值。

**P1 角色编排闭环（2026-09-25，详见下文「★ 第 7 条」与 `ROLE-IDENTITY-DESIGN.md` §14）**：
webhook 轨（`wf-11`）+ 轮询兜底轨（`wf-12`）双轨落地，issue 自动分诊（`svc-triage`）→ 建特征分支
→ 建 Draft MR（`svc-dev`）→ 评审评论（`svc-review`）全链真实跑通。

**遗留**：GitLab webhook 的 `secret token` 校验 —— **P1 已启用**：项目 5 的 2 条 hook 均
`token_present=true`，n8n Webhook 节点用 `authentication=headerAuth`（`X-Gitlab-Token`），
校验失败在**节点入口即 403**（不进工作流）。

---

### 4.31 devops-infra 晋升门禁（CI 静态门禁，2026-09-25 建立，★ 改本仓前先看这条）

**背景**：本仓长期**只有 `main` 一个分支、没有 `.gitlab-ci.yml`**，于是
「develop→test→main 每级流水线必过」的发布闭环在这里**无门禁可依**；角色身份层的第 ③ 层
（CI 门禁）在本仓是空转的。2026-09-25 补齐。

**三段流水线：档位 = 检查强度（逐级包含）**

| job | 适用分支 | 档位 | 检查内容 |
|---|---|---|---|
| `lint_syntax` | 所有分支 | dev | 行尾 / **`.ps1` UTF-8 BOM** / YAML / JSON / Python / Shell / PowerShell |
| `govern_standard` | `test`、`main`（及以二者为目标的 MR） | test | + 敏感信息 / 角色目录 schema / 条目编号唯一性 / 必需文件完整性 / **文档索引** |
| `strict_release` | `main`（及以 `main` 为目标的 MR） | prod | + 文档相对链接 / 文档索引；非 soft 告警升级为失败 |

**门禁本体是一个脚本，本机可直接复跑**（这是「可 trust-but-verify」的前提）：

```bash
python3 scripts/tools/ci_lint.py --tier dev|test|prod   # 退出码 0 = 通过
python3 scripts/tools/ci_lint.py --dump-baseline        # 复核存量明文清单两列
python3 scripts/tools/ci_lint.py --fingerprint '<口令>' --label '<来源说明>'
```

**三个值得记住的点**

1. **门禁保持纯离线、零凭据**：不调 GitLab API、不读 CI 变量里的令牌。把 admin PAT
   塞进 CI 变量会让「最小权限」的治理成果倒退（任何 job 都能读到它）。实盘验收
   `scripts/verify-role-identities.py` 继续留在宿主侧按需执行，不进流水线。
2. **口令指纹 + 棘轮**：已登记的明文口令只以 `SHA-256 前 16 位 + 长度` 入库
   （`config/ci-lint-secret-fingerprints.txt`），于是**同一口令出现在新位置会立刻 FAIL**；
   存量位置由 `config/ci-lint-secret-baseline.txt` 冻结，只报 WARN。**修一处删一行，
   清单删空即代表本仓零明文口令存量**。
3. **共享底座能力决定判据强度**：`base-ubuntu-22.04` 实测有 python3/bash/git/jq/curl，
   但**没有 pyyaml、没有 pip、没有 pwsh、没有 shellcheck**。故 `.gitlab-ci.yml` 的
   `before_script` 调用 `scripts/tools/ci_bootstrap.sh` 尽力装 `python3-yaml`（失败不致命），
   门禁自动在「完整 YAML 解析」与「结构校验」之间切换；`.ps1` 同理 —— **本机有 pwsh
   即做真实解析，CI 无 pwsh 则退化为括号结构校验**（故本机 `--tier prod` 的 PowerShell
   覆盖强于 CI，这不是缺陷而是如实披露）。

**不要做的事**：不要为「方便」把 `develop/test/main` 的保护或 CI 门禁临时关掉绕过。
改为在门禁里加白名单并写明理由，否则门禁会像所有被绕过一次的守卫一样失效。

### 4.32 主机 Container Registry（:5050）+ podman docker runner（2026-09-29 上线，★ 改主机 registry/runner 前先看这条）

**背景**：FreeBSD 主机（192.168.10.10）原无 Container Registry，构建镜像全在 WSL2 备机 :5050。
#528 落地后主机 registry 自含、备机 19 镜像已迁入；P4 落地后主机自含 docker runner（podman 承载），
**主机构建路径完全自含，与 WSL2 备机平行、互不依赖**。

**服务面（主机，全部 rc.d 管理）**：

| 服务 | rc 变量 | 端口/路径 | 运行身份 |
|---|---|---|---|
| gitlab（puma/workhorse/sidekiq）| `gitlab_enable=YES` | :80 | git |
| **gitlab_registry**（distribution）| `gitlab_registry_enable=YES` | **:5050** | git |
| **podman_service**（Docker 兼容 API）| `podman_service_enable=YES` | `/var/run/podman.sock` | root（socket 组 gitlab-runner）|
| gitlab-runner | `gitlab_runner_enable=YES` | — | gitlab-runner |

**关键文件**：
- registry 配置：`/usr/local/etc/gitlab-registry/config.yml`（filesystem 存储，
  rootdirectory=`/usr/local/www/gitlab/shared/registry`；**`database.enabled: false` 必须显式**，
  缺省会试连 PG 导致 crash-loop）；
- JWT 证书对：`/usr/local/www/gitlab/config/registry.crt|key`（CN=gitlab-issuer，同时是 registry 的
  `rootcertbundle` 与 GitLab `gitlab.yml` `production.registry.key`）；
- `gitlab.yml` 的 `registry:` 块**必须原地替换既有注释模板**——另插新块会因 YAML 重复键被静默吞掉；
- podman 相关：`/usr/local/etc/containers/registries.conf`（`gitlab.local:5050` insecure）；
  runner 归档模板 `freebsd/gitlab-runner-config.toml.example`、rc 脚本 `freebsd/podman_service`。

**双 runner 分工（主机）**：

| runner | executor | tags | 承接 |
|---|---|---|---|
| `freebsd-shell`（id=1）| shell | shell/freebsd | devops-infra（项目变量 `RUNNER_TAG=freebsd` 覆盖）|
| `freebsd-docker-podman`（id=2）| docker→podman.sock | docker | ZSK/AAS/ZM 容器构建（tag=docker 的 job）|

**podman 运维要点（★ 三坑）**：
1. 镜像一律 `podman pull --os=linux`（Docker API 默认 freebsd/amd64 会硬失败；runner 的
   `pull_policy=if-not-present` 依赖本地库命中）；
2. runner 必须 `network_mode = "host"`（podman-on-FreeBSD CNI attach 缺陷：新容器仍报
   「IP already allocated to the same container」，清 IPAM 状态无效）；
3. 容器内访问 registry 靠 `extra_hosts = ["gitlab.local:192.168.10.10"]`（host 网络下同样生效）。

**常用操作**：
```sh
doas service gitlab_registry status|restart      # registry
doas service podman_service status|restart       # Docker 兼容 socket
doas podman images | head                        # 本地镜像库（--os=linux 预拉）
doas sockstat -l -p 5050                         # registry 监听
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:5050/v2/   # 期望 401
```

**存储水位**：registry 落盘 `du -sh /usr/local/www/gitlab/shared/registry/docker`（当前 ~2.5G，
zroot 余量充足）。**AAS/ZM 真实构建流水线尚未在 podman 上跑过**（builder 重、主机 RAM 8G），
留首次真实开发推送时验证——若 puma/构建争内存，优先给 gitlab 已有低内存调优扩 swap 而非加物理内存。

**E73 增补（2026-09-29，ZM 首跑验证后）**：
- **镜像预拉清单**：ZM dev 档需 9 镜像（2 个 tauri builder 各 1.95G + base-ubuntu-22.04 + base-alpine-3.20
  + alpine:3.20 + python:3.12-alpine + curlimages/curl + helper）。全清单入库后 `if-not-present` 零远程拉取；
- **`registries.conf` 已扩**（`freebsd/containers-registries.conf` 同步归档）：短名解析需
  `unqualified-search-registries = ["docker.io"]`；docker.io 直连超时，走 `docker.m.daocloud.io` mirror；
- **GitLab `max_artifacts_size` 已调 100MB → 2048MB**（API `/application/settings`）——debug 产物
  超默认 100MB 会 413（nginx 侧已是 `client_max_body_size 0`，瓶颈在应用设置）；
- **★ 已知问题：musl node 挂起**——python:3.12-alpine 等musl 镜像里跑 node 会 busy-spin 挂死
  （dual_engine 类 job）；glibc 镜像内 node 正常。此类 job 待换 glibc 基础镜像；
- **验证判据**：ZM #421 真实全矩阵（linux/web/android build+verify+deploy 9/10 绿），
  android aarch64 Rust 冷构建 1311s、内存安全。

### ★ 第 4 条（2026-09-25 用一次 CI 失败换来）：门禁的判据**只能来自版本控制里的事实**

第一版 `check_doc_links` 用 `os.path.isdir(repo/norm)` 豁免目录链接。于是 `[.secrets](.secrets)`
在**本机**（目录存在）通过、在 **CI**（`.secrets/` 被 gitignore，工作区里没有）判**坏链**，
MR !7 的 `strict_release` 当场红：`[FAIL] README.md 引用了不存在的目标：.secrets`。

修法是判据改为**从 `ctx.tracked` 反推祖先目录**（`tracked_dirs`），两个环境算出的集合完全相同。
**验证方式也升级**：不再只跑本机，而是 `git clone --branch <br>` 到临时目录跑一遍
（`.secrets/`、`logs/`、`wsl2/data/` 天然不存在）= 复现 CI 环境，省掉一轮 CI 往返。

> **可迁移判据**：凡是 `os.path.isdir` / `os.path.exists` / 本机 PATH 里的工具 / 本机环境变量，
> 都会让门禁在不同环境给出不同结论。**两个环境结论不同的门禁，等于没有门禁。**
> 推论：`.ps1` 的解析在 CI 会因为**没有 pwsh**而降级为结构校验 —— 这不是缺陷而是如实披露，
> 但**判据本身**（如 BOM 只看头 3 字节）必须与环境无关，故 BOM 检查刻意放在 pwsh 分支之前。

### ★ 第 5 条（2026-09-25 用户指出并收口）：**三固定分支（develop/test/main）在三端全部「合并请求」准入，开发走 feature 分支**

**原做法（错）**：GitLab 侧走 MR 合并，然后把服务端产出的 merge commit **本地直推**到
cnb / atomgit。三个问题：

1. **绕过了镜像端自己的分支保护与合并门禁** —— 合并这件事在镜像端**根本没发生过**；
2. 把 GitLab 的合成身份 `Administrator <gitlab_admin_36e3a2@example.com>` 写成了镜像端的历史作者；
3. 镜像端 `test`/`main` 的推进在审计上没有任何「谁把哪支合进哪支」的记录。

**改法（最终口径，2026-09-25 收口）**：`develop`/`test`/`main` 在**每一端**都由**该端自己的合并请求**推进；
**新功能 / 修改一律从 feature 分支做起**（`feat/xxx`、`docs/xxx`），完成后再 MR 进 `develop`。

| 晋升级 | `gitlab` | `cnb` | `atomgit` |
|---|---|---|---|
| `feature → develop` | GitLab MR | `cnb pulls post-pull`→`merge-pull` | V5 `POST/PUT .../pulls` |
| `develop → test` | GitLab MR | `cnb pulls post-pull`→`merge-pull` | V5 `POST/PUT .../pulls` |
| `test → main` | GitLab MR | `cnb pulls post-pull`→`merge-pull` | V5 `POST/PUT .../pulls` |

> GitLab API 合并：`PUT merge(sha, should_remove_source_branch=false)`；cnb 需先轮询
> `mergeable_state: mergeable`；atomgit `access_token` **走 query 参数**。

**★ 直接后果：三端 `develop`/`test`/`main` 的 commit SHA 全部不再逐位一致**（各端各产自己的
merge commit）。保真判据统一为**树一致**：`git rev-parse <remote>/<branch>^{tree}` 三端全等，
**`develop` 不再有「逐位一致」的例外**。

| 分支 | 判据 |
|---|---|
| `develop` / `test` / `main` | 三端 **树 SHA 一致**（`^{tree}` 全等）；commit SHA 可不同 |

**试点实测（第 4 轮晋升，`49f01de`）**：`test`/`main` 三端 commit 各异、树全为 `690e5c97…`（内容保真，
且每端都留下自己的合并记录）。**后续（第 5 轮 + 2026-09-25 收口）`develop` 也改为三端各走 MR**，
故 `develop` 的 commit SHA 如今同样三端不同，统一以树一致判据。

**顺带踩到的新陷阱（与第 4 条同源）**：`GET /merge_requests/:iid/pipelines` 的返回里会混入
**源分支自己的 push 流水线**（与 MR 头同 SHA）。脚本若「按列表首条判 success 就合并」，会拿到
早已完成的那条 push 流水线，而真正的 MR 流水线（`ref=refs/merge-requests/<iid>/head`）还在跑
⇒ `PUT merge` 返回 **`405 Method Not Allowed`**（`detailed_merge_status=ci_still_running`）。
**必须按 `ref` 精确匹配 MR 自己的流水线**，不能按顺序取第一条。

**分支保护落地状态（2026-09-25）**：

| 平台 | develop | test | main | 逃生口 |
|---|---|---|---|---|
| `gitlab` | `push=40` | `push=40` | `push=40` | root(50) 可直推 |
| `cnb` | `required_must_push_via_pull_request` | 同左 | 同左 | owner `allow_master_pushes=true` |
| `atomgit` | `no_one_can_push` | `no_one_can_push` | `no_one_can_push` | 无（连 owner 也必须 MR） |

> 实测清洗：cnb `test` 曾因探针直推多出一个 merge commit（`a0e91fd`），已 force-reset 回 `52626ed`；
> atomgit `develop` 曾有探针提交 `6a399e4`，已回退到 `1237482`。清洗后三端树全部 `4ba1558…`。
> atomgit 的 `PUT /branches/setting/new` 是**创建专用**（已存在返回 409），改既有保护须先 `DELETE`
> 再 `PUT-new`；且其 `DELETE` 是**单分支**语义（不级联删其它分支），可放心用。

**收口待办**（镜像端分支保护 ✅ 已完成；其余见技能 `gitlab-release-promotion` §9）：
- ✅ 镜像端三分支全保护：`gitlab` 三分支 `push=40`、cnb 三分支 `required_must_push_via_pull_request`、
  atomgit 三分支 `no_one_can_push`。「走合并请求」已从纪律变门禁。
- cnb 的 `allow_master_pushes=true`（owner 逃生口）与 atomgit `no_one_can_push` 不对称，是否收口待定。
- `.cnb.yml` 只挂 `push` 事件（PR 不跑）；`cnb` CLI token 缺 `repo-cnb-history:r`；atomgit 无 CI —— 见 §9。

### ★ 第 6 条（2026-09-25 用户指出并收口）：**功能分支合并进 `develop` 后「即删源」**，定期清理仅作安全网

**问题**：走完 `feature → develop` 的 MR 后，功能分支仍留在仓库里（`should_remove_source_branch=false`
是本仓早期对所有 MR 的统一写法，对**固定分支晋升**正确，但对**功能分支**是错的）。

**联网核对最佳实践的结论**（evidence-based）：

- **主机制 = 合并即删源**（业界主流）：GitHub 默认开启 *Automatically delete head branches*；
  GitLab 有 per-MR「Delete source branch」与项目级默认；GitFlow 在 `feature finish` 即删 `feature/*`。
  **固定分支（`develop`/`test`/`main`/`master`、`release/*`、`hotfix/*`）永不删。**
- **次机制 = 定期清理**（安全网）：只兜底「漏网」的已合并分支（如某端合并时删源失败），**不是主机制**。

**落地（两层都做）**：

| 层 | 动作 | 具体 |
|---|---|---|
| 主 | **合并即删源** | gitlab：`PUT merge(..., should_remove_source_branch=true)`（**仅 feature→develop 的 MR**）；cnb：`merge-pull` 无删源 flag ⇒ 合并后 `git push cnb --delete <branch>`；atomgit：`prune_source_branch=true`，不支持则合并后 `git push atomgit --delete <branch>` |
| 主 | **固定分支晋升不删源** | `develop→test` / `test→main` 的 MR 一律 `should_remove_source_branch=false` |
| 次 | **定期清理脚本** | `scripts/prune-merged-feature-branches.sh`：默认 **dry-run**，`--apply` 才真删；**只删已合并进 develop/test/main 的非保护分支**；固定分支黑名单永不碰 |

```bash
# 主机制：功能分支→develop 的 MR 合并即删源
curl -s -X PUT -H "PRIVATE-TOKEN: $P" \
  --data-urlencode "sha=$SHA" --data-urlencode "should_remove_source_branch=true" \
  "$GL/api/v4/projects/$ID/merge_requests/<iid>/merge"
git push cnb --delete feat/xxx && git push atomgit --delete feat/xxx

# 次机制：定期安全网（先 dry-run 复核，再 --apply）
bash scripts/prune-merged-feature-branches.sh
bash scripts/prune-merged-feature-branches.sh --apply
```

> **易错点**：把「固定分支晋升」也写成 `should_remove_source_branch=true` 会**删掉 `develop`/`test`/`main`**
> （若目标分支保护允许）。删源开关必须**按「源分支是不是功能分支」区分**，不能全局统一。
> 清理脚本同理：`PROTECTED_RE` 固定分支黑名单是最后一道闸，**任何删固定分支的操作都当 destructive 处置**。

### ★ 第 7 条（2026-09-25 P1 落地）：**编排内移 —— 角色 PAT 入 n8n、双轨事件、四类陷阱**

**背景**：P0 只做了身份层（7 个 SA + 三层权限），但平台内 n8n 的 8 个工作流**全部共用 root 全权
PAT**、且与 GitLab **一根线都没接**（`allow_local_requests_from_web_hooks_and_services=false`、
项目 5 hooks=0）。P1 把确定性编排整体搬进平台内。详见 `docs/ROLE-IDENTITY-DESIGN.md` §14（设计）
与 `docs/EXPERIENCE-LOG.md` E51（叙事）。

**落地要点（四步）**

| 步 | 内容 |
|---|---|
| ① | `deploy.py` 增 `ROLE_CREDENTIALS`（triage/dev/review/ops）+ `webhook` 凭据；root 凭据从字典移除，`__CRED_GITLAB_HEADER__` 占位符改为 `SystemExit`（漏改即报错） |
| ② | 8 工作流 27 处凭据占位符归位（分诊类→triage、ops 类→ops）；**0 处 root 残留** |
| ③ | GitLab 实例开 `allow_local_requests...=true`；项目 5 建 hook ×2（issues / pipeline），`token_present=true` |
| ④ | 新增 `wf-11`（Issue 角色路由，webhook 加速）+ `wf-12`（轮询兜底，10 min，合成事件投回 webhook） |

**★ 四类陷阱（都是真金白银换来的，务必先读）**

1. **n8n 2.39.6 是「版本化发布」**：`PUT /api/v1/workflows/:id` 只写**草稿**（`versionId`），
   运行中的是 `activeVersionId` ⇒ 只 PUT 不发布 = **库里新、跑起来旧**。Public API
   `POST /:id/activate` 需 `workflow:activate` scope（缺则 403 "saved as a draft"）；**真正的发布入口**
   是内部 `POST /rest/workflows/:id/activate` body `{"versionId":"<新versionId>"}`。**部署后必须核对
   `versionId == activeVersionId`**（`/{id}/publish` 端点不存在，404）。
2. **n8n API Key 的 scope 可单独改**：内部 `PATCH /rest/api-keys/<id>` body `{label, scopes:[...]}`
   → 200，**key 明文值不变**（不必换 key、不必动 `.secrets/n8n_api_key.txt`）。
3. **GitLab webhook 事件字段名是复数**：`issues_events`（**不是** `issue_events`）、
   `pipeline_events`、`merge_requests_events`、`confidential_issues_events`。写单数 **PUT 返回 200
   但事件静默不投递** —— 最难查的一类「成功但没反应」。
4. **撤「触发标签」必须前置**：`wf-11` 第一版把「撤 `new`」放链路**末端** ⇒ 每次标签更新又**再触发**
   一次 issue webhook ⇒ 实测 **#19 收到 4 条重复分诊评论**。修法：撤标节点**提到评论之前**，
   且**同一步** `remove_labels:"new"` + `add_labels`（含幂等哨兵 `wb::n8n-routed`）。
   **可迁移判据**：任何会改变「触发条件」的写操作，都要在链路里尽早完成并带幂等哨兵。

**能力边界补充（P1 实测）**：`GET /projects/:id?statistics=true` **要求成员等级 ≥ Reporter(20)**；
`svc-triage`(Planner 15) 的响应**没有 `statistics` 键**（不是零值，是缺键）⇒ `wf-07` 存储取数
必须用 ops 凭据（`svc-qa`，Developer 30），不能用分诊身份。（承接 §4.30 与 `ROLE-IDENTITY-DESIGN.md` §6。）

**验收结论（三条路径全绿）**：`Test W`（webhook 路径：分诊评论恰好 1 条 author=svc-triage、
标签推进、MR author=svc-dev）；`Test P1`（关 hook → 零动作 → 轮询补漏 exec 928）；
`Test P2`（轮询 CI 建单 exec 932 → #22 指向 pipeline 177，**数据驱动非人工**）。
身份链：`#19`(root) → 评论(`svc-triage`) → 分支 `issue-19` → MR **!22**(`svc-dev`) → 评审评论(`svc-review`)。

**收尾**：`python deploy.py --prune-legacy-cred` 扫全部工作流引用后再删 root 凭据（有引用则拒绝）。
★ 该动作是**独立短路**动作（不重部署工作流），且**删凭据必须走内部 REST** `/rest/credentials/:id`
（n8n **Public API 不支持 DELETE 凭据**：`DELETE /api/v1/credentials/:id` → `405 method not allowed`），
登录读 `.secrets/n8n_account.txt`。实测执行后仅剩 7 枚凭据（角色 4 + webhook + atomgit + cnb）。
残留：`bridge_cli.py` 的非确定性部分（LLM 分诊 / registry 游标）仍在宿主（`ROLE-IDENTITY-DESIGN.md` R4）。

### ★ 第 8 条（2026-09-25 P3 落地）：**发布角色自动化 —— 人类放行后由 `svc-release` 真执行 merge/tag**

**背景**：`wf-08` 建成时只做「建审批工单 + 挂起 30 分钟 + 超时催办」，**从不检测批准、也从不执行**
（节点注释写着「真正的执行由 WorkBuddy 承担」）—— 所以「高危动作必经 HITL」长期只是纪律，
`svc-release`(Maintainer 40) 是个建好了没人用的身份。P3 把「放行 → 执行」的确定性部分搬进平台内。
详见 `docs/ROLE-IDENTITY-DESIGN.md` §15（设计）与 `docs/EXPERIENCE-LOG.md` E52（叙事）。

**落地要点**

| 项 | 内容 |
|---|---|
| `wf-08`（改造） | 建单时把 `{kind,target,remove_source}` 写成 **HTML 注释机读块** `<!-- wb-action: {...} -->` 附在描述里（渲染后不可见，不干扰人读） |
| `wf-13`（新建，21 节点） | 消费 GitLab **Note Hook**：解析审批意见 → 幂等守卫 → 拒绝 / `merge_mr` / `create_tag` → 结果与终态标签写回工单 |
| 审批指令 | **`/wb-approve`** / **`/wb-reject`**（★ 必须带 `wb-` 前缀，见下陷阱 ①） |
| GitLab 侧 | 项目 5 第 **3** 条 hook → `/webhook/gitlab-release-approval`，`note_events` + `confidential_note_events` |
| 幂等闸 | 批准/拒绝即把 `approval::pending` 换终态标签 ⇒ 重投/重放/重复评论自然被挡 |
| 前置不过 | 标签**退回 `approval::pending`** + 记 `release::blocked` ⇒ 修正后 `/wb-approve` 重试（不把失败变终态） |
| 删源 | `should_remove_source_branch = ['develop','test','main'].indexOf(source_branch) === -1` —— **由源分支性质派生，不盲信请求参数**（§4.32 易错点的机读化） |

**★ 五类陷阱（共同特征：工作流 success、日志无错，真实世界什么都没发生）**

1. **GitLab 内置 quick action 会吃掉命令评论**：`/approve` 是 GitLab 自带命令，POST 评论返回
   **202** + `{"summary":["无法应用 approve 命令。"]}`，评论**既不落库也不触发 note hook**；
   更隐蔽的是 `/approve\n\n正文` —— 指令行被剥离，只发布余下正文。**改用 `/wb-approve` / `/wb-reject`**
   （GitLab 不认识 ⇒ 原样保留）。**判据**：给平台 bot 设计斜杠指令前先确认该词不是平台自带命令，一律加自家前缀。
2. **GitLab Note Hook 不含 `noteable_iid`**（实测 `None`）：工单 iid 在**顶层 `issue.iid`**
   （MR 讨论在 `merge_request.iid`）。误用 ⇒ 每条意见判 `no-iid` **静默丢弃**，表现为
   「execution success 却零动作」。
3. **IF 节点读 `$json` 读到的是「上游 HTTP 响应」**：`标记已批准` 是 `PUT /issues/:iid`，输出是
   **工单 JSON**；其后「动作类型=?」用 `$json.kind` 永远 `undefined` ⇒ 静默走错分支。
   跨节点判定一律用 `$('判定与计划').first().json.kind` 指明数据来源。
4. **守卫（guard）与回执耦合 ⇒ 回执不可达**：把「kind 是否在白名单内」放进幂等守卫，白名单外的
   动作被静默拦下，下游「汇总：不支持」节点永远走不到 ⇒ 审批人遇到「批了却没动静」的黑箱。
   守卫只管「是否已处理 / 目标能否解析」，**能力判定交下游并写出 `release::unsupported` 回执**。
5. **占位符注入必须与宿主文件格式同层**：替换发生在 `json.loads` **之前**，给 `__APPROVERS__`
   注入 `["root"]` 的裸双引号会撑破 JSON 字符串层级 ⇒ `JSONDecodeError`。注入 **JS 数组字面量
   `['root']`**（单引号两边都合法），名单含引号/反斜杠直接报错拒绝。

**验收（8/8 全绿）**：越权（合成 `svc-triage` 投递 ⇒ 零效果）/ 人类放行 / 不可合并落库 /
真实 `/wb-reject`（tag 未创建）/ 白名单外回执 / **真打 tag**（项目事件 `author=svc-release`）/
幂等 / **真实合并 MR**。配套**离线校验**：占位符零残留 + RELEASE 凭据分布（必须恰好那 2 个节点）
+ 全部 Code 节点过 `node --check`。

**残留**：`kind=promote`（跨流水线等待类，如 develop→test 全自动晋升）**未自动化** —— 需要
「等流水线转绿」的状态机，v1 刻意不做；审批意见只有 webhook 单轨（丢投重发即可，幂等闸允许重试）。

### ★ 第 9 条（2026-09-26）：工作项来源分层 + 通用三端晋升工具

**背景**：① 临时脚本（`.workbuddy/tmp/p3_promote.py` 等）把仓库 id/令牌/路径全写死，每接一个仓就要模型重写一遍；② 人手建的工作项与平台机器人建的告警/审批单混在同一列表，只能靠标题前缀肉眼区分，`wf-11` 入口判据是「带 `new` 标签」，人建项不打标签 ⇒ 零动作。详见 `docs/EXPERIENCE-LOG.md` E53 与 `docs/WORKITEM-PROVENANCE-DESIGN.md`。

**落地要点**

| 项 | 内容 |
|---|---|
| 通用工具 `scripts/tools/release_promote.py` | 参数化、零硬编码、幂等；三端按 `git remote -v` 的 host 判别；GitLab 项目 id 走 `GET /projects/<urlencoded-path>` 反查；凭据分层查找（目标仓 `.secrets/` → 平台仓 `.secrets/`，`WB_PLATFORM_REPO` 可覆盖）；子命令 `status/verify/prune/promote/full`，`--dry-run`/`--yes` |
| 三端规则差异 | 见技能 `gitlab-release-promotion`（§3/§3b 已固化 cnb 400 签名 / list-pulls YAML 切块 / `--merge-style`+`--commit-title` 成对 / 显式 node cnb.js）；更全对照见 WORKITEM 设计文档 §8 |
| 来源分层 `wf-14` + `triage` op | 三层标签 `src::human/bot/agent` + `triage::pending/done` + 逃生口 `automation::off`；三重判据 机读块 > `src::*` 标签 > 作者 `svc-*` 前缀；全缺默认 human；`wf-14`（第 4 条 hook，`issues_events`）自动打标，`triage` op 队列 `src::human+triage::pending` 交模型；`automation::off` 跳过 |
| GitLab 侧 | 项目 5 第 **4** 条 hook → `/webhook/gitlab-workitem`，`issues_events` + `confidential_issues_events` |
| 人—机边界 | `wf-11` 入口仍是 `new` 标签 ⇒ 人建 issue 不会自动变开发任务，须先经模型判定（保留 human-in-loop） |

**★ 本轮撞出的三类真陷阱**：① 端点缺端口 ⇒ 502 静默失败（`bridge_cli.load_server()` 回退 `http://gitlab.local` 无端口，撞本机代理，队列永远为空；修法默认带 `:8080` 且优先读 `.secrets/devops.env`）；② 收口必须原子（同一次 PUT 内 add+remove 标签，否则重放留脏态）；③ 人类项与机器人项评论策略不同（仅 human 留受理说明，bot/agent 静默）。

**验收（9/9 全绿，真实 API）**：人建 #45→`src::human`+`triage::pending`+受理说明；`svc` 建 #46→`src::bot`、不排队、0 评论；`automation::off` 逃生口；幂等。详见 WORKITEM 设计文档 §8。

**残留**：`triage::needs-model` 未启用；既有平台单的 `src::bot` 仅再次触发事件时补打（未回填）；新工作流建单未直接带 `src::bot`（靠 `wf-14` 兜底）；队列无优先级排序。

### ★ 第 10 条（2026-09-26）：**晋升编排搬进 n8n —— `wf-15` 纯 REST 打通 develop→test→main**

**架构定论（回答「既然有 n8n，为何还用 py」）**：**编排大脑 = n8n**（`wf-15`，纯 REST，复用
`wf-08` 闸门 + `wf-13` 的 `svc-release` 执行器）；**py 退为本地辅助**（`release_promote.py` 的
`status`/`verify`/`converge`/`close-cards`）—— 因为 **n8n 容器内没有本地 git**，做不到三端树精确
校验。上述「第 8 条」的残留（`kind=promote` 跨流水线等待）**由 `wf-15` 补齐**。

**`wf-15` 是什么（48 节点 / 47 连接，单根单终）**

> ★ **顺序铁律（回答「只有 GitLab 有合并流水线」）**：**GitLab 端先合**（它是唯一门禁持有者，
> 其 merge 事件才触发下一级级联），**镜像端（AtomGit / CNB）后合**。三端三 lane 并行建单，
> 在 `三端就绪`（Merge append,3）汇合；审批闸门（`needHitl`）**配置驱动**，不硬编码。

```
发布晋升触发(webhook /webhook/release-promote)
 → 归一化参数
 → 查 GitLab MR(复用/新建) → 判定 GitLab MR → 已有 GitLab MR?
      ├ 是 → 查 GitLab MR(定稿)
      └ 否 → 开 GitLab MR ─┘
 → 查 GitLab MR(定稿) → 查分支差异(compare dst→src) → 判定 GitLab MR(定稿)
      ├ 查到 iid & 有差异 → 继续（已同步?）
      ├ 查不到 & compare 差异=0 → 已同步回报（status=already-synced，幂等早退）
      └ 查不到 & 有差异      → throw（真故障，不掩盖 —— E57 铁律）
 → 已同步?
      ├ 是 → 已同步回报
      └ 否 → 三路并行扇出（★ 三端各自走完「建单→门禁→合并→删源」，互不等待）：
            lane-G: 查 MR 流水线 → 查分支流水线 → 判流水线 → 流水线通过?
                       ├ 否 → 流水线超时检查 → 等待(流水线 15s) ↺ 查 MR 流水线
                       └ 是 → 三端就绪[0]
            lane-A: 开 AtomGit PR → 查 AtomGit PR → 判定 AtomGit PR → 三端就绪[1]
            lane-C: 开 CNB PR    → 查 CNB PR    → 判定 CNB PR    → 三端就绪[2]
 → 三端就绪(Merge append,3) → 查审批配置 → 判审批配置 → 需要人工审批?  (配置驱动：approvals_before_merge=0 ⇒ 全自动)
      ├ 是(人工) → 触发审批闸门(POST /webhook/wb-approval) → 等待(卡片 10s) → 查审批单
      │            → 判定审批单(捕获iid) → 查 MR 合并态 → 判合并态 → GitLab已合并?
      └ 否(自动) → 直接合并 GitLab MR(带 sha，极狐 19.3.1-jh 强制) → 查 MR 合并态 → 判合并态 → GitLab已合并?
 GitLab已合并?(轮询，等 svc-release 合并 / 自动路径直接合)
      ├ 否 → 合并超时检查 → 等待(合并 10s) ↺ 查 MR 合并态
      └ 是 → 合并 AtomGit PR + 合并 CNB PR → 镜像汇合(Merge append,2)
 → 镜像汇合 → 收尾标记 → 需删 CNB 源分支? → (删则删 CNB 源分支) → 有审批单? → (有则关闭审批单) → 完成回报
```

> **★ 级联顺序闸已移除（E62，2026-09-26 实测）**：曾用 workflow `staticData` 做跨执行协调
> （上一级镜像收敛后写 `wf15_mirrors_done:<dst>`，下一级读它来串行）。实测该原语**不可靠**
> （① 执行启动即快照、读不到刚写的凭据；② 执行结束整列覆盖写回、互相踩掉对方写入 ⇒ #2369
> 拖满 30×10s 超时窗才放行，且 `:test` 被覆盖丢失）。且在「GitLab 先合 + 每级镜像端独立收敛」
> 的新设计下，该闸要防的「上一级镜像没合完导致下一级 no-op」场景**根本不存在**（每级合并的是
> 不同的 src→dst 分支对），纯属净负资产。移除后每级独立收敛，三端树一致性由 `release_promote.py verify` 对账。

**怎么用**

> ★ **2026-09-26 起，通常不需要手工触发**：`wf-02` 已扩为 MR 事件网关 ——
> 任意分支开 MR 指向 `develop`（hook 的 `merge_requests_events`）⇒ 自动发起 `<源> → develop`；
> 每级 MR **被合并**（`merged & target=develop|test`）⇒ 自动发起下一级。
> 即「推分支 → 开 MR → 每级点一次审批」闭环全在服务端。判据与实测见 `EXPERIENCE-LOG.md` E61。
> 下面的 curl 保留为**手工补触发**通道（事件漏投、或不走 MR 想直接推一级时用）。

```bash
WTS=$(cat .secrets/webhook_secret.txt)
curl -s -X POST "http://localhost:5678/webhook/release-promote" \
  -H "X-Gitlab-Token: $WTS" -H "Content-Type: application/json" \
  -d '{"src":"develop","dst":"main","title":"chore: 晋升 develop -> main（wf-15 编排）"}'
```

`wf-15` 会自动建三端合并请求、等 GitLab 流水线转绿、然后开审批工单并挂起；**人类**在工单里评论
**`/wb-approve`**（必须是 `approvers.txt` 白名单内的人类账号）后，`wf-13` 以 `svc-release` 合并
GitLab MR，`wf-15` 随即收敛 AtomGit/CNB 镜像端并关单。**全程无模型手搓 curl/py 驱动晋升。**

**★ 排查前必读（否则会误判为「触发无反应」）**：`/api/v1/executions` **默认不列 `running` 执行**，
而 `wf-15` 设计上要跨 wait 循环**存活数十分钟** ⇒ 看状态请直接查 PG：

```bash
wsl -d Ubuntu -- docker exec -e PGPASSWORD=<pg_pwd> n8n-postgres psql -U n8n -d n8n -t -c \
 "SELECT id,status,\"startedAt\",\"stoppedAt\" FROM execution_entity \
  WHERE \"workflowId\"='M7NQJ0Yrrsq39Zv9' ORDER BY id DESC LIMIT 5;"
```

**11 类实测陷阱**（`credentials` 位置 / 缺 `genericAuthType` / 空数组短路 / `.first()` 误当数组 /
iid 空值 / 重跑重复建单 / 流水线 ref 误判 / 轮询计数不增长 / 引用未执行节点 / `/pulls/null/merge` /
CNB 头与合并且法）与两条诊断方法论，见 **`EXPERIENCE-LOG.md` E54**，此处不重复。

**残留 / 待改进**（同样见 E54）：`cnb_pat.txt` 存的是 **git 密码而非 CNB API PAT**（n8n 内凭据侥幸
可用，重建即 404，须补真 PAT）；审批闸门无并发去重（同目标会生多张单）；CI 失败告警只按「未关闭」
去重（关闭后事件重放会重建）；`wf-04` 漂移告警自动关单未生效；MR 合并偶发 405（重试即成功）。

**★ py 工具侧的真 bug（E55 四处 + E58 第五处，2026-09-26 真跑时逐一暴露，均已修）**：`AtomGit` 鉴权
query 参数名必须是 **`access_token`**（写成 `token=` ⇒ GET 403 / POST 400，且报错迷惑性地指向 header）；
MR 流水线过滤必须用**子串包含** `merge-requests/<iid>/`（API 返回的真实 ref 是
`refs/merge-requests/<iid>/head`，等值比较 ⇒ 干等 10 分钟误报 `none`）；CNB 删源必须
`git push <remote 名> --delete`（传仓库**目录**等于删本机仓库自己的分支，被
`refusing to update checked out branch` 拒绝，且调用点只 `warn` 不 `die`）；`prune` **必须三端逐端**
枚举+删除（原实现只看 GitLab 一侧，于是「三端 0 残留」在镜像端从未被校验过）。
⇒ **教训：工具「写完未跑」＝ 未验证，验收判据只能是「一次真实端到端跑通」；
`warn` 级失败必须追到三端 `ls-remote` 的可判定终态；凡结论含「三端/全部」这类全称量词，
实现就必须逐端逐一验证。**第五处（E58）：CNB `find_pr` 曾无条件复用「已合并」的历史 PR
（不看其 head sha 是否等于源分支当前 tip）⇒ 镜像端整级静默未推进（三端都报 ✓，收尾树才揭穿）；
修法 = 幂等复用必须绑定内容判据（`head.sha == git ls-remote <remote> <src>` 的 tip）。** 详见 `EXPERIENCE-LOG.md` E55 / E58。

**★★ 门禁语义（E56，2026-09-26 八臂探针**修正版**，★ 晋升时必读）**：`develop→test` /
`test→main` 的晋升 MR **不能假定有** detached MR 流水线（`GET /pipelines?ref=refs/merge-requests/<iid>/head`
常常返回 `[]`），照「没有」设计即可。**但原因不是目标分支**——同日八臂唯一变量探针已证伪
「target=test/main ⇒ 不创建」：源为普通分支时，目标 test/main **照样**生成
（`#257→test`、`#258→main`、`#265→test`；源**临时置为受保护**→develop 也照样生成 `#261`）。
**已排除**：目标分支、源分支受保护、双受保护 + `protect_merge_request_pipelines=true`
（该设置只把 MR 流水线**标记为受保护**，不阻止创建）、保护配置差异（四分支逐字段一致）、
`workflow` 里的重复流水线抑制规则（`$CI_COMMIT_BRANCH && $CI_OPEN_MERGE_REQUESTS → when: never`）、
「同 sha 已有 push 流水线」（`#253`/`#256` 同 sha 并存）、「一直如此」（MR `!1…!43` 的
`develop→test`/`test→main` **全都有** MR 流水线）。显式补建端点 `POST /merge_requests/:iid/pipelines`
在本平台返回 **405**。**机制仍未定，按「实测边界」使用，不写猜测。**
✅ **已定稿（同日真实晋升补上两次正面样本）**：`!70 develop→test` 与 `!71 test→main`
**都是非空 diff，都生成了 MR 流水线**（`#269 ref=refs/merge-requests/70/head [档=test]`、
`#271 [档=prod]`，工具侧均**未触发兜底** ⇒ 是按 `merge-requests/<iid>/` 精确匹配到的）；
而三个**空 diff** 样本（`!54`/`!66`/`!67`）一致**不生成**。但 `!45`/`!48`/`!52` 是
「有真 diff 也没有流水线」的反例 ⇒ **机制仍未定**（别为了自圆其说把空 diff 写成唯一原因）。
⇒ **落地口径：有 MR 流水线就等它 success；没有就走上面两级判据 —— 不要重跑、不要当失败。**

⇒ 因此 `test` / `prod` 两档的落地判据是：

| 时机 | 证据 |
|---|---|
| **合并前** | **本机复跑目标档门禁**：`python scripts/tools/ci_lint.py --tier test\|prod`（本轮 FAIL 0） |
| **合并后** | 目标分支自己的 push 流水线：`#251 test push` / `#252 main push` 均 success |

**别再把这两级的「无 MR 流水线」误判成「流水线丢了 / 门禁失效」。**
连带：`wf-15`「判流水线」的**兜底取 head 提交流水线是承重结构**（`release_promote.py` 亦已按
同一语义补上兜底并打 WARN），理由是**「该项流水线不保证存在」**；py 的 `promote` 在这两级上
**没有必有之物可等** —— 这正是「编排大脑必须在 n8n、py 只做辅助」的硬证据。
详见 `EXPERIENCE-LOG.md` E56（含八臂探针表 + 逐条证伪清单 + 方法论）。

**★★ wf-04 镜像漂移探测的两层缺陷（E57，2026-09-26 实测，★ 动 wf-04 / 看漂移告警前必读）**：
① **并行 fan-in 使 `比对` 被重复执行**（实测 3 次），下游 `决定动作` 读到**残缺那次** ⇒ `act` **恒为
`none`**，**既不建单也不关单**（原注释里的防误关兜底因此把「永不误关」变成「永不关」）；
已插入 **Merge(`numberInputs:3`)** 让三路等齐，`比对` 实测只跑 1 次且数据完整。
② **判据（比 commit SHA）与平台铁律相抵**：三端各自开合并请求 ⇒ **SHA 必然不同**，
保真判据是**树一致**；实测 `main` 三端 SHA 全不同但 tree 全等 `aee1a8e13d3d`，
wf-04 却报 `drift` ⇒ `devops-infra` **永远 drift**、`act='close'` **永不触发**。
③ 三端 **tree 可得性**：GitLab commit API **无 `tree_id`**、AtomGit branch API **无 tree**、
只有 CNB 给 `commit.commit.tree.sha` ⇒ **跨端树比对在 n8n 内不可实现**，
正确位置是宿主侧 `release_promote.py verify`。**判据改法属待拍板的设计决策**（详见 E57）。
另：#63（漂移告警）**保留 open** —— 它靠「按未关闭单据去重」，保留 open 可避免每小时重复建单刷屏。
**#62（远古流水线 217 的 CI 告警）已按 E59 收口关闭**（见下条）：去重键改为
`(项目, pipeline_id)` 之后，它的标题不再匹配任何查询，成为孤儿单，故关闭而非继续 open。

### ★ 第 11 条（2026-09-26）：**告警去重键必须含「实体标识」，不能只含「类别」**

**事故形态**：项目里长期只有一张 CI 失败单（`#62`，标题 `[n8n] CI 失败: iyxsh/devops-infra`，
内容是远古流水线 `#217`）。此后该项目的**任何**流水线失败都不再产生新单 —— 要么被追加成
`#62` 的评论，要么毫无动作。**新故障被静默吸收进一张旧单里**，而表面上「告警噪声很低」。

**根因**：两个入口（`wf-02` 事件网关 / `wf-12` 轮询兜底）的「查已有单」都是
`state=opened & labels=… & search='[n8n] CI 失败: <项目>' & in=title` —— 去重键 = **项目名**，
与「哪一条流水线」无关。⇒ **「已经有一张该项目的单」被误当成「这一条已经报过了」。**

**判据（可迁移）**：

1. **去重键必须落到实体**：pipeline id / MR iid / commit sha。只含类别（项目、分支名、告警类型）
   的去重键，会把「同类的新实体」误判为已处理，且**失败模式是静默漏报**而不是报错。
2. **「按未关闭单据去重」是双刃剑**：它同时压住刷屏与漏报。当某张单长期 open 成为**吸收器**时，
   噪声下降是**假象**，代价是真实故障不可见 ⇒ 判据写在**实体**上，别写在「有没有 open 单」上。
3. **多入口共用同一去重语义时，模板只能有一份**：本处落在标题字符串（`… (pipeline <id>)`）。
   只改 `wf-02` 不改 `wf-12`（或反之）会出现「一边建单、一边挡单」的半死状态。

**落地（已部署并实测）**：`wf-02` 归一化事件产出 `alertTitle`（含 pipeline id），查询与建单
统一用它，描述加机读块 `<!-- wb-ci: project=… pipeline_id=… -->`；`wf-12` 由「只取最新一条」
改为**逐条投喂**（否则同窗口内其它失败会被漏报）。验证：合成事件 A/B/C（不同 id 各建单、
同 id 只加评论）+ 真实失败流水线 `#280`（hook 自动建单）+ `wf-12` 兜底重建 + 连跑两次挡重。
详见 `EXPERIENCE-LOG.md` E59。

### ★ 第 12 条（2026-09-26）：**「单人时代」的运维结论，会在多客户端场景下变成危险建议**

**事故形态**：本文 §3「三条硬规则」的第 2 条原文是「**不要造 `netsh portproxy`**…
当前 `netsh interface portproxy show all` 应**为空**；非空即有人画蛇添足，删掉」。
它在**单人**场景下完全正确 —— 但一旦前提变成「别的开发者从别的机器开发」，
这条建议会**把唯一的入口指导人删掉**，且症状是「局域网全断」而**宿主自己一切正常**。

**根因**：结论里**省略了前提**。原文的隐含前提是「本平台为个人单用户、全部访问来自宿主本身」。

**判据（可迁移）**：

1. **凡写「不要做 X」，必须同时写「在什么前提下」**。省略前提的禁令，会随前提消失而变成危险建议。
2. **形似而本质不同的两条规则，要显式对照**：本例中 `listen=127.0.0.1:P`（自环 ⇒ 死循环 ⇒ **错**）与
   `listen=<宿主LAN IP>:P`（外部入站 ⇒ **对、且必需**）只差一个字段，却一个是 bug、一个是核心功能。
   文档必须摆成**对照表**，不能只用一句「禁止 portproxy」概括。
3. **「在我这台机器上正常」不能作为验证**：宿主走 `localhostForwarding`，**根本不经过**转发规则 ⇒
   宿主自测**永远看不出**转发坏没坏。**验证必须在另一台机器上做**（或至少从 WSL 用宿主 LAN IP）。

**落地（均已实测）**：§3 三条硬规则第 2 条改写为**对照表 + 判据**；§1 表格新增「★ 局域网访问」行；
宿主脚本 `wsl2/portproxy-setup.ps1`（幂等 `delete`→`add`；`-Check` 只读、**已接进 `devops-start.cmd`**；`-Remove` 清理）；
客户端 `scripts/tools/client-setup.{sh,ps1}`（写 hosts 幂等替换旧 IP + 配 git 凭据助手 + 连通性自检）；
手册 `docs/CLIENT-SETUP.md`。

实测证据：**受控探针**确立因果（唯一变量 = 8080 规则：ON→`200`｜删→`502`｜恢复→`200`）；
宿主与 WSL（非 127.0.0.1 路径）经宿主 LAN IP 均 `200`。
**外部机器验证仍待做** —— loopback 捷径可能绕过防火墙入站规则，故上述只证明「转发有效」，
不证明「外来机器可达」（见总纲 §6 P0 验收）。
