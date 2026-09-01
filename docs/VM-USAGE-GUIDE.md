# VM 使用说明（gitlab-ce / n8n 干净基线版）

> 基线日期：2026-08-30（数据已清空，服务完整可用，可直接部署或迁移）
> 配套：`docs/OPS-GUIDE.md`（运维手册）、`docs/DevOps自动化平台设计方案.md`（架构设计）

## 1. 平台构成

| VM | 角色 | OS | IP | 内存/CPU | 磁盘 VHDX |
|---|---|---|---|---|---|
| gitlab-ce | 代码托管 + CI/CD 调度（GitLab CE 19.2.4, FreeBSD pkg 版） | FreeBSD 14 | 192.168.77.10 | 3584MB / 2vCPU | `generic-freebsd14-hyperv-x64.freshbox.vhdx` (~50GB) |
| n8n | 工作流自动化（n8n 容器）+ CI Runner（gitlab-runner 容器，docker executor） | Ubuntu 22.04 | 192.168.77.11 | 2048MB / 2vCPU | `generic-ubuntu2204-hyperv-x64.vhdx` (~34GB) |

- 网段：192.168.77.0/24（网关 .1 = 宿主 NAT，由 `scripts/create-nat.ps1` 幂等重建）
- 域名：`gitlab.local` → 192.168.77.10、`n8n.local` → 192.168.77.11（宿主与来宾 hosts 均已注入）

## 2. 基线状态（2026-08-30 清空后）

| 组件 | 状态 | 首次使用动作 |
|---|---|---|
| GitLab | ✅ 服务完整可用，**空实例**（无项目/组/用户，仅 root 管理员） | 浏览器登录 `http://gitlab.local`，`root / DevOps@2026`（建议立即改密） |
| n8n | ✅ 服务完整可用，**空实例**（未初始化 owner） | 访问 `http://n8n.local:5678` 或 `POST /rest/owner/setup` 初始化 admin |
| gitlab-runner | ✅ 容器运行中，**未注册**（config.toml 已清空 runner 段） | 按 §5.3 重新注册 |

> 基线 VHDX 备份：`E:\backups\vm\2026-08-30-clean-baseline\`（含数据备份在 `E:\backups\vm\2026-08-30-with-data\`）

## 3. 凭据与密钥

| 项 | 值 | 存放 |
|---|---|---|
| GitLab root | `DevOps@2026`（基线默认，建议改密） | — |
| n8n owner | `admin@devops.local / DevOps@2026`（初始化时设置） | — |
| SSH gitlab-ce | `ssh -i C:\Users\pc\gitlab_access root@192.168.77.10` | 私钥 `C:\Users\pc\gitlab_access`（公钥已注入 /root/.ssh/authorized_keys） |
| SSH n8n | `ssh -i <repo>\.vagrant\machines\n8n\hyperv\private_key vagrant@192.168.77.11` | 仓库内 per-instance 密钥 |
| GitLab API PAT | `glpat-9CPKDg9ZkmfHMLQkqv15C286MQp1OjEH.01.0w0r17z7d`（root，scopes: api/repo） | 见 OPS-GUIDE |
| Atomgit | `aohke` + PAT（.secrets/atomgit.env，不入库） | 云端镜像 |

## 4. 启动 / 停止 / 健康检查（宿主管理员 PowerShell）

```powershell
Start-VM -Name gitlab-ce, n8n        # 启动
# GitLab 自愈：gitlab_wait=300 + gitlab-heal 看门狗，重启/强停后 2.5-5min 自愈到 HTTP 302，无需人工干预

# 优雅停止（推荐）
ssh -i C:\Users\pc\gitlab_access root@192.168.77.10 "shutdown -p now"
ssh -i <repo>\.vagrant\machines\n8n\hyperv\private_key vagrant@192.168.77.11 "sudo shutdown -h now"
```

健康检查：`scripts/health-check.ps1`（GitLab HTTP / n8n HTTP / VM 状态 / 内存 / 磁盘，计划任务每 30 分钟）
- GitLab 就绪标志：`curl -sI http://192.168.77.10/` → `302`（502 "Waiting for GitLab to boot" 是 Puma 预载期正常现象）
- n8n 就绪标志：`curl -s http://192.168.77.11:5678/healthz` → `200`

## 5. 首次初始化指南（从基线开始使用）

### 5.1 GitLab
1. 浏览器 `http://gitlab.local` → `root / DevOps@2026` 登录
2. 建议：Profile → 修改 root 密码；关闭/限制注册（Admin → Settings → Sign-up）
3. 创建项目/组，或 `git clone http://gitlab.local/<group>/<repo>.git` 推送

### 5.2 n8n
1. 浏览器 `http://n8n.local:5678` → 进入 owner 初始化页，设 `admin@devops.local / DevOps@2026`
2. 或 API：`POST /rest/owner/setup {"email":"admin@devops.local","firstName":"Admin","lastName":"","password":"DevOps@2026"}`

### 5.3 CI Runner 注册（在 n8n VM 上）
1. 在 GitLab 创建 runner token（管理员 → CI/CD → Runners → New project/group runner），或 API：
   ```bash
   PAT=<root PAT>; curl -s -H "PRIVATE-TOKEN: $PAT" -X POST http://192.168.77.10/api/v4/user/runners \
     --data "runner_type=group_type" --data "group_id=<gid>" --data "description=docker-runner-n8n" \
     --data "run_untagged=true" --data "tag_list=docker,shared"
   ```
2. 编辑 `/opt/gitlab-runner/config.toml`（n8n 上，bind 挂载进容器）的 `[[runners]]`：
   - `url = "http://192.168.77.10"`、`token = "glrt-..."`（新 token）
   - `[runners.docker]` 保留：`extra_hosts`、`dns = ["223.5.5.5","114.114.114.114"]`、`environment = ["TZ=Asia/Shanghai"]`、`pull_policy = "if-not-present"`、`privileged = true`、`volumes = ["/cache"]`
3. `sudo docker restart gitlab-runner` → GitLab Runners 页确认 online

## 6. 备份（双轨架构）

> 2026-08-30 定稿：**整机级 = VHDX 复制 + VM 配置 JSON（组合，坏道兼容）；数据级 = GitLab rake / n8n 打包（重建 VM 后导入数据恢复）**。
> ⚠️ E 盘(USB Seagate)存在坏道：`Export-VM` 复制大 VHDX 会 CRC 失败(0x80070017)，故主方案用带重试的 robocopy `/J` + 配置导出；磁盘健康时也可用 `backup-vm.ps1`(Export/Import)。

### 6.1 整机级备份（可完整复原整个虚拟机）
```powershell
# 1) 先优雅关机目标 VM（保证一致性）
# 2) 复制虚拟磁盘（robocopy /J 自动重试，坏道可过）
robocopy "<VHDX 目录>" "E:\backups\vm\<Label>\<VMName>" "*.vhdx" /J /NP /R:2 /W:2
# 3) 导出 VM 配置（内存/CPU/网卡/COM/磁盘/检查点 → JSON，几十 KB）
scripts\export-vm-config.ps1 -VMName gitlab-ce,n8n -Label <Label>
```
- 当前已有：`E:\backups\vm\2026-08-30-with-data\*.vhdx` + `E:\backups\vm\configs\*-2026-08-30-with-data.json`（含数据）
- 干净基线后续：`E:\backups\vm\2026-08-30-clean-baseline\` + `...-clean-baseline.json`

### 6.2 整机级恢复（完整复原：New-VM 按配置 + 挂备份盘）
1. 按 `E:\backups\vm\configs\<VM>-<Label>.json` 手工 New-VM（Gen1/内存/CPU 见 JSON）
2. `Add-VMHardDiskDrive -VMName <VM> -ControllerType IDE -ControllerNumber 0 -ControllerLocation 0 -Path "<备份 vhdx>"`
3. `Connect-VMNetworkAdapter -VMName <VM> -SwitchName "DevOps-Switch"`（MAC 见 JSON，FreeBSD 静态 IP 不受影响）
4. 如需串口诊断：`Set-VMComPort -VMName <VM> -Number 1 -Path '\\.\pipe\<vm>com'`
- **替代（磁盘健康时）**：`scripts\backup-vm.ps1 -Restore -VMName gitlab-ce -ExportPath E:\backups\vm\exports\<Label>`（Export/Import 一键复原）
- 跨机器迁移：复制 vhdx + json 到目标机 → 按上述步骤建 VM（或 Export 目录整体拷贝后 Import-VM -Copy）

### 6.3 数据级备份（重建 VM 后导入数据恢复）
- **GitLab**：`scripts\gitlab-backup.ps1`（每日 03:00 计划任务，rake 全量 → E:\backups\gitlab\，保留 7 天）
  - 恢复：同版本 GitLab 上 `bundle exec rake gitlab:backup:restore BACKUP=<编号>`（先停 puma/sidekiq）
- **n8n**：`provisioning\backup-n8n.sh`（n8n VM 上 sudo 执行，打包 /opt/n8n/data → /opt/n8n-backups/，保留 7 份）
  - 恢复：解包回 /opt/n8n/data → `sudo docker restart n8n`（工作流/凭据/owner 全部恢复）
- **runner**：无业务数据，重建后按 §5.3 重新注册即可

## 7. 迁移到其他机器

1. 复制 `E:\backups\vm\<基线>\` 下两个 VHDX 到目标机
2. 目标机建网：管理员跑 `scripts\create-nat.ps1`（幂等重建 DevOps-Switch + NAT，网关 192.168.77.1）
3. 建 VM（Gen1）：
   ```powershell
   New-VM -Name gitlab-ce -Generation 1 -MemoryStartupBytes 3584MB
   Add-VMHardDiskDrive -VMName gitlab-ce -ControllerType IDE -ControllerNumber 0 -ControllerLocation 0 -Path "<拷贝的 gitlab vhdx>"
   Set-VMMemory -VMName gitlab-ce -DynamicMemoryEnabled $false -StartupBytes 3584MB
   Connect-VMNetworkAdapter -VMName gitlab-ce -SwitchName "DevOps-Switch"
   # n8n 同理：2048MB + ubuntu vhdx
   ```
4. 注入 hosts：`scripts\update-hosts.ps1`（gitlab.local/n8n.local）
5. 启动两台 → GitLab 自愈 2.5-5min → 按 §5 初始化

> ⚠️ 迁移后若 GitLab 内网 IP 变化：改 `/etc/rc.conf`（ifconfig_hn0）与 n8n 的 `/etc/netplan`，并更新 runner `config.toml` 的 `extra_hosts`/`url`。

## 8. 关键路径速查（来宾内）

| 项 | gitlab-ce (FreeBSD) | n8n (Ubuntu) |
|---|---|---|
| 服务管理 | `service gitlab start\|stop\|status`、`service postgresql`、`service redis` | `sudo docker ps`、`sudo docker restart n8n / gitlab-runner` |
| 数据目录 | PG: `/var/db/postgres/data18`；仓库: `/usr/local/www/gitlab/git-data`；配置: `/usr/local/www/gitlab/config` | n8n 数据: `/opt/n8n/data`；runner 配置: `/opt/gitlab-runner/config.toml` |
| 自愈看门狗 | `/usr/local/bin/gitlab-heal-watchdog.sh`（日志 /var/log/gitlab-heal.log） | 容器 `restart: unless-stopped` 自动恢复 |
| 时区 | Asia/Shanghai（CST） | Asia/Shanghai（CST），job 容器 TZ=Asia/Shanghai |

## 9. 常见问题

- **GitLab 502 卡 "Waiting for GitLab to boot"**：Puma 预载期正常，等 2.5-5min；超过 15min 查 `/var/log/gitlab-heal.log` 与 `service gitlab status`，手动 `service gitlab start`
- **CI job 下载外网超时**：runner 已配 IPv4 DNS（dl.google.com 只解析 IPv6 的坑，见 OPS-GUIDE §4.9b）
- **CI 全部 500**：job token 签名密钥丢失 → `scripts/tools/fix-gitlab-job-token-key.rb`（OPS-GUIDE §4.8）
- **磁盘脱机（E:）**：USB 外接盘 UASP 问题，见 OPS-GUIDE §4.1；脱机期间 VM 全部卡死
