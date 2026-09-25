---
name: wsl2-docker-devops-platform
description: 本地 DevOps 平台（WSL2 发行版内原生 docker-ce 承载极狐 GitLab + Runner + Registry + n8n + PostgreSQL）的**平台层唯一技能**。适用于：平台起不来/掉线/重启不自愈、容器健康、宿主端口（localhost:8080/5678/5050/8929）访问不通、CI 克隆失败、registry push 失败、GitLab webhook 打不到 n8n、n8n 登录不上、WSL 内存/磁盘吃紧、.wslconfig 调优。**凡是涉及「WSL2 + 容器化 GitLab/n8n」的运行、诊断、加固，都先读本技能**，不要临场拼命令。旧 VirtualBox/PVE 路径见 vagrant-virtualbox-ops / pve-in-vbox-ova-import（已退役）。
agent_created: true
---

# WSL2 Docker DevOps 平台 —— 运行与诊断

> 唯一事实来源：`E:\data\gitCode\AIO\devops-infra\docs\WSL2-PLATFORM-AUDIT.md`（审计与问题清单）
> **两代方案对比 + 手动启停决策论证**：`E:\data\gitCode\AIO\devops-infra\docs\WSL2-VS-PVE.md`
> 修正件与运维脚本：`E:\data\gitCode\AIO\devops-infra\wsl2\`（compose / gitlab.rb / runner 模板 / devops-start.cmd / devops-stop.cmd / verify-platform.sh）
> 总入口路由：`devops-ops-runbook`

---

## 0. ★★ 先看这条：我的沙箱硬约束

> ★★ **2026-09-18 更新（重要，推翻旧版本）：`wsl.exe` 已被用户从黑名单移除，现在 AI 可以直接执行 WSL 命令。**
> 已实测可用的标准范式（全程用这个，别再退回"只能取证"的旧姿势）：
> ```bash
> export MSYS_NO_PATHCONV=1
> wsl.exe -d Ubuntu -u root --exec /usr/bin/bash -lc '<命令>' 2>&1 | tr -d '\0'
> ```
> ★ 命令里**必须写 `/usr/bin/bash` 绝对路径** —— 裸 `bash` 会被解析成 `C:\Windows\System32\bash.exe`（WSL 启动器，仍属黑名单，报 `PROGRAM BLOCKED BY SECURITY POLICY`）。
> `reg.exe` / `sc.exe` **未复测**，仍按黑名单对待。
>
> ⇒ 现在 AI 可以**直接起停平台、执行容器命令、调 API、推 git**；不再需要"全部交给用户手动跑"。

### 替代取证通道（仍然极有用 —— 零副作用读法）

> 即便 `wsl.exe` 已可用，**直接读文件系统**仍是最轻的取证方式（不起进程、不改状态）。

| 想干什么 | 用什么 |
|---|---|
| 读发行版内任意文件（/etc、/var/log、/proc、/sys/fs/cgroup、/home） | **`//wsl.localhost/<Distro>/...` 当普通文件路径直接读**（纯文件通道，不触发黑名单） |
| 判断 systemd 是否在跑 | `ls //wsl.localhost/<Distro>/sys/fs/cgroup/` → 有 `system.slice`/`init.scope` 才算在跑；只有顶层 `cgroup.*` ⇒ **没在跑** |
| 判断 dockerd 是否在跑 | `/run/docker.sock` 是否存在（`//wsl.localhost/<Distro>/run/docker.sock`） |
| 发行版内存/负载 | `//wsl.localhost/<Distro>/proc/meminfo`、`/proc/loadavg`、`/proc/uptime`（uptime = **VM** 启动时长） |
| 平台被谁关掉的 | `//wsl.localhost/<Distro>/var/log/syslog`（systemd 会记 `Stopping docker.service`） |
| 宿主侧端口/进程/服务 | 宿主脚本落盘后读，或 `Get-NetTCPConnection`（内核 socket 表，**可信**） |
| 发行版内深度体检 | `bash devops-infra/wsl2/verify-platform.sh`，报告落 `/mnt/e/data/gitCode/AIO/.workbuddy/tmp/wsl-verify.txt`，AI 直接读 |
| **★ 容器真实内存占用** | 读 cgroup `anon`（**不要用 `docker stats`**）：`/sys/fs/cgroup/system.slice/docker-<完整Id>.scope/memory.stat` 的 `anon` 字段。★ `docker ps -q` 的**短 id 匹配不到 scope**，必须 `docker inspect -f '{{.Id}}'` 取全长 id |
| **★ 页缓存可回收性验证** | VM 内 `sync; echo 3 > /proc/sys/vm/drop_caches`，对照 `free -m` 与 cgroup `anon` —— **anon 不变**即证明释放的纯是页缓存 |
| **★★ 内存取证 / 主动回收一站式** | `bash devops-infra/wsl2/mem-forensics.sh`（WSL 内 root，会自动从 Windows 侧转交进去）。子命令：`report`（只读，默认）/ `reclaim [SIZE] [ROUNDS]` 把冷 `anon` 推进 swap 换回宿主 RAM / `dropcache` / `health` / `all`。★ 从宿主根命名空间量 PSS，避开容器内跨 UID 读空的坑 |
| **★ 宿主侧内存分布** | `Get-Process` 按 `WorkingSet64` 排序落盘再 Read —— 实测宿主第一大块常是 **WorkBuddy 自身**（4.1GB/16 进程），别默认都是 WSL 的锅 |

**内存读数的七条纪律（否则数字必错）**：
1. `docker stats` 的 `MEM USAGE` = cgroup `memory.current`，**含页缓存** ⇒ 会虚高 1GB+。要真实占用看 `anon`。
2. 同一应用 fork 出的多个进程（如 puma cluster master+worker）**RSS 会重复计共享页**，逐个相加无意义。
   ★★ **要精确到"谁独占多少"必须算 PSS**：从宿主根命名空间遍历 `/proc/<pid>/cgroup` 匹配容器**完整 Id**
   → 逐进程读 `/proc/<pid>/smaps_rollup` 的 `Pss` 字段。实测对照（同一时刻）：
   puma 三进程 **RSS 合计 3489MB**，而 **PSS 合计只有 2546MB** —— RSS 虚高 **37%**。
3. 宿主侧看 `Get-Process vmmemWSL` 的 `WorkingSet64`；PowerShell **stdout 常被沙箱吞掉** ⇒ 一律 `Set-Content` 落盘再 Read。
4. ★★ **判断内存压力看 `swap used`，不是 `anon`**。实测：调优前 `anon 3995 + swap 1739`，调优后 `anon 3723 + swap 193`
   —— **anon 只降 272MB 而真实需求降了 1.6GB**。swap 是「被藏起来的真实需求」，只看 anon 会误判"没优化到"。
5. ★★ **`/proc/<pid>/environ` 不可信**：对容器内**已 setuid 且跨 user-namespace** 的进程返回**空**
   （实测 puma/sidekiq 读出 **0 行**，而小包装进程读得出）。**别据此判定「环境变量没生效」** —— 我为此白绕了一圈。
   判定容器内进程 env 只能靠「多条投递路径 + 从功能/内存侧验证」。
6. ★★ **在容器内读跨 UID 进程的 `smaps_rollup` 同样返回空**（同一根源：跨 UID/user-ns 的 `PTRACE_MODE_READ` 被拒）。
   实测 `docker exec gitlab` 遍历 63 个进程只统计到 **6MB**（`ruby`/`postgres` 全被静默跳过），
   而**同一时刻从宿主**统计同一 cgroup 得 **1875MB** —— 差 300 倍，极易得出"GitLab 几乎不占内存"的错误结论。
   ∴ **量容器内存一律从宿主根命名空间量**（`cgroup.procs` → 宿主读 `/proc/<pid>/smaps_rollup`），容器内只适合看自己 UID 的进程。
7. ★★ **`autoMemoryReclaim` / `drop_caches` 只回收页缓存，永不碰 `anon`**。想降 `anon` 只有 `memory.reclaim`（见铁律 6）。

**不要用 HTTP 探测下结论**：`curl` / `Invoke-WebRequest` 打 localhost 会被沙箱出网代理劫持成 **502**；
加 `--noproxy '*'` 则变 connection refused。**只有 `Get-NetTCPConnection` 的结果可信。**

---

## 1. 拓扑与环境速览

- 宿主：Windows 11 专业版 **Build 22000 (21H2)**，i7-11390H 4C/8T，RAM 16GB；**只有一块内置盘**（NVMe 512G → C:），D:/E: 同在一块 **USB** Seagate 上。
- `hypervisorlaunchtype = Auto`（WSL2 必需）⇒ 与 VirtualBox 嵌套 KVM **互斥**，PVE 已退役，且 **VBS 被拉起**。
- 发行版：**`Ubuntu`**（Store 版，WSL 2.7.14 / kernel 6.18.33.2），含 `[boot] systemd=true`。
- 部署目录：**`/home/lifan/devops`**（WSL 用户 `lifan`，主机名 `DESKTOP-HGFCLV0`，compose 项目名 `devops`，网络 `devops_devops-net`）。
- 容器：`gitlab`（极狐 `registry.gitlab.cn/omnibus/gitlab-jh:19.3.1-jh.0`）/ `gitlab-runner` / `n8n-postgres`（pg17-alpine）/ `n8n`（2.39.6）。
- 端口映射：GitLab HTTP `8080:8080`、Registry `5050:5050`、SSH `8929:22`、n8n `5678:5678`。**PG 不发布端口**（只在内部网络，正确做法）。
- 宿主 hosts：`127.0.0.1 gitlab.local` / `127.0.0.1 n8n.local`（已存在，可直接复用）。
- 宿主访问：`http://gitlab.local:8080` ・ `http://localhost:5678` ・ `ssh -p 8929 git@gitlab.local`
- 反代/转发：WSL2 **NAT** 模式 + `localhostForwarding`（21H2 **不能用 mirrored**，需 22621+）。
- **资源（7GB 档；2026-09-19 内存调优 v2 后实测，~58min 时点）**：`.wslconfig` `memory=7GB` / `processors=4` / `swap=4GB` / `autoMemoryReclaim=dropCache` / `sparseVhd=true`。实测 VM `MemTotal` 6934MB、`used` 4823MB、**guest `anon` 4175MB**（gitlab 4178 / n8n 261 / runner 34 / pg 27）、**`swap used` 仅 193MB**、宿主可用 **1243MB**、`vmmemWSL` WS **5608MB**。详见 §3 与铁律 6。
  ★ 之后用 `memory.reclaim` 主动回收，宿主可用一度到 **3696MB**、`vmmemWSL` WS 掉到 **2908MB**，但 **~20 分钟后自然回吐**（anon 606→1513MB）—— 该手段是**按需救援**而非稳态配置，见铁律 6。
  ★ 平台稳定态（任意时刻 `mem-forensics.sh report` 可复核）：4 容器 `anon` 合计 ~1.65GB、Σ PSS ~2.06GB，其中 **gitlab 占 91%**（PSS 1875MB，puma 842 + sidekiq 530 + gitaly 285 + postgres 92 + workhorse 55 + registry 51 + 其余 20）。
- **启停模型**：**手动** `devops-start.cmd` / `devops-stop.cmd`，**不随开机自启**（用户明确要求，见 §3）。
- Registry 地址：**GitLab 内置 registry 在 `:5050`**（旧 PVE 方案是独立 `registry:2` 在 `:5000`）。

---

## 2. 十二条铁律（每一条都踩过）

### ★ 铁律 1：WSL 默认 60 秒空闲就回收整个 VM
`vmIdleTimeout` 官方默认 **60000 ms**；`[general] instanceIdleTimeout` 默认 **15000 ms**。
不设 `-1` ⇒ **关掉终端约 1 分钟后 WSL 把 VM 优雅关机，dockerd 与全部容器一起死**。
这是"平台搭好了却总掉线"的头号原因，`syslog` 里表现为 `systemd: Stopping docker.service`。

### ★ 铁律 2：`external_url` 不许用 `localhost`（localhost 陷阱）
`external_url 'http://localhost:8080'` / `registry_external_url 'http://localhost:5050'` 会让 GitLab
生成 `localhost:8080` / `localhost:5050` 的克隆与镜像地址。而在 **作业容器 / 其它容器** 里，`localhost` 指向它自己 ⇒
① CI `git clone` 必败 ② `docker push` 必败 ③ GitLab→n8n webhook 必败（Rails 容器打自己）。
**解**：主机名统一用 `gitlab.local`，并在 compose 网络里给服务加 `aliases: [gitlab.local]` / `[n8n.local]`；
浏览器侧靠既有 hosts `127.0.0.1 gitlab.local` 照样能开。

### ★ 铁律 3：n8n ≥ 1.0 没有 BasicAuth
`N8N_BASIC_AUTH_ACTIVE/USER/PASSWORD` 已被**移除**（官方 v1.0 迁移指南："Mandatory owner account…removes support for BasicAuth"）。
真实鉴权 = **首次访问时注册的 owner 账号**；在完成注册前，任何能访问实例的人都能认领它。
忘记密码：`docker compose exec n8n n8n user-management:reset`。

### ★ 铁律 4：宿主陈旧自环 portproxy 会占掉端口
`0.0.0.0:PORT → 127.0.0.1:PORT`（同端口自环）这类规则的典型受害者是 **8929（GitLab SSH）**。
先 `netsh interface portproxy show all`，发现自环就 `netsh interface portproxy delete v4tov4 listenport=<P> listenaddress=0.0.0.0`。

### ★ 铁律 5：容器日志与执行历史必须有上限
4 个服务都不写 `logging:` ⇒ Docker 默认 `json-file` 无限增长，GitLab 日志量极大，**会吃满 C:（本机 C: 仅剩 ~120GB）**。
统一加 `logging: {driver: json-file, options: {max-size: "20m", max-file: "3"}}`；n8n 加
`EXECUTIONS_DATA_PRUNE=true` + `EXECUTIONS_DATA_MAX_AGE=336`，否则 PG 无限膨胀。

### ★ 铁律 6：GitLab 内存调优 —— 有效项 / 无效项 / 已证伪项

**★★ 2026-09-19 v2 实测总账（同为 ~58 分钟运行时长的相同时点比对）：平台总逻辑内存（Σ PSS+VmSwap）5734MB → 4368MB（-24%）；**
**guest `swap used` 1739MB → 193MB（核心成果）；宿主可用 635MB → 1243MB；`vmmemWSL` WS 6115MB → 5608MB。**

**★★★ 首要口径纪律：驻留内存几乎不降，降的是「真实需求」**
改造后 `anon`/`PSS` **没有下降甚至略升**（gitlab PSS 3828→4178MB），唯一可信的改善指标是 **`swap used` 从 1739MB 掉到 193MB**
—— 改造前平台在真实压力下把 1.7GB 冷页换到 swap（冷页一访问就要读盘，是**性能损耗**）；改造后真实需求少了 1.37GB，
内核无需换页，便把这些页留在 RAM 里。**Linux 在内存有余量时不会主动还给 Windows**，所以：
- **要判断"有没有优化到"，看 `swap used`，别只看 anon/PSS**；
- 刚重启后的数字**会虚低**（堆还没长起来）——实测 30 分钟时点曾测到 -31%/-959MB，58 分钟时点只剩 -24%/-507MB。
  **引用数据必须标注运行时长，并与旧数据取相同时点。**
- 逻辑需求降 1.37GB 只换来宿主可用 **+608MB**，中间被两层损耗吃掉（guest 内核留住富余 + balloon 回收非 1:1）。

**有效项（按收益排序）**

| 改动 | 旧 → 新 | 实测收益 | 依据 |
|---|---|---|---|
| `puma['worker_processes']` | 2 → **1** | 逻辑 **-1276MB**（puma 集群 3363→2087） | **最大单项**。个人实例无并发压力，1 worker × 4 threads 足够 |
| `MALLOC_ARENA_MAX=2` | 无 → 有 | 数百 MB（Ruby RSS 虚高的标准修法） | ★ 必须**双层投递**，见下 |
| `postgresql['shared_buffers']` | 256MB → **128MB** | -128MB（实测 postgres 逻辑 250→130MB） | 库总共才 214MB（gitlabhq 160 + registry 54） |
| `postgresql['max_connections']` | 400 → **100** | 小幅 + 压小后端池 | 实测稳态只用 15 条连接 |
| `sidekiq['concurrency']` | 5 → **2** | **≈0，别指望** | 只为拉低 PG 连接池；理由见"无效项" |

**无效项 / 已证伪（别再试，附证据）**

| 方向 | 结论与证据 |
|---|---|
| 调小 sidekiq 并发省内存 | **无效**。`-c 5` = 1429MB vs `-c 2` = 1401MB（PSS+Swap），差 28MB。**Rails boot 基线 ~1.4GB 才是成本** |
| 降低 `.wslconfig` 的 `memory=`（7GB→6GB） | **无效**。`vmmemWSL` WS 只有 5608MB，低于 6912MB 天花板 ⇒ **上限不是瓶颈** |
| 靠丢页缓存省宿主内存 | **转化率极低**。guest 内释放 1.3GB（file 1634→313），宿主导出仅 521MB，WS 只缩 161MB |
| 调 THP | **无效**。`enabled=[madvise]` 且 `AnonHugePages=0` —— 根本没在用 |
| 关监控组件 | **早已关完**。`gitlab-ctl status` 只剩 10 个必需组件，无 prometheus/alertmanager/exporter/kas |
| 关 `preload_app!`（去掉 master 常驻的预加载镜像） | **做不到**。`puma.rb.erb:121` **硬编码**，omnibus 无此配置键 |
| 降 redis / gitaly / workhorse / registry | **无空间**。分别只有 5.5MB / 297MB / 56MB / 53MB，且都必需 |
| 以为 puma worker 在泄漏 | **不是泄漏**，是「先快后慢」的**预热曲线**：755MB@1min → 1329MB@30min → 1422MB@58min。所以 `per_worker_max_memory_mb` 基本不会触发，收益极小 |

**★ 已到地板**：改造后 4085MB 中 **puma 2087 + sidekiq 1401 = 3488MB（85%）**，全是 omnibus GitLab 的 Rails boot 硬成本。

★ **查宿主侧时要往别处看**：实测宿主第一大块是 **WorkBuddy 自身 4.1GB / 16 进程**（比半个 WSL VM 还大），
其下才是 `vmmemWSL` 5.6GB。用户抱怨"宿主可用内存少"时，**先量清宿主各进程**，别默认都是 WSL 的锅。

**★★★ 主动回收：把冷 `anon` 推进 swap 换回宿主 RAM（唯一能"立刻"降 `vmmemWSL` 的手段）**

配置调优只能压「真实需求」；**已驻留的 `anon` 若不主动换出，Linux 在有富余时不会还给 Windows**。
真要把 RAM 交回宿主，只有一条路：写 cgroup v2 的 **`memory.reclaim`**。

```bash
# 遍历各容器：完整 Id → scope → 写 memory.reclaim（写一个尺寸字符串，阻塞至回收完成/部分完成）
c=$(docker inspect -f '{{.Id}}' gitlab)
echo 1G > /sys/fs/cgroup/system.slice/docker-$c.scope/memory.reclaim
```

2026-09-19 实测（3 轮 × 1G + 小容器各 200M，约 13 秒）：

| 指标 | 回收前 | 回收后 |
|---|---|---|
| 各容器 `anon` 合计 | 4224 MB | **606 MB** |
| guest `swap used` | 192 MB | 3902 MB |
| guest `free` / `available` | 1393 / 2067 MB | **4901 / 5495 MB** |
| 宿主 `vmmemWSL` WS | 5608 MB | **2908 MB** |
| 宿主可用 | 1243 MB | **3696 MB** |

GitLab `/users/sign_in`、n8n `/healthz`、registry 全部 **200**，零中断 —— **完全可逆**（页被访问时自动换回），无数据丢失风险。

★★ **但这个收益是「暂时」的，别当稳态配置**：回收后约 20 分钟（仅我自己做取证 + 几次 API 调用），
`anon` 就从 606MB 自然回升到 **1513MB**，`swap used` 从 3902 掉回 **2836MB** —— **用多少就回吐多少**。
∴ 正确定位 = **按需救援工具**（宿主要跑大程序时先收一把），**不是 cron 定时任务**；定时回收只会反复把活页踢出去、白付缺页延迟。

★ **`autoMemoryReclaim` / `dropCache` 做不到这件事**：它只管**页缓存**，从不碰 `anon`
（已开着 dropCache 时 anon 仍稳在 4178MB，显式 `memory.reclaim` 后才降）—— 两套完全不同的机制，别再指望配置项能降 anon。

★ 现成工具：**`devops-infra/wsl2/mem-forensics.sh`**
（`report` 只读取证 / `reclaim [SIZE] [ROUNDS]` 主动回收 / `dropcache` / `health` / `all`；无参数 = report，永远零副作用）。

**★ 收尾建议（未应用，待拍板）**：`swap=4GB` 偏薄 —— 回收 3.2GB 后仅剩 ~850MB 余量（79% 占用），
而 prod 档 CI 峰值本来就贴 7GB 天花板。swap 是 C: NVMe 上的文件、只花磁盘不花内存（C: 余 101GB），**提到 8GB 近乎零成本**。

**四处"看着对、其实不生效"的坑**

| 坑 | 真相 | 正确写法 |
|---|---|---|
| 写 `grafana['enable'] = false` | **19.3.1 没有这个键** ⇒ `reconfigure` 直接 **FATAL**（`Reading unsupported config value grafana`）。`gitlab_rails['sentry_enabled']` 同 | 用 `gitlab-ctl show-config` 先确认键存在；这两个键**别写** |
| 写 `sidekiq['min_concurrency']` / `max_concurrency` | **不驱动 `-c` 参数**，sidekiq 仍以默认 `-c 20` 启动 | 必须用**单键** `sidekiq['concurrency']` |
| 只跑 `reconfigure` 就以为 PG 参数生效 | **PG 的 `shared_buffers`/`max_connections` 属「需重启」项** —— reconfigure 只在输出末尾标 `pending`（极易漏看） | 必须再 `gitlab-ctl restart postgresql`。验证：`gitlab-psql -tAc "select name||'='||setting from pg_settings where name in ('shared_buffers','max_connections');"`；★ 注意 `shared_buffers` 单位是 **8kB**，`16384` 即 128MB |
| 在**容器内**读跨 UID 进程的 `smaps_rollup` / `environ` | **静默返回空**（不是 0，是整行缺失）⇒ 误判成"这些进程没占内存"。实测容器内 `docker exec gitlab` 遍历 63 个进程，只统计到 **6MB**（`ruby`/`postgres` 等跨 UID 进程全被跳过）；同一时刻**宿主侧**统计同一 cgroup 得 **1875MB** | ★ **量容器内存一律从宿主根命名空间量**：`docker inspect -f '{{.Id}}' <c>` 取完整 Id → 读 `.../docker-<Id>.scope/cgroup.procs` → 在宿主读 `/proc/<pid>/smaps_rollup`。容器内只能看自己 UID 的进程 |

**★★ `MALLOC_ARENA_MAX` 必须双投递（只走一条不可靠）**

```ruby
# 路径 A：gitlab.rb —— 走 runit envdir，实测能到达 sidekiq-cluster 包装进程
gitlab_rails['env'] = { "MALLOC_ARENA_MAX" => "2" }
```
```yaml
# 路径 B（更可靠）：docker-compose.yml 的 gitlab 服务 —— PID 1 继承链覆盖所有子进程
environment:
  TZ: Asia/Shanghai
  MALLOC_ARENA_MAX: "2"
```
★ 改路径 B 需 `docker compose up -d gitlab` **重建容器**（实测 180s 就绪）。两条都留着，别只留一条。

**验证是否真生效（别只看配置文件）**：
```bash
# sidekiq 并发：看 -c 参数
ps -eo rss,args | grep -E 'sidekiq-cluster|sidekiq [0-9]' | grep -v grep
# puma worker 数：应只有 1 个 worker（+ master）
ps -eo rss,args | grep 'puma' | grep -v grep
# 监控是否真关：容器内 service 目录应只剩 10 个
docker exec gitlab ls /opt/gitlab/service
# 期望：gitaly gitlab-workhorse logrotate nginx postgresql puma redis registry sidekiq sshd
# ★★ 环境变量不能用 /proc/<pid>/environ 验（容器内 setuid 进程读出为空）—— 用容器配置：
docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' gitlab | grep MALLOC
```

### ★ 铁律 7：换代后 registry 是空的 —— builder 镜像必须自己灌

**症状**：CI 作业日志停在 `Pulling docker image gitlab.local:5050/<ns>/<proj>/builder-<平台> ...`，
或直接 `manifest unknown`。

**根因**：`.gitlab-ci.yml` 的 `BUILD_IMAGE = ${BUILDER_REGISTRY}/builder-<平台>`，
而 `BUILDER_REGISTRY` 默认 = `$CI_REGISTRY_IMAGE`（本实例 registry + 项目小写路径）。
**GitLab 代码仓可以重推，但 Container Registry 的镜像数据不会跟着走** ⇒ 新实例 registry 是空的。

**三件事**：
1. registry 写入通路先自测：`docker login 127.0.0.1:5050 -u root -p <PAT>` → `Login Succeeded`；
   `docker push` 一个 `alpine:3.20` 小镜像看是否返回 digest。★ GitLab 内置 registry 在 **:5050**（旧 PVE 方案是独立 `registry:2` 在 `:5000`，别搞混）。
2. 构建脚本 = **平台仓 `devops-infra/scripts/build-builder-images-wsl2.sh`**
   （★★ 2026-09-19 起**不再放业务仓** —— 用户明确要求 AstrologAsStar **保持零改动**；它是平台资产）。
   脚本**在 WSL 发行版内用原生 docker 本地构建** + 推 `gitlab.local:5050/iyxsh/astrologasstar`
   （= `$CI_REGISTRY_IMAGE` = CI 的 `BUILDER_REGISTRY` 默认值），带**自转交**：检测到不在 WSL 内时
   把 `/e/...` → `/mnt/e/...` 后 `exec wsl.exe`，Windows git-bash / cmd **直接跑同一份文件**即可。
   `--list` 列平台，`PUSH_REGISTRY=0` 只本地构建，`NO_CACHE=1` 强制重建。
   实测：8/8 全绿，**总耗时 9 分 53 秒**，尺寸 392MB(alpine) ~ 2039MB(windows)。
3. helper 镜像 `registry.gitlab.com/gitlab-org/gitlab-runner/gitlab-runner-helper:x86_64-v<runner版本>`
   ★ 2026-09-19 实测 runner **首次自动拉取成功且很快（16 秒）** ⇒ 无需预拉
   （此前"可达但会停滞、需手动预拉一次"的结论**不成立**，已订正）。
4. ★★ **CI 还会用非 builder 镜像，必须逐一备齐** —— 因 `pull_policy=if-not-present`，
   现场拉要走 Docker Hub（**直连不通**，只能靠 `daemon.json` 国内镜像源）。已知清单：
   | 镜像 | 用在哪 | 实测 |
   |---|---|---|
   | `${BUILDER_REGISTRY}/builder-*` ×8 | build 作业 | 内置 registry，本地已有 |
   | `curlimages/curl:latest` | **deploy 模板**（上传 Generic Package Registry） | 35.4MB，镜像源可拉 |
   | `gcc:12` | **verify 模板**（只解包 + `ar t` 校验，`before_script: []`） | 1.95GB，镜像源可拉 |
   | `alpine:3.20` | `release` 阶段 atomgit 同步（**仅 tag 触发**） | 12.2MB |
   清点法：`grep -oE "image: [^ ]+" .gitlab-ci.yml | sort -u`

**★★ 构建这 4 个坑（2026-09-19 全部实测踩过，改板时必须带上）**：

| # | 症状 | 根因 | 修法 |
|---|---|---|---|
| 1 | `bash` 报 `set: pipefail: invalid option name`、`case ... in\r` 语法错 | 宿主 `core.autocrlf=true` 而 `.gitattributes` 只有 `* text=auto`（无 `eol=lf`）⇒ `*.sh`/`Dockerfile` 检出即 CRLF。**CRLF 的 .sh 无法脚本自愈**（守卫行自身的 `\r` 会先炸） | 在 `.gitattributes` 补 `*.sh` / `Dockerfile*` / `.gitattributes` = `text eol=lf`（根因修法）；工作区既有文件 `sed -i 's/\r$//'` 转回。★ 平台仓 `devops-infra/.gitattributes` **已含** `*.sh text eol=lf`；业务仓 AstrologAsStar 保持零改动 |
| 2 | `docker login` 报 `HTTP Basic: Access denied`（**文案误导成 token 过期/scope 不足**） | GitLab 新版 **routable token** = `glpat-<32字符>.<后缀>`，**中间有点**；提取正则 `glpat-[A-Za-z0-9_-]+` 在点处截断 ⇒ 拿到 38 字符残串 | 正则加 `.`：`glpat-[A-Za-z0-9._-]+`；并做**多候选逐个试登**（env → `.bootstrap` → `.secrets/gitlab_pat.txt`） |
| 3 | `docker build` 报 `'docker buildx build' requires 1 argument` | docker 29 起 `docker build` 已是 **buildx 别名**，`-f` 必须写在位置参数(PATH)之前；漏写会把 Dockerfile 路径当成 PATH | 写成 `docker build "${ARGS[@]}" -f "$DF" -t "$TAG" "$CONTEXT"`。★ 排查法：**先手动跑同一条命令**（区分"命令本身错" vs "脚本 argv 错"），再 `bash -x` 抓真实展开 |
| 4 | `docker push` 报 `error from registry: blob unknown to registry - sha256:<…>` | buildkit 默认 `--provenance=mode=min` 会产出 **attestation 清单**，把结果包成 OCI image index，**GitLab 内置 registry 拒收**。★ 极具迷惑性：**layer 其实都推成功了**（同层已存在），只有 manifest 落不下去 | 构建参数固化 `--provenance=false --sbom=false` |

**★ 验证镜像"真的可用"的三个层次（缺一不可）**：
1. GitLab API 核对入库：`GET /api/v4/projects/:id/registry/repositories` + `.../repositories/:rid/tags`
2. **权威性测试**：`docker rmi` 掉本地镜像 → 再从 `gitlab.local:5050/...` **pull 回来**（digest 一致才算数）
3. **工具链实测**：`docker run --rm --entrypoint /usr/bin/env <镜像> bash -c 'cmake --version; g++ --version; make --version'`
   （alpine 用 `sh`，它没有 bash）

> 相关：`concurrent=1` ⇒ 一次只跑一个作业。★ **订正**：早期笔记说"全量要数小时"是**缺镜像卡死造成的误判**；
> 2026-09-19 实测单个 build 作业 **26~52 秒**（项目体量小）⇒ main 的 25 作业整条 **≈15~20 分钟**。
> 想立刻收紧，用 `POST /api/v4/projects/:id/pipelines/:pid/cancel` 取消，别直接杀容器。
> ★★ **推送前必看**：`scripts/**/*`、`docker/**/*`、`.gitattributes`、`.gitlab-ci.yml` 都在 `workflow.rules`
> 的 `changes:` 清单里 ⇒ **改这些文件一 push 就会触发整条重度流水线**（main=25 作业 prod 级 Release+fat-LTO）；
> `develop`/`test` 分支的 build/verify 作业也分别按分支门控。要不触发就别 push，或先想清楚代价。

### ★ 铁律 8：CI 的"触发 / 重跑"语义 —— 不碰业务仓也能把流水线跑通

**症状 A —— 造不出冒烟流水线**：`POST /api/v4/projects/:id/pipeline`（带 `content`）报
`The resulting pipeline would have been empty`（或回落到仓库自带 `.gitlab-ci.yml` 后无任何作业）。
**根因**：**所有 build/verify/deploy 作业的 rules 都带 `$CI_PIPELINE_SOURCE == "push"`** ⇒
api / web 来源的流水线**匹配不到任何作业**。仓库 `workflow.rules` 的 `changes:` 门控更是雪上加霜
（api 来源没有 diff 可比对 ⇒ 落 `when: never`）。**结论：只有真实 `git push` 能触发 CI。**

**症状 B —— 流水线一直显示"已取消"，单个作业却能重跑成功**：
**根因**：**pipeline 状态只在"全部作业都脱离 `canceled`"后才翻转**。只 retry 一个作业 ⇒
其余仍是 `canceled` ⇒ pipeline 永远是 `canceled`，看起来"怎么重跑都没用"。
**修法**：
```bash
# 整条重试 canceled / failed 作业 —— 这是"不修改仓库"也能跑通 CI 的唯一钥匙
curl -X POST -H "PRIVATE-TOKEN: $PAT" \
  http://gitlab.local:8080/api/v4/projects/<id>/pipelines/<pid>/retry
```
★ 关键原理：**job 已存在 ⇒ 不重新求值 rules**，所以 `$CI_PIPELINE_SOURCE == "push"` 的门控不会被绕开也不会失效。

**症状 C —— 跨项目子模块 clone 被拒**：作业秒级失败，日志里
`remote: Authentication by CI/CD job token not allowed from <A> to project #N` + `403`。
**根因**：**GitLab 19 默认强制 CI job token 入站白名单** ——
实例级 `enforce_ci_inbound_job_token_scope_enabled = true`，且每个项目的白名单**默认只含自己**。
`../swisseph.git` 这类相对 URL 子模块必然被拒。
**修法（平台侧改设置，不动业务仓）**：
```bash
# 把「源项目」加进「目标项目」的入站白名单
curl -X POST -H "PRIVATE-TOKEN: $PAT" -d "target_project_id=<源项目id>" \
  http://gitlab.local:8080/api/v4/projects/<目标项目id>/job_token_scope/allowlist
# 排查
curl -H "PRIVATE-TOKEN: $PAT" http://gitlab.local:8080/api/v4/projects/<id>/job_token_scope            # inbound_enabled
curl -H "PRIVATE-TOKEN: $PAT" http://gitlab.local:8080/api/v4/projects/<id>/job_token_scope/allowlist
```
★★ **一次排查全部项目**，别只修一个：
`GET /projects/:id/repository/files/.gitmodules/raw?ref=<默认分支>`（无 `.gitmodules` 即无依赖）。

**症状 D —— runner 日志狂刷 `WARNING: Checking for jobs... failed  status=502 Bad Gateway`**：
**根因是冷启动噪声，不是故障**。compose 同时拉起 4 容器，GitLab 容器内 nginx 先就绪而 puma/workhorse 未就绪
⇒ 该窗口内 nginx 对 `/api/v4/jobs/request` 回 502，而 runner 启动即轮询、正好撞上。GitLab 起来后自愈。
**判定法（★ 别误判成故障去瞎修）**：
```bash
docker logs --since 3m gitlab-runner | grep -c "502 Bad Gateway"                 # 当前应为 0
docker exec gitlab grep -c " 502 " /var/log/gitlab/nginx/gitlab_access.log       # 当前应为 0
docker exec gitlab sh -c 'zcat /var/log/gitlab/nginx/gitlab_access.log.1.gz | grep -c " 502 "'
#   轮转日志里的历史值（实测 1481 条）全部集中在冷启动窗口 —— 这才是那批 502 的出处
# 健康判据：POST /api/v4/jobs/request 稳定 204（204 = 正常"当前无作业"）
```
**★ CI 跑通前的"预检四件套"**（照这个顺序查，能省掉重复卡死）：
① 8 个 builder 镜像在 registry；② 跨项目 job token 白名单；③ deploy/verify 用的非 builder 镜像本地已备；
④ runner `online` 且 `POST /jobs/request` 稳定 204。

### ★★ 铁律 9：镜像「重复占盘」的真相 = registry 已全局去重；浪费在**近重复层 + 孤儿 manifest**

**用户问题**：每个项目各有镜像仓库，项目一多，相同/重叠层会不会重复存储？

**实测结论（2026-09-19，勿凭直觉下判断）**：

| 事实 | 证据 |
|---|---|
| registry 是**单一全局 blob CAS** | `blobs/` 2.32 GB / 38 文件，`repositories/` 只剩 96K（tag/manifest 关系在 PG） |
| 同 sha256 层**跨项目只存一份** | 逻辑（各仓层求和）≈3.0 GB vs 物理 2.32 GB ⇒ 去重省 ~23% |
| 推送时**跨仓挂载**（不重传） | 推日志 `20c3783cc497: Mounted from iyxsh/zm/builder-tauri-linux` |
| 去重**只在层字节完全相同时生效** | `builder-tauri-linux` 4 个 ~29 MB **近重复层**（29012935/41/47/48，互差 1–6 字节） |
| ★★ **孤儿 manifest 不会被自动回收**（2026-09-20 更正） | `manifests=35` / `tags=19` ⇒ **16 个无 tag 旧 manifest** 仍在表里，其**独有层 34 个 / 3903MB（占物理 63%）**；而 **dead blob 仅 1–2 个 / KB 级** ⇒ **GC 没东西可删** |

**★★ 元数据库启用 ⇒ 不能用 `gitlab-ctl registry-garbage-collect`**（该命令仅 legacy 元数据可用，会**拒绝执行**）。
GitLab 17.3+ 用 registry 自带**在线零停机 GC**：`registry.gc.Agent` + `BlobWorker`/`ManifestWorker`；
本机**默认已启用**（config.yml 无 `gc:` 段即用默认 `disabled=false`）。确认它在跑：
```bash
docker exec gitlab grep -E 'registry\.gc|BlobWorker|no task available' /var/log/gitlab/registry/current | tail
# 期望：msg="running worker" component=registry.gc.Agent worker=…BlobWorker → msg="no task available" → msg=sleeping duration_s≈4896
```
调参：`registry['gc'] = { 'disabled'=>false, 'reviewafter'=>'24h', 'maxbackoff'=>'24h' }` → `gitlab-ctl reconfigure`。
**⚠ 但别把「物理不降」归因到 `reviewafter` 头上**（2026-09-20 更正）：`reviewafter` 只决定
**已入队**的 blob 何时删；**覆盖 `:latest` 留下的旧 manifest 根本不入队**（它仍在 `manifests`/`layers`
表里）⇒ 等多久都不会回收。实测：97 blobs/6241MB 中 dead 仅 1–2 个/KB 级，而历史残留
**34 层 / 3903MB**。⇒ **要回收必须显式删无 tag manifest**（registry 原生
`DELETE /v2/<name>/manifests/<digest>`，零功能损失）**或**启用 cleanup policy
（须先开全局 `container_expiration_policies_enable_historic_entries`，实测 = `false`）。
★ **看到「物理不降」先查队列里有没有符合删除条件的对象，别先假设「还没到期」**（曾据此空等 40 分钟）。
★ 量这些量用 `bash scripts/tools/registry-storage-report.sh`（含正确口径的 dead blob + 历史残留层）。

**★★★ 正解 = 共享基础镜像（Layer 1）**：把「OS + 镜像源 + 公共工具链」固化为**独立项目**
`iyxsh/ci-images` 的 `base-*`，各项目 builder 只 `FROM` 它、再叠差异层：
```
L0  ubuntu:22.04 rootfs                 发行版官方   全局共享
L1  iyxsh/ci-images/base-ubuntu-22.04   本仓维护     N 个项目共享 1 份 blob ← 关键
L2  <项目>/builder-* 差异层               各项目       仅差异部分
```
- 维护：`bash devops-infra/ci-images/build.sh [base-ubuntu-22.04]`（含 `--platform linux/amd64` 铁律）；说明见 `ci-images/README.md`。
- 下游 Dockerfile：`ARG BASE_IMAGE=gitlab.local:5050/iyxsh/ci-images/base-ubuntu-22.04:latest` + `FROM ${BASE_IMAGE}`；
  拉私有 base 需先 `docker login`（构建脚本已加）。
- 实测增量：新增 base 仅 **+3 blob / +143 MB**，其余层全 `Mounted`；改 FROM 后 150 MB 公共层在
  `base-ubuntu-22.04` 与 `builder-tauri-linux` 间共享。
- ★★ **2026-09-19 已落地（AstrologAsStar ubuntu 系三 platform）**：`devops-infra/scripts/build-builder-images-wsl2.sh`
  新增 `CI_BASE_REGISTRY` / `BASE_IMAGE` 变量，**仅对声明了 `ARG BASE_IMAGE` 的 Dockerfile 注入
  `--build-arg`**（非 ubuntu 系自动跳过），并在构建前校验底座在位（缺失则 pull，失败即中止、不静默降级）。
  实测唯一层净减 ≈ **−1.15 GB**：ubuntu-22.04 差异层仅 +lcov(1.52MB)（旧版自建 441MB apt 层）、
  android 差异层 = **0**（与底座逐层同 digest，新增 blob 为 0）、windows 差异层 = mingw(+posix, 1.15GB)
  （旧版把 cmake/make/g++ 也打进自建层 1.56GB）。底座那个 **437MB 层现由 5 个仓库共同挂载**
  （base + ZM 的 builder-tauri-linux + builder-{ubuntu-22.04,android,windows}），优化前仅 2 个。
  验收要**实跑**（cmake configure+build 出可执行文件 / mingw 产出真实 PE32+ exe），不是 `command -v`。
- ★★★ **迁到共享底座后必须做「包集合等价性复核」（2026-09-19 血泪）**：不要因为冒烟通过就宣称
  「新镜像是旧镜像的超集」——**实测这句话是错的**。ubuntu-22.04 新镜像比旧镜像**少 40 个包**
  （android 少 27 / windows 少 36）。根因不是漏装，而是 **apt Recommends 的取舍不同**：
  旧业务仓 Dockerfile 的 `apt-get install` **没写 `--no-install-recommends`**，共享底座写了。
  缺失集 = 老清单 Recommends 的传递闭包：
  `git→openssh-client→xauth→libx11-6/libxau6/libxcb1/libxdmcp6/libxext6`、
  `→libcbor0.8/libfido2-1/libedit2/libbsd0/libsasl2-modules`、
  `lcov→libgd-perl→libgd3→libjpeg8/libpng16-16/libtiff5/libwebp7/libjbig0/libdeflate0`、
  `libc6-dev→libc-devtools`、`manpages/manpages-dev/less/netbase/publicsuffix`。
  - 复核命令（两侧取包名后 `comm -23`）：
    `docker run --rm --entrypoint /usr/bin/bash <img> -lc "dpkg -l 2>/dev/null | awk 'NR>5 {print \$2}' | sort -u"`
  - 判定口径：`--no-install-recommends` **不会跳过硬依赖 `Depends`** ⇒ 缺失集在逻辑上**必然**
    只来自 Recommends/Suggests ⇒ 编译/链接/测试的库链完整。再叠加「CI 脚本对缺失工具名**零引用**」
    + 「实跑冒烟通过」+ 「真实流水线绿」⇒ 无功能回归。
  - 本次实测：缺 40 包共 **21.7 MB**；新镜像安装体积 478.2 MB **反而比旧镜像 482.1 MB 小 3.9 MB**。
  - 若要**严格超集**：整段去掉 `--no-install-recommends`。代价 = base 变大 + 所有下游 L1 失效并连带重建
    L2（含别项目的，如 ZM `builder-tauri-linux`）⇒ 先算清代价再决定，**别默认**。
- ★★★ **Dockerfile 归属铁律（2026-09-19 定）**：`devops-infra/docker/` = **GitLab/WSL2 靶向**（可 FROM
  共享底座，runner 够得着 `gitlab.local:5050`）；`AstrologAsStar/docker/` = **CNB 靶向**（CNB 云端
  访问不到本机 registry ⇒ 必须自包含 `FROM ubuntu:22.04`）。**两者故意不同源**，文件头已注明。
  ⚠ 血泪：`build-builder-images-wsl2.sh` 读 `$ROOT/docker`，而 **2026-09-19 前 `devops-infra/docker/`
  根本不存在**（Dockerfile 全留在业务仓）⇒ 脚本按原样跑必在「前置检查」阶段退出。已补建，**勿再删**。
- ★ `.gitattributes` 需含 `Dockerfile` / `Dockerfile.*` → `eol=lf`（`RUN ... \` 续行遇 CRLF 会把 `\r` 带进指令）。
  查 CR 用 `tr -cd '\r' < f | wc -c`；**Git Bash 的 `grep -c $'\r'` 会按行虚报，不可信**。
- ★ **变更纪律**：改 base ⇒ 所有下游 L1 失效并连带重建 L2，故 base 须「尽量少变、只放真·公共项」。

**查重复/共享的现成 SQL（registry 库在 gitlab 容器内 PG）**：
```bash
docker exec gitlab gitlab-psql -d registry -c "select (select count(*) from repositories) repos,(select count(*) from manifests) m,(select count(*) from blobs) blobs, pg_size_pretty((select sum(size) from blobs)) phys;"
# 跨仓共享层（repos>1 即已去重共享）
docker exec gitlab gitlab-psql -d registry -c "select encode(l.digest,'hex') d, l.size, count(distinct l.repository_id) repos from layers l group by l.digest,l.size having count(distinct l.repository_id)>1 order by repos desc,l.size desc;"
# 近重复层（同尺寸多份 = 高度可疑）
docker exec gitlab gitlab-psql -d registry -c "select size, count(*) copies from blobs group by size having count(*)>1;"
# 无引用 blob（满 reviewafter 后将被在线 GC 回收）
docker exec gitlab gitlab-psql -d registry -c "select count(*) dead, coalesce(sum(b.size),0) bytes from blobs b where not exists(select 1 from layers l where l.digest=b.digest) and not exists(select 1 from manifests m where m.configuration_blob_digest=b.digest);"
```


---

### ★★ 铁律 10：清 docker 垃圾 —— **先物化清单，再删**（2026-09-20 真实事故换来）

**事故**：用 `docker volume ls -f dangling=true`「边删边重新查询」做卫生，
结果删掉了 **14GB 的活跃 runner cache 卷**，磁盘 76G→57G（当时以为赚了 19G）。

**根因（决定性）**：`-f dangling=true` 的**结果集会随删除动作本身变化**。
出事卷 `runner-<40hex>-project-3-concurrent-0-cache-<40hex>-protected` 原本被 2 个 **exited**
的 job 容器引用着 ⇒ 不在 dangling 集合里；脚本第 1 步删掉那 2 个容器后，该卷**失去引用**，
第 2 步「重新查询 dangling」时它已经**进入了集合** ⇒ 被一并删除。

**后果定级**：不是灾难、但是真实回退 —— runner 会在下次 job 自动重建**同名空卷**，
所以功能无损；代价是 **下一次 CI 冷启动**（`/cache` 空 ⇒ 重下 android SDK/NDK >6GB）。

**三条铁律（写进 `scripts/tools/docker-hygiene.sh`）**：
1. ★★★ **先物化清单，再执行删除** —— 一次性 `mapfile` 出待删集合，后续循环只读该数组，
   **绝不「边删边重新查询条件」**；
2. ★★ **`dangling` 不是安全判据** —— 退出容器的缓存卷会**暂时**算 dangling 却仍要被复用；
3. ★★ **`runner-*` / `devops_*` / `*protect*` 卷默认永不删** —— 前者是 runner 自管的
   跨 job 缓存（删 = 下次冷启动），后者是 compose 管理的（删了会被重建为空卷，纯误导）。

**工具**：`bash scripts/tools/docker-hygiene.sh`（**默认只读**，`--apply` 才动，`--build-cache` 附带清缓存）。
它打印受保护卷及其**引用容器数**，正是为了在动手前看见「这个卷还有谁在用」。

**其他可回收项的量级（2026-09-20 实测）**：dangling images ~7.1GB、exited 容器 1.07GB、
**build cache 27.04GB（可回收 10–16GB）**、dangling 卷仅 189MB。注意 `/` 当时有 880G 空闲
⇒ 卫生的收益是**清晰度**而非容量，**别为省这点空间冒删除风险**。

---

### ★★ 铁律 11：CI 挂「宿主持久缓存」必须用 **bind 形式** —— 单路径会被变成**空具名卷**（2026-09-20）

**场景**：让 CI 跨 job / 跨镜像复用一个**大块数据集**（如 Android NDK 506MB、解压 1.7GB）——
既不塞进共享镜像（各项目不同、动不动几百 MB），也不每轮重下。

**配置两处（缺一不可）**：

```toml
# runner/config.toml  → runners.docker.volumes
volumes = ["/cache", "/home/lifan/devops/data/ci-cache:/opt/ci-cache", "/var/run/docker.sock:/var/run/docker.sock"]
```
```yaml
# docker-compose.yml  → gitlab-runner.volumes
    volumes:
      - ./data/ci-cache:/opt/ci-cache      # 挂进 runner 容器（便于自检/维护）
```

**★★★ 必须写 `<宿主绝对路径>:<容器路径>`，不能图省事写单路径 `"/opt/ci-cache"`：**
- socket binding 模式下**作业容器由宿主 daemon 创建** ⇒ `-v` 的 source 在**宿主侧**解析；
- 而 Runner 对**单路径**卷的语义是「新建/复用一个**空具名卷**」（`/cache` 就是这个机制，
  卷名 `runner-<hash>-cache-<hash>-protected`）⇒ 宿主预置的内容**静默不可见**。
  现象极具迷惑性：**配置看起来完全正确，CI 里就是探测不到**。
- ⚠ 改完 `config.toml` 必须重启 runner 容器（`check_interval = 0` ⇒ 不会热重载）。

**验收三步（照抄）**：
```bash
# ① runner 容器侧能看到
docker exec gitlab-runner ls /opt/ci-cache/ndk/
# ② 作业容器视角（模拟同一条 bind）
docker run --rm -v /home/lifan/devops/data/ci-cache:/opt/ci-cache <base> sh -c 'ls /opt/ci-cache/ndk/'
# ③ 真实证据在 trace：「命中 …缓存」=1、回退分支 =0、apt-get install =0
```

**预置大型工具链：解压必须用容器里的 `unzip`**
宿主 WSL **没有 unzip**；用宿主 `python3 -m zipfile` 能过 CRC，**但会丢可执行位与符号链接**
（实测 `clang exists: True, executable: False`；NDK 的 `bin/` 大量依赖 `clang -> clang-14` 这类链接）。
✅ `docker run --rm -v <宿主目录>:/w -w /w <带 unzip 的底座> sh -c 'unzip -q -o x.zip'`
⇒ 解压后自检 `ls -l .../bin/clang` 应是 **symlink** 且 `--version` 可跑。

**实测收益**（AAS `build_prod_android`，2026-09-20，pipeline #23）：
NDK 获取 **54.5s → 0.001s**，整 job **98.4s → 25.8s（−73.8%）**。

**★ 验收纪律：看「阶段时间戳」，不要看整 job 时长。**
同一轮里 windows build 明明省掉了 8.0s 的 `apt install mingw`，整 job 却是 73.7s vs 旧的 72.5s
—— 64s 的编译段有 ±5s 波动，把收益淹没了。**改造类验收一律取关键环节起止时间戳。**

---

### ★★ 铁律 12：「镜像接入了吗」必须**分两层问**（2026-09-20，AAS 空转一轮换来）

被问「某项目到底用没用共享镜像库」时，**一次只查一层会得出完全错误的结论**：

| 层 | 问的是 | 怎么查 |
|---|---|---|
| **L1 镜像本体** | 该项目的 `builder-*` / `Dockerfile` 有没有 `FROM` 共享底座？ | 比 **`RootFS.Layers` 逐层 sha256 前缀**（`docker manifest inspect` 或 registry API） |
| **L2 每个 job 的运行时镜像** | 该项目的**每一个 CI job** 是否都跑在共享镜像上？ | 逐 job 抓 trace 的 `Using docker image <xx> for <name> with digest` 并归类 |

**★★★ L1 的判据只能用 `RootFS.Layers`，绝不能用 `.Id`：**
推镜像到 GitLab registry 时带 attestation，`.Id` **必然各不相同** ⇒ 据 `.Id` 会得出
「builder 没接入共享底座」的**相反结论**（本轮真实踩到，白查一轮）。

**★★★ L2 才是最容易漏的层**（因为 Dockerfile 看着完全正常）：
AAS 共 96 个 job，第一轮只把 27 个（8 build + golden_diff + …）迁到了共享库，
剩下 **~60 个（8 verify + 8 deploy + prepare + release）仍跑在 Docker Hub 的
`gcc:12` / `curlimages/curl:latest` / `alpine:3.20`** —— 与平台无关、还要联网拉。
修法：CI 里**非构建 job 直接 `image:` 选共享底座**（见 `ci-images/README.md` §三 用法 ③）；
AAS 侧的具体做法（新增 `CI_SHARED_REGISTRY` 全局变量 + 改生成脚本后重新生成 `.gitlab-ci.yml`）
落在 AAS 仓 `scripts/gen-gitlab-ci.py`。

**取证模板**（一次跑出两层的答案，可复用）：
```python
# L2：逐 job 抓 trace 的镜像名（别信 job 的 image 字段，trace 才是 runner 实际拉的）
m = re.search(r"Using docker image \S+ for (\S+) with digest", trace(job_id))
```
⇒ 统计结果应满足：**所有 job 的镜像都属 `<你的 registry>`，外站镜像 = 0**。
AAS 2026-09-20 复测：25 个 job 全部命中（16 × `base-ubuntu-22.04` + 9 × `builder-*`），外站 **0**。

> ★ 相关纪律见 `ci-images/README.md` §一「判定判据 / 下游接入的两种形态」，
> 以及 `.workbuddy/reports/aas-ci-shared-image-verification-2026-09-20.md`（可复算的取证回执）。

---

## 3. 标准作业流（起平台 / 停平台 / 恢复平台）

### ★★ 启停模型 = **手动**（用户 2026-09-18 明确否决开机自启）

> 原设计要求"自启闭环（计划任务 + watchdog）"，用户否决："**不要开机自动启动而是需要的时候手动启动关闭**"。
> 理由是这机器只有 16GB，平台常驻要占 ~6.6GB ⇒ **不用时占用为零** 才是最大优化。
> 自启成品保留在 `wsl2/optional-autostart/`（未安装），要点：
> - `wsl.conf` **不写** `[boot] command=`（那是自启路径）
> - ★ **必须 `systemctl disable docker.service containerd.service`** —— 否则**一开 WSL 终端就会自动拉起 4GB 栈**，手动模式形同虚设
> - `devops-boot.sh` 用 `systemd-run` 自我后置 + flock 单实例锁，报告落 `/mnt/c/Users/pc/devops-boot-report.txt`

```bat
:: ① 启动（宿主，已复制到 C:\Users\pc\）
C:\Users\pc\devops-start.cmd

:: ② 停止（宿主）
C:\Users\pc\devops-stop.cmd```

`devops-start.cmd` 实质 = `wsl.exe -d Ubuntu -u root --exec /usr/bin/bash -lc "DEVOPS_BOOT_FG=1 /usr/bin/bash /home/lifan/devops/wsl-entry.sh"`。
启动顺序：等 systemd → `docker start`（**非 enable**）→ `docker compose up -d` → 等 GitLab `/-/health`（最长 600s）
→ 探测 n8n/Registry/端口/资源 → `gitlab-ctl status`。

> ★ **自动化场景别直接调 `devops-start.cmd`**：它结尾有 `pause`，**无人值守时会一直挂住**。
> 用上面那条等价命令（`DEVOPS_BOOT_FG=1 ... wsl-entry.sh`）替代；该命令**前台阻塞到启动完成**，
> 适合 `run_in_background` + 等通知。

> ★★ **GitLab 冷启动 ≈10 分钟**（omnibus 首次 reconfigure 慢）。这是判断"起了没"的基准 ——
> 别在 2 分钟没起来时就判定失败。**2026-09-19 实测冷启动 10 分 19 秒**（与基准一致）。

AI 直接操作（现已可用）：
```bash
export MSYS_NO_PATHCONV=1
wsl.exe -d Ubuntu -u root --exec /usr/bin/bash -lc 'cd /home/lifan/devops && /usr/bin/docker compose ps'
```

`.wslconfig` 关键项（**2026-09-18 定稿：7GB 档，已实测**）：
```ini
[general]
instanceIdleTimeout=-1        # 默认仅 15000ms

[wsl2]
memory=7GB                    # 上限；稳态 used ≈4.8GB。★ 实测 WS 5608MB < 6912MB 天花板 ⇒ 上限不是瓶颈，别再降
processors=4                  # 从 6 降下来（puma worker 数曾跟 nproc 走）
swap=4GB
vmIdleTimeout=-1              # 默认 60000ms
networkingMode=NAT            # 21H2 不支持 mirrored
localhostForwarding=true
nestedVirtualization=false    # PVE 已退役，减面

[experimental]
autoMemoryReclaim=dropCache   # gradual → dropCache，回收更积极
sparseVhd=true
```

**实测对照（供回归时比对；★ 必须取相同时点，刚重启后堆未长起会虚低）**：

| 项 | 8GB/未调优 | 7GB/调优 v1 | **7GB/调优 v2（当前）** |
|---|---|---|---|
| VM `MemTotal` | 8132732 kB（≈7942MB） | 6934 MB | **6934 MB** |
| 宿主 `vmmemWSL` WorkingSet | 7710 MB | 7075 → 6265 MB | **5608 MB** |
| 宿主可用内存 | 224 MB | 480 → 1097 MB | **1243 MB** |
| puma worker / sidekiq -c | 6 / 20 | 2 / 5 | **1 / 2** |
| 容器内 service 数 | 17+ | 10 | **10**（监控全家桶消失） |
| 容器 `anon` 合计 | —— | 3987 MB | 4175 MB ⚠️ |
| **guest `swap used`（★ 压力指标）** | —— | 1739 MB | **193 MB** |
| 平台总逻辑内存 Σ(PSS+VmSwap) | —— | 5734 MB | **4368 MB（-24%）** |

★ 回归时请注意：**「anon/PSS 几乎没降但 swap 大降」是正常结果**，不是没优化到 ——
见 §0「内存读数五条纪律」第 4 条与铁律 6 开头的「首要口径纪律」。

---

## 4. 诊断决策树

| 症状 | 先查 | 大概率结论 |
|---|---|---|
| 宿主 8080/5678/5050/8929 全部无监听 | `ls //wsl.localhost/Ubuntu/sys/fs/cgroup/`、`/run/docker.sock` | 无 `system.slice` ⇒ VM 起来了但 **systemd 没起** ⇒ 整发行版 `wsl --shutdown` 重启；有 systemd 但无 sock ⇒ `systemctl enable --now docker` |
| 平台"过一会儿自己没了" | `var/log/syslog` 尾部找 `Stopping docker.service` | **铁律 1** → `.wslconfig` 加 `vmIdleTimeout=-1` |
| 重启后不开终端就访问不到 | 计划任务是否存在 | **铁律 1** → 注册 `DevOps-WSL-KeepAlive` |
| CI 里 `git clone` 失败 | `docker exec gitlab grep external_url /etc/gitlab/gitlab.rb` | **铁律 2** |
| CI 里 `docker push` 失败 | `registry_external_url` | **铁律 2** |
| GitLab webhook 投递失败 | `docker exec n8n printenv WEBHOOK_URL` | `localhost` → 改 `http://n8n.local:5678/`（铁律 2/3） |
| n8n 登录不上 / 文档密码无效 | `psql -c 'select email,role from "user";'` | **铁律 3**；无记录=未注册 owner |
| GitLab SSH 连不上 | `netsh interface portproxy show all` | **铁律 4** |
| C: 空间快速下降 | `du -sh /var/lib/docker/containers/*/*-json.log` | **铁律 5** |
| 宿主卡顿 / 内存告急 | cgroup `anon` + **PSS**、`/proc/meminfo`、宿主 `vmmemWSL` | 见 **铁律 6**（有效项/无效项清单）。★ **别用 `docker stats`**，也别只看 anon |
| GitLab 502 | `docker exec gitlab gitlab-ctl status` | 冷启动窗口内大量 502 是**噪声不是故障**（见铁律 8）；持续 502 再查 puma/内存 |
| 改了 PG 参数但不生效 | `gitlab-psql -tAc "select name,setting from pg_settings where name='shared_buffers';"` | 漏了 `gitlab-ctl restart postgresql`（reconfigure 只标 pending，见铁律 6） |
| CI 探测不到宿主预置的缓存/工具链 | trace 里出现「宿主无 …缓存，回退下载」 | **铁律 11** → `volumes` 必须写 `<宿主绝对路径>:<容器路径>` bind 形式；单路径会变空具名卷 |
| 改了 `config.toml` 但行为没变 | `docker inspect gitlab-runner` 的创建时间 | `check_interval = 0` 不热重载 ⇒ **必须重启 runner 容器**（铁律 11） |
| 「某项目用没用共享镜像库？」 | ① 比 `RootFS.Layers` 逐层 sha256（**别用 `.Id`**）；② 逐 job 抓 trace 的 `Using docker image … for <name>` | **铁律 12** → 必须**分两层问**：Dockerfile 层 + **每个 job 的运行时镜像层**（后者最易漏，AAS 96 job 曾漏 ~60 个） |
| `curl` 打 registry `/v2/` 返回 401 | 换用 `docker pull` 或走 `jwt/auth` 验证 | **401 是正常的**（registry 要 Bearer token，不是 Basic）——**别误判成 registry 坏了** |
| `/-/health` 打出来 404 | 换容器内探：`docker exec gitlab curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/-/health` | **容器内 200 / 宿主侧 404 都对**。该端点受 `monitoring_whitelist`（默认只含 127.0.0.1）限制，宿主机经 docker-proxy 后 client IP 变 172.x ⇒ 404（GitLab 故意用 404 而非 403）。判活性用容器内探，判对外可用性用 `/users/sign_in`=200 |
| **`git push/fetch` 打 gitlab 报 `upstream connect failed (os error 10061)` + `502`** | `git remote -v` 看 URL **有没有 `:8080`** | ★★ **看着像代理/防火墙，实为 URL 缺端口**（`http://gitlab.local/` = 80，而 GitLab 发布在 **8080**）。代理对 8080 是通的（实测 302）⇒ **不要动 `NO_PROXY`**。修：`git remote set-url gitlab http://oauth2:<PAT>@gitlab.local:8080/iyxsh/<repo>.git`。查端口存活：`curl -s -o /dev/null -w '%{http_code}' --noproxy '*' http://127.0.0.1:8080/`（401 = 活，000 = 无监听） |
| 远端仓库"推了但像是空的" | `git ls-remote <remote> main`（**输出为空 = 仓库零 refs，从没推成功**） | 别信 `git status` 的 ahead/behind —— 那是**本地缓存**的远端 ref，可能早已失真。**必须 `ls-remote` 实连复核** |

---

## 5. 常用取证命令（全部可直接抄）

```bash
# ---- 宿主侧（AI 可自己跑）----
Get-NetTCPConnection -State Listen | ? {$_.LocalPort -in 8080,5678,5050,8929,2222}
netsh interface portproxy show all
Get-CimInstance Win32_SystemDriver | ? Name -match 'uaspstor|usbstor'

# ---- 发行版侧（AI 用 //wsl.localhost 读；或让用户执行）----
ls //wsl.localhost/Ubuntu/
cat //wsl.localhost/Ubuntu/etc/wsl.conf
cat //wsl.localhost/Ubuntu/var/log/syslog | tail -30
ls  //wsl.localhost/Ubuntu/sys/fs/cgroup/
ls  //wsl.localhost/Ubuntu/run/
cat //wsl.localhost/Ubuntu/proc/meminfo

# ---- 发行版内（需 root）----
cd /home/lifan/devops
docker compose ps -a
docker inspect -f '{{.State.Status}} {{.RestartCount}} {{.State.OOMKilled}}' gitlab
docker stats --no-stream
ss -tlnp | grep -E ':(8080|5050|22|5678)\b'
docker exec gitlab gitlab-ctl status
docker exec n8n-postgres psql -U n8n -d n8n -c 'select email,role from "user";'
```

---

## 6. Git Bash / 沙箱工具链坑（不记住会浪费大量时间）

- `find` / `sort` / `bash` 会被解析成 **Windows 同名程序**：`find`→`FIND.EXE`（`FIND: 参数格式不正确`）、
  `sort`→`SORT.EXE`（`-u 系统找不到指定的文件`）、`bash`→`C:\Windows\System32\bash.exe`（**WSL 启动器**，被沙箱拦）。
  ⇒ 一律用 **`/usr/bin/find`、`/usr/bin/sort`、`/usr/bin/bash`**。
- 用 `while read` 读 Windows 侧生成的路径清单时，先 `tr -d '\r'`（CRLF 会让 `git -C "$p"` 全部失败且**静默无报错**）。
- MSYS `/tmp` 写入会静默失败 ⇒ 临时文件放 `E:/data/gitCode/AIO/.workbuddy/tmp`。
- 宿主脚本（`.ps1`）必须带 **UTF-8 BOM**，否则 PS 5.1 按 GBK 解码中文注释 → 块注释提前终止 → 报「缺少右 }」且行号错位。
  MSYS `printf '\xEF\xBB\xBF'` 在本机不可靠，**用 Python 写入 BOM**。
- `.ps1` 里**不要用 `$Pid` 当参数名**（撞内置只读 `$PID`）。
- Bash 里带「宿主脚本 / PowerShell」等词的 heredoc 可能被安全策略误判拒收 ⇒ 改用 Edit/Write 工具写文件。
- 沙箱里 PowerShell 的 stdout 常被吞 ⇒ 一律 **落盘 + Read 读回**。
- ★★ **判行尾别用 `grep -c $'\r'`——它会假阳性**。实测对一份**全 LF** 文件报「238 处 CR」（= 文件行数），
  因为 `$'\r'` 在该上下文被展开成**空模式**，于是匹配所有行。2026-09-19 为此一度误判"blob 是 CRLF、`.gitattributes` 失效"。
  **正确判法（字节计数）**：
  ```bash
  tr -dc '\r' < "$f" | wc -c      # 0 = 纯 LF
  file -b "$f"                     # 出现 "CRLF line terminators" 才是 CRLF
  ```
  ⇒ 同理：**凡是"计数/存在性"判定，都要选一个不会因引用展开而退化成空模式的写法**，并用第二种方法交叉验证。

---

## 7. 验收硬标准

> ★ **2026-09-18 起"常驻/自愈"不再是验收项** —— 平台改为**手动启停**（见 §3）。
> 原来的"关终端 5 分钟仍存活 / 重启后自动可访问"两条**已作废**，替换为下面第 1 条。

| 项 | 通过条件 |
|---|---|
| **手动启停可控** | `devops-start.cmd` 后全部就绪；`devops-stop.cmd` 后端口全释放、`vmmemWSL` 进程消失。★ 且**只开一个 WSL 终端不会自动拉起栈**（验证 `systemctl is-enabled docker` = disabled） |
| 全栈健康 | `docker compose ps` 4 容器 Up，gitlab/n8n-postgres **healthy**；`docker exec gitlab gitlab-ctl status` **10 个组件全 run** |
| 宿主端口 | 8080 / 5050 / 5678 / 8929 全 LISTENING |
| **CI 克隆（localhost 陷阱的判据）** | runner 日志出现 `Checking for jobs... received ... repo_url=http://gitlab.local:8080/...` ⇒ 真链路证伪，胜过任何配置检查 |
| Registry 写入 | `docker login 127.0.0.1:5050 -u root -p <PAT>` 成功 + `docker push` 返回 digest |
| Webhook | GitLab 测试 webhook → n8n 收到（URL 用 `http://n8n.local:5678/...`） |
| n8n 鉴权 | owner 可登录，文档凭据与真实一致 |
| SSH | `ssh -p 8929 git@gitlab.local` 返回 banner |
| 资源 | VM 空载 `used` ≈4.7GB（7GB 档）；宿主可用 > 1GB；无单个 `*-json.log` > 100MB |
| swap | `free -m` 的 swap used ≈ 0（若持续增长 ⇒ 内存给少了） |

---

## 8. 相关技能与文档

- 总入口路由 → `devops-ops-runbook`
- 业务层（glab：项目/分支/MR/流水线/作业日志/Token）→ `gitlab-cli-skills`
- **服务本身（现役）= 容器级** → **本技能 §3/§4/§5**（`gitlab-ctl status`、`gitlab-psql`、runner 重启、
  n8n 容器）。★ 别再找 `gitlab-service-ops` —— 它依赖的 `guest-exec.ps1` / VBoxManage 已随旧栈退役。
- 流程层（提交 / 晋升 / 三端同步 / 门禁）→ `gitlab-release-promotion`
- 桥接与 n8n 工作流部署 → `gitlab-project-agent`、`n8n-workflow-verify`、`n8n-custom-node-deploy`
- 旧栈（已退役，仅供迁移参考）→ `gitlab-service-ops`、`vagrant-virtualbox-ops`、`pve-in-vbox-ova-import`、`gitlab-freebsd-reset`
- USB 掉线加固 → `devops-infra/scripts/fix-usb-disk-stability.ps1`
