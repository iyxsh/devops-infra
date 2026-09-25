# devops-infra Skills（技能库备份与分发）

本目录是 WorkBuddy 技能（`~/.workbuddy/skills/`）的**仓库级备份**，随 devops-infra 三端推送
（GitLab + CNB + Atomgit），防止本地丢失；也是换机/重装后恢复技能的单一来源。
已废弃技能归档在 `skills/archive/`（不参与安装、不会被 WorkBuddy 加载）。
**业务层技能 `gitlab-cli-skills`（glab，通用）不在本仓库**——它来自 SkillHub 开放技能注册中心，
由 `find-skills` 渠道安装到 `~/.workbuddy/skills/gitlab-cli-skills/`；本仓库只记录其用法与配置。

> ⚠️ **2026-09-25 更新**：本文件原先把**旧栈（VirtualBox/FreeBSD）**的技能写成"服务层唯一入口"，
> 且技能地图里**完全没有现役平台层**。平台自 2026-09-18 已换代到 **WSL2 + 原生 docker-ce**
> （见 `docs/README.md`、`wsl2/README.md`），下面的路由已按现役形态重写。
> 旧栈技能保留了内容，但**描述里都标了「已退役」**，其工具在现役平台不存在。

## 技能地图（先路由，再动手——详见 devops-ops-runbook §0）

```
任何平台问题
   │  判断属于哪一层
   ▼
┌─ 流程层 ── 任何代码提交/推送/MR 合并/切 tag/走门禁
│            → gitlab-release-promotion（三级晋升闭环 + 三端同步；铁律不可绕）
├─ 业务层 ── 应用数据：项目/流水线/作业/MR/Runner 业务/镜像/用户/Token
│            → gitlab-cli-skills（glab CLI，官方通用；SkillHub 安装，配置见 runbook §1）
├─ 平台层（现役）── 平台起不来/掉线/端口/内存/CI 克隆与推送/服务本身（容器级）
│            → wsl2-docker-devops-platform（§3 作业流 / §4 决策树 / §5 取证）
├─ 集成   ── GitLab↔WorkBuddy 桥 / n8n 工作流
│            → gitlab-project-agent、n8n-workflow-verify、n8n-custom-node-deploy
└─ 旧栈（已退役，仅档案）── VirtualBox 平台层 / FreeBSD pkg 服务层 / L3 全量重置 / PVE
             → vagrant-virtualbox-ops、gitlab-service-ops、gitlab-freebsd-reset、pve-in-vbox-ova-import
```

| 技能 | 角色 | 触发场景 | 主工具 |
|---|---|---|---|
| `devops-ops-runbook` | **总入口**：路由决策树 + 健康判活 + 知识地图 | 任何平台问题先查它定层 | 路径表 + `curl` 判活 + `wsl2/` 脚本 |
| `wsl2-docker-devops-platform` | **平台层（现役）**：WSL2 平台本身 + **服务本身（容器级）** | 平台起不来/掉线/端口不通/C: 吃满；CI 克隆与 push 失败；`gitlab-ctl` 组件异常、502、PG 参数、runner 重启、n8n 容器、备份恢复 | `wsl2/` 脚本、`docker compose`、`docker exec`、`//wsl.localhost` 取证 |
| `gitlab-release-promotion` | **流程层**：三级晋升闭环（develop→test→main）+ 三端镜像同步 | 提交/推送代码、合 MR、切 tag、给新仓建发布门禁、排查"推送后无流水线/MR 合不了/镜像被回退" | 本机可复跑的 `ci_lint.py` + glab/curl |
| `gitlab-cli-skills` | GitLab **业务层**（通用，SkillHub 安装） | 查/改项目、流水线、作业日志、MR、Runner 业务、镜像、用户/Token（服务健康时） | glab CLI（gitlab.local:8080 已配） |
| `gitlab-project-agent` | **集成层**：GitLab ↔ WorkBuddy 双向自动化 | 新项目自动接管、Events 轮询、写计划/反馈 | `gitlab-workbuddy-bridge/bridge_cli.py` |
| `gitlab-service-ops` | 📜 **旧栈**服务层（VirtualBox + FreeBSD pkg） | 仅查旧世代排障结论；**其 guest-exec.ps1 / VBoxManage 已不存在** | —（档案） |
| `gitlab-freebsd-reset` | 📜 **旧栈** L3 全量重置（FreeBSD pkg） | 仅查重置阶段与检查项清单；命令路径已失效 | —（档案） |
| `vagrant-virtualbox-ops` | 📜 **旧栈**平台层（VirtualBox） | 仅查 VirtualBox 平台操作法与迁移排障记录 | —（档案） |
| `tauri-appimage-builder-image` | 构建器镜像（Tauri 2 / AppImage / Android） | 预烘焙 CI 构建器镜像、消除每轮重下依赖 | `ci-images/`、`docker/` |
| `archive/hyperv-vm-boot-troubleshoot` | **归档**（不安装） | Hyper-V 平台已废弃，仅历史参考 | — |

## 知识点 Owner（避免多份拷贝漂移——2026-09-25 重新收敛）

| 知识点 | 唯一详述处 | 其他位置的形态 |
|---|---|---|
| **现役平台形态**（容器/端口/别名/启停/寻址） | `docs/OPS-GUIDE.md` §1–§3 | 各技能只留 1 行口诀 + 指针 |
| **健康判活**（含 `/-/health` 宿主侧 404 陷阱） | `docs/OPS-GUIDE.md` §1「端点与健康判据」 | runbook §2 留判活命令 |
| **备份与恢复**（整发行版 `wsl --export`） | `docs/OPS-GUIDE.md` §5 + `wsl2/BACKUP-RESTORE.md` | 其他处只留指针 |
| **平台层 12 条铁律**（含 localhost 陷阱、内存调优、registry 去重） | `wsl2-docker-devops-platform` §2 | 其他技能不重复 |
| **runner config.toml 基线** | `wsl2/runner-config.toml.example`（已与实盘逐项核对） | 旧详述在 `gitlab-service-ops` E 节（📜 已退役） |
| **晋升闭环 / MR 合并 / MR 档位** | `gitlab-release-promotion` | runbook/README 只留指针 |
| **门禁设计（三档 + 指纹棘轮）** | `docs/OPS-GUIDE.md` §4.31 | `gitlab-release-promotion` §4 |
| 登录 422 / 时间一致性三层 / Gitaly 误判 | `gitlab-service-ops`（📜 根因分析跨世代成立，**命令须按现役重写**） | 其他技能 1 行指针 |
| 寻址铁律 `.56` vs `.77` | `docs/OPS-GUIDE.md` §4.27 —— 📜 **已随 VirtualBox 作废** | 其他处删除 |
| 迁移档案（VHDX→VMDK 等） | `docs/OPS-GUIDE.md` §4.22–§4.28（均标 📜） | virtualbox-ops §6 只写指针 |
| 故障深档（命令/验证/产物） | `docs/EXPERIENCE-LOG.md`（E01~E48） | 技能内不重复长篇过程 |

## 安装 / 恢复（从仓库装回 WorkBuddy）

```powershell
# 安装仓库内 7 个技能
# （runbook / wsl2-platform / release-promotion / service-ops / reset / virtualbox-ops / tauri-builder）
powershell -ExecutionPolicy Bypass -File scripts/install-skills.ps1
```
或手动复制（**勿复制 skills/archive/**）：
```bash
copy /Y skills\devops-ops-runbook %USERPROFILE%\.workbuddy\skills\
copy /Y skills\wsl2-docker-devops-platform %USERPROFILE%\.workbuddy\skills\
copy /Y skills\gitlab-release-promotion %USERPROFILE%\.workbuddy\skills\
copy /Y skills\gitlab-service-ops %USERPROFILE%\.workbuddy\skills\
copy /Y skills\gitlab-freebsd-reset %USERPROFILE%\.workbuddy\skills\
copy /Y skills\vagrant-virtualbox-ops %USERPROFILE%\.workbuddy\skills\
```
> ★ 若 `install-skills.ps1` 打印 `REPLACE-FAILED`（宿主安全删除守卫会拦工作区外的递归删除），
> 它会退化为**合并拷贝**：**从仓库里删掉的文件会残留在用户目录里**，需手工清理。
> 这是"技能改了但 agent 仍按旧内容执行"的常见成因，改完技能务必确认 `~/.workbuddy/skills/<name>/SKILL.md`
> 的修改时间已更新。

**业务层 `gitlab-cli-skills` 另行安装（SkillHub）**：装 glab 后（`winget install GLab.GLab`，
exe 在 `C:\Users\pc\AppData\Local\Programs\GLab\glab.exe`），下载
`https://lightmake.site/api/v1/download?slug=gitlab-cli-skills` 解压到
`~/.workbuddy/skills/gitlab-cli-skills/`；再 `glab auth login --hostname gitlab.local`（PAT，
http 协议）+ `glab config set -g host gitlab.local`。
**通用 `Git` 技能同样来自 SkillHub**（slug=`git`，v1.0.8，下载
`https://lightmake.site/api/v1/download?slug=git` 解压到 `~/.workbuddy/skills/git/`）——
凡涉及 commit/push/branch/rebase/冲突/历史恢复的仓库操作，先按该技能执行（默认纪律层）。
安装后重启/刷新 WorkBuddy 会话即可在技能列表中使用。若用户目录已有旧副本（如已归档的
hyperv-vm-boot-troubleshoot），需**手动删除**，否则旧技能仍会被加载。

## 维护约定（重要）

- **每次技能内容更新后**：同步回本目录 + 提交推送三端（`git add skills/` + commit + push gitlab/cnb/atomgit）
  + 重跑 `install-skills.ps1`（并核对上一条的 `REPLACE-FAILED` 提示）。
- **新增知识点只写一处**（见 Owner 表），其它技能只放指针——历史上多份拷贝只改一处造成多次漂移翻车
  （`.77` 超时、`/opt/gitlab-runner`、Hyper-V 残留、`guest-exec.ps1` 已退役却仍被路由）。
- **技能与文档分工**：
  - `docs/OPS-GUIDE.md` —— 运维手册（**现役 = §1–§3、§5、§6、§7**；§4 为跨世代故障档案，退役条目带 📜）
  - `docs/EXPERIENCE-LOG.md` —— 过程档案（E01~E48，含命令/脚本/验证证据）
  - `skills/` —— 可执行工作流（agent 加载后按步骤操作）
  - 文档索引：`docs/README.md`（由 CI 门禁强制：未登记的 `.md` 会让流水线红）
- 废弃技能 → 移入 `skills/archive/` 并从 `install-skills.ps1` 移除（保留内容防丢，但不加载）。
  ★ 旧栈技能（service-ops / reset / virtualbox-ops）**暂不归档**：它们的根因分析仍有查阅价值，
  但已在 `description` 与正文顶部明确标注**已退役**，避免被误路由。
- 新增技能时：先在 `~/.workbuddy/skills/<name>/SKILL.md` 编写（frontmatter 需 `agent_created: true`），
  验证可用后复制到本目录并登记上表。
