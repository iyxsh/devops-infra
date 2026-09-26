# devops-infra — 本地 DevOps 平台（WSL2 + 原生 docker-ce）

个人单机自建 DevOps 平台：**WSL2 发行版内的原生 docker-ce** 承载极狐 GitLab（含内置 Container
Registry）+ GitLab Runner + n8n + PostgreSQL，服务于 AstrologAsStar / ZM / ZSK 等业务仓的
CI/CD、代码托管与自动化编排。

> ⚠️ **代际说明**：本项目历史上曾用过 Hyper-V → VMware → VirtualBox/PVE + FreeBSD GitLab 的
> **裸虚拟机栈**，现均已**退役**。本文与 `docs/` 只把 WSL2 栈当现役；退役栈的内容一律标注为
> **历史档案**，仅供排障参考（见 [§7 已退役](#7-已退役历史档案)）。

---

## 1. 平台架构（现役，2026-09-25 实测）

| 组件 | 容器名 | 镜像 | 宿主端口 | 用途 |
|---|---|---|---|---|
| 极狐 GitLab | `gitlab` | `registry.gitlab.cn/omnibus/gitlab-jh:19.3.1-jh.0` | `8080` HTTP / `8929` SSH / `5050` Registry / `8091` Pages | 代码托管 + CI 调度 + 内置 Container Registry |
| GitLab Runner | `gitlab-runner` | `registry.gitlab.cn/jihulab/gitlab-runner:alpine-v19.0.1` | — | Docker Executor + socket binding，`concurrent=1` |
| n8n | `n8n` | `n8nio/n8n:2.39.6` | `5678` | 工作流编排（探测/建单/通知，**不执行**） |
| n8n 数据库 | `n8n-postgres` | `postgres:17-alpine` | — | n8n 后端存储 |

| 项 | 值 |
|---|---|
| 宿主 OS | Windows 11，WSL2 |
| WSL 发行版 | **Ubuntu 24.04.1 LTS**（`wsl -d Ubuntu`），用户 `lifan`，平台目录 `/home/lifan/devops` |
| 引擎 | Docker `29.8.1` + Compose `v5.5.1`（**原生 docker-ce，非 Docker Desktop 容器内 WSL**） |
| 网络 | compose 网络 `devops_devops-net`（`172.19.0.0/16`，**名字显式钉死**，runner 的 `network_mode` 依赖它） |
| 容器内互访 | 网络 alias：`gitlab.local` / `n8n.local`（★ 容器内解析不到对方的 `localhost`，CI 克隆 / registry push / webhook 全靠别名） |
| 宿主访问 | hosts：`127.0.0.1 gitlab.local` / `127.0.0.1 n8n.local`（`localhostForwarding=true`） |
| ★ 局域网访问 | **其它机器默认不可达**（NAT 模式）。多客户端需宿主建 `portproxy`（`wsl2/portproxy-setup.ps1`，已落地）+ 防火墙放行；接入手册 [`docs/CLIENT-SETUP.md`](docs/CLIENT-SETUP.md) |
| 资源上限 | `.wslconfig`：`memory=7GB` / `processors=4` / `swap=8GB` / `instanceIdleTimeout=-1` |
| 启停模型 | **手动**，不随 Windows 自启。`docker.service` 在 WSL 内 **`disabled`**（由 `devops-boot.sh` 按需拉起） |

### 端点

| 服务 | 地址 |
|---|---|
| GitLab（Web） | http://gitlab.local:8080 |
| GitLab（SSH） | `ssh -p 8929 git@gitlab.local` |
| Container Registry | `gitlab.local:5050` |
| GitLab Pages | http://gitlab.local:8091 |
| n8n | http://n8n.local:5678 |

---

## 2. 快速开始

```cmd
:: 启动平台（WSL + dockerd + 全部容器；GitLab 冷启动 3~5 分钟）
wsl2\devops-start.cmd

:: 停止平台（优雅停容器 → 按需关 WSL）
wsl2\devops-stop.cmd
```

启动脚本会：拉起 WSL → 起 `dockerd` → `docker compose up -d` → 轮询端点 → 打印容器/端点清单，
并把自检报告写到 `C:\Users\pc\devops-boot-report.txt`。

**首次在新机器恢复平台**（整发行版备份/还原）：见 [`wsl2/BACKUP-RESTORE.md`](wsl2/BACKUP-RESTORE.md)。
备份用 `wsl2/backup-distro.sh`（`wsl --export` 整发行版，含引擎 + 全部镜像/卷/数据）。

**让另一台机器（其它开发者）接入**：宿主先以管理员跑一次端口转发，客户端再跑一行接入 —

```powershell
# 宿主（管理员，只需一次；换网后重跑）
powershell -ExecutionPolicy Bypass -File wsl2\portproxy-setup.ps1
```

```sh
# 客户端（Linux/macOS；Windows 用 scripts\tools\client-setup.ps1 -PlatformIp <宿主IP>）
sh scripts/tools/client-setup.sh <宿主IP>
```

全流程见 [`docs/CLIENT-SETUP.md`](docs/CLIENT-SETUP.md)（含故障排查与黄金验收测试）。

---

## 3. 平台规约（★ 改任何东西之前先看这几条）

1. **发布闭环三级晋升**：`develop` → `test` → `main`，**每级流水线必须通过**；`main` 只接收来自
   `test` 的合并，**严禁直落 `main`**，tag 只从 `main` 切。详见
   [`skills/gitlab-release-promotion/SKILL.md`](skills/gitlab-release-promotion/SKILL.md)。
2. **三端镜像同步**：`gitlab`（权威，URL 必须带 `:8080`）/ `cnb` / `atomgit`，每级合并后各自推送
   并 `git ls-remote` 复核。（`atomgit` 的 `HEAD` 指向自身 `develop`，**勿用 `ls-remote HEAD` 判定**。）
3. **CI 硬约束**：`concurrent=1` 串行；金样 9 位小数一致；`golden_diff` 样本数与 CLI 机器格式
   锚点由 `gen-gitlab-ci.py` 统一编排。
4. **三层权限叠加**：成员角色 ∩ 分支保护白名单 ∩ CI 合并门禁，缺一层就漏。平台提供
   7 个角色 Service Account 作为业务自动化身份，`root` 收敛为**平台管理面专用**。
   目录单一事实源：[`config/role-identities.yaml`](config/role-identities.yaml)。
5. **工作流里不写端点**：n8n 工作流 JSON 一律用占位符，由 `deploy.py` 解析真实端点。
6. **容器日志有上限**（json-file `20m × 3`）—— 防止吃满 C:，别去掉。

---

## 4. 目录

### 现役

| 路径 | 说明 |
|---|---|
| [`wsl2/`](wsl2/) | **平台本体**：`docker-compose.yml`、`gitlab.rb`、`runner-config.toml.example`、`.env.example`、`wslconfig.template`、启停脚本、备份/恢复。`wsl2/README.md` 为迁移期说明（含历史段）。 |
| [`config/`](config/) | 平台配置源：`role-identities.yaml`（角色目录）、`ci-lint-secret-*.txt`（门禁指纹/基线）、`machines.yml`（**已退役**的 VM 清单，仅档案） |
| [`scripts/`](scripts/) | 运维脚本：角色身份供给/验收、健康检查、镜像构建、VM 元数据（退役栈） |
| [`scripts/tools/`](scripts/tools/) | 与平台无关的可复用工具：`ci_lint.py`（CI 门禁本体）、`ci_bootstrap.sh`、`docker-hygiene.sh`、`registry-storage-report.sh` |
| [`n8n-workflows/`](n8n-workflows/) | n8n 工作流 **JSON 唯一事实源** + `deploy.py` |
| [`gitlab-workbuddy-bridge/`](gitlab-workbuddy-bridge/) | GitLab × WorkBuddy 桥接（`bridge_cli.py`）+ 项目注册表 `registry.json` |
| [`ci-images/`](ci-images/) | CI **共享底座**镜像定义（ubuntu/debian/fedora/rockylinux/alpine + tc-rust/tc-node） |
| [`docker/`](docker/) | 业务仓 builder 镜像定义（AAS / ZM 各平台） |
| [`skills/`](skills/) | WorkBuddy 技能库备份（见其 [README](skills/README.md)） |
| `.secrets/` | **凭据（gitignore，不入库；故不加链接）**；权威清单 `.secrets/PLATFORM-CREDENTIALS.md` |
| [`.gitlab-ci.yml`](.gitlab-ci.yml) | 本仓晋升门禁（dev/test/prod 三档） |

### 已退役（历史档案，勿照做）

`Vagrantfile`、`bootstrap.ps1`、`provisioning/`、`scripts/create-*-net.ps1`、`scripts/vm-power.ps1`、
`scripts/vm-meta.ps1`、`config/machines.yml`、`config/vm-meta/` —— 属 VirtualBox/PVE + FreeBSD 世代，
**保留仅为复原历史与排障**。它们在当前平台上跑起来只会失败。

---

## 5. 凭据

**全部凭据在 `.secrets/`（gitignore，不入库），本文不复制任何值。** 权威清单见
`.secrets/PLATFORM-CREDENTIALS.md`（该目录不入库 ⇒ 上面两处**故意不写成链接**）；环境变量类（PostgreSQL 口令、n8n 加密密钥）在 WSL 内
`/home/lifan/devops/.env`（权限 `600`）。

> ⚠️ `N8N_ENCRYPTION_KEY` 丢失 ⇒ PostgreSQL 里存的连接凭据**永久无法解密**，必须与数据库备份
> 一起异地保存。模板见 [`wsl2/.env.example`](wsl2/.env.example)。

---

## 6. 文档索引

完整文档地图（含每份文档的**地位**：现役 / 历史档案）见 **[`docs/README.md`](docs/README.md)**。
最常用的三份：

| 文档 | 用途 |
|---|---|
| [`docs/OPS-GUIDE.md`](docs/OPS-GUIDE.md) | 运维手册：架构、生命周期、故障速查 §4（§4.29+ 为现役 WSL2 内容） |
| [`docs/EXPERIENCE-LOG.md`](docs/EXPERIENCE-LOG.md) | 过程档案 E01~E48（命令 / 验证证据 / 结论） |
| [`docs/ROLE-IDENTITY-DESIGN.md`](docs/ROLE-IDENTITY-DESIGN.md) | 角色身份层：7 个 SA + 三层权限 + 晋升门禁 |

---

## 7. 已退役（历史档案）

| 世代 | 时间 | 说明 |
|---|---|---|
| Hyper-V + Vagrant | ~2026-08 | 最初设计，2 VM + 6 环境机，`DevOps-Switch` + NAT |
| VMware Workstation | 2026-09-02 | VHDX→VMDK，同日即再迁 |
| VirtualBox（natnetwork `DevOpsNet`） | 2026-09-02 ~ 09-17 | `192.168.77.0/24` + host-only `192.168.56.0/24` 双网卡 |
| Proxmox VE（嵌套虚拟化） | 2026-09 中旬 | 导入 VirtualBox VM 为 PVE 客户机 |
| **WSL2 + 原生 docker-ce** | **2026-09-18 ~ 至今** | **现役** |

迁移过程与对比留档：[`docs/WSL2-VS-PVE.md`](docs/WSL2-VS-PVE.md)、
[`docs/WSL2-DEVOPS-REBUILD-PLAN.md`](docs/WSL2-DEVOPS-REBUILD-PLAN.md)、
[`docs/WSL2-PLATFORM-AUDIT.md`](docs/WSL2-PLATFORM-AUDIT.md)、
[`docs/PLATFORM-DESIGN-v1.0-2026-08-27.md`](docs/PLATFORM-DESIGN-v1.0-2026-08-27.md)。
