---
name: devops-ops-runbook
description: 本地 DevOps 平台（Windows 11 宿主 + Hyper-V + GitLab CE FreeBSD pkg + n8n Docker + GitLab Runner）的日常运维速查与可执行 runbook。当需要启动/停止 VM、检查平台健康、重启 GitLab 服务、处理登录 422、排查 Puma 假死、维护 CI runner（config.toml 基线/子模块 403）、执行备份恢复、监控流水线、或诊断网络与磁盘问题时使用。覆盖 SSH 管理通道、看门狗自愈机制、全部踩坑后的标准操作与陷阱速记，可直接照做。
agent_created: true
---

# DevOps 平台日常运维 Runbook（devops-infra 工作空间）

> 本项目详细文档（配置唯一来源）：`E:\data\gitCode\AIO\devops-infra\docs\OPS-GUIDE.md`（§4 故障速查）
> 过程档案（每条问题的完整诊断/验证记录）：同目录 `EXPERIENCE-LOG.md`

## 环境速览
- 宿主：Windows 11 + **VirtualBox 7.x**（管理员 PowerShell；WorkBuddy 会话默认 IsAdmin=True）
- 双网卡（2026-09-03 定型）——**寻址规则见 OPS-GUIDE §4.27**：
  - natnetwork `DevOpsNet` = `192.168.77.0/24`（网关 .1）：guest 出网 + guest↔guest。
    **宿主侧无网卡、不可直连**，只能用端口转发。
  - host-only `192.168.56.0/24`（宿主 = 192.168.56.1，适配器"以太网 2"）：宿主→guest 直连。
- gitlab-ce（FreeBSD 14，pkg GitLab 19.2.4）：`.77.10`（出网）/ `.56.10`（宿主直连），web :80
- n8n（Ubuntu，docker 容器 `n8n`，含 docker-runner-n8n）：`.77.11` / `.56.11`，n8n :5678
- 宿主端口转发：gitlab-web 8080→.10:80、n8n-web 5679→.11:5678、ssh-gl 1922→.10:22、ssh-n8n 2222→.11:22
- 环境机（按需启停）：dev/test/prod-linux .21/.22/.23、dev/test/prod-win .31/.32/.33
- 项目 id（iyxsh 组）：AstrologAsStar=9、swisseph=10、devops-infra=11
- 凭据：root 密码/API PAT 在 `E:\data\gitCode\AIO\devops-infra\.secrets\`（gitlab_root.txt / gitlab_pat.txt）

## SSH 管理通道
> **宿主侧一律用 host-only `192.168.56.x`**（或端口转发 `127.0.0.1:1922/2222`）。
> 用 `192.168.77.x` 必然超时——VirtualBox NAT Network 不在宿主机建网卡。

```bash
# gitlab-ce（root，ed25519 密钥已注入）
ssh -i C:\Users\pc\gitlab_access root@192.168.56.10
# 等价端口转发：ssh -i C:\Users\pc\gitlab_access -p 1922 root@127.0.0.1

# n8n（vagrant 用户）
ssh -i "E:\data\gitCode\AIO\devops-infra\.vagrant\machines\n8n\hyperv\private_key" vagrant@192.168.56.11
# 等价端口转发：ssh -i <同上> -p 2222 vagrant@127.0.0.1
```

## 高频操作

### 1. VM 启停（宿主机管理员 PowerShell）
```powershell
VBoxManage startvm gitlab-ce --type headless
VBoxManage startvm n8n --type headless
VBoxManage controlvm n8n acpipowerbutton        # 优雅关机（等价 ACPI 按钮）
VBoxManage controlvm n8n poweroff               # 强停（仅紧急时）
VBoxManage list runningvms                      # 看在跑的
VBoxManage showvminfo gitlab-ce --machinereadable | Select-String VMState
# 也可以 guest 内 `service gitlab stop` + `shutdown -p now`（FreeBSD）
```
- 宿主开机**不会**自动拉起（用户要求手动）。需要开机自启才用
  `VBoxManage modifyvm <vm> --autostart-enabled on`（默认 off）。

### 2. GitLab 服务管理（guest 内）
```sh
service gitlab status        # 正常 = web/sidekiq/workhorse/gitaly 全 running
service gitlab restart       # Puma 假死 / 服务异常时
service gitlab-heal restart  # 重置看门狗（维护后清 TIMEOUT 假记录）
sysrc gitlab_heal_enable=YES # 自愈看门狗开关（gitlab_wait=300 + 90s 轮询，冷启 2.5~5min 自愈 302）
tail -n 50 /var/log/gitlab-heal.log
```
- **Puma 假死判据**（进程在但全挂）：`sockstat -4 -l | grep 8080` 无监听（FreeBSD 用 sockstat 不用 ss）→ `service gitlab restart`。特征：Web 全超时/502、runner 上传 artifacts 报 502（job 失败，retry 即可）。

### 3. 平台健康检查（宿主机）
```powershell
powershell -ExecutionPolicy Bypass -File "E:\data\gitCode\AIO\devops-infra\scripts\health-check.ps1"
# 6 项巡检（GitLab/n8n HTTP、常驻 VM 状态、宿主内存、E 盘空间、VM 内存压力），退出码 0/1，日志 E:\backups\gitlab\health.log
```
- 快速判活（宿主）：`curl -o /dev/null -s -w '%{http_code}' http://192.168.56.10/` 或 `http://127.0.0.1:8080/` → 302=GitLab 就绪。（勿用 `192.168.77.10`，宿主不可达）

### 4. 登录 422「The change you requested was rejected」（已根治，见 OPS-GUIDE §4.20）
- 根因：GitLab 19.2.4 org 作用域登录路由 CSRF bug——`POST /o/<org>/users/sign_in` **必 422**（全新 session 实测），无前缀 `/users/sign_in` 正常。未登录访问 `/o/default` 会被 302 进坑。
- 已修复：nginx rewrite `/o/<org>/users/sign_in` → `/users/sign_in`（保 method/body；旧配置备份 `gitlab.bak.20260901`）。**无需再动**。
- 复发检查：`ssh` 后 `grep -n "users/sign_in" /usr/local/www/gitlab/lib/support/nginx/gitlab`；升级 GitLab 大版本后需复测，官方修复可移除该 location 块。
- 浏览器残留旧实例 cookie 时：清空该站点浏览器数据再登录（新实例 session 不匹配也会 422）。

### 5. CI runner 维护（n8n VM）
```sh
# 重启 runner（是 docker 容器，不是 systemd 命令！）
sudo docker restart gitlab-runner
# 排查
journalctl -u gitlab-runner -n 20   # 看 "Configuration loaded"
sudo docker logs --tail 30 gitlab-runner
```
- **config.toml 基线**（`/opt/gitlab-runner/config.toml`；重装/注册后是默认值，必须补回，否则 CI 各种隐性失败）：
  `concurrent = 1`（n8n 内存墙）、`request_concurrency = 4`、`dns = ["223.5.5.5","114.114.114.114"]`（缺则 dl.google.com 只解析 IPv6 挂起）、`pull_policy = "if-not-present"`、`extra_hosts = ["gitlab.local:192.168.77.10","n8n.local:192.168.77.11"]`、`environment = ["TZ=Asia/Shanghai"]`、`volumes = ["/cache","/opt/ci-cache:/opt/ci-cache:rw","/usr/share/zoneinfo:/usr/share/zoneinfo:ro"]`（**zoneinfo 挂载必加**：job 基础镜像无 tzdata，缺则容器内时间 UTC 差 8h，CI 日志时间戳全错）。改完无需 restart（3s 热重载）。
- **流水线日志时间差 8 小时（双层根因，2026-09-01 修复）**：① GitLab 应用层 `gitlab.yml` 的 `time_zone` 默认 UTC → 改 `time_zone: 'Asia/Shanghai'` + `service gitlab restart`；验证 `su -m git -c 'cd /usr/local/www/gitlab && RAILS_ENV=production bin/rails runner "puts Time.zone.name"'`（**必须 RAILS_ENV=production**，否则 development 报 `undefined method 'lookbook'`）。② runner 容器层 = 上面 volumes 的 zoneinfo 挂载。系统时钟三机（宿主机/gitlab-ce/n8n）均正常 +0800，别误判为时钟漂移。详见 OPS-GUIDE §4.21 / EXPERIENCE-LOG E28。
- **子模块 403**：GitLab 19 新建项目默认 `job_token_scope.inbound_enabled=true` → 给**子模块项目**加父项目白名单（方向别反）：
  `curl -X POST -H "PRIVATE-TOKEN: $PAT" -H "Content-Type: application/json" -d '{"target_project_id":<父id>}' "http://gitlab.local/api/v4/projects/<子模块id>/job_token_scope/allowlist"`
- **runner 装法**：TUNA pool 直拉 .deb 解包（`mirrors.tuna.tsinghua.edu.cn/gitlab-runner/ubuntu/pool/main/g/gitlab-runner/`，14MB/s；官方源 0.09MB/s）。

### 6. 备份/恢复（VirtualBox 双层方案，OPS-GUIDE §5）
```powershell
# ① 数据级（可在线）：GitLab rake + nginx config -> E:\backups\gitlab
powershell -ExecutionPolicy Bypass -File "E:\data\gitCode\AIO\devops-infra\scripts\gitlab-backup.ps1"
#    一键数据级（含 n8n）：scripts\backup-all.ps1
# ② 整机级（VM 必须 Off）：VMDK 快照 C: -> E:\backups\vm\snapshots
powershell -ExecutionPolicy Bypass -File "E:\data\gitCode\AIO\devops-infra\scripts\vm-snapshot.ps1"
# ③ 查看已有备份（只读）：scripts\list-backups.ps1
```
- **铁律**：整机快照必须跨盘（C:→E:），且不要对运行中 VM 做；不要叠自动任务（备份一律手动触发）。
  历史教训：同盘并发读写 50GB 触发 USB CRC `0x80070017`。
- **前置检查**：`service gitlab status` 必须 **Gitaly running**。Gitaly 没起来时 rake 备份
  会走完 DB dump 后在仓库阶段全量报 `dial unix .../gitaly.socket: connection refused`，
  产出的 tar **不含仓库**（等于废备份）。先 `service gitlab restart`。

### 7. 流水线监控（宿主机）
```bash
PAT=$(cat "E:/data/gitCode/AIO/devops-infra/.secrets/gitlab_pat.txt")
curl -s --header "PRIVATE-TOKEN: $PAT" "http://192.168.56.10/api/v4/projects/9/pipelines?per_page=3" | jq '.[]|{iid,ref,status}'
curl -s --header "PRIVATE-TOKEN: $PAT" "http://192.168.56.10/api/v4/projects/9/pipelines/<iid>/jobs?per_page=100"
# 宿主侧也可用端口转发：http://127.0.0.1:8080/api/v4/...
```
- 重跑流水线必须走 push 语义：`git commit --allow-empty -m retry && git push`（API 创建 pipeline 会 400 "would have been empty"）。

### 8. 陷阱速记（细节均见 OPS-GUIDE / EXPERIENCE-LOG）
- PowerShell 5.1 脚本必须 **UTF-8 with BOM**；curl 下载大文件**禁用 --retry**（会 -C - 循环续传）。
- ~~Gen2 VM 启动顺序 `Set-VMFirmware`~~：Hyper-V 时代经验，VirtualBox 平台不再适用；启动顺序用
  `VBoxManage modifyvm <vm> --boot1 disk --boot2 net`。
- FreeBSD GitLab **无 `gitlab-rails`/`gitlab-rake`** 二进制；Rails 入口：`su -m git -c 'cd /usr/local/www/gitlab && RAILS_ENV=production bin/rails runner <script>'`。
- GitLab 19.2 两个 CI bug：`POST /pipeline?ref` 400（必须 push）；`environment:` 关键字报错（去掉）。
- 交叉编译必须显式 `-DCMAKE_SYSTEM_NAME=Windows` 等（CMake 不自动推断；产物落错目录）。
- 预编译二进制**绝不入库**（glibc libswe.a 曾致 musl 链接失败）——SWE 走源码构建 + git submodule（相对 URL `../swisseph.git`）。
- E 盘（USB Seagate 4.6TB）UASP/坏道历史：DisableUAS=1 已写注册表，需物理重插/重启宿主落地；大文件操作避开与 VHDX 同盘并发。
