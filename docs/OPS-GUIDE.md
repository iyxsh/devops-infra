# DevOps 平台运维手册（OPS GUIDE）

> 本手册沉淀本项目全部关键经验与操作流程，随项目仓库（GitLab + Atomgit）迁移。
> 最后更新：2026-08-28

---

## 1. 架构总览

| 项 | 值 |
|---|---|
| 网段 | 192.168.77.0/24（网关 .1 = 宿主 NAT，DNS 114.114.114.114/223.5.5.5） |
| 交换机 | DevOps-Switch（Hyper-V 内部），NAT 名 DevOps-NAT |
| GitLab | `http://gitlab.local`（192.168.77.10，FreeBSD 14，4GB RAM，puma 单进程） |
| n8n | `http://n8n.local:5678`（192.168.77.11，Ubuntu 22.04，1.5GB，Docker） |
| CI Runner | Docker 容器跑在 n8n VM（docker-runner，在线） |
| 数据 | E:\hyperv-vms、E:\vagrant\home、E:\backups\gitlab |

### 凭据（勿外泄，均存 .secrets/）
| 凭据 | 位置 |
|---|---|
| GitLab root / DevOps@2026 | 记忆 + 需改（建议后续改） |
| GitLab admin PAT | glpat-9CPKDg...（API 用，有效期 1 年） |
| n8n admin@devops.local / DevOps@2026 | — |
| Atomgit PAT | `.secrets/atomgit.env`（ATOMGIT_USER=aohke） |
| GitLab VM SSH key | `.secrets/gitlab_backup_rsa`（已部署到 root authorized_keys） |
| GitLab Runner 注册 token | rails runner 读取 `ApplicationSetting.current.runners_registration_token` |

## 2. VM 生命周期

### 启动（宿主机管理员 PowerShell）
```powershell
Start-VM -Name gitlab-ce    # 或 n8n / runner
# GitLab 慢启动：puma 预加载 ~100s 超时，需手动
ssh -i .secrets/gitlab_backup_rsa root@192.168.77.10 "service gitlab start"
```
- n8n 容器自动重启（restart: unless-stopped）；runner 容器同。
- **顺序**：GitLab(4GB) + n8n(1.5GB) 同时跑需宿主机 ≥3GB 空闲；加 CI job 时 n8n VM 需 ≥800MB 空闲。

### 停止
```powershell
# 优雅关机（避免 SU 不一致）
ssh root@192.168.77.10 "shutdown -p now"
Stop-VM -Name n8n -Force   # Linux 可强制
```
> ⚠️ **勿频繁 -Force 停 FreeBSD**：会产生 UFS 软更新不一致 → 启动卡 fsck（见 §4.2）

## 3. 网络重建（迁移/断网后）
```powershell
powershell -ExecutionPolicy Bypass -File scripts/create-nat.ps1   # 幂等重建 NAT + vNIC
# 验证：vNIC 192.168.77.1 存在 + Get-NetNat 有 DevOps-NAT
```
- VM 静态 IP 已固化在 rc.conf / netplan（Vagrantfile + provisioning 生成）
- **DNS 坑**：GitLab VM 曾残留 Default Switch DNS（172.29.144.1）→ 外网解析失败。已持久化 `/etc/resolvconf.conf` + `/etc/resolv.conf`

## 4. 常见故障速查

### 4.1 E 盘（D/E 同盘）脱机
- **根因**：USB 外接盘 UASP 模式 + 电源管理
- **修复**：禁用 UASP（设备管理器对应 USB 控制器）→ 重插 → 显示为 USB Attached SCSI
- **提示**：E 盘脱机时所有 VM 卡死；务必先备份（§5）

### 4.2 FreeBSD 启动卡 fsck（"UNEXPECTED SOFT UPDATE INCONSISTENCY"）
- **根因**：强制关机产生 SU 不一致；已根治：`tunefs -n disable`（软更新）+ `-j disable`（journal）
- **如再发生**：救援盘（C:\Users\pc\rescue\*.vhdx 挂 IDE + gitlab VHDX 挂 SCSI + Default Switch）→
  `fsck -fy /dev/da1p2` → 切回独立启动
- **诊断启动卡死**：`scripts/tools/serial-reader.ps1 -VMName gitlab-ce`（需 VM COM1 → \\.\pipe\gitlabce-com1）

### 4.3 GitLab NOSCRIPT 500（rate limit）— 已修复（重点）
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

### 4.4 GitLab puma 慢启动（"Waited 120s for pids"）
- 预加载 ~100s 超 rc 等待 → `service gitlab start` 手动拉起即可（PID 文件最终会写）
- 内存优化已做：puma workers=0（单进程）、threads=4；sidekiq 并发 3；PG max_connections=50

### 4.5 Git credential 弹窗（helper-selector）
- **根因**：PortableGit system gitconfig `credential.helper=helper-selector`
- **修复**：改 `etc/gitconfig` 为 `helper = store`；remote URL 内嵌 token 时不触发

### 4.6 n8n 常见问题
| 问题 | 修复 |
|---|---|
| Secure cookie 报错 | compose 加 `N8N_SECURE_COOKIE=false`（provisioning/n8n.sh 已含） |
| 容器 Restarting（权限） | `chown -R 1000:1000 /opt/n8n/data` |
| 工作流导入 | CLI：`docker exec n8n n8n import:workflow --input=...`（connections 用节点 name + 顶层 id） |

### 4.7 Windows OpenSSH 私钥 "too open"
- `icacls key /inheritance:r /grant:r "$env:USERNAME:R"`（PowerShell 传参给 ssh 的远程命令需 base64 编码，见 §6）

### 4.8 CI job token 签名密钥缺失（CI 全部 500 — 已修复，重点）
- **症状**：PATCH /api/v4/jobs/:id/trace 500（runner 无法回传日志 → job 卡 running）；无任何应用日志（异常在 Rack::Attack 中间件层，`action_dispatch.exception` 才有）
- **根因**：GitLab setup 时未生成 `application_settings.ci_job_token_signing_key` → Rack::Attack throttle 解码 job token JWT 抛 `RuntimeError: CI job token signing key is not set`
- **修复**：`scripts/tools/fix-gitlab-job-token-key.rb`（rails runner 生成 RSA-2048 写入设置）→ 重启 gitlab
- **排查方法**：Rack::MockRequest.env_for 模拟请求后读 `env['action_dispatch.exception']`（ShowExceptions 存入）
- **注意**：重新安装/恢复 GitLab 后若 CI 500，先跑此脚本

### 4.9 CI runner 容器 DNS（gitlab.local 解析失败）
- **症状**：job 失败 `fatal: Could not resolve host: gitlab.local`（git clone 阶段）
- **根因**：runner 的 docker executor job 容器无 hosts 映射
- **修复**：`/opt/gitlab-runner/config.toml` 的 `[runners.docker]` 加
  `extra_hosts = ["gitlab.local:192.168.77.10", "n8n.local:192.168.77.11"]` + 重启 runner 容器
- **job token 获取**：`bin/rails runner -e production "b = Ci::Build.find(N); puts b.token"`（测 trace API 用真实 token）

### 4.10 GitLab 19.2 CI 配置 bug（两个，均有绕过）
1. **deploy 阶段 job 带 environment/only → script 校验报错**（"script configshould be a string or a nested array"）
   - merged_yaml 正确但校验失败（GitLab 19.2 解析 bug）
   - **绕过**：deploy job **不要用 environment/only**（个人项目不需要环境页）；script 用单行
2. **runner docker pull_policy [always] 卡镜像拉取**（n8n VM 内存紧张时）
   - **绕过**：config.toml `[runners.docker] pull_policy = "if-not-present"`（本地有镜像就不拉）
- **参考**：devops-demo 的 .gitlab-ci.yml（test + deploy 两阶段，106s 跑通）

## 5. 备份与恢复

### 每日自动备份（已配置计划任务 "GitLab Daily Backup" 03:00）
```
scripts/gitlab-backup.ps1  → E:\backups\gitlab\（备份 tar + config tgz）
```
- 手动：`powershell -File scripts/gitlab-backup.ps1`
- 备份前若报 `shared/agent_plan_content` 缺失 → `mkdir -p` 该目录

### GitLab → Atomgit 自动镜像（push mirror）
- devops-infra 已配（id=1）；push 后 ~90s 自动同步
- 新项目：`scripts/gitlab-add-mirrors.ps1 -GitLabPAT xxx`（Atomgit API 401 时手动建仓）

### 恢复
1. 装好同版本 GitLab → 停止 puma/sidekiq → `bundle exec rake gitlab:backup:restore BACKUP=<编号>`
2. 恢复 config（gitlab-config tgz）

## 6. 脚本编写铁律（踩坑总结）

1. **PowerShell 5.1 `-File` 模式**：传参给 ssh 时**引号会被破坏**（`cd /x && cmd` 变 `pwd=/root`）→ **远程命令必须 base64 编码**：
   ```powershell
   $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($remoteCmd))
   & ssh @sshArgs "echo $b64 | base64 -d | sh"
   ```
2. 函数返回：ssh 输出会污染返回值 → `| ForEach-Object { Write-Host $_ }`，函数只 return exit code
3. **.ps1 保存 UTF-8 with BOM**（PS5.1 正确解析中文）
4. 改 gem/库代码后**必须清 bootsnap 缓存**再重启（GitLab）
5. 私钥文件权限必须收紧（Windows OpenSSH 检查）

## 7. 关键文件索引

| 文件 | 用途 |
|---|---|
| config/machines.yml | 全部 VM 唯一配置源（box/IP/内存/脚本） |
| Vagrantfile | vagrant 定义（common_env 含 GITLAB_RUNNER_TOKEN） |
| provisioning/*.sh | 机器初始化脚本（gitlab/n8n/runner） |
| scripts/create-nat.ps1 | 网段重建 |
| scripts/gitlab-backup.ps1 | 每日备份 |
| scripts/tools/serial-reader.ps1 | 串口诊断 |
| .secrets/ | 凭据（gitignore，勿入库） |

## 8. 待办 / 已知问题
- ⚠️ **CI job 卡住**：GitLab 19.2 PATCH /api/v4/jobs/:id/trace 500（无日志，组件单独测正常）→ 疑为 pkg 包 bug，**升级 GitLab 或等官方修复**
- GitLab root 密码建议更换
- runner 注册 token 会随 GitLab 重置变化（重注册用 §1 命令读取）
