# WSL2 方案 vs PVE 方案 —— 两代本地 DevOps 平台对比总结

> 成文时间：2026-09-18（GMT+8）
> 适用对象：单机、单用户、16GB 内存的 Windows 11 开发机
> 相关文档：[`WSL2-PLATFORM-AUDIT.md`](WSL2-PLATFORM-AUDIT.md)（审计）、[`WSL2-DEVOPS-REBUILD-PLAN.md`](WSL2-DEVOPS-REBUILD-PLAN.md)（重建方案）

---

## 0. 一句话结论

**方向是对的，但"更省层"不等于"更省心"。**

PVE 方案的问题不在 PVE 本身，而在它叠了 **宿主机 → VirtualBox → PVE → 客户机** 四到五层，
且业务数据落在 **USB 机械盘** 上；WSL2 方案把层数压到 **宿主 → WSL2** 两层、数据搬到
**C: NVMe**，这是实质改善。

代价是 **WSL2 不是"常驻服务器"**：它的默认语义是"开终端才活、空闲 60 秒回收"。
所以换代必须同时补三件事 —— **关掉空闲回收、杀掉 localhost 陷阱、把内存从 8GB 收到 7GB 并调优 GitLab**。

---

## 1. 拓扑对照

### 1.1 PVE 方案（旧，已退役）

```
Windows 11 宿主 (16GB)
└─ VirtualBox 7.2.4
   └─ PVE 9.1  (VM pve, RAM 6912MB, vmbr1=192.168.77.1/24)
      ├─ VM100 gitlab-ce : FreeBSD 14 + pkg 安装 GitLab 19.2.4  @192.168.77.10 (3072MB)
      └─ VM101 n8n       : Ubuntu 22.04 + VMDK 后端            @192.168.77.11 (1536MB)
      └─ runner 跑在 n8n VM 上 (docker executor, id=3)
```

- 网络：DevOpsNet `192.168.77.0/24`，`192.168.56.x` host-reachable、`192.168.77.x` NAT-only
- 业务数据：**ext4 on USB(Seagate)** —— 与 `E:` 分区同盘同 USB
- 运维入口：`E:\IT\VirtualBoxVMs\pve\pve_sh.py`（paramiko → 127.0.0.1:2200）
- 自愈：三层（`gitlab_wait=300` + `gitlab-heal-watchdog.sh` 90s 轮询 + `hvshutdown0` 优雅关机 v9 + Event 1074）

### 1.2 WSL2 方案（现役）

```
Windows 11 宿主 (16GB)
└─ WSL2 发行版 Ubuntu   (vhdX 在 C: NVMe，约 19.2GB)
   └─ 原生 docker-ce (发行版内安装，非 Docker Desktop)
      └─ compose 项目 `devops`  @ /home/lifan/devops
         ├─ gitlab         极狐 JH 19.3.1-jh.0  (含内置 Registry)  → gitlab.local:8080 / :5050 / ssh :8929
         ├─ gitlab-runner  docker executor, socket binding
         ├─ n8n            2.39.6              → n8n.local:5678
         └─ n8n-postgres   PG 17
```

- 网络：`networkingMode=NAT`（Win11 21H2 Build 22000 **不支持** mirrored，需 22621+）
- 域名：容器内靠 compose 网络 **alias** 解析 `gitlab.local` / `n8n.local`；宿主侧复用 hosts 里已有的 `127.0.0.1` 映射（访问需带 `:8080` / `:5678`，因为 80 无监听）
- 启停：**手动** `devops-start.cmd` / `devops-stop.cmd`（**不**做开机自启，见 §5）

---

## 2. 维度对比

| 维度 | PVE（旧） | WSL2（现役） | 判定 |
|---|---|---|---|
| **故障暴露面** | 宿主 USB × VBox × PVE × KVM × 客户机 = **5 层** | 宿主 × WSL2 = **2 层** | ✅ 实质改善 |
| **业务数据落盘** | ext4 **on USB 机械盘**（UAS 驱动偶发 Event 51 风暴） | ext4 in vhdx **on C: NVMe** | ✅ 实质改善 |
| **虚拟化依赖** | 需 VT-x 嵌套虚拟化（VBox → KVM） | 只需 Hyper-V/WSL2 平台 | ✅ 少一层争用 |
| **资源模型** | PVE 固定吃 6912MB，其中自身约 1.6G | **按需上限 7GB**，空闲可回收 | ✅ 换代后更省 |
| **常驻性** | PVE 常驻，开机即在 | 默认 60s 空闲回收 → **已按需求改为手动启停** | ⚠️ **设计选择**（见 §5） |
| **内存调优** | FreeBSD 侧 puma/sidekiq/PG 手工调优 | 容器侧 `puma` / `sidekiq` / 关监控全家桶 | ✅ 两边都要调 |
| **域名 / 端口** | 需 portproxy + DNAT；存在 8929/2424 **自环 portproxy** | 宿主端口洁净，hosts 可直接复用 | ✅ |
| **CI 克隆链路** | NAT 内网直连可用 | **曾因 `localhost` 陷阱全链路必败 → 已修** | ⚠️ 坑已填 |
| **GitLab 发行版** | FreeBSD pkg（无 `gitlab.rb` / `gitlab-ctl`，运维手法非主流） | 官方 omnibus 容器（**主流、可查文档**） | ✅ 实质改善 |
| **升级 / 回滚** | pkg 升级，回滚依赖 VM 快照 | 镜像 tag 钉死，改 compose 一行即可回滚 | ✅ |
| **可移植性** | OVA 导出，体积大 | compose + 数据目录，可整体打包 | ✅ |
| **数据迁移成本** | —— | 两业务仓代码**全在本地**，新建仓库重推即可 | ✅ 无需迁数据 |
| **与现有工具链** | glab / bridge / PAT 直接可用 | 需重新对表（glab 版本、PAT scope、JH 镜像） | ⚠️ 一次性成本 |
| **多 hypervisor 并存** | VMware/VBox 常驻 | 已切 `hypervisorlaunchtype=auto` ⇒ **PVE 嵌套 KVM 永久失效** | ⚠️ 互斥，已选定 |

### 2.1 数量对比

| 项 | PVE | WSL2 |
|---|---|---|
| 虚拟化层数 | 4–5 | 2 |
| 独立操作系统要维护 | 3（FreeBSD + Ubuntu + PVE） | 1（Ubuntu） |
| 需要常驻的守护进程 | PVE + VBox + VM ×2 + GitLab 组件几十个 | WSL 实例 + 4 个容器 |
| 内存上限（可配） | 6912MB（固定） | 7GB（按需） |
| 业务数据所在设备 | USB 机械盘 | C: NVMe |

---

## 3. PVE 方案的真实痛点（为什么换）

1. **层数太多，每层都能单独坏。** VBox 启动链、PVE 引导、嵌套 VMM 权限、客户机系统，任一环出问题整栈不可用。
2. **数据在 USB 上。** UAS（`uaspstor`）驱动偶发 I/O 超时 → `Event 51` 风暴（一次可重复 10 条）/ `Event 153`，宿主 `AsyncCompletion ... after 15~18s`。已在 2026-09-18 17:42:55 观测到一次风暴。
   - 且**已证伪两条"修法"**：设备级 `DisableUAS=1` Win11 不采纳；`UASPStor` 服务设 `Start=4` **危险**（枚举阶段拒绝加载 ⇒ 盘不挂载、`E:` 消失）。
   - 结论：**Windows 没有"只对某块 USB 盘禁用 UAS"的可靠开关**，别在注册表死磕。
3. **FreeBSD + pkg 版 GitLab 是非主流形态**：没有 `gitlab.rb` / `gitlab-ctl`，网上排查资料几乎为零，每次故障都得自己啃。
4. **嵌套虚拟化把 VT-x 让给了 PVE**，同机 VMware/VBox 与 WSL2 只能二选一，长期看是负担。

---

## 4. WSL2 方案引入的新坑（及已落地的修法）

换代不是纯收益 —— WSL2 有它自己的一套"反直觉"。以下是**实测确认**过的坑：

### 🔴 P0 级（不修等于没搭）

| # | 坑 | 真相 | 修法 |
|---|---|---|---|
| P0-1 | **平台活不过 60 秒空闲** | `.wslconfig` 未设 `vmIdleTimeout` 时官方默认 **60000ms**；`[general] instanceIdleTimeout` 默认仅 15000ms | 两者都设 `-1` |
| P0-2 | **`localhost` 陷阱** | 容器内 `localhost` = 容器自己 ⇒ CI 克隆、registry push、GitLab→n8n webhook **三条链路必败** | `external_url` 改 `gitlab.local:8080` + compose 网络 alias |
| P0-3 | **自环 portproxy 占端口** | `0.0.0.0:8929 → 127.0.0.1:8929` 让 GitLab SSH 不可用；`2424` 同型 | `netsh interface portproxy delete` |
| P0-4 | **n8n BasicAuth 是空操作** | n8n ≥1.0 已移除 BasicAuth，改为 **owner 账号**模型；`N8N_BASIC_AUTH_*` 全无效 | 删掉三行，首次访问立即注册 owner（否则实例"无主"，任何人可认领） |
| P0-5 | **`WEBHOOK_URL=localhost`** | 按 UI 复制粘贴的 webhook 地址必然投递失败 | `N8N_HOST=n8n.local` + `WEBHOOK_URL=http://n8n.local:5678/` + `N8N_SECURE_COOKIE=false` |

### 🟠 P1 级（跑起来就炸）

| # | 坑 | 修法 |
|---|---|---|
| P1-1 | GitLab **零内存调优**：puma worker 跟 CPU 数（6 个）、sidekiq 高并发、Prometheus + 5 个 exporter 全开 | 见 §6 调优清单 |
| P1-2 | `swap=2GB` 偏小、VHDX 无法回缩 | `swap=4GB` + `[experimental] sparseVhd=true` |
| P1-3 | Docker 日志无上限 ⇒ 吃满 C: | 每服务 `logging: json-file, max-size 20m, max-file 3` |
| P1-4 | n8n 执行历史不清理 ⇒ PG 膨胀 | `EXECUTIONS_DATA_PRUNE=true` + `MAX_AGE=336` |
| P1-5 | Runner **`privileged=true` + 挂 docker.sock** 双重授权 | socket binding 模式下 `privileged` 不必要 → `false`（**两者别叠加**） |
| P1-6 | 无备份闭环，`.env`（含 `N8N_ENCRYPTION_KEY`）与数据同盘 | `gitlab-backup` + `pg_dump` + `.env` 四件套，异地存放 |
| P1-7 | Docker Desktop 遗留 **≈40GB** `docker_data.vhdx` 仍占 C: | 确认无需要后回收 |

### 调优踩坑记录（值得单独记）

- **`grafana['enable'] = false` 会让 reconfigure 直接 FATAL** —— GitLab 19.3.1 里**根本没有** `grafana` 这个配置键（`gitlab-ctl show-config` 可证）。同理 `gitlab_rails['sentry_enabled']` 也是不存在的键。写了就炸。
- **sidekiq 并发必须用单键 `sidekiq['concurrency']`** —— 写 `min_concurrency`/`max_concurrency` **不会**驱动 `-c` 参数，sidekiq 仍以默认 `-c 20` 启动。这是最容易踩的一处配置坑。
  - ⚠️ 但要**订正一个常见误解**：调小并发**并不省内存**。实测 `-c 20` 与 `-c 5` 的 sidekiq RSS 都是约 1.39GB —— 那是 Rails 应用 boot 的固有开销，不是线程栈。调它的价值在于**省 15 条 PG 连接、降低堆竞争**，不在于省内存（详见 §9.3）。

---

## 5. 关键决策：为什么是**手动启停**而不是开机自启

审计报告最初的设计是"**自启闭环**"（计划任务 + 看门狗 + 开机拉起），但**用户 2026-09-18 明确否决**：

> "发现问题，不要开机自动启动而是需要的时候手动启动关闭"

这个决策是对的，理由是：

| | 开机自启闭环 | **手动启停（采用）** |
|---|---|---|
| 宿主常驻内存 | 平台一直占 ~7GB（16GB 机器的 44%） | **不用时为 0** |
| 自启组件复杂度 | 计划任务 + 看门狗脚本 + 失败重试 + 幂等锁 | 两个 `.cmd` |
| 失败模式 | 自启失败要排查"为什么没起来"（新增一类问题） | 你按了才起，起不来是显性问题 |
| 适用场景 | 团队共享的常驻服务 | ✅ **个人开发机，按需使用** |

⇒ **"常驻性"从"缺陷"变成了"设计选择"**：PVE 必须 24/7 是因为它太重、启停太慢；
WSL2 冷启动约 10 分钟（GitLab omnibus 本身慢），但换来的是不用时零占用。

### 手动启停的实现

```cmd
:: 启动（C:\Users\pc\devops-start.cmd）
wsl.exe -d Ubuntu -u root --exec /usr/bin/bash -lc "DEVOPS_BOOT_FG=1 /usr/bin/bash /home/lifan/devops/wsl-entry.sh"
:: 结束后打印 docker ps + 各端点地址

:: 停止（C:\Users\pc\devops-stop.cmd）
docker compose stop   →  wsl.exe --shutdown
```

关键点：
- `wsl.conf` **不写** `[boot] command=`（那是自启路径，已弃用）
- `systemctl disable docker.service containerd.service` —— 否则**一开 WSL 终端就会自动拉起 4GB 的栈**，手动模式形同虚设
- `devops-boot.sh` 用 `systemd-run` 自我后置，带 flock 单实例锁，报告落 `/mnt/c/Users/pc/devops-boot-report.txt`
- 启动顺序：等 systemd → `docker start`（非 enable）→ `docker compose up -d` → 等 GitLab `/-/health`（最长 600s）→ 探测 n8n/Registry/端口/资源 → `gitlab-ctl status`

> 自启相关的成品（计划任务 XML + watchdog.ps1）保留在 `wsl2/optional-autostart/` 里备用，
> 但**未安装**。若将来要改成常驻，直接装即可。

---

## 6. 内存调优清单（7GB 档）

用户 2026-09-18 追加要求：**8GB 太大，宿主机可用内存太少，收到 7GB**。

### 6.1 `.wslconfig`（宿主 `C:\Users\pc\.wslconfig`）

```ini
[general]
instanceIdleTimeout=-1        ; 关掉"空闲即回收"（默认仅 15s）

[wsl2]
memory=7GB                    ; 上限，不是预分配
processors=4                  ; 从 6 降下来（puma worker 数跟它走）
swap=4GB
vmIdleTimeout=-1              ; 关掉 60s 回收（关键）
networkingMode=NAT            ; Win11 21H2 不支持 mirrored
localhostForwarding=true
nestedVirtualization=false    ; 不再需要，减面

[experimental]
autoMemoryReclaim=dropCache   ; 由 gradual 改为 dropCache，回收更积极
sparseVhd=true
```

> **注意**：`memory=` 是**上限**而非预分配。宿主"可用内存变少"的真正来源是
> **WSL 不会主动还内存**（Linux 的 page cache 会一直占着），所以 `autoMemoryReclaim`
> 比单纯下调 `memory=` 更关键。

### 6.2 GitLab 容器内存调优（`gitlab.rb`）

| 配置 | 值 | 作用 |
|---|---|---|
| `puma['worker_processes']` | `2` | 默认跟随 CPU 数（6 个 → 每 ~1.3GB） |
| `puma['max_threads']` | `4` | |
| `sidekiq['concurrency']` | `5` | **单键才生效**，默认 `-c 20`；省 PG 连接（不省内存，见 §9.3） |
| `sidekiq['metrics_enabled']` | `false` | |
| `postgresql['shared_buffers']` | `256MB` | |
| `postgresql['max_worker_processes']` | `4` | |
| `prometheus_monitoring['enable']` | `false` | |
| `alertmanager / node_exporter / redis_exporter / postgres_exporter / gitlab_exporter` | `false` | 合计常驻 300–500MB |
| `gitlab_kas['enable']` | `false` | 不用 K8s agent |
| `usage_ping_enabled` | `false` | |

**不要写**：`grafana['enable']`、`gitlab_rails['sentry_enabled']`（19.3.1 无此键，写了 reconfigure 直接 FATAL）。

> 完整调优前后的实测内存数字见 §9「实测记录」。

---

## 7. 运维对照速查

| 操作 | PVE 方案 | WSL2 方案 |
|---|---|---|
| 启动平台 | `VBoxManage startvm pve` → 等 PVE → 起 VM×2 | `devops-start.cmd` |
| 停止平台 | 优雅关机脚本 + watchdog | `devops-stop.cmd` |
| 进入 shell | `pve_sh.py`（paramiko:2200） | `wsl.exe -d Ubuntu` |
| 看服务状态 | 各 VM 内 `service gitlab status` | `docker compose ps` / `gitlab-ctl status` |
| GitLab 地址 | `http://192.168.77.10` | `http://gitlab.local:8080` |
| n8n 地址 | `http://192.168.77.11:5678` | `http://n8n.local:5678` |
| Registry | `192.168.77.10:5000` | `gitlab.local:5050` |
| 看日志 | VM 内 syslog / pkg 日志 | `docker compose logs -f <svc>` |
| 改 GitLab 配置 | 手工改 FreeBSD 配置 | 改 `gitlab.rb` → `gitlab-ctl reconfigure` |
| 备份 | VM 快照 / OVA | `gitlab-backup` + `pg_dump` + `.env` |
| 全量重建 | 导入 OVA | 重装 distro + `docker compose up` |

---

## 8. 遗留 / 未闭环

| # | 项 | 状态 |
|---|---|---|
| 1 | AstrologAsStar 推到新 GitLab 并跑通 CI | ⏳ 待办（验证 localhost 陷阱修复的端到端证据） |
| 2 | 9 个 n8n 工作流导入新实例 | ⏳ **JSON 侧已改造完成**（58 处写死端点 → 占位符），待 n8n owner 账号 + 新 API Key |
| 3 | n8n owner 账号注册 + API Key 重新生成 | ⏳ 需人工在 UI 完成（`n8n_api_key.txt` 是**实例绑定**的，旧的无效） |
| 4 | 备份闭环（P1-6） | ⏳ 未做 |
| 5 | Docker Desktop 遗留 40GB 回收（P1-7） | ⏳ 未做，需确认无需要的镜像/卷 |
| 6 | 极狐 JH 镜像 vs 既有 CE 工具链对表（glab 版本、PAT scope、API 路径） | ⏳ 未做 |
| 7 | PVE 相关技能与文档归档 | ⏳ `vagrant-virtualbox-ops` / `pve-in-vbox-ova-import` 等已标为「历史」 |

---

## 9. 实测记录

> 本节数字为**实测值**，非估算。测量口径见备注。

### 9.1 调优前（`memory=8GB / processors=6`，GitLab 默认配置）

| 项 | 实测 | 备注 |
|---|---|---|
| 宿主 `vmmemWSL` WorkingSet | 7710 MB | `Get-Process` |
| 宿主可用内存 | 224 MB | 16GB 总量 |
| GitLab 容器 RSS | 4600 MB | 其中 sidekiq `-c 20` ≈1400MB、puma 3×≈1300MB、gitaly ≈330MB |
| VM `MemTotal` | 8132732 kB（≈7.76GiB） | `/proc/meminfo` |

### 9.2 调优后（`memory=7GB / processors=4 / dropCache`，`sidekiq['concurrency']=5`，监控全关）

**已实测确认生效**（不是"配了"，是"验了"）：

| 项 | 实测 | 证据 |
|---|---|---|
| `sidekiq-cluster -c 5` | ✅ | `ps` 显示 `sidekiq-cluster ... -c 5`，`[0 of 5 busy]` |
| puma worker 数 | ✅ **2 个** | `puma: cluster worker 0 / worker 1`（原为 6） |
| 监控全家桶 | ✅ 全关 | 容器内 `/opt/gitlab/service` **只剩 10 个**：gitaly / workhorse / logrotate / nginx / postgresql / puma / redis / registry / sidekiq / sshd（prometheus / alertmanager / 4 个 exporter / gitlab-kas **全部消失**） |
| swap | ✅ 0 使用 | `Swap: 4096 total, 0 used` |

**内存数字对照**：

| 项 | 调优前（8GB） | 调优后（7GB） | 变化 |
|---|---|---|---|
| VM `MemTotal` | 8132732 kB（≈7942 MB） | **6934 MB** | **−1008 MB** |
| VM `MemUsed` | —— | 4683 MB | —— |
| VM 不可回收底板 `anon` | —— | **4130 MB** | —— |
| 宿主 `vmmemWSL` WorkingSet | 7710 MB | 7075 MB → 回收后 **6265 MB** | **−1445 MB** |
| 宿主可用内存 | 224 MB | 480 MB → 回收后 **1097 MB** | **+873 MB** |
| `docker stats` gitlab | 4.6 GB | 4.44 GB | −0.16 GB |
| GitLab 冷启动耗时 | —— | ≈10 分钟（服务 uptime 603s） | —— |

**容器匿名内存（cgroup `anon`，比 `docker stats` 准确 —— 后者把页缓存也算进去）**：

| 容器 | `anon` | `file`（可回收缓存） |
|---|---|---|
| gitlab | **3643.7 MB** | 920.5 MB |
| n8n | 321.9 MB | 230.4 MB |
| gitlab-runner | 15.2 MB | 72.1 MB |
| n8n-postgres | 6.3 MB | 49.5 MB |
| **合计** | **3987.1 MB** | 1272.5 MB |

**页缓存回收能力实测**（验证 `autoMemoryReclaim=dropCache` 确实能还内存）：

```
[before] Mem: 6934  4762 used   99 free  2369 buff/cache
[after ] Mem: 6934  4683 used 1646 free   862 buff/cache     ← echo 3 > drop_caches
         宿主 vmmemWSL WS: 7074.5 → 6264.7 MB
         宿主可用内存   :  480.2 → 1097.4 MB
         anon           :  4130.6 MB（纹丝不动 ⇒ 证明释放的纯是页缓存）
```

### 9.3 ⚠️ 一处需要订正的早期判断

审计期我判断「**sidekiq `-c 20` ≈ 1.4GB，是最大可回收块**」，**这个归因是错的**：

| | 调优前 `-c 20` | 调优后 `-c 5` |
|---|---|---|
| sidekiq RSS | ≈1.4 GB | **1,458,552 kB（≈1.39 GB）—— 没有变化** |

⇒ sidekiq 那 1.4GB 是 **Rails 应用 boot 的固有开销**（加载整个 gitlab-rails 代码库），
**不是线程栈**。空载时 20 个线程 vs 5 个线程的 RSS 差异可以忽略
（Ruby 线程栈按需增长，无作业时几乎不占 RSS）。

真正省下内存的是 **puma worker 6→2**（每个 worker 独立 ~150–300MB 唯一页）
+ **监控全家桶关闭**。`sidekiq['concurrency']=5` 仍然值得保留（省 15 条 PG 连接、
降低堆竞争），但**不要指望它省内存**。

### 9.4 还能再压吗？

> ⚠️ **重要实测补充：7GB 在 CI 运行时是紧的。** 空载稳态 VM `used` 约 4.68GB，但
> **一旦跑流水线**（作业容器 + pipeline 处理），实测涨到 **5.93GB、available 仅剩 ~1.0GB**，
> gitlab 容器从 4.44GB 涨到 5.09GB。页缓存回收后回落（`free` 127→618MB）。
> ⇒ 7GB 是「空载舒适、CI 时贴顶」，再往下降会直接撞上 CI 峰值。

| 手段 | 预估收益 | 代价 | 建议 |
|---|---|---|---|
| `puma['worker_processes']` 2→1 | ~150–300 MB | 单 worker，请求并发下降（单用户可接受） | 可选 |
| `memory` 7GB→6.5GB | 强迫更早回收 | **CI 作业容器也要吃内存**，实测 CI 峰值已 5.93GB ⇒ 余量被压太薄，OOM 风险高 | ❌ **不建议** |
| 回收 Docker Desktop 遗留 40GB vhdx | 省 C: 空间，不省内存 | 无 | ✅ 建议做 |
| 不用时 `devops-stop.cmd` | **释放全部 ~6.6GB 宿主内存** | 下次启动等 ~10 分钟 | ✅ **主要手段** |
| CI 跑完后触发一次页缓存回收 | 回收 ~0.5–1.5GB | 无（`dropCache` 本应自动做） | ℹ️ 观察即可 |

> 最后一条才是重点：这台机器是 16GB，其中 WorkBuddy 自身就占 ~3.1GB。
> **"手动启停"这个决策本身就是最大的内存优化** —— 不用时平台占用为零。

### 9.5 功能验收

| 验收项 | 结果 |
|---|---|
| 5 个容器启动 | ✅ gitlab(healthy) / gitlab-runner / n8n / n8n-postgres(healthy) / 内置 registry |
| 宿主端口监听 | ✅ 8080 / 5050 / 5678 / 8929 |
| Runner 能拉作业 | ✅ 向 `gitlab.local:8080` 请求作业成功（**证明 localhost 陷阱已修**） |
| `gitlab-ctl status` | ✅ 10 个组件全 `run` |
| 手动停止释放资源 | ✅ `docker compose stop` + `wsl --shutdown` 后端口全释放、`vmmemWSL` 进程消失 |

---

## 10. 结论

| 问题 | 答案 |
|---|---|
| 换 WSL2 值得吗？ | **值得**。层数 5→2、数据从 USB 搬到 NVMe、GitLab 形态从非主流 pkg 变成主流 omnibus。 |
| 换来的是"更省心"吗？ | **不是**。换来的是"更少的层 + 更可控的资源"，但需要一次性补上 P0-1~P0-5 五个坑。 |
| 现在的稳定性比 PVE 好吗？ | **在"手动启停 + 已修 P0"的前提下，是**。但**前提不能省** —— 不修 P0 的裸 WSL2 比 PVE 还差。 |
| 还需不需要 PVE？ | **不需要**，且 `hypervisorlaunchtype=auto` 已让 PVE 嵌套 KVM 永久失效。旧栈仅作数据来源参考。 |
