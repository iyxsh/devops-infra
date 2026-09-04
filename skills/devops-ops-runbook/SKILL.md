---
name: devops-ops-runbook
description: 本地 DevOps 平台（Windows 11 宿主 + VirtualBox + GitLab CE FreeBSD pkg + n8n Docker + GitLab Runner systemd）的**总入口 runbook**：判断问题属于「业务层」还是「服务层」，并路由到对应技能。当需要启动/停止 VM、检查平台健康、判断 GitLab 服务异常该用哪个技能、处理登录 422、排查 Puma 假死、维护 CI runner（config.toml 基线/子模块 403）、执行手动导出备份或诊断网络与磁盘问题时使用。业务层（服务健康，项目/流水线/API）→ 用 `gitlab-ops`；服务层（服务本身/VM/guest 配置）→ 用 `gitlab-service-ops`；全量重置 → `gitlab-freebsd-reset`。覆盖 SSH 管理通道、看门狗自愈机制、全部踩坑后的标准操作与陷阱速记，可直接照做。
agent_created: true
---

# DevOps 平台日常运维 Runbook（devops-infra 工作空间）

> 本项目详细文档（配置唯一来源）：`E:\data\gitCode\AIO\devops-infra\docs\OPS-GUIDE.md`（§4 故障速查）
> 过程档案（每条问题的完整诊断/验证记录）：同目录 `EXPERIENCE-LOG.md`

## 0. 先路由，再动手 —— 业务层 vs 服务层（2026-09-04 定稿）

**先判断问题属于哪一层，再选对应技能。混用是历史教训（见 EXPERIENCE-LOG E32）。**

| 判断 | 属于 | 用哪个技能 |
|---|---|---|
| 服务健康，查/改**应用数据**（项目、流水线、作业日志、MR、Runner 业务、镜像、Release、用户、Token） | **业务层** | `gitlab-ops`（REST API + git，**零 SSH**；工具 `scripts/gitlab-api.ps1`） |
| **服务本身**问题：服务起不来、组件异常（Gitaly/Puma）、VM 启停、guest 内配置（时区/nginx/422）、runner systemd 服务、n8n 容器 | **服务层** | `gitlab-service-ops`（工具 `scripts/guest-exec.ps1` 白名单 Op + VBoxManage） |
| 全量清空/重置/DB 损坏/孤儿仓库（**破坏性**） | 服务层·L3 | `gitlab-freebsd-reset` |
| VM 起不来/引导故障/网络救援 | 服务层·L3 | `vagrant-virtualbox-ops` + vagrant ssh |

**SSH 分层铁律**（越靠前越优先，能不上 SSH 就不上 SSH）：
- L0 宿主脚本 / Web UI / REST API —— 完全不需要 SSH
- L1 `scripts/guest-exec.ps1 -Op <白名单>` —— 常规服务运维主通道
- L2 `scripts/guest-exec.ps1 -Repair -Reason "..." -Raw "<cmd>"` —— 白名单外修复（有审计）
- L3 vagrant ssh / VBoxManage 救援 / 专用重置技能 —— VM 起不来时

**禁止**临场手写 `ssh ... <随意命令>`；白名单缺动作就补 Op，不走 -Raw 捷径。
本技能其余章节为「高频操作速查」，涉及 guest 的操作请一律改用 guest-exec.ps1 执行。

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
# 6 项巡检（GitLab/n8n HTTP、常驻 VM 状态、宿主内存、E 盘空间、VM 内存压力），退出码 0/1，日志 E:\backups\health\health.log
```
- 快速判活（宿主）：`curl -o /dev/null -s -w '%{http_code}' http://192.168.56.10/` 或 `http://127.0.0.1:8080/` → 302=GitLab 就绪。（勿用 `192.168.77.10`，宿主不可达）

### 4. 登录 422「The change you requested was rejected」（已根治，见 OPS-GUIDE §4.20）
- 根因：GitLab 19.2.4 org 作用域登录路由 CSRF bug——`POST /o/<org>/users/sign_in` **必 422**（全新 session 实测），无前缀 `/users/sign_in` 正常。未登录访问 `/o/default` 会被 302 进坑。
- 已修复：nginx rewrite `/o/<org>/users/sign_in` → `/users/sign_in`（保 method/body；旧配置备份 `gitlab.bak.20260901`）。**无需再动**。
- 复发检查：`ssh` 后 `grep -n "users/sign_in" /usr/local/www/gitlab/lib/support/nginx/gitlab`；升级 GitLab 大版本后需复测，官方修复可移除该 location 块。
- 浏览器残留旧实例 cookie 时：清空该站点浏览器数据再登录（新实例 session 不匹配也会 422）。

### 5. CI runner 维护（n8n VM）
```sh
# ★ runner 是 systemd 服务，不是 docker 容器（2026-09-04 实证修正；
#   曾误用 docker restart；docker ps 里只有 n8n 与 runner 派生的 job 容器）
sudo systemctl restart gitlab-runner     # 重启
systemctl status gitlab-runner           # 状态（Main PID=gitlab-runner run --config /etc/gitlab-runner/config.toml）
sudo journalctl -u gitlab-runner -n 20   # 排查：看 "Configuration loaded"
```
- **config.toml 基线**（`/etc/gitlab-runner/config.toml`，**不是** /opt/gitlab-runner；重装/注册后是默认值，必须补回，否则 CI 各种隐性失败）：
  `concurrent = 1`（n8n 内存墙）、`request_concurrency = 4`、`dns = ["223.5.5.5","114.114.114.114"]`（缺则 dl.google.com 只解析 IPv6 挂起）、`pull_policy = "if-not-present"`、`extra_hosts = ["gitlab.local:192.168.77.10","n8n.local:192.168.77.11"]`、`environment = ["TZ=Asia/Shanghai"]`、`volumes = ["/cache","/opt/ci-cache:/opt/ci-cache:rw","/usr/share/zoneinfo:/usr/share/zoneinfo:ro"]`（**zoneinfo 挂载必加**：job 基础镜像无 tzdata，缺则容器内时间 UTC 差 8h，CI 日志时间戳全错）。改完无需 restart（3s 热重载）。
- **流水线日志时间差 8 小时（双层根因，2026-09-01 修复）**：① GitLab 应用层 `gitlab.yml` 的 `time_zone` 默认 UTC → 改 `time_zone: 'Asia/Shanghai'` + `service gitlab restart`；验证 `su -m git -c 'cd /usr/local/www/gitlab && RAILS_ENV=production bin/rails runner "puts Time.zone.name"'`（**必须 RAILS_ENV=production**，否则 development 报 `undefined method 'lookbook'`）。② runner 容器层 = 上面 volumes 的 zoneinfo 挂载。系统时钟三机（宿主机/gitlab-ce/n8n）均正常 +0800，别误判为时钟漂移。详见 OPS-GUIDE §4.21 / EXPERIENCE-LOG E28。
- **子模块 403**：GitLab 19 新建项目默认 `job_token_scope.inbound_enabled=true` → 给**子模块项目**加父项目白名单（方向别反）：
  `curl -X POST -H "PRIVATE-TOKEN: $PAT" -H "Content-Type: application/json" -d '{"target_project_id":<父id>}' "http://gitlab.local/api/v4/projects/<子模块id>/job_token_scope/allowlist"`
- **runner 装法**：TUNA pool 直拉 .deb 解包（`mirrors.tuna.tsinghua.edu.cn/gitlab-runner/ubuntu/pool/main/g/gitlab-runner/`，14MB/s；官方源 0.09MB/s）。

### 6. 备份（手动 VirtualBox 导出，详见 OPS-GUIDE §5）
- **备份**：已取消全部备份脚本（`gitlab-backup.ps1` / `backup-all.ps1` / `vm-snapshot.ps1` / `list-backups.ps1` / `backup-n8n.sh`）。改为**人工用 VirtualBox 导出**：
  - GUI：VirtualBox 管理器 → 选中 VM → `文件 → 导出虚拟电脑` → 选 E: 目标路径 → 导出 `.ova`（含整台 VM）。
  - CLI：`VBoxManage exportvm <vm> --output E:\backups\vm\exports\<vm>-<日期>.ova`
- **铁律**：导出前 VM 必须 **Off**（先 `VBoxManage controlvm <vm> acpipowerbutton`）；导出目标盘不要与源 VMDK 同盘（源在 C:，导到 E: 即满足跨盘），同盘并发 I/O 触发 USB CRC `0x80070017`。
- **恢复**：`VBoxManage import <vm>.ova` → 重连网卡（natnetwork `DevOpsNet` + host-only，见 OPS-GUIDE §4.23/§4.27）→ 启动。`.ova` 已含完整磁盘（GitLab `/usr/local/www/gitlab` 数据、n8n `/opt/n8n/data`），无需单独恢复应用数据。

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
