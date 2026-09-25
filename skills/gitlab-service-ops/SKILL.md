---
name: gitlab-service-ops
description: ⚠️【已退役 · 仅作档案】本地 DevOps 平台**旧栈（VirtualBox + FreeBSD pkg GitLab）**的服务层技能。它描述的是已不存在的环境：`scripts/guest-exec.ps1` 白名单通道、VBoxManage VM 电源、FreeBSD pkg 版 GitLab（无 omnibus）、`gitlab-heal` 自愈看门狗、host-only `192.168.56.x` 寻址——**这些工具与主机在现役平台上都不存在，照做必然失败**。现役平台（WSL2 + 原生 docker-ce，4 容器）的服务层操作请用 `wsl2-docker-devops-platform` 的 §3 作业流 / §4 诊断决策树 / §5 取证命令；runner 配置基线见 `devops-infra/wsl2/runner-config.toml.example`。保留本技能的唯一价值：查旧世代排障结论（组件级根因、登录 422、时间一致性三层）。
agent_created: true
---

# GitLab 服务层操作（旧栈：VirtualBox + FreeBSD pkg）—— ⚠️ 已退役

> ## 📜 本技能已随 VirtualBox/FreeBSD 平台退役（2026-09-25 标注）
>
> **不要按本技能操作现役平台。** 它依赖的东西全部不存在了：
>
> | 本技能依赖 | 现状 |
> |---|---|
> | `scripts/guest-exec.ps1 -Op ...`（L1 白名单）/ `-Repair`（L2 逃生舱） | **脚本已退役**，随 VM 一并作废 |
> | `VBoxManage controlvm ... acpipowerbutton`（VM 电源） | VM 已不存在（现役是 WSL2 发行版内 4 个容器） |
> | FreeBSD `pkg` 安装 GitLab、`service gitlab start`、`/usr/local/www/gitlab` | 现役是 omnibus **容器**，操作为 `docker exec gitlab gitlab-ctl ...` |
> | `gitlab-heal` 看门狗 + `gitlab_wait=300`（rc.conf） | 现役手动启停，无自愈看门狗（见 `wsl2/README.md`） |
> | host-only `192.168.56.x` / 端口转发 1922·2222·5679 | 现役一律 `127.0.0.1` + 发布端口（8080/8929/5050/8091/5678） |
>
> **现役替代**：`wsl2-docker-devops-platform`（§3 起停恢复 / §4 诊断决策树 / §5 取证命令）；
> 路由见 `devops-ops-runbook` §0。
> **仍可参考的部分**：组件级故障的**根因分析**（puma 为何不启动、gitaly 误判、登录 422 的
> nginx 成因、时间一致性的三层模型）——这类结论跨世代成立；但其**命令**要按现役形态重写。

> 与「gitlab-cli-skills」（业务层，glab CLI）的分界是**是否进 guest 系统**：
> - **业务层**（gitlab-cli-skills）：服务健康，只查/改应用数据 → glab CLI（REST API），**零 SSH**。
> - **服务层**（本技能）：服务安装/启停/异常/配置，必须进 guest → 用 guest-exec.ps1 白名单。
> 判断口诀：HTTP 500 / 仓库克隆 502 / `dial unix gitaly.socket` → 服务层；其余都是业务层。

## 操作分层铁律（OPS-GUIDE §4.28，2026-09-04 定稿）

| 层 | 通道 | 何时用 |
|---|---|---|
| L0 | 宿主脚本 / Web UI / glab CLI（REST API） | 服务正常，查/改应用数据——**完全不需要 SSH** |
| L1 | `scripts/guest-exec.ps1 -Op <白名单名>` | 常规服务运维（状态/日志/受控重启）——**本技能主通道** |
| L2 | `scripts/guest-exec.ps1 -Repair -Reason "..." -Raw "<cmd>"` | 白名单外的修复动作，必须写明理由（有审计） |
| L3 | vagrant ssh / VBoxManage 救援 / gitlab-freebsd-reset | VM 起不来、SSH 不通、需全量重置 |

**禁止**：直接在命令行手写 `ssh ... service xxx` / `ssh ... rm -rf ...` 等临场命令。
WorkBuddy 内置 PowerShell 工具沙箱无法派生 ssh（`$LASTEXITCODE` 为 null 且无输出）——凡 ssh
一律走 Bash 通道或 guest-exec.ps1 自诊断（退出 127 = 沙箱限制，非命令失败）。

## 服务拓扑

| 承载 | OS | IP（host-only / natnetwork） | 服务 |
|---|---|---|---|
| gitlab-ce | FreeBSD 14 | 192.168.56.10 / .77.10 | GitLab CE 19.2.4（FreeBSD **pkg**，非 omnibus）：puma+sidekiq+workhorse+gitaly，nginx；自愈看门狗 `gitlab-heal` |
| n8n | Ubuntu | 192.168.56.11 / .77.11 | docker 容器 `n8n`（:5678）+ docker 容器 `gitlab-runner`（docker-runner-n8n，CI） |

- 宿主端口转发：gitlab-web `8080→.10:80`、n8n-web `5679→.11:5678`、ssh-gl `1922→.10:22`、ssh-n8n `2222→.11:22`。
- **寻址铁律**：宿主→guest 一律 `.56.x` 或 `127.0.0.1:<转发>`；`.77.x` 宿主不可达（NAT Network 无宿主路由，非防火墙）。guest 出网/互访才用 `.77.x`。
- 凭据/密钥：`.secrets/`（不入库）+ `C:\Users\pc\.ssh\gitlab_backup_rsa`（gitlab-ce root）+ `devops-infra/.vagrant/machines/n8n/hyperv/private_key`（n8n vagrant 用户）。

## 核心工具（本技能主通道）

### 1) `scripts/guest-exec.ps1`（白名单执行器，L1/L2）
```powershell
.\guest-exec.ps1 -List                                          # 枚举全部 Op 与命令
.\guest-exec.ps1 -Target gitlab-ce -Op gitlab-status            # GitLab 组件状态（含 Gitaly）
.\guest-exec.ps1 -Target gitlab-ce -Op heal-log                 # 看门狗日志
.\guest-exec.ps1 -Target n8n       -Op docker-ps                # n8n VM 容器
.\guest-exec.ps1 -Target gitlab-ce -Repair -Reason "<原因>" -Raw "service gitlab restart"   # L2 逃生舱
```
- 每次执行落审计：`devops-infra/logs/guest-exec.log`。
- **新增 Op 而不是临场拼命令**：确有高频需求 → 编辑脚本白名单（含 `[ordered]@{...}`），不要用 -Raw 走弯路。
- Bash 通道直连参考（等价手动执行，仅诊断用）：gitlab-ce `ssh -i C:\Users\pc\.ssh\gitlab_backup_rsa root@192.168.56.10`；n8n `ssh -i <n8n私钥> vagrant@192.168.56.11`。

### 2) VBoxManage（VM 电源，L0/L3）
```powershell
VBoxManage list runningvms
VBoxManage showvminfo gitlab-ce --machinereadable | Select-String '^VMState='   # running/poweroff/saved
VBoxManage startvm gitlab-ce --type headless            # 拉起（GitLab 冷启 1~5min 自愈到 302）
VBoxManage controlvm n8n acpipowerbutton                # 优雅关机（首选）
VBoxManage controlvm n8n poweroff                       # 强停（仅紧急）
VBoxManage controlvm gitlab-ce screenshotpng C:\Users\pc\shot.png   # 无头 VM 截屏看引导状态
```

### 3) `scripts/health-check.ps1`（宿主侧 6 项巡检）
GitLab/n8n HTTP、常驻 VM 状态、宿主内存、E 盘空间、VM 内存压力；退出码 0/1；日志 `E:\backups\health\health.log`。

## 高频服务操作

### A. GitLab 组件状态与误判防线
```powershell
.\guest-exec.ps1 -Target gitlab-ce -Op gitlab-status
# 期望：web/sidekiq/workhorse/gitaly 全 running
```
- **Gitaly 停摆是头号误判源**：Workhorse 仍在跑时 **HTTP 照样 200/302 响应**，但仓库相关全挂
  （克隆 502、备份 rake 在仓库阶段 `dial unix .../gitaly.socket: connection refused`、产物只有 DB 没有仓库 = 废备份）。
  `gitlab-status` 必须 **Gitaly running** 才算健康。
- Gitaly 起不来的常见根因：`tmp/sockets/private` 目录缺失（`bind: no such file or directory`）。
  修复：`mkdir -p /usr/local/www/gitlab/tmp/sockets/private && chown git:www ... && chmod 750 ...`
  （L2 通道执行，并写进 `/usr/local/bin/gitlab-heal-watchdog.sh` 的 `service gitlab start` 之前持久化）。
- 组件异常统一处置：`-Op gitlab-restart`（≈102s 全组件拉起）→ 30~60s 后 `-Op gitlab-status` 复查。

### B. Puma 假死判定与处置
- 判据：`gitlab-status` 显示 running 但 Web 全超时/502、runner 上传 artifacts 报 502（job 失败）。
- FreeBSD 用 `sockstat` 不用 ss：`-Op sockstat` 看 8080 是否在监听；无监听 = Puma 假死。
- 处置：`-Op gitlab-restart` → 复查。CI job 失败是表象，`retry` 即可（服务层修好后）。

### C. 自愈看门狗 gitlab-heal（三层自愈的守护）
- 机制：`/etc/rc.conf` `gitlab_wait=300` + `/usr/local/bin/gitlab-heal-watchdog.sh`（90s 轮询）
  + rc.d/gitlab-heal 服务；冷启/强停后 2.5~5min 自动自愈到 HTTP 302，无需人工 `service gitlab start`。
- 命令：`-Op heal-restart`（维护后清 TIMEOUT 假记录，必须做）；`-Op heal-log` 看历史。
- 手动开关（L2）：guest 内 `sysrc gitlab_heal_enable=YES|NO` + `service gitlab-heal start|stop|restart`。
- **清空/重置期间必须先停看门狗**（否则抢着拉起 GitLab，DROP DB 时连接清不掉）——见 gitlab-freebsd-reset Phase A。

### D. VM 引导故障（含 2026-09-04 n8n 实例）
- 症状：TCP 通但 SSH 握手超时 / 截屏停在 `Loading essential drivers...` / host-only 与转发都不通。
- 处置顺序：
  1. `VBoxManage showvminfo <vm> --machinereadable` 看 VMState + NIC 状态；`screenshotpng` 看实际引导画面。
  2. **优雅重启一次**（VM 卡引导时的首选）：`VBoxManage controlvm <vm> acpipowerbutton` → 轮询
     `VMState=poweroff`（≤5min）→ `VBoxManage startvm <vm> --type headless` → 再等 1~3min 复查。
  3. 仍不通 → 截屏定位阶段；必要时 L3：`vagrant ssh <vm>` 或 VirtualBox GUI 打开控制台。
- **n8n 引导卡顿实录（2026-09-04）**：host-only .56.11:22 超时、2222 TCP 通但 SSH 握手超时、
  截屏停在 `Loading essential drivers...`。对策=上述优雅重启；重启后依次验证：
  `docker-ps`（n8n + gitlab-runner 容器起来）→ web 5679 → CI job 可跑。

### E. n8n / runner 服务（n8n VM 内；注意 runner 是 systemd 服务，非 docker 容器）
```powershell
.\guest-exec.ps1 -Target n8n -Op docker-ps          # 期望 n8n 容器 Up（runner 不在此列，见下）
.\guest-exec.ps1 -Target n8n -Op n8n-logs           # n8n 容器日志
.\guest-exec.ps1 -Target n8n -Op runner-status      # runner systemd 服务状态
.\guest-exec.ps1 -Target n8n -Op runner-logs        # journalctl -u gitlab-runner（找 "Configuration loaded"）
.\guest-exec.ps1 -Target n8n -Op runner-config      # /etc/gitlab-runner/config.toml 基线核对
.\guest-exec.ps1 -Target n8n -Op runner-restart     # sudo systemctl restart gitlab-runner
.\guest-exec.ps1 -Target n8n -Op n8n-restart        # sudo docker restart n8n
.\guest-exec.ps1 -Target n8n -Op clock              # date + timedatectl 同步状态
.\guest-exec.ps1 -Target gitlab-ce -Op clock        # date + ntpd + ntpq
```
- **gitlab-runner = systemd 服务**（`/usr/local/bin/gitlab-runner run --config /etc/gitlab-runner/config.toml`，
  `systemctl enable` 自启，version 19.2.3）——**不是 docker 容器**。`docker ps` 里只会看到 n8n 与
  runner 派生的 job 容器（`runner-*-project-*` 前缀）。曾误用 `docker restart gitlab-runner`，
  2026-09-04 实证修正；旧文档如遇该写法请一律改为 systemctl。
- n8n 容器 `RestartPolicy=unless-stopped` + docker 开机自启——**VM 重启后自动拉起，无需 systemd unit**（已实证）。
- **runner config.toml 基线**（路径 `/etc/gitlab-runner/config.toml`；重装/注册后是默认值，必须补回，否则 CI 隐性失败）：
  `concurrent = 1`（n8n 内存墙，勿调高）、`request_concurrency = 4`、`dns = ["223.5.5.5","114.114.114.114"]`
  （缺则 dl.google.com 只解析 IPv6 → 下载挂起）、`pull_policy = "if-not-present"`、
  `extra_hosts = ["gitlab.local:192.168.77.10","n8n.local:192.168.77.11"]`、
  `environment = ["TZ=Asia/Shanghai"]`、`volumes = ["/cache","/opt/ci-cache:/opt/ci-cache:rw","/usr/share/zoneinfo:/usr/share/zoneinfo:ro"]`
  （**zoneinfo 必加**：缺则 job 容器无 tzdata，时间 UTC 差 8h）。改完无需 restart（3s 热重载）。
- ★ **2026-09-19 起平台已换代到 WSL2**：runner 现在是**容器**（compose 服务 `gitlab-runner`，
  镜像 `registry.gitlab.cn/jihulab/gitlab-runner:alpine-v19.0.1`），配置由
  `wsl2/runner/config.toml` bind-mount，网络 `devops_devops-net`，**不再是 systemd 服务**。
  上面 `192.168.77.x` / `systemctl` 那套是 FreeBSD 时代内容，仅作历史参考。
  WSL2 侧 dns 基线 = **`dns = ["<WSL 默认网关>", "223.5.5.5"]`**（网关在前！），
  理由与四组实测矩阵见 `wsl2/runner-config.toml.example`；
  `wsl2/devops-boot.sh` 步骤 2.5 会在启动时按 live `ip route` 自愈该行（网关 IP 随重启会变）。
- ★★★ **改 runner 的 dns 必须「双侧验证」，只测一侧必翻车**：
  既测**外网解析**（`github.com`），**也**测**国内包源拉取**（alpine 的 `dl-cdn.alpinelinux.org`）。
  2026-09-19 事故即由此而来：上一轮为修 github 解析把 dns 写成「只有公共 DNS」，
  结果 ZM `verify_prod_linux` 的 `apk add` 卡 **14 分钟**（正常 ~5s）。
  实测（alpine:3.20）：`223.5.5.5` 单独用 → apk **rc=1 直接失败**；`119.29.29.29` 单独用 → **107s**；
  仅继承网关 → apk 1s 但 github **解析失败**；**网关 + 223.5.5.5 → github 1s + apk 2s**（采用）。
  验证手法（30 秒跑完，别拿真实流水线试）：
  ```bash
  for cfg in "" "--dns 223.5.5.5" "--dns 172.18.176.1 --dns 223.5.5.5"; do
    docker run --rm $cfg alpine:3.20 sh -c 'apk add --no-cache bash >/dev/null 2>&1; echo rc=$?'
  done
  ```
- runner 配置文件位置：**`/etc/gitlab-runner/config.toml`**（systemd 服务 `--config` 指向；`/opt/gitlab-runner` 是旧 Docker 版残留路径，勿用）。runner **安装/注册**流程（华为云 pool 直拉 .deb 等）见 `gitlab-freebsd-reset` Phase D1。

### F. 时间一致性巡检（2026-09-04 新增；三层各自独立，逐层核对）
- **为何分三层**：① VM 系统时钟漂移（gitlab-ce 曾无 NTP 慢 47min，2026-09-04 修复）；② GitLab
  应用层显示时区（gitlab.yml `time_zone`）；③ runner job 容器时区（zoneinfo 挂载）。只查 "+0800"
  会漏掉第 ① 层（时钟绝对值漂移）——必须比 **epoch 秒数**。
- **巡检命令**（guest-exec.ps1，两侧均有 `clock` Op）：
  ```powershell
  .\guest-exec.ps1 -Target gitlab-ce -Op clock    # date epoch + ntpd 进程 + ntpq 锁定
  .\guest-exec.ps1 -Target n8n       -Op clock    # date epoch + timedatectl 同步状态
  .\guest-exec.ps1 -Target gitlab-ce -Op timezone # 静态读 gitlab.yml time_zone（勿 rails runner！）
  ```
  宿主对照：`date +%s`。三机 epoch 互差应 ≤1s。
- **ntpd 运维**（gitlab-ce，FreeBSD）：`-Op ntpd-status` / `-Op ntpd-restart`。
  配置已持久化：`/etc/ntp.conf`（aliyun prefer/tencent/pool）+ `sysrc ntpd_enable=YES` +
  `ntpd_flags="-g"`（允许开机大步校准，缺则偏移 >1000s 时 panic 拒绝启动）。详见 OPS-GUIDE §4.21b。

## 已知服务问题与标准处置

| 症状 | 根因 | 处置（本技能范围） |
|---|---|---|
| 登录 `POST /o/<org>/users/sign_in` 422 | GitLab 19.2.4 org 路由 CSRF bug（已 nginx rewrite 根治） | 复发检查：guest 内 grep nginx 配置 `users/sign_in`；升级大版本后复测可移除 |
| UI 时间差 8h（UTC） | `gitlab.yml` 无 `time_zone` | `-Repair` 改 `time_zone: 'Asia/Shanghai'` + `-Op gitlab-restart`；验证用 `-Op timezone`（已改**静态读 gitlab.yml**，2026-09-04） |
| **日志时间整体偏移**（非固定 8h，逐渐拉大） | **gitlab-ce 无 NTP 时钟漂移**（第三层根因，2026-09-04 实测慢 47min） | `-Op clock` 看三机 epoch 对照 → `-Op ntpd-restart`（已配 `ntpd_flags="-g"` 开机大步校准）；首次偏差 >1000s 须先 `ntpdate -u ntp.aliyun.com`。详见 OPS-GUIDE §4.21b |
| job 容器时间差 8h | runner 未挂 zoneinfo | 补 volumes（见 E 节基线） |
| 登录即 500 `CI job token signing key is not set` | 重置后漏补加密 RSA 签名密钥 | gitlab-freebsd-reset Phase B2（本技能不重复） |
| dashboard 500/422 `Namespace can't be blank` | 重置后 root 缺个人 namespace | gitlab-freebsd-reset Phase B2 |
| 备份产物只有 DB 无仓库 | Gitaly 停摆（HTTP 仍 200） | `-Op gitlab-status` 确认 → `-Op gitlab-restart` |
| 手动导出 .ova 中途 CRC 0x80070017 | 源 VMDK 与目标同物理盘并发 I/O | 导出前 VM Off；源 C: 导到 E:（跨盘）；OPS-GUIDE §5 |
| VM 卡 `Loading essential drivers...` | 引导阶段异常 | 见 D 节优雅重启流程 |

## 安装 / 升级（FreeBSD pkg，低频率操作）
- 安装方式：FreeBSD pkg `pkg install gitlab-ce`（当前 19.2.4）。**非 omnibus**：无 `gitlab-ctl`/`gitlab-rails`/`gitlab-rake`。
- ⚠️ **禁止在 gitlab-ce 上跑 `rails runner` 做时区/数据验证**（2026-09-04 实测：拉起完整 Rails
  环境 ~1GB+ → 3.5G 内存 VM 触发内核 OOM 杀 Puma → nginx 502 全挂，见 E36）。查配置一律**静态读文件**。
  Rails runner 仅限重置类技能（gitlab-freebsd-reset）在低负载窗口内的必要操作。
- 升级后必做：复测登录 422 nginx rewrite 是否需要移除（官方修复后）；`gitlab_status` 全组件确认；
  时区（`-Op timezone` 静态读）/ runner zoneinfo（`-Op runner-config`）双层复测；三机时钟（`-Op clock`）；CI 跑一次真实验证。
- 升级属高危服务操作：先 `.ova` 手动导出（OPS-GUIDE §5），再动 pkg。

## L3 深层修复逃生舱（本技能之外，指向专用技能）
- **全量清空/重置/DB 损坏/孤儿仓库** → `gitlab-freebsd-reset`（破坏性极强，Phase A 先停看门狗；
  执行前必须显式确认数据不可恢复）。
- **VM 起不来 / 引导故障 / 网络救援** → `vagrant ssh` + `vagrant-virtualbox-ops`（natnetwork/网卡/VMDK）。
- **登录 422 等历史问题的完整诊断档案** → `docs/EXPERIENCE-LOG.md`（E20/E21/E28 等）。

## 一句话流程
服务异常 → `guest-exec.ps1 -Op gitlab-status / heal-log / docker-ps` 判层 → 受控 Op 修复 →
`gitlab-status` / HTTP 302 / web 200 验证 → 仍不行再上 L2 -Repair（写明理由）→ 最后 L3 专用技能。
应用数据操作 → 切回 `gitlab-cli-skills`（glab，零 SSH）。
