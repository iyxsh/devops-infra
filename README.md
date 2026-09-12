# devops-infra — 本地 DevOps 自动化平台（Hyper-V + Vagrant）

2 台常驻虚拟机：GitLab CE 仓库源 + n8n 自动化编排；另有 6 台图形界面环境机（dev/test/prod × linux/win）仅规划、按需置备。

## 架构

| 主机名 | IP | 系统 | 用途 |
|---|---|---|---|
| gitlab-ce | 出网 `192.168.77.10` / 宿主直连 `192.168.56.10` | FreeBSD 14 | GitLab CE 19.x（http://gitlab.local） |
| n8n | 出网 `192.168.77.11` / 宿主直连 `192.168.56.11` | Ubuntu 22.04 | n8n（http://n8n.local:5678） |
| dev-linux / test-linux / prod-linux | .21/.22/.23 | Ubuntu 22.04 桌面版（GNOME） | 开发/测试/生产 |
| dev-win / test-win / prod-win | .31/.32/.33 | Win Srv 2022 Desktop | 开发/测试/生产 |

网络（单网卡架构）：每台 VM 一张网卡 → 内部交换机 `DevOps-Switch`，静态 IP 192.168.77.x + 默认路由 via 192.168.77.1（宿主 NAT 上外网）。vagrant 管理通道在 VM 无 IPv4 时自动走 IPv6 link-local（Hyper-V provider 特性），配置完成后切回 192.168.77.x。

## 快速开始

```powershell
# 0. 管理员 PowerShell
Set-ExecutionPolicy Bypass -Scope Process -Force

# 1. 重建内网（每台新宿主机只需一次）
.\scripts\create-virtualbox-net.ps1

# 2. 写入宿主机 hosts
.\scripts\update-hosts.ps1

# 3. 启动虚拟机（按需）
vagrant up gitlab-ce        # GitLab 为 FreeBSD 14: vagrant box add generic/freebsd14 --provider hyperv
# 环境机桌面镜像: vagrant box add gusztavvargadr/ubuntu-desktop-2204-lts --version 2607.0.0 --provider hyperv
.\scripts\vm-power.ps1 start       # 启动平台 VM（gitlab-ce + n8n, headless）
.\scripts\vm-power.ps1 stop        # 优雅关闭平台 VM（ACPI）
.\scripts\vm-power.ps1 status      # 查看 VM 状态
```

## 环境变量（PowerShell 会话）

```powershell
$env:VAGRANT_HOME = 'E:\vagrant\home'   # box 缓存与 vagrant 元数据
$env:VAGRANT_DEFAULT_PROVIDER = 'hyperv'
```

## 目录

- `Vagrantfile` + `config/machines.yml` — 全部虚拟机定义（改 IP/内存只改 yml）
- `provisioning/` — 初始化脚本（GitLab / n8n / 环境机 GUI / Runner / Win）
- `scripts/` — create-nat（迁移关键）、启停、备份、Atomgit 镜像
- `.secrets/` — 凭据（已 gitignore，不入库）
- `n8n-workflows/` — n8n 工作流导出（可迁移 / 版本化）

## 迁移到新机器（3 步）

1. 安装 VirtualBox + Vagrant（管理员），拷贝 `C:\VirtualBoxVMs`（VMDK）与 `E:\vagrant\home`（box 缓存）
2. 管理员运行 `.\scripts\create-virtualbox-net.ps1`（重建 natnetwork DevOpsNet 192.168.77.0/24）
3. `VBoxManage startvm gitlab-ce --type headless`（或环境机 `vagrant up --provider virtualbox`）

## 关键凭据

- GitLab root 密码：`G1tL@b-Dev0ps-R00t-2026!`（见 `.secrets/gitlab_root.txt`，权威来源；P1 后建议改密）
- GitLab 数据库 git 用户密码：`gitlabpass`（仅本机 local trust，见 gitlab.sh）
- Windows VM：vagrant / vagrant（gusztavvargadr box 默认用户，带完整桌面体验）
- Atomgit：见 `.secrets/atomgit.env`（PAT 仅授权 git 推送）

## GitLab (FreeBSD) 说明

- 安装方式：`pkg install gitlab-ce`（官方源 pkg.freebsd.org 直连实测 4.8MB/s；国内镜像清华/USTC/阿里均不可用——403/404）
- 安装文档依据：mfechner/freebsd-gitlab-docu 19.2-freebsd.md（`config/machines.yml` 配置，非 Omnibus 的 gitlab.rb）
- 组件：PostgreSQL 18 + Redis 8(unix socket) + Puma/Sidekiq + Gitaly + Workhorse + Nginx
- 服务管理（VM 内）：`service gitlab start|stop|status`、`service nginx`、`service postgresql`、`service redis`
- 备份：已取消脚本化备份，改为**手动 VirtualBox 导出**（VirtualBox 管理器 → 文件 → 导出虚拟电脑 → E: 目标路径 → `.ova`）；详见 OPS-GUIDE §5。
- 升级：见 https://gitlab.com/mfechner/freebsd-gitlab-docu/tree/master/update（patch 版直接 pkg upgrade）
