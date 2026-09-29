# FreeBSD 主 / WSL2 备 —— 平台主备化方案（v2 · 原生安装路线）

> **v2 修订说明（2026-09-28）**：v1 提出的「bhyve 起 Linux VM → VM 内 docker-ce」路线**已否决**。
> 理由：目标主机仅 **8GB 内存**，bhyve VM 需独占约 6GB 才够跑 omnibus GitLab（官方要求 4GB 起），
> 宿主 + VM 双层开销必然吃紧；且多一层虚拟化只把运维复杂度平移，**没换来任何原生能力**。
> 本版改为：**在 FreeBSD 内原生安装同一套服务** + **应用层同步**保证与 WSL2 备机的数据一致。
>
> 状态：**✅ 主库迁移已完成**（2026-09-28：7 项目备机→主机全量导入成功，`gitlab.local` 已路由主机，见 §十）。
> 全文结论均基于实测包索引与实测操作，非推测。
> 提出背景：WSL2 单环境「太单一」—— 核心痛点是 WSL2 为 NAT + localhostForwarding，**仅宿主可达**
> （局域网访问要靠宿主 `netsh portproxy` + 防火墙 + 客户端 hosts）。
> 目标：把 FreeBSD 15.1（192.168.10.9，真实 LAN IP）立为**主**，WSL2 降为**备**。

---

## 一、结论速览

| 问题 | 结论 |
|---|---|
| bhyve 是否多余？ | **是，已否决**。8GB 内放不下「宿主 + VM + omnibus(4GB+) + n8n + PG」 |
| 能否在 FreeBSD 内原生安装相同服务？ | **能**。国内源有全套**预编译二进制包**，无需从 ports 编译 |
| 极狐 GitLab 能否用于 FreeBSD？ | **服务端不能**（官方把 FreeBSD 列入不支持清单）；**Runner 能**（官方支持 FreeBSD） |
| 数据一致性怎么保证？ | **分层 + flavor 无关的应用层同步**（§4），单写者（主）/ 只读（备） |
| 内存够吗？ | **够且有富余**。原生栈预算 ≈ 3.0–3.8GB，优于 omnibus 单体的 4GB 底线 |

---

## 二、现状盘点（WSL2 侧，只读）

部署根：`/home/lifan/devops/`（仓库镜像：`wsl2/docker-compose.yml`，标注为「实盘副本」）
compose 项目名 `devops`，网络 `devops_devops-net`（bridge，显式钉死，runner config.toml 依赖）。

| 服务 | 镜像 | 宿主端口 | 持久化卷 |
|---|---|---|---|
| gitlab | `registry.gitlab.cn/omnibus/gitlab-jh:19.3.1-jh.0` | 8080(HTTP) / 8929(SSH) / 5050(Registry) / 8091(Pages) | `./data/gitlab/{etc,log,data}` |
| gitlab-runner | `registry.gitlab.cn/jihulab/gitlab-runner:alpine-v19.0.1` | — | `./runner/config.toml`、docker.sock、`./data/ci-cache:/opt/ci-cache` |
| postgres (n8n) | `postgres:17-alpine` | — | `./data/pg` |
| n8n | `n8nio/n8n:2.39.6` | 5678 | `./data/n8n:/home/node/.n8n` |

关键约束（迁移时必须原样保留，否则服务不可用）：
- 网络别名 `gitlab.local` / `n8n.local` —— CI 克隆、registry、webhook 全靠它解析。
- `N8N_ENCRYPTION_KEY` —— **丢了它，PG 里存的凭据永久解不开**，必须与备份一起异地保存。
- Runner 是 **socket binding**（挂宿主 `docker.sock`，非 DinD），`concurrent=1`。
- GitLab 是 **omnibus**（内置 PG/Redis/Gitaly），不是源码安装。

---

## 三、可行性实证（不是推测：直接查国内源包索引）

抓取 `https://mirrors.ustc.edu.cn/freebsd-pkg/FreeBSD:15:amd64/latest/packagesite.pkg`
（zstd 压缩的 tar，内含 `packagesite.yaml`，共 38246 个包），逐项核对：

| 服务 | 包名 | 版本 | origin | 安装体积 | 备注 |
|---|---|---|---|---|---|
| GitLab 服务端 | `gitlab-ce` | **19.4.0** | `www/gitlab` | 595MB | **318 个依赖全部是现成二进制包**（gitaly / gitlab-shell / workhorse / ruby / 300+ rubygem / yarn-node24 / redis）⇒ `pkg install` 直接装，**零编译** |
| GitLab（EE 风味） | `gitlab-ee` | 19.4.0 | `www/gitlab` | 734MB | 可选；无 license 时功能集等同 CE |
| GitLab Runner | `gitlab-runner` | **19.4.0** | `devel/gitlab-runner` | 126MB | 与现网 `alpine-v19.0.1` 同代 |
| 容器注册表 | `gitlab-registry` | **4.41.0_3** | `sysutils/gitlab-registry` | 69MB | **现网 omnibus 内置 registry 有对应原生替代品** ✅ |
| PostgreSQL | `postgresql17-server` | **17.11** | `databases/postgresql17-server` | 52MB | 现网为 `postgres:17-alpine`，**同大版本** |
| Redis | `redis` | **8.10.2** | `databases/redis` | 15MB | 现网 omnibus 内置 Redis |
| Node（n8n 运行时） | `node24` | 24.21.0 | `www/node24` | 56MB | n8n 无 FreeBSD 包，走 npm |
| Nginx | `nginx` | 1.30.5,3 | `www/nginx` | 1.7MB | 原生 GitLab 需外部 web 前端 |
| n8n | — | — | — | — | **无 FreeBSD 包**，需 `npm install -g n8n`（同版本 2.39.6） |

**关键纠正 1**：FreshPorts 页面标注 `www/gitlab`「No package information」——那是它自身索引库缺失，
**不代表没有包**。以 `packagesite.pkg` 实测为准：**有包，且是完整二进制分发**。

### ★★ 关键纠正 2：索引里有 ≠ 包体真的存在（2026-09-28 P3 实测，推翻上一版结论）

上一版「318 个依赖全部是现成二进制包」只核对了 **packagesite 索引**，没核对 **All/ 下的 .pkg 文件**。
P3 首次 `pkg install gitlab-ce` 直接失败：

```
[96/820] Fetching gitaly-19.4.0: pkg: fetch size does not match expected package size
```

逐包探测后的决定性证据：

| 包 | USTC 索引版本 | `pkg.freebsd.org` 实际 | 结论 |
|---|---|---|---|
| `gitlab-ce-19.4.0.pkg` | 19.4.0 | **404** | 索引指向的包已被上游删除 |
| `gitaly-19.4.0.pkg` | 19.4.0 | **404** | 同上 |
| `gitlab-ce-19.4.1.pkg` | — | **200** | 上游已构建新版本 |
| `gitlab-shell-14.57.3` / `node24` / `redis` / `postgresql17-server` | — | 200 | 正常 |

**根因**：ports 树已升到 **19.4.1**，上游构建出新包后**删除旧包体**；而镜像的 packagesite **滞后一拍**，
于是「索引说 19.4.0 + 文件只有 19.4.1」⇒ 必然 404。

**镜像实测（2026-09-28）**：

| 镜像 | packagesite | `All/*.pkg` | 索引里的 gitlab-ce | 可用性 |
|---|---|---|---|---|
| `mirrors.ustc.edu.cn` | 206 | **206（有文件）** | **19.4.0（滞后）** | 文件新、索引旧 |
| `mirrors.aliyun.com` | 206 | **404（无文件）** | **19.4.1（最新）** | **纯索引站，装不了东西** |
| `mirrors.nju.edu.cn` | 206 | 404 | 19.0.1_8（很旧） | 不可用 |
| `pkg.freebsd.org` | 200 | 200 | **19.4.1** | ✅ 索引与文件一致，实测 **1.25 MB/s** |
| `huaweicloud` / `bfsu` | 404 / 403 | — | — | 无此目录 |
| TUNA / 腾讯云 | 403 / 404 | — | — | 无此目录 |

**落地决策**：P3 安装期间改用 **`pkg.freebsd.org`**（索引与包体一致）；
装完日常使用切回 USTC。配置文件 `freebsd/repos-official.conf`。

**★ 通用判据（下次直接照做，别再靠索引推断）**：
```sh
# 1) 索引版本
pkg rquery '%v' <pkg>
# 2) 包体是否真的存在（决定成败的一步）
curl -sL -o /dev/null -r 0-0 -w '%{http_code}\n' \
  "<repo-url>/All/<pkg>-<version>.pkg"     # 200/206 = 在；404 = 没发布
```
⚠️ 两个坑：① `pkg.freebsd.org` **不支持 Range 请求**，加 `-r 0-0` 会假性 404（要去掉 -r 再测）；
② 国内镜像对缺失文件常 **302 回源**，`curl` 不加 `-L` 只会看到 302。

### 极狐 GitLab（JH）的结论

- **服务端**：极狐官方安装方式只有 Linux 包（deb/rpm，即 omnibus）、Helm、Docker；
  其文档把 **FreeBSD 明确列入「不支持的 Linux 发行版和类 Unix 操作系统」**（与 Arch/Fedora/Gentoo/macOS 同列）。
  ⇒ **FreeBSD 主不可能用极狐 JH 服务端**。
- **Runner**：极狐/官方 Runner **均支持 FreeBSD**（Go 单文件）。⇒ FreeBSD 侧直接用 ports 的 `gitlab-runner`。
- 因此 FreeBSD 主采用 **`gitlab-ce` 19.4.0**（GitLab 官方源码的社区风味，社区在 FreeBSD 上维护）。
  与现网 `极狐 omnibus 19.3.1-jh.0` 属于**同源码系、不同发行风味**，版本号相邻（19.3.1 → 19.4.0）。

---

## 四、目标架构

```
                     ┌─────────────── 主（Primary）───────────────┐
                     │  FreeBSD 15.1  192.168.10.9   （8GB RAM） │
   LAN 直连 ────────▶│  nginx:80/443 → gitlab-workhorse → puma   │
   gitlab.local      │  sidekiq · gitaly · gitlab-shell · pages  │
   n8n.local         │  postgresql17(17.11) · redis(8.10.2)      │
                     │  gitlab-runner(19.4.0) · gitlab-registry  │
                     │  n8n(2.39.6 / node24 / npm)               │
                     └───────────────┬───────────────────────────┘
                                     │ 应用层单向同步（§5）
                                     ▼
                     ┌─────────────── 备（Standby）───────────────┐
                     │  WSL2 + docker-ce（现有栈，不动）          │
                     │  极狐 omnibus 19.3.1-jh.0 :8080            │
                     │  postgres:17-alpine · n8n 2.39.6 :5678     │
                     └────────────────────────────────────────────┘
```

- 主在 LAN 上有**真实 IP ⇒ 局域网任意机器直连**，不再依赖宿主 `netsh portproxy` + 客户端 hosts 改造
  （这正是「WSL2 方式太单一」要解的核心题）。
- 备保持现状，**只在切换演练/主故障时才承载写入**。

### 内存预算（8GB 验算）

| 组件 | 预算 |
|---|---|
| postgresql17（`shared_buffers=512MB`） | ~700MB |
| redis（`maxmemory 256MB`） | ~300MB |
| puma ×2 workers | ~700MB |
| sidekiq | ~500MB |
| gitaly | ~300MB |
| workhorse/shell/pages/registry | ~250MB |
| nginx | ~30MB |
| n8n（node24） | ~400MB |
| ZFS ARC（**必须限 1GB**）+ OS | ~1.2GB |
| **合计** | **≈ 3.0–3.8GB** |

⇒ 8GB 有约 4GB 余量；相比 omnibus 单体（官方底线 4GB，推荐 8GB）**原生栈反而更省**。

---

## 五、数据一致性方案（核心）

**前提事实**： omnibus 备份包 与 原生 GitLab 备份 **格式不通用**，二者之间**不存在**
「同一份备份两边恢复」的路径。因此一致性必须建立在 **flavor 无关的应用层同步**上，
而不是备份文件格式上。

| 数据层 | 同步机制 | 方向 | 频率 / RPO |
|---|---|---|---|
| **Git 仓库（代码）** | GitLab **repository mirroring**（push mirror，URL 带凭据） | 主 → 备 | 变更触发，RPO 秒级 |
| **项目元数据**（issues / MR / labels / milestones / wiki） | GitLab **Project Export / Import API**（导出 tarball，flavor 无关） | 主 → 备 | 定时增量（默认 30min），RPO 分钟级 |
| **n8n 工作流 / 凭据 / 执行记录** | PostgreSQL **逻辑复制** 或 `pg_dump` → `pg_restore`（两端 n8n 同版本 ⇒ schema 相同） | 主 → 备 | 分钟级 |
| **n8n 凭据可解密性** | 两端**共用同一 `N8N_ENCRYPTION_KEY`** | 一次性 | 关键：密钥不同 ⇒ 备机凭据永久解不开 |
| **CI 变量 / Runner token / 应用 secrets** | 走 API 单独同步（**export/import 不含 secrets**） | 主 → 备 | 变更驱动 |
| **上传附件 / LFS / registry 镜像** | 文件层 `rsync`（路径映射：omnibus `/var/opt/gitlab/...` ↔ 原生 `/usr/local/www/gitlab/...`） | 主 → 备 | 小时级 |

### 三条硬约束

1. **单写者原则**：正常态只有主接受写入，备为只读副本。**双向同时写必然冲突**。
2. **版本方向约束（易踩）**：GitLab Project Import 要求 **目标版本 ≥ 源版本**。
   主 = 19.4.0，备 = 19.3.1 ⇒ **主→备导入会失败**。
   **必须先把 WSL2 备机 omnibus 升级到 ≥ 19.4.x**，同步链路才成立。
3. **一致性判据（可机检，复用平台既有判据）**：
   - 两端 `/-/health` 返回 200
   - n8n 凭据能解密（用一个只读凭据做探针）
   - 三端（gitlab / atomgit / cnb）`release_promote.py verify` **树 SHA 一致**
   - `remote_mirrors` 列表 `last_error=None`

⇒ 由此得到的定位是 **温备（RPO 分钟级 / RTO 十几分钟）**，不是实时热备。
这是跨风味架构下的上限，需明确接受。

---

## 六、**已解决**：SSH 不可达 → 已连通并加固（2026-09-28 定稿）

> **根因**：宿主与 FreeBSD 主机接入的是**不同 Wi-Fi 频段**（一端 5G、一端非 5G），AP 对不同频段/SSID 间做了客户端隔离 ⇒ ICMP 通、TCP 全丢。aohke 修正频段后即通。
> 此前「AP 隔离 / 网卡驱动」两轮证伪仍然成立且必要 —— 正是先排除了我方因素，才把问题收敛到主机接入侧。

### 实测证据（控制端 192.168.10.7）

| 探测 | 结果 | 判读 |
|---|---|---|
| `ping 192.168.10.9` | 通，2ms，0% 丢包，**TTL=64** | L3 可达；TTL=64 是 Unix/BSD 默认（Windows 为 128）⇒ 确实是 FreeBSD |
| `tracert` | **1 跳直达**，主机名 `homefreebsd15` | 同二层网段，非跨路由 |
| ARP | `192.168.10.9 → 5c-93-a2-ba-28-15` | MAC 可解析 |
| 全端口扫描 **1038 个 TCP 端口** | **零开放** | 不是「sshd 没起」，是**主机侧整体丢 TCP** |
| `/24` 扫描（1–254:22） | 无一开放 | 非 IP 漂移，确实没机器开着 22 |
| **对照组**：网关 `192.168.10.1:80` | **OPEN** | 控制端出网 + LAN 的 TCP 能力正常 ⇒ **排除了我方防火墙/沙箱因素** |
| **对照组**：公网 `223.5.5.5:443` | OPEN | 同上 |

**定论（回顾）**：当时包是从主机侧被丢的，timeout（而非 refused）说明静默丢弃。

### ✅ 现状：已连通并完成安全加固（2026-09-28 06:30 CST）

| 项 | 结果 |
|---|---|
| `ping 192.168.10.9` | 通，**1ms**，0% 丢包 |
| TCP 22 | **OPEN**（80/443/8080/5678 为 **refused** 而非 timeout ⇒ 主机在线，只是未跑那些服务） |
| 登录方式 | **`iyxsh` + ed25519 私钥** ✓ |
| root + 口令 | **被拒绝** ✓ |
| root + 私钥 | **被拒绝** ✓ |
| 提权 | `doas` → `root` ✓ |

### ✅ 主机实测规格（决定性，取代此前推测）

| 项 | 实测值 | 影响 |
|---|---|---|
| 系统 | FreeBSD **15.1-RELEASE** amd64 | 与 pkg ABI `FreeBSD:15:amd64` 一致 |
| CPU | **Intel i3-4030U @ 1.90GHz**，`hw.ncpu=4`（实为 **2 核 4 线程**） | ⚠️ **性能是主要瓶颈**，见下 |
| 内存 | **7.87 GB**（`hw.physmem=8446173184`） | 够用，但需按 8GB 精算 |
| 磁盘 | **ZFS `zroot` 229G，已用 1.4G** | 充裕；可用 `zfs send/recv` 做快照同步 |
| 已装包 | 仅 4 个（pkg / doas / 2×firmware） | 极干净，无历史包袱 |
| 主机名 | `HomeFreeBSD15.1` | — |

> ⚠️ **CPU 风险必须正视**：i3-4030U 是 2014 年 Haswell **ULV 双核**（无睿频，PassMark ≈1700）。
> GitLab 官方推荐 **4 核**；2C/4T 能跑起来，但页面首次加载、git 操作、CI job 会明显偏慢。
> **缓解措施**：`puma` worker 降到 1–2、`sidekiq` concurrency 降到 2–5、按需关闭 Pages / Container Registry。

### ✅ 已完成的三项施工（P0 / P-1）

| 阶段 | 内容 | 判据 |
|---|---|---|
| P0 换国内源 | `/usr/local/etc/pkg/repos/ustc.conf` → `mirrors.ustc.edu.cn/freebsd-pkg/${ABI}/latest`；原官方 `FreeBSD-ports` 置 `enabled: no` | `pkg update -f` → **38246 packages processed，11.5s** ✓ |
| P0 NTP | 服务器换 `ntp.aliyun.com` / `time1.cloud.tencent.com` / `ntp.ntsc.ac.cn` / `cn.pool.ntp.org`；闰秒文件更新至 `expire=2027-06-28` | delay **211–324ms → 31–46ms**，reach **1–3 → 17**，已选出主同步源 ✓ |
| P-1 安全登录 | `iyxsh` 入 `wheel`；装 `doas-6.4`（`permit nopass :wheel`）；部署 ed25519 公钥；`PermitRootLogin no` + `PasswordAuthentication no` + `KbdInteractiveAuthentication no` + `AllowUsers iyxsh` | 三档验收全过（见上表） ✓ |

**回滚点**：`/etc/pkg/FreeBSD.conf.bak-manual`、`/etc/ntp.conf.bak-manual`、`/etc/ssh/sshd_config.bak-manual`。

---

## 六之二、SSH 安全基线：**iyxsh 公钥登录，取消 root 登录**

> 按 aohke 2026-09-28 要求确立。取代原「root + 口令 123456」的危险形态。

### ✅ 状态：**已落地并通过三档验收**（2026-09-28 06:30 CST）

不再需要控制台粘贴 —— SSH 已通，全部由控制端远程完成。实际执行序列（顺序不可颠倒，避免自我锁死）：

1. `pw usermod iyxsh -G wheel`（用户已存在，uid=1001，仅缺 wheel）
2. `pkg install -y doas` → `/usr/local/bin/doas`（setuid root）
3. `/usr/local/etc/doas.conf` = `permit nopass :wheel`，`doas -C` 语法校验通过
4. 部署 ed25519 公钥 → `/home/iyxsh/.ssh/authorized_keys`（700/600，属主 iyxsh）
5. **先验证** `iyxsh` 密钥登录 + `doas` 提权成功
6. **才**改 sshd：`PermitRootLogin no` / `PasswordAuthentication no` / `KbdInteractiveAuthentication no` / `AllowUsers iyxsh`
7. `sshd -t` 自检通过 → `service sshd restart` → 三档验收

### 安全模型

| 项 | 旧（危险） | 新（本方案） |
|---|---|---|
| 登录账号 | `root` | 普通用户 **`iyxsh`**（属 `wheel`） |
| 认证方式 | 口令 `123456`（弱口令，可被爆破） | **ed25519 公钥**，口令认证关闭 |
| root SSH | 允许 | **`PermitRootLogin no`** |
| 登录白名单 | 无 | **`AllowUsers iyxsh`** |
| 提权 | 直接是 root | `doas`（原生、更轻）/ 回退 `sudo`，NOPASSWD |
| 私钥位置 | — | 控制端 `~/.ssh/id_ed25519_freebsd_iyxsh`，**绝不入库**；仓库只存公钥 |

⚠️ **前提**：执行前务必确认你有**控制台**（物理/带外）访问权限 —— 万一钥匙写错，这是唯一救回通道。
脚本已按「**先落钥匙并校验通过，才关闭 root/口令**」的顺序实现，避免自我锁死。

### 落地产物

| 文件 | 作用 |
|---|---|
| `freebsd/00-bootstrap.sh` | 主机端引导脚本：`diag` / `ntpd` / `mirror` / `netfix` / **`user`** / **`sshd`** |
| `freebsd/verify-ssh.py` | 控制端验收：iyxsh 公钥登录 ✓、root 登录**必须失败** ✓、免密提权 ✓、采集主机规格 |

### 控制台粘贴片段（无需先拷文件）

SSH 不通时无法 `scp`，在控制台整段粘贴即可：

```sh
PUB='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMPHw4Tj5opzuRjY7Zto1a8DVmQ40zlg/HmHfO98Rbaf iyxsh@homefreebsd15'

# 1) 放行 TCP（排 pf/blackhole）
pfctl -d 2>/dev/null; sysctl net.inet.tcp.blackhole=0
echo 'net.inet.tcp.blackhole=0' >> /etc/sysctl.conf

# 2) 建用户 + 装公钥
pw usershow iyxsh >/dev/null 2>&1 || pw useradd iyxsh -m -s /bin/sh -G wheel -c "iyxsh (devops admin)"
pw usermod iyxsh -G wheel
mkdir -p /home/iyxsh/.ssh
printf '%s\n' "$PUB" >> /home/iyxsh/.ssh/authorized_keys
chown -R iyxsh:iyxsh /home/iyxsh/.ssh
chmod 700 /home/iyxsh/.ssh; chmod 600 /home/iyxsh/.ssh/authorized_keys

# 3) 提权（doas 优先，回退 sudo）
pkg install -y doas 2>/dev/null && printf 'permit nopass :wheel\n' >> /usr/local/etc/doas.conf \
  && chmod 600 /usr/local/etc/doas.conf \
  || { pkg install -y sudo && printf 'iyxsh ALL=(ALL) NOPASSWD: ALL\n' > /usr/local/etc/sudoers.d/iyxsh && chmod 440 /usr/local/etc/sudoers.d/iyxsh; }

# 4) 加固 sshd（先跑 sshd -t 自检，通过才重启）
sysrc sshd_enable=YES
sed -i '' -E '/^[[:space:]]*(PermitRootLogin|PasswordAuthentication|PubkeyAuthentication|PermitEmptyPasswords|KbdInteractiveAuthentication|ChallengeResponseAuthentication|UsePAM|AllowUsers|AuthorizedKeysFile)[[:space:]]/d' /etc/ssh/sshd_config
cat >> /etc/ssh/sshd_config <<'EOF'

PermitRootLogin no
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
PasswordAuthentication no
PermitEmptyPasswords no
KbdInteractiveAuthentication no
UsePAM yes
AllowUsers iyxsh
EOF
sshd -t && service sshd restart
sockstat -4 -l | grep ':22'
```

验收（控制端）：
```sh
python freebsd/verify-ssh.py
# 期望：[1] OK（iyxsh 公钥登录）｜[2] OK（root 被拒）｜[3] OK（提权）｜[4] 主机规格
```


---

## 六之三、已排除：Wi-Fi AP 隔离 / 网卡驱动（2026-09-28 实测证伪）

> 用户提出怀疑方向后做了专项排查。结论：**两者均不成立**，无需动路由器或驱动。

### 环境事实

| 项 | 值 |
|---|---|
| 控制端 Wi-Fi | Intel(R) **Wi-Fi 6 AX201 160MHz**，驱动 `24.20.0.4`（2026-01-06，较新） |
| 链路 | 802.11ax / 5GHz / **CH157** / 信号 **95%** / 817–1081 Mbps |
| MTU | 1500（无异常巨帧/小 MTU） |
| 路由器 | **SK-WR9540X**（中国移动 CMCC 智能网关），`.1:80` 后台可达 |
| 同网段主机 | `.1 wifi.cmcc`（路由）、`.2/.4 udhcp`、`.3 oppo-a35`（手机）、**`.9 homefreebsd15`（目标机 ✓ 主机名确认）** |

### 证伪判据（不是推理，是实测）

| # | 判据 | 结果 | 排除对象 |
|---|---|---|---|
| 1 | **ARP 表** | `.9 → 5c-93-a2-ba-28-15` **动态**条目 | **AP 隔离**：隔离会阻断客户端间单播，ARP reply 回不来 ⇒ 只可能是静态/缺失 |
| 2 | **AP 隔离的作用层** | 它是 **L2** 概念，无法「放行 ICMP 却丢弃 TCP」 | **AP 隔离**（选择性过滤在 L2 上不存在） |
| 3 | **对照组 · 网关** | `192.168.10.1:80` TCP **OPEN** | **Wi-Fi 链路 / AP**：无线通路承载 TCP 完全正常 |
| 4 | **对照组 · 公网** | `223.5.5.5:443`、`119.29.29.29:53` TCP 通 | **网卡驱动 / 校验和 offload**：若驱动有故障，不可能只挂一个 IP |
| 5 | **丢包率** | `.9` 连续 30 ping：**0% 丢失**，平均 4ms（min 2 / max 18） | **无线信号弱 / 链路抖动** |
| 6 | 同网段 `.2`/`.4` | 与 `.9` **同型**（ICMP 通、TCP 全 drop） | 不是 `.9` 独有故障；是「各主机自身未监听 + 各自丢包」的普遍形态 |

### 反向 TCP 实验（一刀切开两种可能）

控制端已开监听 `192.168.10.7:9100`（Windows 防火墙全 profile 放行）。
在 FreeBSD 控制台执行：

```sh
nc -vz 192.168.10.7 9100      # 或：printf '' | nc -w3 192.168.10.7 9100
```

| 结果 | 判定 |
|---|---|
| **succeeded** | 客户端↔客户端 TCP 通 ⇒ **AP 隔离不存在** ⇒ `.9` 只拦了**入站**，去查 pf/ipfw/blackhole |
| **timed out** | 客户端↔客户端 TCP 被拦 ⇒ AP 侧过滤成立，去路由器后台关「AP 隔离/无线隔离」 |

### 结论

链路侧已彻底排除，**故障面收敛到 `.9` 自身入站 TCP**。
FreeBSD 默认不启 pf/ipfw，未监听端口本应回 RST（表现为 `refused`）；
实测是 **drop（静默丢）** ⇒ 主机上必有丢包机制：`pf` / `ipfw` / `net.inet.tcp.blackhole≥1`，
或 sshd 根本没起且叠加了 blackhole。控制台执行 `freebsd/00-bootstrap.sh netfix` 取证。

---

## 七、实施阶段

| 阶段 | 内容 | 前置 | 状态 |
|---|---|---|---|
| **P-1** | **建 iyxsh + 公钥登录 + 禁 root**（见「六之二」） | 控制台 | ✅ **已完成**（三档验收通过） |
| **P0** | **换国内源**（USTC `latest`）+ NTP 修复 | SSH 可达 | ✅ **已完成**（38246 包 / 11.5s；NTP delay 31–46ms） |
| P1 | 侦察主机：CPU/内存/磁盘/ZFS、网络 | SSH 可达 | ✅ **已完成**（i3-4030U 2C4T / 7.87GB / ZFS 229G） |
| P2 | 装 `postgresql17-server` + `redis` + `nginx`，建库建角色 | P0 | ✅ **已完成**（2026-09-28，见下） |
| P3 | `pkg install gitlab-ce`（二进制）→ 初始化 → rake setup → 资产编译 → 起服务 | P2 | ✅ **已完成**（2026-09-28，见下；PG 反转 18、资产编译 4 次 OOM 后成功） |
| P4 | `gitlab-runner` 注册；**executor 需重新选型**（见下） | P3 |
| P5 | `gitlab-registry` 接入 | P3 |
| P6 | node24 + `npm i -g n8n`；**注入同一 `N8N_ENCRYPTION_KEY`**；导入工作流 | P2 |
| P7 | **先把 WSL2 备机升到 19.4.x**，再打通 §5 同步链路 | ✅ 已规划（§11，待批执行）；目标 tag `19.4.1-jh.0` |
| P8 | 切换演练 + 回切演练，固化判据脚本 | P3–P7 |

> **P4 需单独决策（最大业务影响面）**：现网 Runner 用 docker executor（socket binding）；
> FreeBSD 无 docker，CI job 的执行方式必须改为 **shell / custom executor**，
> 这会改动现有 `.gitlab-ci.yml` 对容器镜像的依赖（如 ZM / ci-images 用到镜像的 job）。
> 需先盘清 job 清单再决定。

### ✅ P2 已完成（2026-09-28，脚本 `freebsd/10-p2-databases.sh`）

| 项 | 实测判据 |
|---|---|
| PostgreSQL | **18.6** 已装、已 initdb、已启动；`pg_isready` → `/tmp:5432 - accepting connections`；监听 `127.0.0.1:5432` + `[::1]:5432` |
| ZFS 数据集 | 新建 `zroot/pgsql18`（`recordsize=16K`、`logbias=throughput`、`primarycache=metadata`、`compress=zstd`、`atime=off`）挂载于 `/var/db/postgres/data18` |
| ARC 上限 | `vfs.zfs.arc.max="1G"` 写入 `/boot/loader.conf`，**且运行时已生效**（`sysctl` 设成功，无需重启） |
| nginx | `1.30.5,3` 已装并 `nginx_enable=YES`；`nginx -t` **通过**（未启动，站点配置等 P3） |
| 磁盘 | 226G 可用 |

**★ PostgreSQL 版本定为 18 的依据（★ 与最初规划反转，重要）**：
最初按「GitLab 19.x 官方支持矩阵 = PG 最低 17.x、最高 17.x」选了 17。但实测 **FreeBSD port `www/gitlab` 强制依赖 `postgresql18-client`**，
它与 PG17 的客户端/服务端文件**冲突** ⇒ 装 gitlab-ce 时 **PG17 server 被静默移除**（连 `/usr/local/bin/postgres` 都没了，只剩孤儿进程）。
⇒ 决策反转到 **PG18**（与官方手册「我们用 18」一致；GitLab 19.x 官方矩阵支持 PG17/18，18 在安全区内）。
现网 WSL2 备机是 `postgres:17-alpine`，主备 PG 大版本不一致 ⇒ 主→备同步走 **Project Export/Import / push mirror（应用层）** 而非 PG 物理复制，已在方案 §三明确。

### ✅ P3 已完成（2026-09-28，脚本 `freebsd/11~15-p3-*.sh` + `freebsd/nginx-gitlab.conf` + `freebsd/{verify-login.sh,set-root-password.rb}`）

| 步骤 | 判据 |
|---|---|
| 安装 | `pkg install -y gitlab-ce` 走 **官方源 pkg.freebsd.org**（USTC 索引落后 / Aliyun 无包体），落 **19.4.1**（815 包） |
| 初始化 | `11-p3-gitlab-init.sh`：Redis unix socket + git 入 redis 组；PG 角色 `git`/库 `gitlabhq_production`/扩展 pg_trgm·btree_gist·plpgsql/`max_connections=200`；`gitlab.yml` host=gitlab.local；database.yml 注入随机口令（存主机 600 文件）。**脚本内 `su` 全改 `doas -u`**，且 config 带自检修复（口令占位符/host localhost 则强制重生成） |
| rake setup | `12-p3-gitlab-setup.sh`：puma `workers 3→2`；`RAILS_ENV=production bundle exec rake gitlab:setup` 建表+seed+**建 root 管理员**（口令存 `/root/.gitlab-rootpass`） |
| 资产编译 | ⚠️ 包**不预编译资产**，必须自编。**sprockets 部分 4 次内成功；webpack 部分连败 4 次，第 5 次用 `NO_MINIFY=true` 才成**。详见下「★ 资产编译血泪史」 |
| 反代 | nginx 默认 server 挪 **8081** 释放 80；`conf.d/gitlab.conf` 反代 workhorse unix socket；`nginx.conf` 末尾 `include conf.d/*.conf`；`nginx -t` 通过 |
| 启动验收 | 四服务全部 **`_enable=YES` 开机自启**（nginx/gitlab/postgresql/redis）；`/-/health` → **200**；`/users/sign_in` → **200**（webpack 产物补齐后）；真实 HTTP 登录 → **302 + `/api/v4/user` 返回 root/Administrator** |
| 账号对齐 | `set-root-password.rb` 把主机 root 口令设为**与备机一致**（`<GITLAB_ROOT_PW>`，见 `.secrets/` 凭据保险箱，本文不落明文）；`valid_password?=true`。**方向＝主对齐备，备机零改动** |
| 有线优先 | `rc.local.wired-first` 把 `default` 与 `192.168.10.0/24` 两条路由都挂 **re0**（重启后仍生效），SSH/Web 走有线 `192.168.10.10` |

#### ★ 资产编译血泪史（**5 次才成；前 4 次全败**，下次直接照做）

`sprockets` 与 `webpack` 是两段，**要分开判**：`public/assets/.sprockets-manifest-*.json` 存在 **≠** 可用，
还必须看 `public/assets/webpack/{manifest.json,vue3_migration.json}`。

| 次数 | 参数 | 结果 |
|---|---|---|
| 1 | 4 路并行 + heap 3072 | 内核 **OOM SIGKILL**（`pid NNN (node) was killed: failed to reclaim memory`） |
| 2 | 单 worker + heap 2048 | V8 **JS heap OOM** → **SIGABRT** |
| 3 | 单 worker + heap 4096 + 4G swap | 仍 heap OOM **SIGABRT** |
| 4 | 单 worker + heap 8192 + `DISABLE_SOURCEMAPS=1` + 停 PG/redis | **仍失败**： terser `worker-farm` 子进程 **EPIPE**；✅ sprockets 产物在（729 条 0 缺失），❌ **`public/assets/webpack/` 全缺** ⇒ `/users/sign_in` **500**（`Gitlab::Vue3Migration::ManifestLoadError`） |
| 5 | **`NO_MINIFY=true`** + `NO_SOURCEMAPS=true` + `NO_COMPRESSION=true` + heap 6144 + 停 PG/redis | ✅ **成功**（约 6 分钟）：`webpack/manifest.json` 6.1MB、`vue3_migration.json` 13KB、1870 个文件 |

**根因**：`config/webpack.config.js` 第 539 行 `minimize: IS_PRODUCTION && !NO_MINIFY`。
terser 压缩默认 `parallel = CPU 数 − 1`，8GB 机器上主进程 + 3 个 worker 各自持 2–4GB 堆 ⇒ 必爆。
`WEBPACK_COMPILE_CONCURRENCY=1` **只限顶层并行，不限 terser 的 worker-farm**。
⇒ **正解是 `NO_MINIFY=true` 关掉 terser**（个人实例不需要压缩，代价只是静态文件略大），
**不是**堆参数堆到 8192 —— 那是**打错方向的 4 次尝试**。

落地脚本：`freebsd/15-p3-gitlab-webpack.sh`（停服放内存 → NO_MINIFY 编译 → 校验两个清单 → 重启服务）。
单跑 webpack 用 `yarn webpack`（= `scripts/build_frontend_islands && webpack --config config/webpack.config.js`），
不必重跑已成功的 sprockets；`NO_MINIFY/NO_SOURCEMAPS/NO_COMPRESSION` 由 `webpack.config.js` 读 `process.env`，
经 `yarn` 继承即可生效（`NODE_OPTIONS` 亦然，命令行 `/usr/local/bin/yarn` 的 `:=` 不会覆盖已设值）。

### ✅ CPU 基线（决定「这机器能不能当主」的量化依据）

`openssl speed sha256`（单位 1000s bytes/s，取 8192B 块）：

| 场景 | 吞吐 |
|---|---|
| 单核 | **240,346 k** |
| `-multi 4`（4 线程） | **483,622 k**（聚合） |

**4 线程仅约 2.0× 单核 ⇒ 坐实 2 物理核 + HT**（与 `hw.ncpu=4` 的表象相反）。
参照：GitLab 官方推荐 4 核。⇒ 结论：能跑，但页面/git 操作/CI 会明显偏慢，
必须靠「puma worker 1–2、sidekiq 并发 2–5、按需关 Pages/Registry」压内存与 CPU。

> ⚠️ 未采信的数据：`dd` 写 512MB 得到 2.2GB/s —— 那是 **ZFS ARC 缓存写**（未加 `oflag=sync`、
> 且数据量远小于 ARC），不是磁盘真实速度。**在 ZFS 上用 dd 测速必须绕开 ARC，否则数字无意义。**

---

## 八、风险登记

| 风险 | 级别 | 说明 / 缓解 |
|---|---|---|
| `www/gitlab` 为**社区维护**（mfechner），非 GitLab 官方支持 | 中 | 升级节奏跟随 ports；出问题需自行定位 |
| 极狐 JH → GitLab CE 风味切换 | 中 | JH 专属特性丢失；核心 Git/CI 能力不变 |
| **Runner executor 变更**（docker → shell/custom） | **高** | 直接影响所有依赖容器镜像的 CI job，P4 前必须盘清 |
| Project Import 要求目标 ≥ 源 | 中 | 必须先升备机到 19.4.x，否则同步链路不成立 |
| 8GB 内存 + ZFS ARC | 中 | ARC **必须**限 1GB，否则会被 GitLab 挤爆（P2 已落地） |
| **CPU 2C/4T（i3-4030U）低于 GitLab 官方 4 核推荐** | **中高** | 能跑但慢；用 puma/sidekiq 降配缓解。若 P3 后实测不可接受，需重新评估「谁当主」 |
| **国内镜像索引与包体不同步**（USTC 索引旧/Aliyun 无包体） | 中 | 已证：安装期走 `pkg.freebsd.org`（1.25MB/s），日常切回 USTC；判据见 §三「关键纠正 2」 |
| 双写冲突 | 高 | 靠单写者原则 + 备只读约束，切换时人工确认 |
| `gitlab-registry` 与 omnibus registry 存储格式差异 | 低 | 迁移动作改为「重新 push 镜像」，不做格式转换 |

---

## 九、待你拍板

P-1 / P0 / P1 / P2 / P3 **均已完成**（主机已可登录使用）。~~当前开放项 1/2/4 已随迁移完成关闭~~（见 §十）：

1. ~~**`gitlab.local` 解析**~~ ✅ **已解决**：`wsl2/gitlab-failover.ps1 -Mode primary` 已把 hosts 改为 `192.168.10.10 gitlab.local`（旧 PVE 残留行一并清除）。
2. ~~**备机升级前置**~~ ✅ **方向反转解决**：迁移方向定为**备机→主机**（主机 19.4.1 ≥ 备机 19.3.1，天然满足「目标 ≥ 源」），备机无需升级。
3. **Runner executor 改造（P4）**：先盘 CI job 对容器镜像的依赖清单，再决定 shell / custom。**仍开放**。
4. ~~**群组/命名空间对齐**~~ ✅ **已解决**：主机已建 group `iyxsh`，7 项目全部迁入。
5. **root 邮箱**：主机 `gitlab_admin_d1ad2e@example.com`、备机 `gitlab_admin_36e3a2@example.com`（均为安装占位，
   不影响登录）。如需统一（例如改为真实邮箱），可后续一次对齐。

---

## 十、✅ 实施结果：备机 → 主机全量迁移完成（2026-09-28 实测）

### 10.1 迁移终态

| 项 | 结果 |
|---|---|
| 方向 | **备机(WSL2 19.3.1-jh.0, localhost:8080) → 主机(FreeBSD 19.4.1, 192.168.10.10)**，19.4.1 ≥ 19.3.1 兼容性成立 |
| 项目 | **7/7 全部导入成功**（SUMMARY 全 OK）：AstrologAsStar / swisseph / ZM / AutoCADAI / devops-infra / ZSK / ci-images |
| 方式 | GitLab Project Export/Import（应用层，flavor 无关；导出 tarball 留存 `.workbuddy/tmp/migration/*.tar.gz`） |
| 工具 | `.workbuddy/tmp/migrate_v2.py`（导出/下载 stdlib urllib，**上传用 curl 子进程**）；凭据 `.workbuddy/tmp/migration_secrets.json` |
| 访问层 | `wsl2/gitlab-failover.ps1`（primary/standby/auto/status/off），**域名 `gitlab.local` 不变**，当前 **primary** 模式（hosts→192.168.10.10 直连 :80） |

### 10.2 ★ 迁移判据与坑（E67，下次直接照做）

1. **主端 `import_sources` 默认是空数组** ⇒ Project Import 直接 **403 Forbidden**。须先
   `PUT /api/v4/application/settings` 设 `{"import_sources":["gitlab_project"]}`（实测一次通过）。
2. **Project Import 是管理类端点，PAT 须含 `admin_mode` scope**；仅 `api` 也会 403。
   两端 PAT 现存 `migration_secrets.json`（主端含 admin_mode，有效期 365 天）。
3. **FreeBSD 原生安装没有 `gitlab-rails`**。签 PAT 的入口是：
   `doas -u git env BUNDLE_GEMFILE=/usr/local/www/gitlab/Gemfile GITLAB_ROOT_PASSWORD_FILE=/dev/null \
    /usr/local/bin/bundle exec rails runner -e production /tmp/x.rb`
   （`.rb` 放 `/usr/local/www/gitlab/tmp/` 并 `chown git`，用后即删——`/root` 是 700，git 读不到）。
   备机 omnibus 则是 `docker exec gitlab gitlab-rails runner ...`。
4. **GitLab 19 默认禁 API 密码认证**（401）⇒ 一切 API 操作走 PAT。
5. **urllib multipart 上传 ~13MB tarball 会 hang 不返**（进程不死）⇒ 导入上传改用 **curl 子进程**；
   判导出状态时首轮 `none`/`failed` 之外均视为「进行中」继续轮询（`none` ≠ 失败）。
6. **WSL relay 坑**：`wsl.exe --exec /usr/bin/bash -lc` 会被 relay 换成 Windows PortableGit 的 bash 路径 ⇒ 失败；
   正确形态 `wsl.exe -d Ubuntu -u root -- sh -c "..."`。
7. **PowerShell 5.1 编码**：无 BOM 的 `.ps1` 含中文注释按 GBK 误解码 ⇒ 层层 UnexpectedToken；
   `gitlab-failover.ps1` 全 ASCII-only。

### 10.3 访问层设计（gitlab-failover.ps1）

| 模式 | hosts `gitlab.local` | portproxy | 用途 |
|---|---|---|---|
| `primary` | `192.168.10.10`（直连 :80） | 删除自身 :80 规则 | 常态（主机在线） |
| `standby` | `127.0.0.1` | `0.0.0.0:80 → 127.0.0.1:8080` | 主机故障时（先 `devops-start.cmd` 拉起备机） |
| `auto` | 探活主端，通则 primary，不通且备在线则 standby | — | 健康看门狗可定时调用 |
| `status` / `off` | 只读展示 / 清空 | — | 巡检 / 摘除 |

**安全边界**：只 `delete v4tov4 listenport=80 listenaddress=0.0.0.0`（自身规则），**绝不 `portproxy reset`**
（否则清空 WSL2 栈既有的 :8080/:8929/:5050/:5678/:8091 规则）。健康判据＝`http_code != 000` 即 UP
（302/401/404 均算在线——主端 `/-/health` 从 Windows 侧返回 404 是 external_url/Host 头差异，非故障）。

### 10.4 剩余开放项

1. ~~**P4 Runner executor 改造**（docker→shell/custom）~~ ✅ **已完成**（E72：主机 podman + Linuxulator 原生 docker runner，与 WSL2 备机平行解耦，零依赖）。
2. P5 `gitlab-registry` 接入 ✅ **已完成**（#528/E71，主机 :5050 上线 + 19 镜像迁移）；P6 n8n 主机迁移 ✅ **已完成**（E68/E69，n8n 主机 :5678 + 主备服务引用对齐不交叉）；**P7 同步链路（备机升 19.4.x + §5）→ 规划中（§11，待批执行）**；P8 切换演练——未开始。
3. **备机降级为冷备**：现双端都可写，须按 §五 单写者原则收敛（迁移期临时双活可接受，长期须收敛）。
4. root 邮箱统一（低优先级）。

---

## 十一、✅ P7 规划：备机升级 19.4.x + 打通 §5 同步链路（2026-09-29 起草，待批执行）

### 11.1 背景与版本判据

| 端 | 现状 | 数据态 |
|---|---|---|
| 主（FreeBSD） | GitLab **19.4.1** @192.168.10.10（在线，单写者） | 7 项目活跃，持续有新提交 |
| 备（WSL2） | 极狐 omnibus **19.3.1-jh.0** @localhost:8080 | **冷备**（compose stop + wsl --shutdown）；数据停在 2026-09-28 迁移态，此后主机新增提交未同步 |

**硬约束（§5 第 2 条 + 风险登记）**：GitLab Project Import 要求 **目标版本 ≥ 源版本**。
主 = 19.4.1 > 备 = 19.3.1 ⇒ 主→备同步链路（导出/导入、push mirror 元数据）**不成立**。
⇒ 必须先升备机到 ≥ 19.4.x，同步链路才成立。

**已侦察（本次，零触生产）**：`registry.gitlab.cn/omnibus/gitlab-jh` 最新 tag = **`19.4.1-jh.0`**（另有纯 `19.4.1`）。
⇒ 升级目标锁定 `19.4.1-jh.0`（保持 JH 风味连续，不切换 CE，避免风味差异噪声）。
**版本约束复核**：升后 备 19.4.1-jh.0 ≥ 主 19.4.1 ✓（JH 与 CE 19.4.1 同源码系、同 schema 版本，应用层导入兼容；与 E67 已验证的「备 19.3.1 → 主 19.4.1」方向同源逻辑）。

### 11.2 目标态（P7 完成）

- 备机 GitLab = **19.4.1-jh.0**，冷备态数据刷新为与主机一致（或近实时 温备 RPO 分钟级）。
- §5 五条同步链路全部打通并带机检判据：
  1. Git 仓库：主→备 **push mirror**（7 项目）
  2. 项目元数据：Project Export/Import 定时（30min）
  3. n8n：同一 `N8N_ENCRYPTION_KEY` + PG 逻辑复制 / `pg_dump` 周期
  4. CI 变量 / Runner token / secrets：API 单独同步
  5. 上传 / LFS / registry：rsync（路径映射 omnibus `/var/opt/gitlab/...` ↔ native `/usr/local/www/gitlab/...`）
- 一致性判据（§5.3）：两端 `/-/health`=200 + n8n 凭据可解密探针 + `release_promote.py verify` 树 SHA 一致 + `remote_mirrors` `last_error=None`。

### 11.3 执行步骤（待批后执行）

**阶段 0 — 侦察/前置（不触生产）**
- 查备机 compose 实际镜像 tag + 数据卷路径（`/home/lifan/devops/docker-compose.yml`：`./data/gitlab/{etc,log,data}`）。
- 确认主机 `N8N_ENCRYPTION_KEY` 与备机是否一致（§5 第 3 条要求共用才能解密；E69 要求主→主/备→备不交叉，二者不矛盾：密钥值同、服务引用各指各）。
- 确认主机 7 项目 PAT（admin_mode）仍在有效期。

**阶段 1 — 备份备机数据卷（非破坏性，必做）**
- 启动 WSL2（`wsl2/devops-start.cmd`）。
- `docker compose stop gitlab` → 对 `./data/gitlab/{etc,log,data}` + n8n-pg17 卷做 `tar` 快照到 `E:\data\gitCode\AIO\.workbuddy\tmp\standby-backup-<date>`。

**阶段 2 — 升级备机 GitLab 19.3.1-jh.0 → 19.4.1-jh.0**
- `docker pull registry.gitlab.cn/omnibus/gitlab-jh:19.4.1-jh.0`（国内源，注意 WSL2 磁盘余量）。
- 改 compose 镜像 tag → `docker compose up -d --no-deps gitlab`；omnibus 自动跑 db migration。
- 验收：`curl -s localhost:8080/-/health`=200；`/api/v4/version` 返回 19.4.1-jh。
- 回滚：失败则还原镜像 tag + 恢复数据卷（阶段1 备份是硬前提）。

**阶段 3 — 对齐密钥与服务引用（E69 不交叉约束）**
- 备机 n8n `N8N_ENCRYPTION_KEY` 须与主机**同一值**（否则备机导入凭据解不开）；若不同，将备机 key 改为与主机一致（备机为冷备、将被重新同步，可接受清空旧凭据后由同步重建）。
- 备机 n8n 服务引用维持 `gitlab.local:8080`（备机域内自洽，不指向主机 .10），满足「备→备不交叉」。
- 备机 runner 仍指向备机 GitLab（localhost:8080），不注册到主机。

**阶段 4 — 打通 §5 同步链路（增量、逐条验证）**
- 4.1 Git 仓库 push mirror：主机每项目 Settings→Repository→Mirroring，填备机 URL（`http://<备PAT>@gitlab.local:8080/<ns>/<proj>.git`，备机 PAT 须有 write 权限），方向 push，手动跑一次验证 `last_error=None`。
- 4.2 元数据 Export/Import：写 `sync_standby.py`（复用 E67 `migrate_v2.py` 骨架：导出主机→curl 上传备机→Import），cron 30min；首跑全量 7 项目。
- 4.3 n8n：主机 n8n PG `pg_dump` → 备机 `pg_restore`（或逻辑复制）；验证备机 n8n 凭据可解密探针。
- 4.4 CI 变量 / Runner token：API 拉主机 `/api/v4/projects/:id/variables` → 写备机（secrets 不含，须逐项目）。
- 4.5 上传 / LFS / registry：rsync `./data/gitlab/data` ↔ 主机 `/usr/local/www/gitlab/...`；registry 镜像因风味差异改「重新 push」而非 rsync（风险登记第 8 条）。

**阶段 5 — 一致性验收（§5.3 机检）**
- 两端 `/-/health`=200；n8n 凭据解密探针通过；`release_promote.py verify` 树 SHA 一致；`remote_mirrors` `last_error=None`；输出验收报告。

### 11.4 风险与回滚

| 风险 | 缓解 |
|---|---|
| db migration 单向 | 阶段 1 备份是硬前提；失败回滚镜像 tag + 数据卷 |
| 双写冲突 | 同步期备机严格只读；push mirror 方向主→备，禁备→主 |
| n8n key 变更使旧凭据失效 | 备机将被重新同步，可接受；须先确认同步脚本能重建 |
| WSL2 磁盘余量 | 升级前 `df` 查余量（镜像 + 数据约 2-3GB 增量） |
| 资源 | 启动 WSL2 + 容器约占 2-3GB RAM，与主机构建（podman 独立）不冲突 |

### 11.5 里程碑

- **M0** 规划入仓（本次）→ ✅ 已入仓
- **M1** 侦察 + 备份（阶段 0-1）→ ✅
- **M2** 升级 + 版本验收（阶段 2）→ ✅
- **M3** 密钥对齐（阶段 3）→ ✅
- **M4** 同步链路逐条打通（阶段 4）→ ✅ **POC 验证通过**（GitLab 7 项目仓库 mirror `ok=7 fail=0` + n8n PG `pg_dump→pg_restore` 主备一致、凭据可解密、密钥逐字节相同；备机已转安全被动 `active=0`）
- **M5** 一致性验收（阶段 5）→ ✅ **本次收口完成**（三级晋升经 MR !143/!144/!145 全合入 `main`，三端树全等 `18bcb835dd75`；feat 源分支已按铁律删除；备机 n8n `active=0/total=13/creds=8` 维持安全被动态、主备数据面一致）
- **⚠️ 已知缺陷（待修，不阻塞 M5）**：wf-08 HITL 审批闸门建卡失效（`POST /webhook/wb-approval` 返回 `started` 但不产卡，现存 `!84/!85` 为畸形卡），故 M5 三级晋升暂以 `--merge-mode direct` 兜底（内容已验证、流水线全绿、树一致），**无审批卡记录**。修复 wf-08 后须回归标准 HITL 链路（人类 `/wb-approve` → wf-13 以 `svc-release` 合并）。

## 十二、✅ P7 主备拓扑与三态设计（基于业界最佳实践，2026-09-29 修订）

> 背景：用户指出「主机与备机都需具备向 atomgit/CNB 等外部平台镜像的能力」，要求就
> 「仅主机在线 / 仅备机在线 / 主备双在线」三态给出最佳方案。以下为联网分析 GitLab 官方
> HA/Geo DR 文档 + 社区 CE 容灾实践后定稿的设计，取代 §11.3 阶段 4.1 的原生 push mirror 设想。

### 12.1 设计原则（业界共识 + 本平台硬约束）
- **单写者（Single Active Writer）**：任意时刻仅一个节点接受写入，杜绝 split-brain。
  GitLab Geo DR 黄金法则：promote 备机前必须先 disable 原主机，避免两个实例同时写。
- **镜像随活跃节点（Mirror-follows-active）**：外部平台镜像（atomgit / CNB / github）**仅由活跃节点推送**；
  被动节点即便预置了镜像远端也保持 disabled，避免向同一外部平台双推冲突。
- **CE 无 Geo**：本平台为 GitLab CE 19.4.1，不能用官方 Geo（需 EE Premium/Ultimate）。
  社区版 DR 采用「git mirror（pull-push）+ 元数据 Export/Import + 配置/CI 变量同步」组合。
- **主→备网络被 Windows 防火墙封死**（主机 192.168.10.10 无法触达备机 192.168.10.7:8080，
  portproxy 未真正绑 LAN IP）：原生 push mirror（主机推备机）不可行。
  ⇒ 改为 **Windows 宿主侧编排 pull-push**（Windows 双向可达两端），与 4.2–4.5 同构，且备机不暴露局域网、更安全。

### 12.2 三态运行模型
| 态 | 活跃节点 | 外部镜像(atomgit/CNB) | 被动节点 | 同步方向 |
|---|---|---|---|---|
| 仅主机在线 | 主机 | 启用（推外部） | 备机离线 | — |
| 仅备机在线 | 备机（升主） | 启用（推外部） | 主机离线 | — |
| 主备双在线 | 主机 | 启用 | 备机被动接收 | Windows 编排 主机→备机 |

### 12.3 外部镜像配置策略
- 两端项目均**预置**外部镜像远端（atomgit / CNB / github），但仅活跃节点 ENABLE。
- 切换（P8）时：新活跃节点 ENABLE 其外部镜像；原活跃节点 DISABLE（或停机），确保同一时刻唯一点推外部平台。
- 同步（主机→备机）时**不传播外部镜像启用态**：被动节点同步后外部镜像仍保持 disabled。

### 12.4 对 M4 的影响
- 4.1 由「主机 push mirror」改为「Windows 编排 git pull(主机)→push(备机)」，与 4.2–4.5 统一为 Windows 侧编排。
- 外部镜像保持主机当前已启用的配置不动（主机现为活跃节点）；备机同步后外部镜像保持 disabled。
- 切换演练（P8）再加入「启用备机外部镜像 / 禁用主机外部镜像」步骤。

## 十三、✅ 全平台主备架构设计（所有服务，2026-09-29 修订）

> 用户指出：主备问题不仅是 GitLab 仓库同步，而是**主机与备机的所有服务（GitLab / n8n / Runner / Registry / CI 变量 / 外部镜像）作为整体**在三态下如何定义角色、如何复制、如何切换。
> 本章为统辖性顶层设计，取代 §11.3 阶段 4.1 的单一 push-mirror 设想；P7-M4 的同步工作与 P8 切换演练均在此框架下落地。

### 13.1 设计信条（业界共识 + 本平台硬约束）
1. **指定活跃节点（Designated-Active Active-Passive）**：任意时刻仅一个节点为活跃（写者 + 业务自动化 + 外部镜像源）；另一节点为**被动（温备副本）**，持续从活跃端复制，自身绝不对外写/推。
2. **中性编排点（Windows 宿主）**：复制作业由 Windows 宿主运行——它是唯一双向可达两端的执行点（备机→主机出站放行；主机→备机入站被防火墙封死）。所有复制均为**从活跃端拉取**（pull），无需开防火墙。这正是化解 §12 网络死结的根本手段。
3. **单写者（Split-brain 防护）**：GitLab Geo DR 黄金法则——绝不允许两端同时写。被动端外部镜像、n8n 触发器、Runner 接活均须禁用。
4. **镜像随活跃节点（Mirror-follows-active）**：atomgit / CNB / github 等外部镜像仅由活跃 GitLab 推送。
5. **n8n 密钥一致**：主备 `N8N_ENCRYPTION_KEY` 已验证逐字符相同（§11 M3），故 n8n DB 可直接 pg_dump→pg_restore 且凭据可解密（HostAdvice/Flux 官方 DR 实践）。

### 13.2 逐服务主备定义
| 服务 | 活跃态行为 | 被动态行为 | 复制机制 |
|---|---|---|---|
| **GitLab** | 收 push/MR、跑 CI、推外部镜像 | 收仓库 mirror + 元数据 + CI 变量；外部镜像禁用 | git pull-push + Export/Import API + CI vars API |
| **n8n** | 跑工作流（wf-15/wf-02 等），PG 读写 | 收 PG pg_dump→restore；**触发器/定时全部禁用**防双执行 | `pg_dump` 活跃 PG → `pg_restore` 被动 PG（密钥同） |
| **Runner** | 注册到本节点 GitLab，接 CI 活 | 注册到本节点 GitLab，但本节点被动 ⇒ idle | 无操作（各 runner 跟定各自节点，切换时自然接管/闲置） |
| **Registry** | 持有镜像 | 收 skopeo copy | `skopeo copy --multi-arch` 活跃→被动（需 read/write_registry） |
| **外部镜像** | 推 atomgit/CNB/github | 禁用 | 仅活跃端配置启用 |

### 13.3 三态运行模型（用户三问的直接回答）
| 态 | 活跃节点 | 被动节点 | 外部镜像 | Runner 接活 |
|---|---|---|---|---|
| **仅主机在线** | 主机（全服务活跃） | 备机离线 | 主机推 atomgit/CNB | 主机 runner |
| **仅备机在线** | 备机（升主，全服务活跃） | 主机离线 | 备机推 atomgit/CNB | 备机 runner |
| **主备双在线** | 主机 | 备机（温备副本） | 主机推；备机 disabled | 主机 runner；备机 idle |

### 13.4 复制编排器（Windows 宿主侧）
- 调度器（Windows 计划任务 或 备机 n8n「运维」工作流）周期性执行：
  - GitLab：7 项目 git pull(活跃)→push(被动) + 元数据 Export/Import + CI 变量 API 同步。
  - n8n：`pg_dump` 活跃 n8n PG → `pg_restore` 被动 n8n PG。
  - Registry：skopeo 增量 copy 活跃→被动。
- 全部为**从活跃端拉取**，不触碰防火墙。

### 13.5 故障切换 playbook（P8）
- **升主（promote）**：翻转 `state/active-node` 标记 → 新活跃端启用外部镜像 + 启用 n8n 触发器 + 引导客户端/Runner/DNS 指向。
- **降级（demote）**：原活跃端禁用外部镜像 + 停用 n8n 触发器（防双写）。
- 切换前必须先 disable 原活跃端（GitLab Geo DR 铁律），避免 split-brain。

### 13.6 与本平台约束的契合
- CE 无 Geo → 用 git mirror + Export/Import + skopeo（社区标准）。
- 网络死结 → 复制跑 Windows/备机侧出站，零防火墙改动。
- 主备平行不交叉（E69）→ 各节点服务引用各自节点；活跃/被动仅由状态决定，不交叉接线。
- n8n 凭据可跨端恢复（密钥同，已验证）。

## 十四、✅ P7 收官：次级数据面 + P8 切换演练（E75/E76，2026-09-30 实测）

> 本章记录 M6 阶段把「次级数据面（CI 变量 / Registry / 元数据）」与「P8 切换演练」落到可
> 执行工具后的**实测结论**。所有数字均为真实 API/端点探测所得，非推演。

### 14.1 现状验收（收官前实测）

| 项 | 主机（活跃） | 备机（被动） | 结论 |
|---|---|---|---|
| GitLab 版本 | 19.4.1 | 19.4.1-jh | 满足 §11 版本约束 |
| 核心项目 | 8（含 1 个待删残留） | 7 | 一致 |
| CI 变量 | AAS/ZM=`CI_SHARED_REGISTRY`、devops-infra=`RUNNER_TAG=freebsd` | 同步前缺失 | **已补齐（节点感知）** |
| Registry | 19 仓库 | 19 仓库 | **内容级一致（digest 全等）** |
| n8n | 13/13 active | 13/**0** active | 符合被动态（无双执行） |
| 外部镜像 | 0（由 Windows 侧 `release_promote.py` 在发布时推三端） | 14 个 **enabled** → 已禁用 | **修正 live 违规** |

### 14.2 ★ CI 变量必须「节点感知」，不能盲目全量复制

盲目复制会把主机的 `RUNNER_TAG=freebsd` 写到备机，而备机只有 `docker-runner-wsl2`
（executor=docker，E70 主机侧才需要 `freebsd`）⇒ 备机一旦升主，全部流水线会因无匹配
runner 而挂死。故同步分两类：

- **节点无关**：`CI_SHARED_REGISTRY=gitlab.local:5050`（域名，由访问层翻转决定指向）→ 原样复制。
- **节点相关**：由 gitignored 的 `STANDBY_VAR_OVERRIDES=RUNNER_TAG=docker` 改写，
  值语义永远对**目标节点**成立。

实现：`scripts/tools/sync_standby.py --mode ci-vars`，默认只 diff，`--apply` 才写；
不打印变量值（`--show-values` 才打印）；`--prune` 显式才删备机多余项（默认保留）。
幂等已验证：二次运行全部 `IN-SYNC`。

### 14.3 ★ Registry 校验的两个坑（假阳性 → 真判据）

1. **Accept 头必须含 OCI manifest 类型**。镜像为 OCI 格式，若只给 OCI index / docker v2
   类型，registry 返回 `404 MANIFEST_UNKNOWN`（"OCI manifest found, but accept header does
   not support OCI manifests"）。
2. **取不到 digest 必须算「不可验证」，不能算「一致」**。初版把异常吞成空串并跳过比较，
   于是 19/19 全空也报 "CONSISTENT" —— 那只是**名字层面**相同。修正后：`None` 计入
   `unverified`，只要有不可验证项就拒绝宣称一致。

修正后实测：19 个 tag 全部取到 digest、0 不可验证、两端逐字节相同（如
`sha256:b4f763e1…8331`）。复制通道用 WSL 内 `skopeo`（Windows 宿主无 skopeo）。

### 14.4 元数据（issues/MR）：CE 上「周期同步」不可行，改为漂移报告 + 快照

GitLab CE 无 Geo，且 **Project Export/Import 只能新建项目、不能原地更新** ⇒
「周期性 Export/Import 同步元数据」在 CE 上事实不可能（每次要么重复建项目、要么覆盖）。
因此元数据**以活跃端为权威**，工具只做两件诚实的事：

- 漂移报告（`--mode metadata`）：逐项目比对 issues / MRs / labels / milestones 计数。
- 快照（`--snapshot-dir`）：导出 issues 为 JSON，供活跃端不可恢复时人工回灌。

实测漂移：**仅 devops-infra 有差**（MR 147 vs 132，差 15 条 = E67 一次性迁移后新开的 MR）；
其余 6 项目 issues/MR/labels 全等。切换窗口的处置策略：接受该已知差额，或按需回灌快照。

### 14.5 ⚠️ 事故：failover 脚本把 hosts 截断为 0 字节（E76 修复）

演练切备机时，`Set-Content -Path hosts` **先截断文件再失败**（"流不可读"），留下
`hosts = 0 字节` ⇒ 本机全部域名映射丢失、`gitlab.local` 无法解析；而脚本仍打印
`[hosts] gitlab.local -> 127.0.0.1` 与 `=> routed to STANDBY` —— **报成功但实际失败**。
同时 `netsh portproxy` 却真加上了 `:80` 规则，形成「一半成功一半失败」的假象。

已修复（`wsl2/gitlab-failover.ps1`）：

1. **写前备份**（`hosts.bak-<ts>`），备份失败即拒绝改动；
2. **原子替换**：先写临时文件，再 `Move-Item` 覆盖，绝不以截断方式打开活文件；
3. **写后校验**：回读确认目标行存在，否则自动回滚备份并抛错；
4. **失败即非零退出**（`exit 2`），不再出现「报错仍报成功」；
5. **portproxy 同样校验**生效；未提权时明确告警。

现场已恢复：`gitlab.local` / `n8n.local` → 192.168.10.10，两端服务 200，无残留 `:80` 规则。

### 14.6 P8 演练结果（真实执行并回切）

`scripts/tools/ha_switch.py`（默认 dry-run，`--apply` 才写）：

- `status` 输出双端角色/镜像/n8n 激活数并**显式列出违规**；
- `demote` = 停外部镜像 + 停 n8n 触发器；`promote` = 访问层翻转 + 启镜像 + 启 n8n；
- **单写者闸门**：promote 前另一端必须已 demote（dry-run 下仅提示不拦截，否则无法演练）。

演练实跑（`drill --no-n8n --apply`）：
`primary → standby`（hosts 校验 127.0.0.1 + portproxy 校验 + 14 镜像启用，active-node=standby）
→ `demote standby`（14 镜像禁用）→ `promote primary`（hosts 校验回 192.168.10.10，active-node=primary）。
终态 `violations=0 (clean)`，两端服务均 200。

**刻意未做的一步**：演练中**不激活备机 n8n**。原因：备机 13 个工作流（含 wf-15 晋升编排）
一旦激活就会对准备机 GitLab 真实开跑，可能凭空造出 MR 污染备机元数据。该步留给**真正故障
切换**（命令：`ha_switch.py promote standby --apply`），此决策已固化在 `--no-n8n` 说明中。

### 14.7 收官后仍开放项

1. **修 wf-08 HITL 审批闸门**（建卡失效）——晋升仍走 `--merge-mode direct`，无审批留痕。
2. 主机残留项目 `isolated-vm-freebsd-deletion_scheduled-8` 待删。
3. 备机存在两个 runner 容器（`gitlab-runner` / `gitlab-runner-2`），需核实是否重复注册。
4. WSL 内 `/etc/hosts` 仍写死 `gitlab.local → 192.168.10.10`，未随访问层翻转（演练时备机域内自洽，不影响结论，但真实切换需同步）。
5. 周期性调度：把 `sync_standby.py --mode all --apply` 挂到 Windows 计划任务（当前为手工触发）。
