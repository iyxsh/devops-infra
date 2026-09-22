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

**★ 宿主侧文件不在 tar 内**：`.wslconfig`、启停 `.cmd`、hosts、凭据（`.secrets/`）。
它们本在**平台定义仓**里（git 已三端同步），恢复时也可单独放回；但为了**备份自包含**（换机器时无需再翻 git 仓），
建议在导出完成后把它们一并快照进备份目录的 `host-side/`：

```
<备份目录>/
├── README.md                     # 索引（入口）
├── RESTORE.md                    # 恢复手册
├── ubuntu-devops-<date>.tar      # 发行版全量
└── host-side/                    # ★ tar 之外必需的宿主文件
    ├── README.md                 # 各文件去向 + 明文凭据安全处置建议
    ├── .wslconfig
    ├── devops-start.cmd / devops-stop.cmd
    ├── hosts-entries.txt
    └── secrets/                  # 明文凭据（见 §四）
```

**⚠️ `secrets/` 是明文凭据**：若备份会离开本机（U 盘 / 网盘 / 另一台机器），
**先加密**（7-Zip AES-256 打包整目录）或**先移除该子目录**。详见 §四。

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

# 3) 宿主侧文件 —— 优先用备份目录里的 host-side/（自包含）；无则从本仓取
#    .wslconfig         <- <备份目录>\host-side\.wslconfig       (C:\Users\<你>\.wslconfig)
#    devops-start/stop  <- <备份目录>\host-side\                  (C:\Users\<你>\)
#    hosts              <- <备份目录>\host-side\hosts-entries.txt  (追加到 etc\hosts，需管理员)
#    凭据               <- <备份目录>\host-side\secrets\           (放回 devops-infra\.secrets\)
#    —— 回退来源：wsl2/wslconfig.template · wsl2/*.cmd · scripts/update-hosts.ps1 · .secrets/

# 4) 启动
C:\Users\<你>\devops-start.cmd
```

**校验**：`wsl -l -v` = Running；`docker compose ps -a` 4 容器 Up；`docker exec gitlab gitlab-ctl status` 10 组件 run；宿主 8080/5050/5678/8929 LISTENING。★ GitLab 冷启动 ~10min。

**★ 不恢复也能先验归档**（省 62GB 空间 + 半小时）：

```bash
python3 wsl2/verify-distro-tar.py <备份目录>/ubuntu-devops-<date>.tar          # 快速（前 2 万成员）
python3 wsl2/verify-distro-tar.py <备份目录>/ubuntu-devops-<date>.tar --deep   # 全量（62GB 实测 ~10min）
```

检查：① 大小为 10240 整数倍；② 首块 ustar 头合法；③ 末尾 ≥2 个 512B 零块且末记录闭合；
④ 逐成员头链无错位（`off += 512 + ceil(size/512)*512`）。实测 62GB → **1,255,171 成员**全程一致，PASS。

## 三、要点 / 坑

| 项 | 说明 |
|---|---|
| 顺序 | **先 stop 再 shutdown 再 export**，否则 DB 文件可能不一致 |
| ★ **导出后须再 shutdown** | `wsl --export` 会**自行启动 VM 并保持 `Running`**（WSL 2.7.14.0 实测：导出结束时 guest `uptime` 已 28 分钟）⇒ 若目标是"备份完保持关闭"，导出后**必须再 `wsl --shutdown`** 并 `wsl -l -v` 确认 `Stopped` |
| 无害告警 | `bsdtar: .../gitlab-rails/sockets/gitlab.socket: pax format cannot archive sockets` —— Unix socket 无法入 tar，GitLab 启动时自动重建，**可忽略**（导出仍 EXIT=0） |
| 盘空间 | tar ≈ 发行版实际占用（本机 62GB / 61.74 GiB）；导出盘需留足 |
| 默认用户 | `wsl --import` 后为 root，须补 `/etc/wsl.conf` 的 `[user] default=lifan` |
| 冷启动 | GitLab omnibus 首次 reconfigure ≈10 分钟，勿早判失败 |
| 平台定义仓 | `devops-infra`（compose/gitlab.rb/runner/启停/宿主脚本）已三端镜像，恢复时按需取 |
| 凭据 | `.secrets/PLATFORM-CREDENTIALS.md`（单一事实源）；备份含明文时按 §四 处置 |
| 端口/端点 | 8080 GitLab / 5050 Registry / 8929 SSH / 5678 n8n；`gitlab.local` / `n8n.local` 靠 hosts |

## 四、凭据安全处置（备份含 `host-side/secrets/` 时）

`host-side/secrets/` 内含 **明文** GitLab/n8n/atomgit/cnb 凭据与 SSH 私钥。
另注：即使不含该目录，`ubuntu-devops-<date>.tar` 里的 GitLab 数据卷**本身也含全部仓库内容与用户口令散列**。

三选一：

1. **加密存放**（推荐）：`7z a -p -mhe=on wsl2-backup-<date>.7z <备份目录>`，再删明文目录；
2. **移出备份**：`mv host-side/secrets <受控位置>`（如 `devops-infra/.secrets/`），备份目录只留其余文件；
3. **接受现状**：仅当目标盘为本机独占、不外借、不同步到云。

> 若该备份会离开本机，**务必先加密或先移除 `secrets/`**。

## 五、平台关闭后的已知限制

平台（含本地 GitLab）一旦 `wsl --shutdown`，`gitlab.local` 即不可达 ⇒ 此时 `git push gitlab` 必返 **502**。
推送 `devops-infra` 变更应**趁平台在跑**；否则接受 **cnb/atomgit 先到**、gitlab 下次启动后 `git push gitlab main` 补齐。
