# devops-infra Skills（技能库备份与分发）

本目录是 WorkBuddy 技能（`~/.workbuddy/skills/`）的**仓库级备份**，随 devops-infra 双端推送
（Atomgit + GitLab），防止本地丢失；也是换机/重装后恢复技能的单一来源。
已废弃技能归档在 `skills/archive/`（不参与安装、不会被 WorkBuddy 加载）。
**业务层技能 `gitlab-cli-skills`（glab，通用）不在本仓库**——它来自 SkillHub 开放技能注册中心，
由 `find-skills` 渠道安装到 `~/.workbuddy/skills/gitlab-cli-skills/`；本仓库只记录其用法与配置。

## 技能地图（先路由，再动手——详见 devops-ops-runbook §0）

```
任何平台问题
   │  判断属于哪一层（业务 / 服务 / 重置 / 平台）
   ▼
┌─ 流程层 ── 任何代码提交/推送/MR 合并/切 tag
│            → gitlab-release-promotion（三级晋升闭环 + 三端同步；铁律不可绕）
├─ 业务层 ── 应用数据：项目/流水线/作业/MR/Runner 业务/镜像/用户/Token
│            → gitlab-cli-skills（glab CLI，官方通用；SkillHub 安装，配置见 runbook §1）
├─ 服务层 ── 服务本身：启停/组件/Gitaly/看门狗/422/时区/runner/VM 电源与引导
│            → gitlab-service-ops（guest-exec.ps1 白名单）
├─ L3 重置 ─ 全量清空/DB 损坏/孤儿仓库（破坏性）
│            → gitlab-freebsd-reset
└─ 平台层 ── VirtualBox 网络/建 VM/救援通道/vagrant 盒子
             → vagrant-virtualbox-ops
```

| 技能 | 角色 | 触发场景 | 主工具 |
|---|---|---|---|
| `devops-ops-runbook` | **总入口**：路由决策树 + 健康判活 + 知识地图 | 任何平台问题先查它定层 | health-check.ps1 |
| `gitlab-release-promotion` | **流程层**：三级晋升闭环（develop→test→main）+ 三端镜像同步 | 提交/推送代码、合 MR、切 tag、给新仓建发布门禁、排查"推送后无流水线/MR 合不了/镜像被回退" | 本机可复跑的 `ci_lint.py` + glab/curl |
| `gitlab-cli-skills` | GitLab **业务层**（通用，SkillHub 安装） | 查/改项目、流水线、作业日志、MR、Runner 业务、镜像、用户/Token（服务健康时） | glab CLI（gitlab.local 已配） |
| `gitlab-service-ops` | GitLab **服务层**（含 n8n/runner/承载 VM） | 服务起不来、Gitaly/Puma 异常、VM 启停与引导故障、422、时区、runner 基线、n8n 容器 | scripts/guest-exec.ps1 |
| `gitlab-freebsd-reset` | 服务层 **L3 重置**（破坏性） | 清空/重置 GitLab 数据、DB 损坏、孤儿仓库（须确认） | rails runner 脚本 |
| `vagrant-virtualbox-ops` | **平台层**（VirtualBox 本身） | 网络（natnetwork/host-only/转发）、建 VM/挂盘、SSH 全断救援、vagrant 盒子 | VBoxManage |
| `archive/hyperv-vm-boot-troubleshoot` | **归档**（不安装） | Hyper-V 平台已废弃，仅历史参考 | — |

## 知识点 Owner（避免多份拷贝漂移——2026-09-04 收敛定稿）

| 知识点 | 唯一详述处 | 其他位置的形态 |
|---|---|---|
| 寻址铁律 .56 vs .77 | `docs/OPS-GUIDE.md` §4.27 | 各技能只留 1 行口诀 + 指针 |
| runner config.toml 基线 | `gitlab-service-ops` E 节 | reset Phase D2 只写"按基线补回 + 指针" |
| 登录 422 / 时区双层 / Gitaly 误判 | `gitlab-service-ops` | 其他技能删或 1 行指针 |
| 手动 .ova 备份 / 恢复 | `docs/OPS-GUIDE.md` §5 | runbook 只留导航 |
| VHDX→VMDK / 迁移档案 | `docs/OPS-GUIDE.md` §4.22-4.25 | virtualbox-ops §6 只写指针 |
| 故障深档（命令/验证/产物） | `docs/EXPERIENCE-LOG.md` | 技能内不重复长篇过程 |

## 安装 / 恢复（从仓库装回 WorkBuddy）

```powershell
powershell -ExecutionPolicy Bypass -File scripts/install-skills.ps1   # 安装仓库内 7 个技能（runbook/release-promotion/service-ops/reset/virtualbox-ops/wsl2-platform/tauri-builder）
```
或手动复制（**勿复制 skills/archive/**）：
```bash
copy /Y skills\devops-ops-runbook %USERPROFILE%\.workbuddy\skills\
copy /Y skills\gitlab-release-promotion %USERPROFILE%\.workbuddy\skills\
copy /Y skills\gitlab-service-ops %USERPROFILE%\.workbuddy\skills\
copy /Y skills\gitlab-freebsd-reset %USERPROFILE%\.workbuddy\skills\
copy /Y skills\vagrant-virtualbox-ops %USERPROFILE%\.workbuddy\skills\
```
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

- **每次技能内容更新后**：同步回本目录 + 提交推送双端（`git add skills/` + commit + push atomgit/gitlab）+ 重跑 install-skills.ps1。
- **新增知识点只写一处**（见 Owner 表），其它技能只放指针——历史上多份拷贝只改一处造成多次漂移翻车（.77 超时、/opt/gitlab-runner、Hyper-V 残留）。
- **技能与文档分工**：
  - `docs/OPS-GUIDE.md` §4 —— 故障速查（每条 3~5 行结论）；§4.27/4.28 = 全局铁律
  - `docs/EXPERIENCE-LOG.md` —— 过程档案（E01~E32，含命令/脚本/验证证据）
  - `skills/` —— 可执行工作流（agent 加载后按步骤操作）
- 废弃技能 → 移入 `skills/archive/` 并从 install-skills.ps1 移除（保留内容防丢，但不加载）。
- 新增技能时：先在 `~/.workbuddy/skills/<name>/SKILL.md` 编写（frontmatter 需 `agent_created: true`），验证可用后复制到本目录并登记上表。
