# WSL2 DevOps 平台修正包

配套审计报告：`../docs/WSL2-PLATFORM-AUDIT.md`

> 本目录是**修正件**，不是重新造轮子。你已经在 `Ubuntu` 发行版的 `/home/lifan/devops`
> 把栈搭起来了；这里只放"让它真正能常驻、能跑 CI"所必需的改动。

---

## 一、先明确一个约束（★ 2026-09-18 更新）

> ★ **已过时更正**：`wsl.exe` 已于 **2026-09-18 从 Program Blacklist 移除**，AI 现在可以**直接**执行 WSL 命令
> （`wsl.exe -d Ubuntu -u root --exec /usr/bin/bash -lc '<cmd>'`，**必须写 `/usr/bin/bash` 绝对路径**）。
> `reg.exe` / `sc.exe` 仍未复测，仍按黑名单对待。
> ⇒ 下文「需要你自己跑」只对 `reg.exe`/`sc.exe` 类操作成立；**`wsl` 命令与 `verify-platform.sh` 现均由 AI 直接驱动**。

（初版背景：早期沙箱曾把 `wsl.exe` / `reg.exe` / `sc.exe` 列入 Program Blacklist）所以最初：

| 我能做 | 你不能指望我做 |
|---|---|
| 直读发行版文件系统（`\\wsl.localhost\Ubuntu\...`） | 执行任何 `wsl` 命令 |
| 读写 Windows 侧文件、跑 PowerShell | 进发行版跑 `docker` / `systemctl` |
| 写脚本、写配置、做分析 | 启动/重启 WSL、重启平台 |

因此本包里的 `fix-host.ps1` / `bring-up.ps1` **需要你自己跑**；
`verify-platform.sh` **需要你在 WSL 里跑**，它会把报告写到
`/mnt/e/data/gitCode/AIO/.workbuddy/tmp/wsl-verify.txt`，之后我就能读取分析。

> 如果你希望我以后能直接驱动 WSL（省掉你手动这一步），
> 把 `wsl.exe` 从 `安全中心 → 命令安全 → 程序黑名单` 里移除即可。

---

## 二、四个必须改的点（对应审计报告）

| 编号 | 问题 | 本包对应文件 |
|---|---|---|
| **P0-1** | WSL 默认 60s 空闲回收整个 VM ⇒ 平台活不过关终端 | `wslconfig.template` + `fix-host.ps1` |
| **P0-2** | `external_url` 用 `localhost` ⇒ CI 克隆 / registry push / webhook 全败 | `gitlab.rb` + `docker-compose.yml`（网络 alias） |
| **P0-3** | 宿主 8929/2424 陈旧自环 portproxy ⇒ GitLab SSH 不可用 | `fix-host.ps1 -CleanPortproxy` |
| **P0-4/5** | n8n Basic Auth 已被移除；`WEBHOOK_URL` 指向 localhost | `docker-compose.yml` |
| P1-1/3/4 | GitLab 无内存调优；日志无上限；n8n 无历史清理 | `gitlab.rb` + `docker-compose.yml` |
| P1-5 | Runner `privileged=true` 与 socket binding 叠加 | `runner-config.toml.example` |

---

## 二·补｜让**另一台机器**接入（2026-09-26 新增）

> **背景**：本目录 `fix-host.ps1 -CleanPortproxy` 是**单人时代**的结论（清掉**自环**规则）。
> 它**不该**、也不能被理解为「禁止一切 portproxy」—— NAT 模式下，
> `listen=<宿主LAN IP> → connect=127.0.0.1` 正是**其它机器唯一的入口**。
> 判据：`listen=127.0.0.1` 判**错**（自环，死循环）；`listen=<宿主LAN IP>` 判**对**（外部接入）。

| 文件 | 作用 |
|---|---|
| `portproxy-setup.ps1` | 建 / 查 / 删 `netsh portproxy` 转发（幂等 `delete`→`add`；`-Check` 只读且不需管理员，**已接进 `devops-start.cmd`**；`-Remove` 清理） |
| `../scripts/tools/client-setup.sh` / `.ps1` | **客户端**一行接入（写 hosts 幂等替换旧 IP + 配 git 凭据助手 + 连通性自检） |
| `../docs/CLIENT-SETUP.md` | 完整接入手册（前置固定 IP / 防火墙 / 故障排查 / 黄金验收） |

---

## 三、施工顺序

### 步骤 1｜宿主（管理员 PowerShell）

```powershell
cd E:\data\gitCode\AIO\devops-infra\wsl2

# 1a 先体检（只读，不改任何东西）
.\fix-host.ps1

# 1b 确认无误后动手：清陈旧 portproxy + 写 .wslconfig + 注册保活计划任务
.\fix-host.ps1 -CleanPortproxy -WriteWslConfig -RegisterKeepAliveTask

# 1c 让 .wslconfig 与 systemd 生效（必须）
wsl --shutdown
```

> `-WriteWslConfig` 会先把现有 `.wslconfig` 备份到 `wsl2\.backup\`。
> `-CleanPortproxy` 会先把现有 portproxy 规则全文备份到 `wsl2\.backup\`。

### 步骤 2｜起平台（管理员 PowerShell）

```powershell
.\bring-up.ps1
```

它会：冷启动 → 校验 systemd → 校验/补起 dockerd → `docker compose up -d` →
轮询 GitLab `/-/health` → 复查宿主 8080/5678/5050/8929。

### 步骤 3｜替换配置（WSL 终端内）

```bash
cd ~/devops
cp docker-compose.yml docker-compose.yml.bak
cp data/gitlab/etc/gitlab.rb data/gitlab/etc/gitlab.rb.bak
cp runner/config.toml runner/config.toml.bak

# 从本包（在 /mnt/e/...）拷入
BP=/mnt/e/data/gitCode/AIO/devops-infra/wsl2
cp $BP/gitlab.rb            data/gitlab/etc/gitlab.rb.new
cp $BP/docker-compose.yml   docker-compose.yml.new

# runner：只改需要的字段，别丢 token
#   url            -> http://gitlab.local:8080
#   privileged     -> false
#   volumes        -> ["/cache", "/var/run/docker.sock:/var/run/docker.sock"]
#   pull_policy    -> if-not-present
# 参考 $BP/runner-config.toml.example（不含真实 token）

# 应用（gitlab.rb 改动会让 GitLab reconfigure，约 3-6 分钟）
mv data/gitlab/etc/gitlab.rb.new data/gitlab/etc/gitlab.rb
mv docker-compose.yml.new docker-compose.yml
docker compose up -d
docker compose restart gitlab
```

> ⚠️ 改 `external_url` 会重建 GitLab 的 URL 配置。因为你还没有任何仓库/CI，
> 现在改代价最小 —— **不要等导入了几十个仓库再改**。

### 步骤 4｜初始化两个"人"的账号

```bash
# GitLab root 初始密码（24 小时后文件会被清理，尽早改密）
docker compose exec gitlab cat /etc/gitlab/initial_root_password

# n8n：Basic Auth 已失效，必须走 owner 注册
#   浏览器打开 http://localhost:5678 立即注册 owner 账号
#   若已被认领且忘记密码：
# docker compose exec n8n n8n user-management:reset
```

### 步骤 5｜体检（WSL 内）

```bash
sudo bash /mnt/e/data/gitCode/AIO/devops-infra/wsl2/verify-platform.sh
```

报告出来发我，我按验收清单逐条核对。

---

## 四、验收硬标准

| 验收项 | 通过条件 | 怎么测 |
|---|---|---|
| 空闲存活 | 关掉所有终端 **5 分钟**后宿主 8080 仍 LISTENING | `.\bring-up.ps1 -ProbeOnly` |
| 重启自愈 | Windows 重启后**不开终端**，8080 自动可访问 | 重启后直接 `.\bring-up.ps1 -ProbeOnly` |
| CI 克隆 | 最小 pipeline 里 `git clone` 成功 | 跑一条 `script: git clone $CI_REPOSITORY_URL /tmp/x` |
| Registry | CI 内 `docker push gitlab.local:5050/<ns>/<proj>:test` 成功 | 同上 pipeline |
| Webhook | GitLab 测试 webhook → n8n 收到 | GitLab 项目 → Webhooks → Test，URL 用 `http://n8n.local:5678/webhook/...` |
| n8n 鉴权 | owner 账号可登录，文档凭据与真实一致 | 浏览器 |
| SSH | `ssh -p 8929 git@gitlab.local` 返回 banner | 宿主终端 |
| 内存 | 稳态 WSL 可用 > 1.5GB，宿主空闲 > 2GB | `verify-platform.sh` 第 3 节 |
| 日志 | 无单个 `*-json.log` > 100MB | `verify-platform.sh` 第 3 节 |

---

## 五、两个待你确认的事实

1. **21:33:30 那次 WSL 关机，是你主动 `wsl --shutdown` 还是关掉终端后自动发生的？**
   若是后者 ⇒ P0-1 100% 坐实。
2. **n8n 的 owner 账号注册过没有？** 没注册 ⇒ 实例目前"无主"，启动后立刻注册。

---

## 六、可选优化（不急，但值得做）

| 项 | 收益 | 风险 |
|---|---|---|
| 回收 `C:\Users\pc\AppData\Local\Docker\wsl\disk\docker_data.vhdx`（**40GB**） | C: 释放 40GB | 需先确认里面没有要留的镜像/卷 |
| 迁到专用 `devops` 发行版（而非复用 `Ubuntu`） | 隔离，互不干扰 | 要重导 vhdx，有停机 |
| 给 GitLab 加 `gitlab-backup create` 定时任务 + `pg_dump` + `.env` 异地副本 | 灾难恢复 | 需要落脚本 |
| 部署完成后 `chmod 600 .env platform-credentials.md` | 收敛凭据面 | 无 |
| 清理 `d:\TraeWorkdata\...\wsl2-deploy` 里的凭据副本 | 收敛凭据面 | 确认无用后再删 |

---

## 七、备份与恢复（2026-09-22 补）

平台用 **`wsl --export` 整发行版备份**（含操作系统 + docker 引擎 + 全部镜像/数据卷/构建缓存 + `/home/lifan/devops`），
`wsl --import` 即可在任意机器还原为等价平台。

- 一键脚本：**`wsl2/backup-distro.sh`**（`docker compose stop` → `wsl --shutdown` → `wsl --export`；默认落 `E:\backups\wsl2\<date>\`）
- 恢复步骤：**`wsl2/BACKUP-RESTORE.md`**
- ★ 宿主侧 `.wslconfig` / 启停 `.cmd` / hosts **不在 tar 内**，由本仓提供（见 BACKUP-RESTORE.md §二）
- ★ 本节取代 §六 中「`gitlab-backup create` 定时任务」的粗方案——整发行版导出更彻底，且一并带走非 GitLab 组件（n8n / PostgreSQL / registry）
