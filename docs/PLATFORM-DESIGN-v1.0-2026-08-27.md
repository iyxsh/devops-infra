# 本地 DevOps 自动化平台设计方案
### Hyper-V + Vagrant + GitLab CE + n8n + Atomgit 镜像

> 版本 v1.0 · 2026-08-27 · 待用户确认后实施
>
> ---
> **⚠ 历史文档（保留作起源记录，勿据以施工）**
>
> 本文是平台的**最初设计稿**。此后技术路线已演进三代：
> `Hyper-V + Vagrant`（本文）→ `VirtualBox` → `Proxmox VE` → **`WSL2 + 原生 docker`（现役）**。
>
> 与本文出入较大的部分（虚拟机数量、网络、资源策略）请以现役文档为准：
> - 现役拓扑与运维：`docs/OPS-GUIDE.md`、`docs/VM-USAGE-GUIDE.md`
> - WSL2 重建：`docs/WSL2-DEVOPS-REBUILD-PLAN.md`
> - 平台审计：`docs/WSL2-PLATFORM-AUDIT.md`
> - 两代方案对比：`docs/WSL2-VS-PVE.md`
> - 经验教训（持续累积）：`docs/EXPERIENCE-LOG.md`
>
> 价值所在：**§0 本机环境实测**与 **§6 待确认决策点**记录了立项时的原始约束与取舍依据，是理解后续所有架构变更动因的起点。
>
> ---

---

## 0. 本机环境实测结果（决定方案的前提）

| 项目 | 实测值 | 影响 |
|---|---|---|
| CPU | i7-11390H，4 核 8 线程（低压 U） | 8 台虚拟机**不能同时满负荷**，需按需启停策略 |
| 内存 | 15.7 GB | **最大瓶颈**，必须精打细算（见 2.2 资源策略） |
| Hyper-V | vmcompute / vmms 服务运行中，无虚拟机 | 可直接使用，需新建虚拟交换机 |
| Vagrant | 2.4.9，无任何 box | 需要下载 box（Windows 版约 10GB+） |
| 磁盘 | C: 剩 44.6GB / D: 剩 758.9GB / E: 剩 1397GB | 所有虚拟机 VHDX 统一放 **E:\hyperv-vms** |

**结论**：可行，但受 15.7GB 内存限制，必须采用「常驻 2 台核心 + 6 台环境机按需启停」策略。

---

## 1. 总体架构

```
                      ┌────────────────────┐
                      │  Atomgit 云端仓库   │  ← 外部，天然冗余备份
                      └─────────▲──────────┘
                                │ push mirror（GitLab 推送）
┌────────────────────── 宿主机 Windows（Hyper-V + Vagrant）─────────────────────┐
│                                                                              │
│   ┌──────────────┐  Webhook/API  ┌──────────────┐                            │
│   │ GitLab CE    │◄─────────────►│ n8n 自动化   │                            │
│   │ gitlab.local │  CI 管道       │ n8n.local    │──SSH 部署──► 环境机        │
│   │ .10          │                │ .11          │                            │
│   └──────┬───────┘                └──────────────┘                            │
│          │ CI/CD 触发                                                         │
│   ┌──────────────────────────────────────────────┐                           │
│   │  dev-linux .21   test-linux .22   prod-linux .23   （Ubuntu 22.04）      │
│   │  dev-win   .31   test-win   .32   prod-win   .33   （Win Server 2022）   │
│   └──────────────────────────────────────────────┘                           │
│   内部网段 192.168.77.0/24（NAT），固定 IP，固定主机名                        │
└──────────────────────────────────────────────────────────────────────────────┘
```

## 2. 虚拟机清单（共 8 台）

| # | 主机名 | IP | 系统 | vCPU | 内存 | 磁盘(VHDX) | 用途 |
|---|---|---|---|---|---|---|---|
| 1 | gitlab-ce | 192.168.77.10 | Ubuntu 22.04 | 2 | **4GB**（调优后） | 80GB | GitLab CE 仓库源 |
| 2 | n8n | 192.168.77.11 | Ubuntu 22.04 | 2 | 1.5GB | 30GB | n8n 工作流编排 |
| 3 | dev-linux | 192.168.77.21 | Ubuntu 22.04 桌面版 | 2 | 3GB | 30GB | 开发环境（GNOME GUI） |
| 4 | test-linux | 192.168.77.22 | Ubuntu 22.04 桌面版 | 2 | 3GB | 30GB | 测试环境（GNOME GUI + Runner） |
| 5 | prod-linux | 192.168.77.23 | Ubuntu 22.04 桌面版 | 2 | 3GB | 30GB | 生产模拟（GNOME GUI） |
| 6 | dev-win | 192.168.77.31 | Win Srv 2022 | 2 | 3GB | 60GB | 开发环境（图形界面） |
| 7 | test-win | 192.168.77.32 | Win Srv 2022 | 2 | 3GB | 60GB | 测试环境（图形界面） |
| 8 | prod-win | 192.168.77.33 | Win Srv 2022 | 2 | 3GB | 60GB | 生产模拟（图形界面） |

**图形界面方案（全部免费，直接使用带 GUI 的镜像）**：Linux 三台 = **Ubuntu 22.04 桌面版镜像**（自带 GNOME 桌面，`gusztavvargadr/ubuntu-desktop-2204-lts`，免去服务器版后装桌面的步骤，RDP 远程）；Windows 三台 = **Windows Server 2022 Desktop Experience**（评估版自带完整图形界面，RDP 远程）。所有环境机同时开通 SSH 作为统一管理通道。

**内存账本**：常驻 GitLab(4) + n8n(1.5) = 5.5GB；环境机 1 台 Linux(3) + 1 台 Win(3) 同时在线 = 11.5GB，宿主保留 ~4GB 余量。**规则：环境机同时最多开 2 台（Windows 同时只开 1~2 台）。**

---

## 3. 关键设计决策

### 3.1 网络：可移植性的核心（满足需求 4）

- 新建 Hyper-V **内部虚拟交换机** `DevOps-Switch` + 宿主机 NAT，固定网段 `192.168.77.0/24`。
- 提供 `scripts/create-nat.ps1`：**在任何 Windows 机器上运行一次**，即重建相同网段、相同网关（192.168.77.1）与 NAT 转发。这是"换机不换平台"的基石。
- **单网卡架构（P1 实测后定稿）**：每台 VM 只有一张网卡连 DevOps-Switch，静态 IP `192.168.77.x` + 默认路由 `via 192.168.77.1`（宿主 NAT 上外网）+ 公共 DNS（114.114.114.114 / 223.5.5.5）。
  - 为什么不用双网卡（NIC2=Default Switch 做管理通道）：实测 Vagrant Hyper-V provider 对多 `public_network` 的附加不可靠（第二张网卡未挂载），且 DHCP 依赖 Default Switch 导致 VM 无默认路由、DNS 全挂。
  - 管理通道不依赖第二张网卡：Hyper-V provider 在 VM 无 IPv4 时**自动回退 IPv6 link-local**（fe80::）SSH/WinRM 连入，静态 IP 配好后切回 IPv4。已实测可行。
  - 换机时只需 create-nat.ps1 重建网段 + box 离线包导入，无其他网络依赖。
- 每台 VM 用**固定 IP + 固定主机名**，通过宿主 `/etc/hosts` 或 Windows hosts 映射 `gitlab.local`、`n8n.local`。
- 为什么不直接用 Hyper-V Default Switch（DHCP）：换机器后 DHCP 分配的 IP 会漂移，所有 CI 脚本、n8n 工作流、镜像配置全部失效。

### 3.2 资源策略（适配 15.7GB 内存）

1. **GitLab 调优**（omnibus）：`prometheus_monitoring['enable']=false`、`puma['worker_processes']=2`、`postgresql shared_buffers` 调小、关闭未用组件 → 内存占用压到 3.5~4GB。
2. **按需启停脚本**：`scripts/start-env.ps1 dev win` / `stop-env.ps1`，n8n 工作流也能通过宿主 OpenSSH 触发启停。
3. 环境机平时**关机不销毁**（`vagrant halt` 保留磁盘，`vagrant up` 秒回）。

### 3.3 Vagrant 多机架构（可移植性的执行层）

```
E:\data\gitCode\AIO\devops-infra\          ← 全部入库，托管到 Atomgit 备份
├── Vagrantfile                            ← 多机定义（YAML 配置驱动，8 台机器一套定义）
├── config/
│   └── machines.yml                       ← 机器清单（名称/IP/内存/box）
├── provisioning/
│   ├── gitlab.sh / n8n.sh / env-linux.sh / env-win.ps1
├── scripts/
│   ├── create-nat.ps1                     ← NAT 网段重建（迁移关键脚本）
│   ├── start-env.ps1 / stop-env.ps1
│   ├── gitlab-backup.ps1                  ← 每日备份到 E:\backups
│   └── gitlab-add-mirrors.ps1             ← 批量配置 Atomgit 镜像
└── n8n-workflows/                         ← n8n 工作流 JSON 导出（入库备份）
```

- **box 选型（免费 + 自带图形界面）**：
  - Ubuntu 环境机：`gusztavvargadr/ubuntu-desktop-2204-lts`（版本 2607.0.0，自带 GNOME 桌面 + Hyper-V provider；provisioning 仅补装 xrdp 提供 RDP 通道）
  - Ubuntu 服务机（gitlab-ce / n8n）：`generic/ubuntu2204`（无桌面需求，轻量）
  - Windows：`gusztavvargadr/windows-server-2022-standard`（Desktop Experience 完整图形界面，支持 Hyper-V + WinRM 自动配置）
  - Windows：`gusztavvargadr/windows-server-2022-standard`（支持 Hyper-V + WinRM，Desktop Experience 自带完整 GUI）
  - 下载后保留 .box 离线包在 `E:\vagrant-boxes\`，换机时 `vagrant box add` 直接导入，不依赖网络。
- **环境变量固定**：`VAGRANT_HOME=E:\vagrant\home`、`VAGRANT_DEFAULT_PROVIDER=hyperv`，所有 VHDX 落 `E:\hyperv-vms\`。
- **不依赖同步文件夹**（Hyper-V provider 的 SMB 同步需要凭据、易失败）：配置分发一律走 `git clone` / `curl` + inline provisioning。
- Windows 机通信统一走 **OpenSSH Server**（安装脚本启用），与 Linux 一致，n8n 的 SSH 节点即可通吃。

### 3.4 GitLab CE 虚拟机

- Ubuntu 22.04，安装 GitLab CE（omnibus 17.x），`external_url http://gitlab.local`（宿主 hosts 映射 192.168.77.10）。
- 开放 Web（80/443）、SSH（22）。
- 备份：`gitlab-backup create` + `/etc/gitlab/gitlab.rb` 每日归档到 `E:\backups\gitlab\`（由宿主机计划任务执行）。

### 3.5 Atomgit 双向对应（满足需求 5）

**方向定义**：本地 GitLab CE 是**主仓库源**，改动实时推送（push mirror）到 Atomgit 对应仓库；Atomgit 侧的外部协作改动可通过 n8n 定时拉回。

```
推送链路（自动）：
  本地 GitLab 仓库 push → GitLab CE push mirror（原生功能）→ Atomgit 对应仓库

自动化增强（n8n）：
  GitLab Webhook（push / project_create / mirror_status）→ n8n
   ├─ 新仓库创建时 → GitLab API 自动添加 Atomgit push mirror（PAT 存于 GitLab 加密存储）
   ├─ mirror 失败 → 自动重试 + 飞书/邮件告警
   └─ 定时轮询 → 检查所有项目 mirror 健康度（mirror_projects API）
```

- **实现要点**：
  1. Atomgit 生成**个人访问令牌（PAT）**，仅授权仓库读写。
  2. 批量为所有项目配置 push mirror：`scripts/gitlab-add-mirrors.ps1` 调用 GitLab API `POST /projects/:id/remote_mirrors`，URL 形如 `https://oauth2:<PAT>@atomgit.com/<用户名>/<仓库>.git`，**启用"仅镜像受保护分支"按需选择**。
  3. 镜像状态查询：`GET /projects/:id/remote_mirrors` 的 `last_successful_update_at` / `last_error`。
  4. GitLab CE 免费版**支持 push mirror**（这是 CE 一直保留的功能），无需升级订阅。

### 3.6 n8n 虚拟机

- Ubuntu 22.04 + Docker Compose 安装 n8n，数据卷持久化 `~/.n8n`。
- 工作流定期用 `n8n export:workflow --all` 导出到 `n8n-workflows/` 入库（备份 + 可迁移）。
- **预设工作流清单**：

| 工作流 | 触发 | 动作 |
|---|---|---|
| atomgit-mirror-health | 每 30 分钟 | 检查全部仓库 mirror 状态，失败重试 + 告警 |
| project-create-hook | GitLab Webhook | 新仓库自动配 Atomgit mirror |
| ci-deploy-dev / test / prod | GitLab push / MR 事件 | SSH 到对应环境机执行部署脚本（Linux 与 Windows 统一走 SSH） |
| env-lifecycle | 手动 / 定时 | 通过宿主 OpenSSH 执行 start-env.ps1 启停环境机 |
| nightly-backup | 每日 02:00 | 触发 GitLab 备份 + 导出 n8n 工作流 + 校验 mirror |
| notify | — | 飞书 / 邮件通知节点（可扩展钉钉、企业微信） |

### 3.7 GitLab Runner 与 CI/CD

- GitLab Runner（docker executor）安装于 **test-linux**，注册到 `http://gitlab.local`。
- 项目 `.gitlab-ci.yml` 标准流水线：`build → test（test-linux） → deploy（dev → test → prod，SSH 到对应环境机）`。
- Windows 环境机部署同样通过 SSH（启用 OpenSSH Server 后统一接口）。

---

## 4. 实施阶段（确认后按序执行）

| 阶段 | 内容 | 验收标准 |
|---|---|---|
| **P0 基建** | 创建 devops-infra 仓库；下载 3 个 box（Ubuntu Server 服务机 + Ubuntu Desktop 环境机 + Windows，大包可后台）；编写 Vagrantfile + machines.yml + create-nat.ps1；执行 NAT 脚本建网 | 网段 192.168.77.0/24 可 ping 通网关 |
| **P1 GitLab** | `vagrant up gitlab-ce`；安装并调优 GitLab CE；配置 hosts 映射；跑通备份脚本 | 浏览器访问 gitlab.local 可注册管理员、建仓、push |
| **P2 n8n** | `vagrant up n8n`；Docker 装 n8n；导入基础工作流骨架 | 访问 n8n.local，定时工作流可运行 |
| **P3 六台环境机** | 先建 3 台 Linux（含 Runner），再建 3 台 Windows；统一 SSH 接入 | 各环境机 SSH 可登录、可部署 hello-world |
| **P4 CI/CD 打通** | 示例项目 .gitlab-ci.yml：build→test→deploy 到 dev/test/prod | 一次 push 自动部署到 6 台环境机 |
| **P5 Atomgit 镜像** | Atomgit PAT；批量添加 mirror；n8n 监控工作流上线 | 本地 push 后 Atomgit 仓库同步；新仓库自动配镜像 |
| **P6 迁移演练** | 用 Hyper-V 导出 gitlab-ce 到模拟"新机器"，跑 create-nat.ps1 + vagrant up 验证 | 新机器上平台原样运行，IP/域名不变 |

---

## 5. 风险与限制（务必知晓）

1. **内存是硬约束**：15.7GB 下 8 台全开不现实，规则是"常驻 2 台 + 环境机按需"。长期建议升级到 32GB（i7-11390H 最大 64GB）。
2. **低压 CPU**：4 核 8 线程跑 Windows Server VM 编译/构建会偏慢，CI 任务尽量放 Linux。
3. **Windows box 体积大**（约 10~12GB 下载），首次下载耗时长；建议后台下载。
4. **Windows Server 评估版** 180 天过期；长期使用需正版授权（或改用已授权的 Windows 11 Pro 镜像）。
5. **Vagrant + Hyper-V 需管理员权限**运行终端；SMB 同步文件夹不可用 → 设计已规避（走 git/SSH）。
6. **Atomgit PAT 属于凭据**：仅存于 GitLab 加密存储与本地脚本，**不入库**（用 .gitignore + 环境变量注入）。
7. **Hyper-V 需 Windows 专业版/企业版**（已确认服务运行，说明系统满足）。

---

## 6. 待确认决策点

见会话中弹出的确认问题，主要四项：
1. Windows 环境机镜像选型（Server 2022 评估版 / Windows 11 Pro）
2. 资源策略（按需启停 / 先升级内存）
3. Atomgit 账号与 PAT 准备情况
4. 是否立即开始实施 P0（基建阶段）

> 确认后我将按 P0→P6 顺序执行，每阶段完成即向你汇报验收结果。
