---
name: devops-ops-runbook
description: 本地 DevOps 平台**总入口 runbook**。⚠️ 平台现役形态是 **WSL2 + 原生 docker-ce**：一个 Ubuntu 发行版内 4 个容器（极狐 GitLab + Runner + Registry 内置 + n8n + PostgreSQL），由 `devops-infra/wsl2/` 定义、手动启停（`wsl2\devops-start.cmd` / `devops-stop.cmd`）。**Hyper-V / VMware / VirtualBox / Proxmox VE / FreeBSD 均为已退役旧栈**，只在排障时作档案参考。职责只有一个：**判断问题属于哪一层、路由到哪个技能/文档**——平台层（起不来/掉线/端口/CI 克隆与推送）→ `wsl2-docker-devops-platform`；服务本身=容器级（gitlab-ctl、puma/gitaly、PG、runner、n8n 容器）→ 同技能 §4/§5；业务层（项目/分支/MR/流水线/作业日志/镜像/Token）→ `gitlab-cli-skills`（glab CLI）；提交与晋升（develop→test→main、三端同步、门禁）→ `gitlab-release-promotion`。任何 devops 平台问题（平台起不来、GitLab 打不开、CI 挂、端口不通、登录 422、runner 异常、备份、巡检）都先查本技能 §0 路由表再动手。旧栈专用技能 `gitlab-service-ops` / `vagrant-virtualbox-ops` / `gitlab-freebsd-reset` 已退役，仅作档案。
agent_created: true
---

# DevOps 平台 Runbook（devops-infra）—— 先路由，再动手

> 运维手册：`docs/OPS-GUIDE.md`（**现役 = §1–§3、§5、§6、§7**；§4 是跨世代故障档案，退役条目均带 📜 标记）
> 过程档案：`docs/EXPERIENCE-LOG.md`；文档地图：`docs/README.md`；技能地图与知识点归属：`skills/README.md`
> 平台本体（唯一事实源）：`devops-infra/wsl2/`（见其 `README.md`）

## 0. 路由决策树（唯一职责；混用是历史教训 E32）

**拿到任何平台问题，先对号入座，再打开对应技能照做。**

| 症状关键词 | 属于 | 去哪个技能 |
|---|---|---|
| **平台层（现役）**：平台起不来 / 过一会儿自己掉线 / 重启后不自愈、宿主 8080·5678·5050·8929 不通、`.wslconfig` 调优、C: 被吃满、CI `git clone` 或 `docker push` 失败、GitLab webhook 打不到 n8n、n8n 登录不上 | **平台层** | `wsl2-docker-devops-platform`（脚本在 `wsl2/`，审计在 `docs/WSL2-PLATFORM-AUDIT.md`） |
| **服务本身（现役 = 容器级）**：`gitlab-ctl status` 组件异常（puma / sidekiq / gitaly / workhorse）、GitLab 502、PG 参数不生效、runner 改了配置不生效、n8n 容器重启、备份与恢复 | **服务层** | 同 `wsl2-docker-devops-platform` **§3 作业流 + §4 诊断决策树 + §5 取证命令**（已完整覆盖，别再找旧技能） |
| 查/改**应用数据**：项目、分支、提交、MR、流水线、作业日志、Runner 业务（列表/注册）、镜像、Release、用户/组/Token | **业务层** | `gitlab-cli-skills`（glab CLI，官方通用技能；`gitlab.local:8080` 已配好） |
| **提交/推送代码、合 MR、切 tag、走 develop→test→main 晋升**；「推送后没跑流水线」「MR 合不了」「镜像被回退」 | **流程层** | `gitlab-release-promotion`（三级晋升铁律 + 三端同步 + 两个高频陷阱 + 新仓建门禁模板） |
| 本仓文档/配置改了要让 CI 通过、想复跑门禁 | 流程层 | `gitlab-release-promotion` §4；门禁本体 `scripts/tools/ci_lint.py`（本机可跑 `--tier dev\|test\|prod`） |
| GitLab × WorkBuddy 双向桥（新项目自动接管、Events 轮询） | 集成 | `gitlab-project-agent` |
| n8n 工作流部署 / 手动触发验证 | 集成 | `n8n-workflow-verify`（触发并核验执行）；自定义节点 → `n8n-custom-node-deploy` |
| **旧栈专用技能（已退役，仅作档案）**：FreeBSD pkg GitLab 服务层、`guest-exec.ps1` 白名单、VBoxManage 电源、全量清空重置 | 档案 | `gitlab-service-ops`、`vagrant-virtualbox-ops`、`gitlab-freebsd-reset` —— ⚠️ **其工具在现役平台不存在，照做必失败** |
| 一次性迁移档案（VHDX→VMDK、网卡改名、双网卡寻址…） | 文档 | `OPS-GUIDE.md` §4.22–§4.28（均标 📜 已退役） |

## 1. 环境速览（现役，2026-09-25 实测）

- **宿主**：Windows 11 + WSL2；发行版 `Ubuntu`（`wsl -l -v` 查状态）。
- **容器**（compose 项目 `devops`，网络 `devops_devops-net` = 172.19.0.0/16）：
  `gitlab`（极狐 `registry.gitlab.cn/omnibus/gitlab-jh:19.3.1-jh.0`）/ `gitlab-runner`（socket binding，非 DinD，`concurrent=1`）/ `n8n`（`n8nio/n8n:2.39.6`）/ `n8n-postgres`（`postgres:17-alpine`）。
- **网络别名**：`gitlab.local` / `n8n.local` 是 compose **网络 alias** —— 容器内互访靠它（不是 hosts）。
- **宿主端口**：8080 GitLab HTTP / 8929 GitLab SSH / 5050 Container Registry / 8091 GitLab Pages / 5678 n8n。
  ★ 宿主访问要**带端口**（80 无监听）：`http://gitlab.local:8080`、`http://n8n.local:5678`。
- **数据落盘**：发行版内 `/home/lifan/devops/data/{gitlab,pg,n8n,ci-cache}`；宿主配置 `C:\Users\<你>\.wslconfig`。
- **启停**：`wsl2\devops-start.cmd` / `wsl2\devops-stop.cmd`（**手动，平台不常驻**）。
  ★ `docker.service` 是 **disabled**（刻意）：随便开个 WSL 终端不该把 7GB 的栈拉起来。判「是不是手动拉起来的」看 `systemctl is-enabled docker`。
- **凭据**：`.secrets/PLATFORM-CREDENTIALS.md`（单一事实源；**不要**把口令写进文档或工作流 JSON）。
- **项目**：`glab repo list`（id 属**活数据**，勿硬编码）。
- **glab（业务层通道）**：`glab.exe`（`C:\Users\pc\AppData\Local\Programs\GLab\glab.exe`），已 `auth login --hostname gitlab.local`；`glab config set -g host gitlab.local` 已设默认实例。

## 2. 健康检查与快速判活

**① 平台在不在跑（两个条件都要满足，缺一即「没起来」）**

```bash
wsl -l -v                        # STATE 必须是 Running
# 且（发行版内）
cd /home/lifan/devops && docker compose ps
```
> ★ `docker compose ps` 显示 `Running` **不等于**栈健康 —— GitLab 要看 `(healthy)`。
> 冷启动窗口内 502 / unhealthy 是**噪声不是故障**（omnibus 要 ~10min，healthcheck `start_period=420s`）。

**② 宿主侧判活（★ 不要用 `/-/health`）**

```bash
curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/users/sign_in   # 200 = GitLab 就绪
curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:5678/healthz         # 200 = n8n 就绪
curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:5050/v2/             # 401 = Registry 健康（正常！）
```
> ★★ **`/-/health`（含 `/-/readiness`、`/-/liveness`）从宿主侧必然 404**，这是**预期行为**不是故障：
> 该端点受 `monitoring_whitelist`（默认只含 `127.0.0.1`）限制，宿主经 docker-proxy 后 client IP
> 变成 172.x ⇒ GitLab 故意回 404（而非 403）。**容器内探才是 200**：
> `docker exec gitlab /opt/gitlab/embedded/bin/curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/-/health`
> 注意 omnibus 镜像里**只有** `/opt/gitlab/embedded/bin/curl`，没有 `/usr/bin/curl`。

**③ 一键体检（发行版内，需 root）**

```bash
wsl.exe -d Ubuntu -u root --exec /usr/bin/bash -lc \
  'bash /mnt/e/data/gitCode/AIO/devops-infra/wsl2/verify-platform.sh'
# 报告落盘：E:\data\gitCode\AIO\.workbuddy\tmp\wsl-verify.txt
```

## 3. 知识地图（一键导航，内容都在目标处）

| 我想… | 去哪 |
|---|---|
| **任何 git 操作**：commit / push / branch / rebase / merge / 冲突 / 历史恢复 / 多 remote 推送 | **`Git` 技能**（`~/.workbuddy/skills/git/`）—— git 默认纪律层，破坏性操作前查其 Safety Checklist |
| 平台起不来 / 掉线 / 端口不通 / 内存告急 | `wsl2-docker-devops-platform`（§3 作业流 + §4 决策树 + 12 条铁律） |
| 看 GitLab 组件健康 / 重启组件 | `wsl2-docker-devops-platform` §5：`docker exec gitlab gitlab-ctl status`（10 组件应全 `run`）/ `gitlab-ctl restart <组件>` |
| 备份 / 恢复整个平台 | OPS-GUIDE §5 + `wsl2/BACKUP-RESTORE.md`（`wsl2/backup-distro.sh` 一键 `wsl --export`；**不是** VM 导出） |
| 查流水线 / 作业日志 / MR / Runner 列表 | `gitlab-cli-skills`：`glab ci status`（仓库内）/ `glab ci trace <job-id>` / `glab mr list` / `glab api runners/all` |
| 触发流水线重跑 | `gitlab-cli-skills`：**push 语义**（`git commit --allow-empty` + push），勿 API 创建 |
| 提交 / 合 MR / 切 tag / 三端同步 | `gitlab-release-promotion` |
| Registry 占用 / builder 镜像 / 去重 | `wsl2-docker-devops-platform` 铁律 9/10/12；盘点 `scripts/tools/registry-storage-report.sh` |
| 改 n8n 工作流 / 部署 / 手动触发验证 | `n8n-workflows/README.md`（部署用其 `deploy.py`）+ `n8n-workflow-verify`（手动跑并核验）；设计见 `docs/N8N-INTEGRATION-PLAN.md` |
| 登录 422 / 时区 / 时间一致性 | 先 `wsl2-docker-devops-platform`；档案 `OPS-GUIDE.md` §4.20 / §4.21（📜 旧栈） |
| 逐条故障深档（根因/命令/验证/产物） | `docs/EXPERIENCE-LOG.md`（E01~E47，编号最新为 E47） |

## 4. 操作通道（★ 现役没有 SSH，也没有 guest-exec 白名单）

| 层 | 通道 | 说明 |
|---|---|---|
| L0 宿主 | `.cmd`（启停）/ PowerShell / REST API / Web UI | 首选，**不需要进发行版** |
| L1 发行版内 | `wsl.exe -d Ubuntu -u root --exec /usr/bin/bash -lc '<cmd>'` | ★ 必须显式 `/usr/bin/bash`：裸写 `bash` 会解析成 `C:\Windows\System32\bash.exe` 并被沙箱拦（见技能 §6） |
| L2 容器内 | `docker exec <container> <cmd>` | 组件级：`gitlab-ctl`、`gitlab-psql`、`n8n` |
| L3 宿主侧文件读 | `ls //wsl.localhost/Ubuntu/...`、`cat //wsl.localhost/Ubuntu/...` | **零副作用取证**（读 syslog / meminfo / cgroup / 配置），AI 可直接用 |
| 破坏性 | `wsl --shutdown` / `wsl --unregister` / 删数据卷 | **必须先确认**，并说明影响面 |

> ⚠️ 历史写法一律作废：`ssh -i ... root@192.168.56.10`（VM 已不存在）、
> `scripts/guest-exec.ps1 -Op ...`（随 VM 退役）、`VBoxManage ...`（同）。
> 现役平台的对应能力见 `wsl2/` 目录；缺能力就补 `wsl2/` 脚本，不要临场拼命令。

## 5. 平台级速记

- **CI 缓存是「宿主持久缓存」**：`wsl2/data/ci-cache` → 容器 `/opt/ci-cache`。★ `config.toml` 的
  `runners.docker.volumes` 必须写 **bind 形式**（`<宿主绝对路径>:<容器路径>`）；只写容器侧单路径会被
  当成「新建空具名卷」，预置内容不可见（技能 §4 诊断树最后几行）。
- **改 `config.toml` 后必须重启 runner 容器**（`check_interval=0` 不热重载）。
- **本仓三端镜像**：GitLab（`gitlab.local:8080`）+ CNB + Atomgit。★ 平台关闭时 `gitlab.local` 不可达
  ⇒ 推送前先确认平台在跑，否则接受「CNB/Atomgit 先到」、平台起来后 `git push gitlab <branch>` 补齐。
- **本仓发布闭环**：`develop → test → main` 三级晋升，每级流水线必过；`main` 只收 `test` 的合并；
  tag 仅从 `main` 切。门禁本体纯离线零凭据，本机可复跑（`python3 scripts/tools/ci_lint.py --tier prod`）。
- PowerShell 5.1 中文脚本必须 **UTF-8 with BOM**（已由门禁硬挡）；`.ps1` 里不要用 `$Pid` 当参数名（撞内置 `$PID`）。
- GitLab 19.x CI 已知 bug 见 `OPS-GUIDE.md` §4.10；升级版本时回归验证。
- AstrologAsStar 构建铁律（预编译二进制绝不入库 / SWE submodule / CI 与代码同步迁移）：
  见 `OPS-GUIDE.md` §4.15–§4.19 与 `EXPERIENCE-LOG.md`；★ 构建前须
  `unset LIBRARY_PATH LD_LIBRARY_PATH CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH`。
