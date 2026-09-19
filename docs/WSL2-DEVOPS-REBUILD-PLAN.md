# WSL2 重建 DevOps 平台 —— 最佳实践选型与实施方案

> 状态：**方案待批准（Draft for Approval）** | 起草日期：2026-09-18
> 触发：PVE-in-VirtualBox 方案下两台业务 VM 仍存在稳定性问题，拟改用 WSL2 承载
> 定位：本文是本次重建的 **owner 文档**；实施完成后，`OPS-GUIDE.md` / `EXPERIENCE-LOG.md` / `machines.yml` 按其改写

---

## 0. 结论速览（TL;DR）

| 项 | 结论 |
|---|---|
| 承载形态 | **WSL2 专用发行版 + 原生 Docker Engine + Docker Compose**（不用 Docker Desktop、不用 VirtualBox、不用 PVE） |
| 发行版 | 新建专用发行版 `devops`（Ubuntu 24.04 LTS），与本机开发用 `Ubuntu` 隔离 |
| 虚拟盘位置 | **必须放 C:（唯一内置 NVMe）** —— 放 D:/E: 等于复刻当前 USB 掉线故障 |
| 网络模式 | **NAT + localhostForwarding**（本机 21H2/22000 不支持 mirrored，见 §4.2） |
| 服务集 | `gitlab-ce` + `gitlab-runner` + `registry:2` + `n8n` + `n8n-postgres`，共 5 容器 |
| 内存预算 | WSL2 上限 **8GB + 8GB swap**；服务常驻约 4.3–7.8GB；Windows 侧留 8.1GB |
| 磁盘预算 | 服务全量约 **36–78GB**，C: 现余 **134.6GB** → 余量 56–98GB |
| 最大代价 | `hypervisorlaunchtype=auto` 常驻 ⇒ **PVE 嵌套 KVM 永久退役**，与 VirtualBox 虚拟化路线互斥 |
| 最大前提 | **必须先做 P0 数据保全 + 冷备，再切 hypervisor**（顺序不可逆） |

---

## 1. 背景与诉求

### 1.1 现状链路（三层套娃）
```
Windows 11 宿主
  └─ VirtualBox 7.2.4（独占 VT-x / HM 后端）
       └─ PVE 9.1（嵌套硬件虚拟化）
            ├─ VM100 gitlab-ce (FreeBSD 14, pkg 安装)   192.168.77.10
            └─ VM101 n8n      (Ubuntu 22.04)            192.168.77.11
```

### 1.2 已识别的稳定性缺陷

| # | 缺陷 | 根因 | 现状 |
|---|---|---|---|
| D1 | 嵌套 KVM 间歇失效 | 宿主 `VirtualMachinePlatform`(WSL2/Docker) 抢占 VT-x → VirtualBox 回退 NEM | 靠 `bcdedit hypervisorlaunchtype off` 压制，与 WSL2 互斥 |
| D2 | PVE / VM 停摆、Guru Meditation | E: 盘（USB Seagate）经 UAS 驱动偶发 I/O 超时 15–18s | 已加固（`UaspEnable=0`、禁止选择性挂起、SATA `hostiocache=on`），但**物理层未根治** |
| D3 | 依赖链过长 | 业务 VM 的可用性 = 宿主USB × VirtualBox × PVE × KVM × 客户机，共 5 层 | 任一层抖动即业务中断 |
| D4 | 内存/磁盘受限 | 宿主 16GB / 唯一内置盘 457GB | PVE 自身要吃 ~1.6GB 才轮得到业务 |

### 1.3 本次诉求
放弃 PVE/VirtualBox 承载，改用 **WSL2** 重建整套 DevOps 平台，要求先给出经联网验证的最佳方案。

---

## 2. 联网最佳实践检索结论

### 2.1 承载形态：**Docker-in-WSL2** 是事实标准
检索到的多篇 2025–2026 实践文章结论一致：Windows 上自托管 GitLab 的最稳路径是 **WSL2 内跑 Docker Engine + Compose**，而非原生安装或 Host 级虚拟机。
- 原生安装：Windows 上不可行；Linux omnibus 在 WSL 内虽能跑但官方**不支持 WSL**，且无法做资源限额与快速回滚。
- 虚拟机（VMware/Hyper-V/VirtualBox）：固定内存占用、多一层虚拟化、I/O 更差。
- **容器化：内存按需、可限额、可版本钉死、可整体备份/回滚** —— 本篇采用。

> 来源：[基于 WSL2 与 Docker 的 GitLab 现代化工作流](https://tsight.io/articles/10488637)、[GitLab on Windows Docker 深度调优](https://tsight.io/articles/16450244)、[Windows 上用 Docker 搭建 GitLab 实战](https://blog.csdn.net/weixin_32821533/article/details/164710322)

### 2.2 Docker Engine 原生 vs Docker Desktop

| 维度 | Docker Engine（在 WSL2 发行版内） | Docker Desktop |
|---|---|---|
| 额外 VM | 无（复用本发行版） | 有独立 `docker-desktop` 发行版，多 ~1–2GB |
| 许可 | 无限制 | 小企业/个人免费，商用规模受限 |
| 资源可控 | 直接受 `.wslconfig` + systemd 管 | 多一层配置 |
| 自启 | `systemctl enable docker` | 依赖 Desktop 进程 + 登录会话 |
| **本机适配** | ✅ 推荐 | 已安装但**不采用** |

> 来源：[How to Run Docker on Windows Using WSL2 Without Docker Desktop](http://cheapwindowsvps.com/blog?p=9920)、[docker-wsl2-installer](https://www.github.com/pinkroosterai/docker-wsl2-installer)

### 2.3 GitLab 内存调优（官方 *memory-constrained environments* 指南）
GitLab 默认会为"开箱即用的完整 DevOps 套件"开启全部组件，非必需组件占掉 1/3 内存。官方给出的关键开关：

| 配置项 | 值 | 官方观测收益 |
|---|---|---|
| `puma['worker_processes']` | `2`（极端可 `0`） | 单进程模式省 100–400MB |
| `sidekiq['concurrency']` | `10`（默认 20） | 显著降低峰值分配 |
| `prometheus_monitoring['enable']` 等 8 项 | `false` | **省约 300MB** + 大幅减少磁盘写 |
| `gitlab_rails['env']['MALLOC_CONF']` | `dirty_decay_ms:1000,muzzy_decay_ms:1000` | 内存更平稳（牺牲少量性能） |
| `gitaly['configuration']['concurrency']` | 每 RPC `max_per_repo = 3` | 限制 Gitaly 峰值 |
| `gitaly['env']['GITALY_COMMAND_SPAWN_MAX_PARALLEL']` | `2` | 限制并发 git 子进程 |

社区实测：**同一份 docker 部署，从 9GB → 2.5GB**（含 `puma worker=0` + 关 Prometheus + `sidekiq concurrency=10` + 关 registry/pages）。

> 来源：[GitLab Docs — Running GitLab in a memory-constrained environment](https://docs.gitlab.com/omnibus/settings/memory_constrained_envs/)、[StackOverflow #64027415](https://stackoverflow.com/questions/64027415/optimization-of-high-memory-usage-for-gitlab-ce)、[ATLASSC 2026-08 实测](https://atlassc.net/2026/08/04/reducing-gitlab-resource-usage-by-disabling-built-in-monitoring-services)

### 2.4 GitLab Runner 执行器选型

| 方案 | privileged | 镜像缓存 | 隔离性 | 结论 |
|---|---|---|---|---|
| **Docker socket binding** | 不需要 | **复用宿主 daemon 缓存（快）** | 弱（job 可控制宿主容器） | ✅ **单机自用首选** |
| Docker-in-Docker | 需要 | 每次重建，慢 | 强 | 单机不需要 |
| Shell executor | 不需要 | — | 无 | 仅需 docker 命令时可 |

官方原文明确：socket binding「共享 daemon 会削弱容器安全边界，但对自有代码的 CI 场景，性能收益显著」。本平台 `concurrent=1` + 自有仓库 ⇒ **采用 socket binding**。

> 来源：[GitLab Docs — Use Docker to build Docker images](https://docs.gitlab.com/ci/docker/using_docker_build)

### 2.5 n8n 生产化要点（社区 + 官方 hosting 模板）
1. **必须用 PostgreSQL**，不用 SQLite（并发 webhook 下文件锁 / 非正常关机后库损坏是主要故障源）。
2. **`N8N_ENCRYPTION_KEY` 必须固定并单独离线备份** —— 丢了等于所有凭据作废。
3. `EXECUTIONS_DATA_PRUNE=true` + `EXECUTIONS_DATA_MAX_AGE=336`（14 天），否则库无界增长。
4. `N8N_RUNNERS_ENABLED=true`（代码节点隔离到独立进程）。
5. `GENERIC_TIMEZONE` / `TZ` 双设 `Asia/Shanghai`（与现有 CI 时区三层一致）。
6. 端口只绑 `127.0.0.1`；单机无需 Caddy/TLS（现有方案也是内网 HTTP）。

> 来源：[n8n-hosting 官方 compose 模板](https://stacksheriff.com/automation/install-n8n-docker-compose)、[n8n Docker Hosting: From Compose to Production](https://osher.com.au/blog/how-to-host-n8n-with-docker/)

### 2.6 WSL2 存活与自启（关键坑）
WSL2 是**按需启停的 utility VM**：没有前台进程就会退出，Windows 重启后也不会自启。行业通行做法三层叠加：
1. `.wslconfig` → `vmIdleTimeout=-1`（禁闲置关闭）
2. **任务计划程序**"计算机启动时"触发 `wsl.exe -d <distro> -u root -e <boot.sh>`，boot.sh 末尾 `exec tail -f /dev/null` 占座保活
3. Startup 文件夹放 `.vbs`（隐藏窗口）作为兜底

> 来源：[Keeping WSL Alive](http://shift1w.com/blog/keeping-wsl-alive/)、[cloudflare-tunnel-manager](http://git-hub.com/ongudidan/cloudflare-tunnel-manager)、[docker-wsl](https://github.com/loresoft/docker-wsl)

### 2.7 WSL2 网络模式门槛（**本机命中限制**）
镜像网络（mirrored）能消除 NAT、让 WSL 共享宿主 IP —— 但**硬性要求 Windows 11 22H2 / Build 22621+**（Win10 需 19045+）。低于门槛时 WSL 会打印 `Mirrored networking mode is not supported, falling back to NAT networking` 并静默回退。

> 本机 Build = **22000** ⇒ **mirrored 不可用**，必须按 NAT 设计。详见 §4.2。

> 来源：[WSL2 镜像网络模式失效的底层逻辑](https://tsight.io/articles/17574904)、[Mirrored Networking prerequisites](https://itfromzero.com/en/virtualization-en/wsl2-networking-mirroring-ipv6-removing-ip-barriers-to-turn-your-vm-into-a-real-server.html)、[theWindows12 排障](https://www.thewindows12.com/blog/fix-wsl-mirrored-networking-not-supported)

### 2.8 存储优化
- `[experimental] sparseVhd=true` + `wsl --manage devops --set-sparse true`：VHDX 按实际占用增长，避免一次性吃满预留空间。
- `[experimental] autoMemoryReclaim=gradual`：空闲内存归还 Windows（**Build 22000 下是否生效需实测**，见 §9 验收）。
- Docker 必须配日志轮转（`max-size`/`max-file`），否则容器日志会撑爆 C:。

> 来源：[wsl2 config 最佳实践](https://dev.to/karleeov/wsl2-config-jno)

---

## 3. 宿主现状取证（2026-09-18 实测）

### 3.1 硬件

| 项 | 实测值 | 判定 |
|---|---|---|
| CPU | Intel i7-11390H，4 核 / 8 逻辑核 | 够用，WSL 给 6 核 |
| 内存 | 物理可见 **16123 MB**，当前空闲 6081 MB | 紧张，必须限额 |
| **内置盘** | **Disk 0: NVMe KIOXIA 512GB → C: 456.1GB，可用 134.6GB** | ⚠️ **唯一内置存储** |
| 外置盘 | Disk 2: Seagate Basic **USB** 4657.5GB → D: 1000GB(余631GB) + E: 3657.5GB(余786GB) | ⚠️ **D:/E: 同盘同 USB** |
| 其他 | Disk 1: SD/MMC 读卡器 7.4GB → G: | 无关 |

> **取证要点**：`Get-Disk` 显示 D: 与 E: 同属 `BusType=USB` 的 Seagate Basic（1000 + 3657 ≈ 4657GB）。此前"E 盘掉线"的真实暴露面是 **整块 USB 盘**（含 D:），不是单个分区。

### 3.2 系统与虚拟化

| 项 | 实测值 | 影响 |
|---|---|---|
| OS | Microsoft Windows 11 专业版 / 10.0.22000 / **Build 22000 (21H2)** | ❌ mirrored 网络不可用；21H2 已停止支持 |
| `hypervisorlaunchtype` | **Off** | WSL2 **当前完全无法启动**（实测 `HCS_E_HYPERV_NOT_INSTALLED`） |
| VirtualMachinePlatform | **Enabled** | ✅ WSL2 依赖已就位 |
| Microsoft-Windows-Subsystem-Linux | **Enabled** | ✅ |
| Microsoft-Hyper-V-All | Disabled | ✅ 不需要 |
| WSL | 2.7.14.0，内核 6.18.33.2-2，WSLg 1.0.73.2 | 版本很新 |
| 现有发行版 | `Ubuntu`(C:\Users\pc\AppData\Local\Packages\CanonicalGroupLimited.Ubuntu_...)、`docker-desktop`、`podman-machine-default` | 均为 Stopped |
| Docker Desktop | 已安装（`C:\Program Files\Docker`），`com.docker.service=Stopped/Manual` | 不采用但保留 |
| VirtualBox | `VBoxSDS=Stopped`，无运行中 VM | 可安全退役 |

### 3.3 端口与网络（**洁净，无需清障**）

| 端口 | 占用 | 判定 |
|---|---|---|
| 80 / 443 / 2222 / 5000 / 5678 / 8006 / 8080 / 8443 | **全部空闲** | ✅ 可直接复用现有端口规划 |
| 2424 / 8929 | svchost | 与本方案无关（portproxy 规则指向 127.0.0.1 自身） |

`hosts` 现有条目可直接复用：
```
127.0.0.1 gitlab.local        # PVE NAT port-forward (was 192.168.56.10)
127.0.0.1 n8n.local           # PVE NAT port-forward (was 192.168.56.11)
```
配合 WSL2 `localhostForwarding=true`，访问语义**完全不变**（浏览器开 `http://gitlab.local/` 即可）。

---

## 4. 关键约束与设计推导

### 4.1 约束一：唯一可靠存储是 C:，且只有 134.6GB
- WSL2 发行版只能以 **VHDX 文件**存在，无法放到物理裸盘。
- 若 VHDX 放 E:/D:：**WSL2 没有任何等价于 VirtualBox `hostiocache` 的解耦机制**，USB 抖动会直接打到 ext4 上，故障模式与现在完全一样，甚至更难诊断。
- ⇒ **VHDX 强制放 `C:\WSL\devops\`**，并把"非关键、可重建"的数据（CI 缓存、构建产物、备份归档）通过 `/mnt/e` 分流到 USB 盘。

**磁盘预算表**

| 项 | 预估占用 | 可变性 |
|---|---|---|
| Ubuntu 24.04 base | 2 GB | 固定 |
| Docker Engine + containerd/buildx/compose | 1 GB | 固定 |
| `gitlab/gitlab-ce` 镜像 | ~4 GB | 固定 |
| GitLab 运行数据（仓库 + PG + Gitaly + uploads） | 8–20 GB | 随仓库增长 |
| `n8n` + `postgres:16` 镜像与数据 | 1.5 GB | 缓慢增长 |
| `registry:2` 本地镜像层 | 2–10 GB | 随 CI 产物增长 |
| CI 构建镜像（ZZM 工具链 / Astrolog 工具链） | 8–20 GB | 可 prune 回收 |
| CI 缓存 / job 工作区 | 5–15 GB | 可迁 E: |
| 系统与日志余量 | 5 GB | 日志轮转控制 |
| **合计** | **36–78 GB** | |
| C: 可用 | **134.6 GB** | |
| **剩余安全余量** | **56–98 GB** | ✅ 可行 |

### 4.2 约束二：Build 22000 不支持 mirrored 网络
- 影响：WSL2 只能 NAT。**宿主→WSL** 走 `localhostForwarding`（默认开）没问题；**局域网→WSL** 需显式 portproxy。
- 本平台为个人单用户、全部访问来自宿主本身 ⇒ **NAT 完全够用**。
- 若将来要暴露给局域网，用这条**稳定技巧**（不要指向 WSL 的浮动 IP）：
  ```
  netsh interface portproxy add v4tov4 listenaddress=0.0.0.0 listenport=8080 connectaddress=127.0.0.1 connectport=8080
  ```
  因为 `connectaddress=127.0.0.1` 会被宿主自己的 localhostForwarding 再转进 WSL，WSL IP 变动不影响。
- 可选项：升级到 22H2+ 后即可用 mirrored（收益：共享 IP、`dnsTunneling`、`autoMemoryReclaim`）。**列为 P3 可选，不阻塞主线。**

### 4.3 约束三：hypervisor 互斥 —— PVE 必须退役
WSL2 运行**必须**让 Windows 虚拟机监控程序常驻（`hypervisorlaunchtype=auto`）。此时 VirtualBox 失去独占 VT-x，`nested-hw-virt` 失效 ⇒ **PVE 下的 KVM 客户机永远起不来**。

| 路线 | WSL2 | VirtualBox 普通 VM (NEM) | VirtualBox + 嵌套 KVM (PVE) |
|---|---|---|---|
| `hypervisorlaunchtype=auto` | ✅ | ✅（较慢） | ❌ |
| `hypervisorlaunchtype=off` | ❌ | ✅（快） | ✅ |

⇒ 本次选择 WSL2 ⇒ **PVE 路线终止**。VirtualBox 本身可保留备用于普通 VM。

### 4.4 约束四：D:/E: 是同盘同 USB
备份不能只放 E:。设计上采取"**三级备份**"（见 §6 P4）。

### 4.5 一个不那么显然的结论
WSL2 **并不是"没有 USB 风险"的银弹** —— 它同样是 Hyper-V utility VM，VHDX 落在 USB 上一样会卡。本方案的可靠性提升来自三处，而非"换了 WSL2"：
1. **减少两层虚拟化**（去掉 PVE + VirtualBox 中间层，链路从 5 层降到 2 层）
2. **VHDX 放到内置 NVMe**（把存储从 USB 移到可靠介质）
3. **容器化 + 版本钉死 + 可整体回滚**（故障恢复从"修 VM"变成"重启容器/回滚 VHDX"）

---

## 5. 推荐架构（目标拓扑）

```
Windows 11 (Build 22000)
├─ 任务计划程序: WSL-DevOps-Boot  (启动时 +1min / 登录时)  ── 保活看门狗
├─ C:\WSL\devops\ext4.vhdx          ← 唯一数据盘（内置 NVMe）
├─ C:\Users\pc\.wslconfig           ← 全局限额 8GB/6core/swap 8GB
└─ WSL2 distro: devops (Ubuntu 24.04 LTS, systemd=true)
     ├─ systemd
     │    └─ docker.service  (原生 Docker Engine, enable)
     └─ /srv/devops/  (Docker Compose 项目)
          ├─ gitlab-ce        8080:80  2222:22  8443:443   [内存 ~2.5–4GB]
          ├─ gitlab-runner    (socket binding, concurrent=1, TZ=Asia/Shanghai)
          ├─ registry:2       5000:5000
          ├─ n8n              5678:5678
          └─ n8n-postgres     (仅 compose 内网)
     │
     └─ /mnt/e/devops-data/   ← 分流到 USB（仅"可重建"数据）
          ├─ ci-cache/        CI 缓存与 job 工作区
          └─ artifacts/       构建产物归档

宿主访问（语义不变）
  gitlab.local  → 127.0.0.1:8080   (hosts + localhostForwarding)
  n8n.local     → 127.0.0.1:5678
  gitlab SSH    → 127.0.0.1:2222
  registry      → 127.0.0.1:5000
```

**关键设计点**
1. `devops` 发行版与开发用 `Ubuntu` **物理隔离**（不同 VHDX），互不污染。
2. 只有 5 个容器，`restart: unless-stopped`；GitLab 用 `shm_size: 256m` 防共享内存耗尽。
3. GitLab 内建 `registry`/`pages`/`prometheus` **全部关闭**，容器仓库用独立 `registry:2`（更省内存、前次方案也是独立 registry）。
4. Runner 用 socket binding（`/var/run/docker.sock`），不需要 privileged，`concurrent=1` 与既有 CI 约束一致。
5. 端口**只绑 `127.0.0.1`**，避免 NAT 之外意外暴露。

---

## 6. 分阶段实施计划

> ⚠️ **P0 必须在 P1 之前完成，顺序不可逆**：一旦 `hypervisorlaunchtype=auto`，PVE 的 KVM 客户机就再也起不来了。

### P0 — 数据保全（在现有 PVE 侧，**不可跳过**）

| 步骤 | 动作 | 产物 |
|---|---|---|
| P0.1 | 记录 GitLab 精确版本、已装组件、`gitlab.rb` 非默认项、时区配置 | `wsl-migration/gitlab-version.txt` |
| P0.2 | VM100 上 `gitlab-backup create` | `<ts>_gitlab_backup.tar` |
| P0.3 | 单独导出 **`gitlab-secrets.json` + `gitlab.rb`**（数据备份不含密钥） | tar.gz |
| P0.4 | VM101 上导出 n8n 运行数据：Postgres/SQLite 库 + `/home/node/.n8n`（**含 encryption key**） | `n8n-data.tar.gz` |
| P0.5 | 记录 registry 全部镜像与 tag | `registry-manifest.txt` |
| P0.6 | 收集凭证：确认 VM-META 中 GitLab PAT、SSH key、app 密码仍有效 | 核对 `config/vm-meta/` |
| P0.7 | 全部产物拷到宿主 `E:\backups\wsl-migration\` | — |
| P0.8 | **VirtualBox 整机冷备**（`VBoxManage export` → `E:\backups\vm\exports\`），作为最终回滚点 | `.ova` |

### P1 — 环境就绪

| 步骤 | 动作 |
|---|---|
| P1.1 | `bcdedit /set hypervisorlaunchtype auto` → **重启** |
| P1.2 | 重启后验证：`wsl --version`、`systeminfo` 中 Hyper-V 需求项、WSL2 可启动 |
| P1.3 | 写 `C:\Users\pc\.wslconfig`（见 §7.1） |
| P1.4 | 安装 `Ubuntu-24.04` → `wsl --export` → `wsl --unregister` → `wsl --import devops C:\WSL\devops <tar>` |
| P1.5 | `wsl --manage devops --set-sparse true`；`/etc/wsl.conf` 开 systemd、设默认用户 |
| P1.6 | `wsl --shutdown` → 重启发行版 → 验 `ps -p 1` 为 systemd |
| P1.7 | apt 源换国内镜像；装 Docker Engine + compose + buildx（APT 官方源）；`systemctl enable --now docker` |
| P1.8 | `daemon.json`：日志轮转 + 国内 registry 镜像加速 + `default-address-pools` |
| P1.9 | 建 `/srv/devops/` 目录树与 `/mnt/e/devops-data/` 分流挂载 |

### P2 — 服务部署

| 步骤 | 动作 |
|---|---|
| P2.1 | 写 `docker-compose.yml` + `.env`（密钥全部走 `.env`，不进 git） |
| P2.2 | 起 `n8n-postgres` → `n8n` → `registry` → `gitlab-runner` |
| P2.3 | 起 `gitlab-ce`（首启 5–10 min reconfigure），配 §2.3 内存调优 |
| P2.4 | `gitlab-backup restore` + 还原 `gitlab-secrets.json` + `gitlab.rb` |
| P2.5 | 注册 Runner（`glrt-` token，tags `docker,shared`，concurrent=1） |
| P2.6 | 导入 n8n 工作流（已有 `n8n-workflows/deploy.py` 幂等部署脚本，改端点后复用） |
| P2.7 | 密钥走 **Credential**（Code 节点拿不到凭据的既有限制保持不变） |

### P3 — 自启与自愈

| 步骤 | 动作 |
|---|---|
| P3.1 | 计划任务 `WSL-DevOps-Boot`（启动时延迟 1min + 登录时双触发，运行身份 `pc`，最高权限） |
| P3.2 | 计划任务 `WSL-DevOps-Watchdog`（每 5min）：探 `curl 127.0.0.1:8080/-/health` + `wsl -l --running`，失败则 `wsl --shutdown` → 重拉 |
| P3.3 | boot.sh 末尾 `exec tail -f /dev/null` 保活；Startup `.vbs` 兜底 |
| P3.4 | 复用 n8n `wf-01-health-check` / 新建 `wf-11-wsl-stack-guard`，端点上移到宿主 localhost |
| P3.5 | （可选 P3-opt）系统升级到 22H2+ 后启用 mirrored + `dnsTunneling` |

### P4 — 备份与容灾（三级）

| 级别 | 内容 | 频率 | 落地位置 |
|---|---|---|---|
| L1 应用级 | `gitlab-backup create`、`n8n` pg_dump、`registry-manifest` | 每日 | `E:\backups\gitlab\` |
| L2 平台级 | `wsl --export devops` 整盘 tar | 每月 | `E:\backups\wsl\` |
| L3 异地 | GitLab 推送镜像（gitlab.local + AtomGit + CNB） | 每次 commit | 远端 |
| **关键** | `N8N_ENCRYPTION_KEY`、`gitlab-secrets.json` | 变更即存 | **不与数据同盘**（建议另一台设备/密码管理器） |

### P5 — 退役与文档对齐

| 步骤 | 动作 |
|---|---|
| P5.1 | 保留 `E:\IT\VirtualBoxVMs\pve\` 目录与 OVA 冷备 ≥1 个月，确认新栈稳定后再删 |
| P5.2 | 改写 `config/machines.yml` → 从"VM 清单"改为"服务清单"（或标注 deprecated） |
| P5.3 | 改写 `docs/OPS-GUIDE.md`：拓扑图、端口表、运维命令（`wsl -d devops` 系列） |
| P5.4 | 追加 `docs/EXPERIENCE-LOG.md`：本次拓扑迁移决策与踩坑 |
| P5.5 | 更新 skills：`pve-in-vbox-ova-import` → 标注 deprecated；`gitlab-service-ops` 操作面改为容器 |
| P5.6 | 记账本次 E: USB 掉线 + hypervisor 互斥为"路线级结论"（谁也别再试两级嵌套） |

---

## 7. 配置文件草案

### 7.1 `C:\Users\pc\.wslconfig`
```ini
[wsl2]
memory=8GB
processors=6
swap=8GB
swapFile=C:\\WSL\\swap.vhdx
localhostForwarding=true
vmIdleTimeout=-1
nestedVirtualization=false
guiApplications=false
# 注意：Build 22000 < 22621，以下两项不可用/不生效
# networkingMode=mirrored
# dnsTunneling=true

[experimental]
autoMemoryReclaim=gradual
sparseVhd=true
```

### 7.2 `/etc/wsl.conf`（devops 发行版内）
```ini
[boot]
systemd=true

[user]
default=devops

[interop]
enabled=true
appendWindowsPath=false
```

### 7.3 `/etc/docker/daemon.json`
```json
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" },
  "registry-mirrors": ["https://docker.m.daocloud.io"],
  "live-restore": true,
  "default-address-pools": [
    { "base": "172.30.0.0/16", "size": 24 }
  ]
}
```

### 7.4 GitLab 内存调优（`GITLAB_OMNIBUS_CONFIG`）
```ruby
# ---- 资源瘦身（官方 memory_constrained_envs 指南）----
puma['worker_processes'] = 2
puma['min_threads'] = 1
puma['max_threads'] = 4
sidekiq['concurrency'] = 10

# ---- 关闭监控栈（约省 300MB + 大幅减少磁盘写）----
prometheus_monitoring['enable'] = false
prometheus['enable'] = false
alertmanager['enable'] = false
node_exporter['enable'] = false
postgres_exporter['enable'] = false
redis_exporter['enable'] = false
gitlab_exporter['enable'] = false
puma['exporter_enabled'] = false
sidekiq['metrics_enabled'] = false
gitlab_kas['enable'] = false

# ---- 用独立 registry:2，关掉内置 ----
registry['enable'] = false
gitlab_pages['enable'] = false

# ---- 内存回收更积极（牺牲少量性能换取平稳）----
gitlab_rails['env'] = { 'MALLOC_CONF' => 'dirty_decay_ms:1000,muzzy_decay_ms:1000' }
gitaly['env'] = {
  'MALLOC_CONF' => 'dirty_decay_ms:1000,muzzy_decay_ms:1000',
  'GITALY_COMMAND_SPAWN_MAX_PARALLEL' => '2'
}
gitaly['configuration'] = {
  concurrency: [
    { 'rpc' => '/gitaly.SmartHTTPService/PostReceivePack', 'max_per_repo' => 3 },
    { 'rpc' => '/gitaly.SSHService/SSHUploadPack',      'max_per_repo' => 3 }
  ]
}
```

---

## 8. 资源预算

### 8.1 内存（宿主物理 16123 MB）

| 组件 | 常驻 RSS 预估 |
|---|---|
| WSL2 utility VM 开销 | ~300 MB |
| dockerd + containerd | ~200 MB |
| `gitlab-ce`（按 §7.4 调优） | 2.5 – 4.0 GB |
| `n8n` + `n8n-postgres` | 0.6 – 1.0 GB |
| `gitlab-runner`（空闲） | 0.15 – 0.25 GB |
| `registry:2` | ~50 MB |
| CI job 容器（并发 1，峰值） | 0.5 – 2.0 GB |
| **WSL2 内合计** | **≈ 4.3 – 7.8 GB** |
| WSL2 上限（`.wslconfig`） | 8 GB + 8 GB swap |
| **留给 Windows** | **≈ 8.1 GB** |

对照旧方案：PVE 自身 ~1.6GB + VM100 3GB + VM101 1.5GB = **6.1GB 固定占用**且不可回收；新方案 **4.3–7.8GB 按需**，且空闲可归还。

### 8.2 磁盘
见 §4.1 磁盘预算表：合计 36–78GB vs C: 可用 134.6GB。

---

## 9. 验收标准

| # | 验收项 | 通过判据 |
|---|---|---|
| A1 | WSL2 可启动且 systemd 为 1 号进程 | `ps -p 1 -o comm=` → `systemd` |
| A2 | Docker 自启 | `systemctl is-enabled docker` → `enabled` |
| A3 | GitLab 数据完整 | 仓库数、commit 数、用户数、CI 变量与备份前一致 |
| A4 | GitLab 健康 | `curl 127.0.0.1:8080/-/health` → `GitLab OK` |
| A5 | GitLab RSS | `docker stats` 常驻 **< 4.5GB** |
| A6 | n8n 工作流可跑 | 手动触发一条，执行状态 `success` |
| A7 | Runner 可跑通 | 最小 `.gitlab-ci.yml` 绿灯；已有 `verify_cli.py` / ZZM 流水线各跑一次 |
| A8 | registry 可用 | push/pull 一个测试镜像 |
| A9 | 冷启动自愈 | **重启 Windows**，不人工干预，5 分钟内 A4/A6 自动恢复 |
| A10 | 断 USB 演练 | **拔掉 USB 盘 30s 再插回** → GitLab/n8n/runner 全部无感（验证 VHDX 与 USB 解耦） |
| A11 | 内存回收 | 空闲 10min 后 `vmmem` 占用回落；`autoMemoryReclaim` 若在 Build 22000 不生效则记录并降级为"靠 8GB 硬顶" |
| A12 | 磁盘闸门 | C: 剩余 **< 25GB** 时告警（复用 n8n 通知） |
| A13 | 端口洁净 | 80/443/2222/5000/5678/8080 均按预期监听，无幽灵占用 |

> A10 是本方案**最关键的验收项** —— 它直接验证 §4.5 的结论：真正的可靠性来源是"存储搬到内置盘"，而不是"换了 WSL2"。

---

## 10. 待拍板的决策点

| # | 决策 | 选项 | 建议 | 理由 |
|---|---|---|---|---|
| **Q1** | WSL2 VHDX 放哪 | (a) `C:\WSL\` 内置 NVMe (b) E: USB | **(a)** | 唯一能真正解决掉线问题的选择；134.6GB 够用 |
| **Q2** | 数据是否迁移 | (a) `gitlab-backup restore` 抹平迁移 (b) 全新空实例重建 | **(a)** | 保留全部仓库/CI 变量/用户/PAT，且是唯一"无痛"路径；代价是多花 P0 一轮 |
| **Q3** | Windows 是否升级 | (a) 保持 22000，NAT 网络 (b) 升 22H2+ 用 mirrored | **(a) 先行**，(b) 列为 P3 可选 | (b) 收益是镜像网络但不阻塞主线；且 21H2 已 EOL，可择机升级 |
| **Q4** | 淘汰旧栈时机 | (a) 新栈验收通过后保留 OVA 冷备 1 个月 (b) 立即清理 | **(a)** | 非破坏性优先，OVA 是可回滚的底线 |
| **Q5** | CI 缓存放哪 | (a) 全放 VHDX（快，吃 C:）(b) 分流到 `/mnt/e`（省 C:，慢） | **(b) 分流** | 缓存可重建、掉线不致命；C: 只留关键数据 |

---

## 11. 对现有仓库资产的改造清单

| 资产 | 影响 | 处置 |
|---|---|---|
| `config/machines.yml` | 从 VM 清单变为服务清单 | P5.2 改写 |
| `config/vm-meta/` | 凭证源（VM Description 机制） | 内容转存为 `secrets/` 或复用，机制保留 |
| `docs/OPS-GUIDE.md` | 运维命令全变（`wsl -d devops` 系列） | P5.3 改写 |
| `docs/EXPERIENCE-LOG.md` | 追加迁移档案 | P5.4 追加 |
| `docs/VM-USAGE-GUIDE.md` | 虚拟机用法失效 | 标注 deprecated |
| `n8n-workflows/deploy.py` | 端点从 `192.168.77.11` → `127.0.0.1:5678` | 改一行配置 |
| `n8n-workflows/wf-0*.json` | 探针目标 IP 需改 | 批量替换 |
| `scripts/vm-power.ps1` / `guest-exec.ps1` / `vm-meta.ps1` | VirtualBox 专用 | 保留但标注 deprecated；新增 `wsl-*.ps1` |
| `scripts/fix-usb-disk-stability.ps1` | USB 掉线加固 | **保留**（备份盘仍走 USB，仍需要） |
| `gitlab-workbuddy-bridge/` | 对接端点 | 改为 `127.0.0.1:8080`，逻辑不变 |
| `Vagrantfile` / `provisioning/` | Vagrant+VirtualBox 路线 | 归档 |
| skills `pve-in-vbox-ova-import` | 路线终止 | 标注 deprecated + 记录"两级嵌套不可行"结论 |
| skills `vagrant-virtualbox-ops` | 平台层 | 追加 WSL2 判据与互斥结论 |
| skills `gitlab-service-ops` | 服务层 | 操作面改为 `docker compose` / `wsl -d devops` |

---

## 附录 A：为什么"再修 PVE"不如"换 WSL2"

| 维度 | 继续修 PVE | 改 WSL2 |
|---|---|---|
| 虚拟化层数 | 2 层（VBox + PVE）+ KVM | 1 层（Hyper-V utility VM） |
| 与 WSL2/Docker 共存 | ❌ 互斥 | ✅ 原生 |
| USB 依赖 | 业务盘在 USB（已加固但未根治） | VHDX 移内置盘，USB 只放可重建数据 |
| 内存固定开销 | PVE 自身 ~1.6GB | ~0.3GB |
| 恢复动作 | 修 VM / Guru 恢复 | `docker compose up -d` / `wsl --shutdown` |
| 冷备粒度 | OVA（数十 GB） | VHDX + 应用级备份 |
| **代价** | 与 WSL2/Docker 永久互斥 | **PVE 退役** |

## 附录 B：本轮实测命令留档

```bash
# 侦察
wsl --version ; wsl -l -v
bcdedit /enum "{current}" | findstr hypervisorlaunchtype
Get-Disk | Select Number,FriendlyName,BusType,Size
Get-Volume | Where DriveLetter | Select DriveLetter,Size,SizeRemaining
Get-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform
netsh interface portproxy show all

# 复现 WSL2 当前不可用（根因即 hypervisorlaunchtype=Off）
wsl -d Ubuntu -u root -e true
# → Wsl/Service/CreateInstance/CreateVm/HCS/HCS_E_HYPERV_NOT_INSTALLED
```
