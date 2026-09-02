# devops-infra Skills（技能库备份与分发）

本目录是 WorkBuddy 技能（`~/.workbuddy/skills/`）的**仓库级备份**，随 devops-infra 双端推送
（Atomgit + GitLab），防止本地丢失；也是换机/重装后恢复技能的单一来源。

## 技能清单

| 技能 | 用途 | 触发场景 |
|---|---|---|
| `gitlab-freebsd-reset` | GitLab CE (FreeBSD pkg) 全量清空 → 干净重置 → 重建 root | 重置/清空 GitLab 数据、修复 DB 损坏/孤儿仓库导致的异常（破坏性，须确认） |
| `hyperv-vm-boot-troubleshoot` | Hyper-V VM「显示 Running 但实际没启动」诊断修复 | Gen2 VM 无法引导、无 DHCP 内网、PowerShell Direct 配置来宾 |
| `devops-ops-runbook` | 平台日常运维速查与可执行 runbook | VM 启停、健康检查、GitLab 服务/Puma 假死、登录 422、runner 维护、备份、流水线监控 |
| `vagrant-vmware-ops` | 从 Hyper-V 迁移到 VMware Workstation 后的全部运维 | 安装 vagrant-vmware 工具链、复刻 192.168.77.0/24、VHDX→VMDK 转换、VMware VM 管理、guest 网卡改名修正、vagrant vmware_desktop 用法 |

## 安装 / 恢复（从仓库装回 WorkBuddy）

一键脚本（PowerShell 5.1，管理员或普通用户均可，写入当前用户技能目录）：

```powershell
powershell -ExecutionPolicy Bypass -File scripts/install-skills.ps1
```

或手动复制：

```bash
# Windows
copy /Y skills\gitlab-freebsd-reset %USERPROFILE%\.workbuddy\skills\
copy /Y skills\hyperv-vm-boot-troubleshoot %USERPROFILE%\.workbuddy\skills\
copy /Y skills\devops-ops-runbook %USERPROFILE%\.workbuddy\skills\
copy /Y skills\vagrant-vmware-ops %USERPROFILE%\.workbuddy\skills\
```

安装后重启/刷新 WorkBuddy 会话即可在技能列表中使用。

## 维护约定（重要）

- **每次技能内容更新后**，必须同步回本目录并提交推送双端（`git add skills/` + commit + push atomgit/gitlab）。
- 技能与文档分工：
  - `docs/OPS-GUIDE.md` §4 —— 故障速查（每条 3~5 行结论）
  - `docs/EXPERIENCE-LOG.md` —— 过程档案（E01~E27，含命令/脚本/验证证据）
  - `skills/` —— 可执行工作流（agent 加载后按步骤操作）
- 新增技能时：先在 `~/.workbuddy/skills/<name>/SKILL.md` 编写（frontmatter 需 `agent_created: true`），
  验证可用后复制到本目录，并在上表登记。
