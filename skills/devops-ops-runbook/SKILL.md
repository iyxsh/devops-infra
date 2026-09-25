---
name: devops-ops-runbook
description: 本地 DevOps 平台**总入口 runbook**。⚠️ 2026-09-18 起平台已换代：**WSL2 + 原生 docker-ce 容器化极狐 GitLab + Runner + Registry + n8n + PostgreSQL**（详见 `wsl2-docker-devops-platform`）；VirtualBox / PVE / FreeBSD 属**已退役旧栈**，仅保留排障参考。职责只有一个：**判断问题属于哪一层、路由到哪个技能/文档**——业务层（服务健康，应用数据/流水线）→ gitlab-cli-skills（glab CLI，官方通用技能）；服务层（服务本身/VM 启停/guest 配置）→ gitlab-service-ops；全量重置 → gitlab-freebsd-reset（L3）；平台网络/VM 创建/救援通道 → vagrant-virtualbox-ops；迁移档案 → OPS-GUIDE §4.22-4.25。任何 devops 平台问题（VM 起不来、GitLab 打不开、CI 挂、网络不通、登录 422、runner 异常、备份、健康巡检）都先查本技能的 §0 路由表再动手，不要直接裸 SSH 临场拼命令。
agent_created: true
---

# DevOps 平台 Runbook（devops-infra）—— 先路由，再动手

> 详细文档（配置唯一来源）：`docs/OPS-GUIDE.md`（§4 故障速查）；过程档案：`docs/EXPERIENCE-LOG.md`
> 技能库地图与知识点归属：`skills/README.md`

## 0. 路由决策树（唯一职责，2026-09-04 定稿）

**拿到任何平台问题，先对号入座，再打开对应技能照做。混用是历史教训（E32）。**

| 症状关键词 | 属于 | 去哪个技能 |
|---|---|---|
| **现役平台层**：WSL2 起不来/过一会儿自己掉线/重启不自愈、宿主 8080·5678·5050·8929 不通、CI `git clone` 或 registry push 失败、GitLab webhook 打不到 n8n、n8n 登录不上、`.wslconfig` 调优、C: 被吃满 | **平台层（现役）** | `wsl2-docker-devops-platform`（脚本在 `devops-infra/wsl2/`，审计在 `docs/WSL2-PLATFORM-AUDIT.md`） |
| 查/改**应用数据**：项目、分支、提交、MR、流水线、作业日志、Runner 业务（列表/注册）、镜像、Release、用户/组/Token | **业务层** | `gitlab-cli-skills`（glab CLI，官方通用技能；gitlab.local 已配好，仓库内自动识别 host） |
| **提交/推送代码、合 MR、切 tag、走 develop→test→main 晋升；「推送后没跑流水线」「MR 合不了」「镜像被回退」** | **流程层** | `gitlab-release-promotion`（三级晋升铁律 + 三端同步 + 两个高频陷阱 + 新仓建门禁模板） |
| **服务本身**：gitlab-ce / n8n / runner 的启停、组件异常（Gitaly/Puma）、看门狗、guest 内配置（时区/nginx/422）、VM 电源与引导故障 | **服务层** | `gitlab-service-ops`（工具 `scripts/guest-exec.ps1` 白名单 Op + VBoxManage；引导故障见其 D 节） |
| 全量清空/重置、DB 损坏、孤儿仓库（**破坏性，须确认**） | 服务层·L3 | `gitlab-freebsd-reset` |
| VirtualBox 平台本身：natnetwork/host-only/端口转发、建 VM/挂盘、SSH 全断需控制台救援、vagrant 盒子（**已退役旧栈**） | 平台层·旧 | `vagrant-virtualbox-ops` |
| 一次性迁移档案（VHDX→VMDK、网卡改名…） | 文档 | `OPS-GUIDE.md` §4.22-4.25 |

**SSH 分层铁律**（能不上 SSH 就不上 SSH）：
- L0 宿主脚本 / Web UI / REST API —— 完全不需要 SSH
- L1 `scripts/guest-exec.ps1 -Op <白名单名>` —— 常规服务运维主通道
- L2 `scripts/guest-exec.ps1 -Repair -Reason "..." -Raw "<cmd>"` —— 白名单外修复（有审计）
- L3 vagrant ssh / VBoxManage 救援 / 专用重置技能 —— VM 起不来时
- **禁止**临场手写 `ssh ... <随意命令>`；白名单缺动作就补 Op，不走 -Raw 捷径。

## 1. 环境速览

- 宿主：Windows 11 + VirtualBox 7.x；双网卡 gitlab-ce/n8n 见下（寻址铁律 OPS-GUIDE §4.27）。
- gitlab-ce（FreeBSD 14，pkg GitLab 19.2.4）：host-only `192.168.56.10`（宿主直连）/ `.77.10`（guest 出网）；web :80
- n8n（Ubuntu，docker 容器 n8n + runner systemd）：`192.168.56.11` / `.77.11`；n8n :5678
- 宿主端口转发：gitlab-web 8080→.10:80、n8n-web 5679→.11:5678、ssh-gl 1922→.10:22、ssh-n8n 2222→.11:22
- 环境机（按需启停）：dev/test/prod-linux .21/.22/.23、dev/test/prod-win .31/.32/.33
- 项目（iyxsh 组 3 个：devops-infra / AstrologAsStar / swisseph）——id 属**活数据**：`glab repo list` 即查，勿记硬编码
- glab（业务层通道）：`glab.exe`（`C:\Users\pc\AppData\Local\Programs\GLab\glab.exe`，winget 装），已 `auth login --hostname gitlab.local`（root，http 协议，keyring 存 token）；`glab config set -g host gitlab.local` 已设默认实例
- 凭据/密钥：`.secrets/`（gitlab_root.txt / gitlab_pat.txt，不入库）+ `C:\Users\pc\gitlab_access`（gitlab-ce root）+ `devops-infra/.vagrant/machines/n8n/hyperv/private_key`（n8n vagrant）

## 2. 健康检查与快速判活（宿主侧）

```powershell
# 一键 6 项巡检（GitLab/n8n HTTP、常驻 VM 状态、宿主内存、E 盘空间、VM 内存压力）
# 退出码 0/1，日志 E:\backups\health\health.log
powershell -ExecutionPolicy Bypass -File "E:\data\gitCode\AIO\devops-infra\scripts\health-check.ps1"
```
```bash
# 快速判活（勿用 .77.x，宿主不可达）
curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/    # 302 = GitLab 就绪
curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:5679/    # 200 = n8n 就绪
VBoxManage list runningvms                                        # 两台常驻 VM 应在跑
```
- GitLab 冷启后 2.5~5min 由自愈看门狗（gitlab-heal）自动到 302，无需人工 `service gitlab start`。

## 3. 知识地图（一键导航，内容都在目标处）

| 我想… | 去哪 |
|---|---|
| **任何 git 操作**：commit / push / branch / rebase / merge / 冲突解决 / 历史恢复 / 多 remote 推送 | **`Git` 技能**（SkillHub v1.0.8，`~/.workbuddy/skills/git/`）——git 默认纪律层，凡涉及仓库操作先按它执行（破坏性操作前查其 Safety Checklist） |
| 查流水线/作业日志/MR/Runner 列表 | `gitlab-cli-skills`：`glab ci status`（仓库内）/ `glab ci trace <job-id>` / `glab mr list` / `glab api runners/all` |
| 触发流水线重跑 | `gitlab-cli-skills`：**push 语义**（按 `Git` 技能做 `git commit --allow-empty` + push），勿 API 创建（GitLab 19.2 `POST /pipeline` 400） |
| 看 GitLab 组件健康 / 重启服务 | `gitlab-service-ops`：`guest-exec.ps1 -Target gitlab-ce -Op gitlab-status / gitlab-restart` |
| Gitaly 误判、Puma 假死、看门狗 | `gitlab-service-ops` A/B/C 节 |
| 登录 422、时间不一致（时区差 8h / 时钟漂移）、runner 基线、子模块 403 | `gitlab-service-ops`（422 详档 OPS-GUIDE §4.20、时间三层 §4.21/4.21b；**时区验证禁 rails runner**，见 E36） |
| 重启 runner / 看 runner 日志 | `gitlab-service-ops` E 节：`guest-exec.ps1 -Target n8n -Op runner-restart / runner-logs`（**systemd 服务**，非 docker 容器） |
| 手动备份（.ova 导出）/ 恢复 | OPS-GUIDE §5（导出前 VM 须 Off，源 C: 导 E: 跨盘） |
| VM 启停 / 看 VM 状态 | `gitlab-service-ops` 工具节（VBoxManage）——VM 电源属服务层前置 |
| 平台网络 / 建 VM / 无 SSH 救援 | `vagrant-virtualbox-ops` |
| 迁移档案（VHDX→VMDK…） | OPS-GUIDE §4.22-4.25 |
| 逐条故障深档（命令/验证/产物） | `docs/EXPERIENCE-LOG.md`（E01~E32+） |

## 4. SSH 管理通道（仅 L2/L3 需要；日常先走 guest-exec 白名单）

> 宿主侧一律 host-only `192.168.56.x` 或端口转发 `127.0.0.1:1922/2222`；`.77.x` 必然超时。

```bash
ssh -i C:\Users\pc\gitlab_access root@192.168.56.10                        # gitlab-ce root
ssh -i C:\Users\pc\gitlab_access -p 1922 root@127.0.0.1                    # 等价端口转发
ssh -i "E:\data\gitCode\AIO\devops-infra\.vagrant\machines\n8n\hyperv\private_key" vagrant@192.168.56.11   # n8n vagrant
```

## 5. 平台级速记（runbook 特有；细节见 OPS-GUIDE/EXPERIENCE-LOG）

- FreeBSD pkg GitLab **无 `gitlab-rails`/`gitlab-rake`**；Rails 入口 `su -m git -c 'cd /usr/local/www/gitlab && RAILS_ENV=production bin/rails runner <script>'`。
- PowerShell 5.1 中文脚本必须 **UTF-8 with BOM**；curl 大文件下载禁用 `--retry`（会 `-C -` 循环续传）。
- GitLab 19.2 两 bug：`POST /pipeline?ref` 400（必须 push）；`environment:` 关键字报错（去掉）。
- AstrologAsStar 构建铁律（预编译二进制绝不入库 / SWE 源码+submodule / CI 与代码同步迁移）：见 OPS-GUIDE §4.15-4.19 与 EXPERIENCE-LOG。
