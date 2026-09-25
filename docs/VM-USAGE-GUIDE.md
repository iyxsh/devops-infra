# VM 使用说明（gitlab-ce / n8n · VirtualBox 平台）

> # 📜 本文已退役（2026-09-25 标注）—— 页面仍保留，但**不要照做**
>
> 本文描述的是 **VirtualBox 双 VM 平台**：`gitlab-ce`（FreeBSD 14，pkg 版 GitLab）+
> `n8n`（Ubuntu 22.04，容器 + systemd runner），双网卡 natnetwork `192.168.77.0/24` +
> host-only `192.168.56.0/24`，靠端口转发 1922/2222/8080/5679 访问。
>
> **这两台 VM 与整张网络都已不存在。** 平台自 2026-09-18 换代到
> **WSL2 + 原生 docker-ce**：一个发行版 `Ubuntu` 内跑 4 个容器，宿主直接 `127.0.0.1`
> 加发布端口（8080/8929/5050/8091/5678），**没有** VirtualBox、**没有**双网段、
> **没有** `VBoxManage`、**没有** SSH 到 guest。
>
> **现役文档请改看**：
> - 平台总览与快速开始 → [`../README.md`](../README.md)
> - 运维手册（架构 / 生命周期 / 网络与端口 / 备份）→ [`OPS-GUIDE.md`](OPS-GUIDE.md) §1–§3、§5
> - 平台本体文件说明 → [`../wsl2/README.md`](../wsl2/README.md)
> - 备份与恢复 → [`../wsl2/BACKUP-RESTORE.md`](../wsl2/BACKUP-RESTORE.md)
> - 文档地图 → [`README.md`](README.md)
>
> **本文仅剩的价值**：查 VirtualBox 世代的操作方法与**迁移期排障记录**
> （双网卡寻址为何那样设计、VMDK 迁移踩过的坑、FreeBSD fsck/串口救援信号）。
> 这些是排障结论，不是可执行流程。§1 起以下内容全部属于历史档案。

---

> 平台定稿：2026-09-03（Hyper-V → VMware → VirtualBox 同日二度迁移后，最终落地 **VirtualBox**）
> 配套：`docs/OPS-GUIDE.md`（运维手册）、`docs/EXPERIENCE-LOG.md`（过程档案）
> 两台 VM 均运行在 **C: 内部 NVMe**（`C:\VirtualBoxVMs\`），彻底脱离 E: 外接 USB 慢盘/坏块风险。
> ⭐ **凭证集中管理（2026-09-14）**：各 VM 的终端/服务登录账号、IP、SSH 密钥、密码均写在 VirtualBox VM Description 的 **VM-META** 结构化块里（GUI「设置 → 描述」可直接查看）。项目脚本用 `scripts/vm-meta.ps1 -VM <name>` 读取，本文仅保留网络拓扑，不在文档里硬编码凭证。
> ⚠️ `scripts/vm-meta.ps1` / **VM-META 机制**同样随 VirtualBox 退役（现役凭据清单：`.secrets/PLATFORM-CREDENTIALS.md`）。

## 1. 平台构成

| VM | 角色 | OS | 磁盘（VMDK） | IP |
|---|---|---|---|---|
| gitlab-ce | 代码托管 + CI/CD 调度（GitLab CE 19.2.4, FreeBSD pkg 版） | FreeBSD 14 | `C:\VirtualBoxVMs\gitlab-ce\gitlab-ce.vmdk` (~37GB) | natnetwork `192.168.77.10` / host-only `192.168.56.10` |
| n8n | 工作流自动化（n8n 容器）+ CI Runner（gitlab-runner 容器） | Ubuntu 22.04 | `C:\VirtualBoxVMs\n8n\n8n.vmdk` (~25GB) | natnetwork `192.168.77.11` / host-only `192.168.56.11` |

- **网络（双网卡）**：
  - NIC1 = **natnetwork `DevOpsNet` = 192.168.77.0/24**（网关 .1，自带 NAT，作**上网出口 + guest 互访**）
  - NIC2 = **host-only `192.168.56.0/24`**（宿主机 `VirtualBox Host-Only Ethernet Adapter` = 192.168.56.1，**不设 gateway**，仅**宿主直连**）
- 域名（宿主 hosts 已注入）：`gitlab.local → 192.168.56.10`、`n8n.local → 192.168.56.11`

### ⭐ 寻址规则（最容易踩坑，务必先看）

> **VirtualBox NAT Network 不会在宿主机侧创建网卡/路由**，所以宿主 `route print` 里
> 只有 `192.168.56.0/24`，**没有 `192.168.77.0/24`**。这不是防火墙问题，是设计使然：
> 宿主主动进 natnetwork 段**只能靠端口转发**。实测两台 VM 都是
> `宿主 → 192.168.77.x` = TIMEOUT，`宿主 → 192.168.56.x` = OPEN。

| 你要做什么 | 用哪个地址 |
|---|---|
| 从**宿主机** SSH / scp / 打开网页 / `git push` | **`192.168.56.x`**（或转发端口 1922/2222/8080/5679） |
| guest 上**网**（apt、pkg、git clone、CI 拉镜像） | `192.168.77.x`（走网关 .1） |
| guest **访问另一台 guest** | `192.168.77.x` |

- **不冲突**：两台 guest 都只有 **1 个默认网关**（`192.168.77.1`），host-only 网卡不设网关，
  不存在双网关/非对称路由问题。
- **两张都不能省**：去掉 natnetwork → guest 断外网、CI 全挂；去掉 host-only → 宿主只剩 4 个转发端口，
  scp 类脚本直接失效。
- 端口转发（宿主访问 natnetwork 段的唯一通道）：`ssh-gl 127.0.0.1:1922→.10:22`、`ssh-n8n 127.0.0.1:2222→.11:22`、`gitlab-web 127.0.0.1:8080→.10:80`、`n8n-web 127.0.0.1:5679→.11:5678`
- 详见 `docs/OPS-GUIDE.md` **§4.27**。

## 2. 凭据与密钥（⭐ 常用，集中在此）

> 权威来源均为 `.secrets/`（gitignore，不入库）。下表为当前**实际可用值**，方便日常使用；若与 `.secrets` 不符以 `.secrets` 为准。

### 2.1 GitLab（gitlab-ce）

| 项 | 值 | 说明 |
|---|---|---|
| Web / API 登录账号 | `root` | GitLab 应用管理员 |
| **Web / API 登录凭据** | 见 `.secrets/gitlab_root.txt` | ★ 2026-09-25 从本文移除明文 —— 本文已退役，不必再承担凭据泄漏面 |
| Web 访问 | `http://gitlab.local/`（→192.168.56.10）→ 302 登录 | 宿主浏览器直接打开 |
| API PAT | 见 `.secrets/gitlab_pat.txt`（**不写入文档**） | 用于 `git push gitlab`（remote=`http://oauth2:此PAT@gitlab.local/...`）与 REST API；n8n 侧同名值存为 Credential「GitLab PAT (n8n)」(httpHeaderAuth)，不再出现在任何 JSON/文档中 |
| SSH（OS 层 root） | `ssh -i C:\Users\pc\.ssh\gitlab_backup_rsa root@192.168.56.10`<br>或端口转发 `ssh -i C:\Users\pc\.ssh\gitlab_backup_rsa -p 1922 root@127.0.0.1` | 私钥 `C:\Users\pc\.ssh\gitlab_backup_rsa`（ed25519，公钥已注入 guest `/root/.ssh/authorized_keys`）。**宿主侧只能用 `.56.10`，`.77.10` 不可达** |
| SSH（端口转发兜底） | `ssh -i C:\Users\pc\.ssh\gitlab_backup_rsa -p 1922 root@127.0.0.1` | 当 host-only 不通时备用 |

### 2.2 n8n（n8n VM）

| 项 | 值 | 说明 |
|---|---|---|
| Web 访问 | `http://n8n.local:5678/`（→192.168.56.11）→ 200 | 宿主浏览器直接打开；`/healthz` 亦 200 |
| **owner 账号** | **尚未初始化**（空实例） | 首次打开 `http://n8n.local:5678` 时创建 admin 账号/密码 |
| SSH（OS 层） | `vagrant / vagrant`，或密钥 `.vagrant/machines/n8n/hyperv/private_key` | `ssh -i <repo>\.vagrant\machines\n8n\hyperv\private_key vagrant@192.168.56.11`（或 `-p 2222 vagrant@127.0.0.1`）。密钥路径名含 `hyperv` 为历史遗留，文件仍有效。**宿主侧只能用 `.56.11`** |
| SSH（端口转发兜底） | `ssh -i <repo>\.vagrant\machines\n8n\hyperv\private_key -p 2222 vagrant@127.0.0.1` | |
| docker 容器 | `n8n`（restart: unless-stopped 自启）、`gitlab-runner`（CI runner `docker-runner-n8n`） | `sudo docker ps` 查看 |

### 2.3 其他（按需）

| 项 | 值 | 说明 |
|---|---|---|
| Windows 环境机（dev-win 等，**当前未置备**） | `vagrant / vagrant`（gusztavvargadr box 默认） | 仅规划，按需 `vagrant up` 起；详见 OPS-GUIDE §4.13（历史） |
| Atomgit 镜像 | `aohke` + PAT | 存 `.secrets/atomgit.env`，仅授权 git 推送，云端双镜像用 |
| GitLab Runner 注册 token | 读 `ApplicationSetting.current.runners_registration_token`（rails runner） | 重注册用 |

## 3. 启动 / 停止 / 健康检查（宿主管理员 PowerShell / Bash）

```powershell
# 启动（headless）
& "C:\Program Files\Oracle\VirtualBox\VBoxManage.exe" startvm gitlab-ce --type headless
& "C:\Program Files\Oracle\VirtualBox\VBoxManage.exe" startvm n8n --type headless

# 优雅停止（推荐，ACPI）
& "C:\Program Files\Oracle\VirtualBox\VBoxManage.exe" controlvm gitlab-ce acpipowerbutton
& "C:\Program Files\Oracle\VirtualBox\VBoxManage.exe" controlvm n8n acpipowerbutton
```

- **GitLab 自愈**：`gitlab_wait=300` + `gitlab-heal` 看门狗（日志 `/var/log/gitlab-heal.log`）；重启/强停后约 2.5–5min 自愈到 HTTP 302，无需人工干预。
- **强停也安全**：UFS 软更新已禁用 + PG WAL 自动恢复 + 看门狗兜底；实测强停后 2.5min 内 HTTP 302。
- **可选自启（宿主重启后）**：`VBoxManage modifyvm <vm> --autostart-enabled on --autostart-delay 60`（需宿主配置 VBoxAutostart 服务；当前为手动启动，按需开启）。

健康检查：`scripts/health-check.ps1`（GitLab HTTP / n8n HTTP / VM 状态 / 内存 / 磁盘）。
- GitLab 就绪：`curl -sI http://gitlab.local/` → `302`（502 "Waiting for GitLab to boot" 是 Puma 预载期正常现象）
- n8n 就绪：`curl -s http://n8n.local:5678/healthz` → `200`

## 4. 首次使用

1. 浏览器 `http://gitlab.local:8080/` → 用 `.secrets/gitlab_root.txt` 里的口令登录（★ 2026-09-25 本文已移除明文）
2. 浏览器 `http://n8n.local:5678/` → 按向导创建 owner admin 账号
3. 如需 CI：GitLab 建 runner（Admin → CI/CD → Runners），token 在 n8n VM 写入 `/opt/gitlab-runner/config.toml` 后 `sudo docker restart gitlab-runner`（历史配置要点见 OPS-GUIDE §4.17）

## 5. 备份（手动 VirtualBox 导出，详见 OPS-GUIDE §5）

> 已取消全部备份脚本（`gitlab-backup.ps1` / `backup-all.ps1` / `vm-snapshot.ps1` / `list-backups.ps1` / `backup-n8n.sh`）。
> 备份完全改为**人工用 VirtualBox 导出**：VirtualBox 管理器 → 选中 VM → `文件 → 导出虚拟电脑` → 选 E: 目标路径 → 导出 `.ova`（含整台 VM）。
> 恢复：`VBoxManage import <vm>.ova` 后重连网卡即可（详见 OPS-GUIDE §5）。

## 6. 迁移 / 故障（历史，供追溯）

- 平台历经 **Hyper-V → VMware → VirtualBox** 同日二度迁移，最终 VirtualBox 落地（理由：qemu-img 读不了新 VHDX，而 `VBoxManage clonehd` 能；natnetwork 比 VMnet1+NAT 干净）。详见 OPS-GUIDE §4.22–§4.26、EXPERIENCE-LOG E29–E31。
- 慢启动根因：VMDK 曾放 E: 外接 USB 盘，宿主开 Hyper-V/虚拟机平台 → VBox NEM 后端 → 虚拟时钟 `Giving up catch-up` 滞后 ~420s；迁 C: 后消除（OPS-GUIDE §4.24）。
- 旧 Hyper-V/VMware 专用脚本（`fix-hyperv-bootorder.ps1`、`create-nat.ps1`、`create-vmware-net.ps1`、`new-vmware-vm.ps1`、`export-vm-config.ps1`）已删除或弃用，不再用于当前平台。

## 7. 关键路径速查（来宾内）

| 项 | gitlab-ce (FreeBSD) | n8n (Ubuntu) |
|---|---|---|
| 服务管理 | `service gitlab start\|stop\|status`、`service postgresql`、`service redis` | `sudo docker ps`、`sudo docker restart n8n / gitlab-runner` |
| 数据目录 | PG: `/var/db/postgres/data18`；仓库: `/usr/local/www/gitlab/git-data`；配置: `/usr/local/www/gitlab/config` | n8n 数据: `/opt/n8n/data`；runner 配置: `/opt/gitlab-runner/config.toml` |
| 网卡 | NIC1=`em0`(192.168.77.10)；NIC2=`em1`(192.168.56.10) | NIC1=`eth0`(192.168.77.11)；NIC2=`eth1`(192.168.56.11) |
| 自愈看门狗 | `/usr/local/bin/gitlab-heal-watchdog.sh` | 容器 `restart: unless-stopped` |
| 时区 | Asia/Shanghai | Asia/Shanghai（job 容器 TZ=Asia/Shanghai） |
