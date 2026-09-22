# WSL2 DevOps 平台 —— 备份与恢复

> 平台层文档。目标：把承载平台的 WSL2 发行版**整体**备份，便于**跨机复用 / 本机恢复**。
> 权威事实源：`docs/WSL2-PLATFORM-AUDIT.md`；运行/诊断见技能 `wsl2-docker-devops-platform`。

## 一、备份（一键）

```bash
# Windows git-bash
bash devops-infra/wsl2/backup-distro.sh
```

脚本做的事（顺序关键，保证 DB 一致）：
1. `docker compose stop` —— 在发行版内**优雅停止** 4 容器；
2. `wsl --shutdown` —— 关闭整个 WSL VM；
3. `wsl --export Ubuntu <OUTROOT>\<date>\ubuntu-devops-<date>.tar` —— 全量导出。

默认落 `E:\backups\wsl2\<YYYY-MM-DD>\`（可用 `OUTROOT=` 覆盖）。可用环境变量：`DISTRO` / `OUTROOT` / `DEPLOY_DIR` / `SKIP_STOP` / `SKIP_SHUTDOWN`。

**为什么用 `wsl --export`（整发行版 tar）**：唯一能一次带走「操作系统 + docker 引擎 + 全部镜像/数据卷/构建缓存 + `/home/lifan/devops`」的形态；`wsl --import` 即可在任意机器还原成等价平台。缺点：体积大（本机约 **64GB**）、导出耗时（USB 盘约 25MB/s ⇒ ~40min）。

**★ 不必包含 / 不必备份的**：宿主侧 `.wslconfig`、启停 `.cmd`、hosts —— 它们在**平台定义仓**里（见下），git 已三端同步，恢复时单独放回即可。

## 二、恢复

前置：目标机启用 WSL2（`wsl --version` 可用）；目标盘 ≥70GB 空闲。

```powershell
# 1) 导入发行版（同名已存在则先 wsl --unregister Ubuntu —— ★ 会删该发行版）
wsl --import Ubuntu "D:\WSL\Ubuntu" "<备份目录>\ubuntu-devops-<date>.tar" --version 2

# 2) 恢复默认用户（import 默认 root；平台用户是 lifan）
#    发行版内向 /etc/wsl.conf 追加：
#      [user]
#      default=lifan
#    再 wsl --shutdown

# 3) 宿主侧文件（来自本仓）
#    .wslconfig  <- wsl2/wslconfig.template     (C:\Users\<你>\.wslconfig)
#    devops-start.cmd / devops-stop.cmd <- wsl2/ (C:\Users\<你>\)
#    hosts: 127.0.0.1 gitlab.local / n8n.local  (scripts/update-hosts.ps1)

# 4) 启动
C:\Users\<你>\devops-start.cmd
```

**校验**：`wsl -l -v` = Running；`docker compose ps -a` 4 容器 Up；`docker exec gitlab gitlab-ctl status` 10 组件 run；宿主 8080/5050/5678/8929 LISTENING。★ GitLab 冷启动 ~10min。

## 三、要点 / 坑

| 项 | 说明 |
|---|---|
| 顺序 | **先 stop 再 shutdown 再 export**，否则 DB 文件可能不一致 |
| 盘空间 | tar ≈ 发行版实际占用（本机 64GB）；导出盘需留足 |
| 默认用户 | `wsl --import` 后为 root，须补 `/etc/wsl.conf` 的 `[user] default=lifan` |
| 冷启动 | GitLab omnibus 首次 reconfigure ≈10 分钟，勿早判失败 |
| 平台定义仓 | `devops-infra`（compose/gitlab.rb/runner/启停/宿主脚本）已三端镜像，恢复时按需取 |
| 凭据 | `.secrets/PLATFORM-CREDENTIALS.md`（单一事实源；**勿入备份外泄**） |
| 端口/端点 | 8080 GitLab / 5050 Registry / 8929 SSH / 5678 n8n；`gitlab.local` / `n8n.local` 靠 hosts |
