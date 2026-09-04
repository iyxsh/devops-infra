---
name: gitlab-ops
description: 本地 GitLab（gitlab.local / 127.0.0.1:8080，FreeBSD pkg GitLab CE 19.2.4）的「**业务层**」唯一入口技能。GitLab 服务健康时的所有应用操作——项目/仓库/分支/提交、合并请求、CI 流水线与作业与日志、Runner 注册与维护、镜像同步、Release、用户与组、设置、Token、Wiki——全部走 REST API 与 git，**禁止 SSH**。覆盖项目 id 映射、PAT 注入、寻址铁律（host-only 192.168.56.x 或 127.0.0.1:8080）、子模块 403 与 job_token_scope、pipeline push 触发 vs API 创建 400、environment 报错、PR/MR 状态机等已知陷阱。当你只想查/改 GitLab 的应用数据、CI 流水线、Runner 或镜像时使用；服务异常请改用「gitlab-service-ops」。
agent_created: true
---

# GitLab 业务层操作（gitlab-ops）—— 服务健康时只用 API

> 同工作空间的「gitlab-service-ops」处理服务层（启动、停止、Gitaly 假死、登录 422、
> 时区、FreeBSD pkg、修复通道等需要进 guest 系统的场景）。**不要混用**——
> 能不进 SSH 就绝不要进 SSH。

## 铁律

1. **所有 GitLab 应用操作走 REST API + git**：项目、流水线、作业、MR、Runner、
   镜像、Release、用户、设置……HTTP/JSON 就够了，没有 SSH 误操作风险。
2. **寻址用 host-only `192.168.56.x` 或端口转发 `127.0.0.1:8080/1922/2222`**
   （natnetwork 的 `192.168.77.x` 在宿主不可达，详见 OPS-GUIDE §4.27）。
3. **绝不在业务层 SSH 进 guest**——若发现需要进 guest（如 service status 起不来、
   `dial unix .../gitaly.socket: connection refused`），切到 `gitlab-service-ops`。

## 工具

### `scripts/gitlab-api.ps1`（核心，自动注入 PAT）

```powershell
# 通用：直接给 /api/v4 后的路径
.\gitlab-api.ps1 -Path "projects/9/pipelines?per_page=5"

# 快捷方式（默认 ProjectId=9 = AstrologAsStar）
.\gitlab-api.ps1 -Pipelines -ProjectId 9
.\gitlab-api.ps1 -Jobs -ProjectId 9 -PipelineId 7
.\gitlab-api.ps1 -Trace -ProjectId 9 -JobId 132 -OutFile C:\tmp\job132.log

# 写：POST/PUT/DELETE（带 -Body）
.\gitlab-api.ps1 -Path "projects/9/pipeline" -Method POST -Body '{"ref":"main"}'

# 路径参数替换为合适 PID（见下方「常用 API 速查」）
```

PAT 自动从 `.secrets\gitlab_pat.txt` 读取；不要在命令行传明文。

### git 直连（提交/拉取/分支）

```powershell
# 远程已在 repo 配好（iyxsh 组的 3 个远端：atomgit / gitlab-local / gitlab）
git push gitlab main
git push gitcode main
# 触发 pipeline：必须 push，不要用 API 创建（GitLab 19 400 "would have been empty"）
git commit --allow-empty -m "retry: <原因>" ; git push
```

## 已知项目 id（iyxsh 组）

| 项目 | id |
 |  |  |
| AstrologAsStar | 9 |
| swisseph | 10 |
| devops-infra | 11 |

## 常用 API 速查

> 完整文档：<https://docs.gitlab.com/ee/api/>（本地版因 pkg 不带文档，请走官方）

### 项目与流水线

| 用途 | 路径 / 快捷 | Method |
 |  |  |  |
| 列出流水线 | `-Pipelines -ProjectId <id>` | GET |
| 触发（失败） | `projects/<id>/pipeline` + body | POST |
| 触发（正确） | **push**（见上） | — |
| 列出作业 | `-Jobs -ProjectId <id> -PipelineId <iid>` | GET |
| 取作业日志 | `-Trace -ProjectId <id> -JobId <jid> -OutFile <p>` | GET |
| 重跑 | `projects/<id>/jobs/<jid>/retry` | POST |
| 取消 | `projects/<id>/jobs/<jid>/cancel` | POST |

### 合并请求

```powershell
# 列出 MR
.\gitlab-api.ps1 -Path "projects/9/merge_requests?state=opened&per_page=10"
# 新建 MR（注意：source/target 都用分支名）
.\gitlab-api.ps1 -Path "projects/9/merge_requests" -Method POST `
  -Body '{"source_branch":"feat/x","target_branch":"main","title":"...","description":"..."}'
# 合并（squash / merge commit / rebase）
.\gitlab-api.ps1 -Path "projects/9/merge_requests/<iid>/merge" -Method PUT `
  -Body '{"squash":true,"should_remove_source_branch":true}'
# 状态机：opened / closed / locked / merged
```

### Runner

```powershell
# 列出所有 Runner（含 instance / group / project token 类型）
.\gitlab-api.ps1 -Path "runners?per_page=20"
# 注册 token：ApplicationSetting.current.runners_registration_token
# （读法：gitlab-service-ops 的 timezone/rails runner 模板）
# 本平台仅 1 个：docker-runner-n8n（id=2/3，n8n VM 内）
```

### 镜像（push mirror）

```powershell
# 列出项目镜像
.\gitlab-api.ps1 -Path "projects/9/remote_mirrors"
# 添加 push mirror
.\gitlab-api.ps1 -Path "projects/9/remote_mirrors" -Method POST `
  -Body '{"url":"https://.../repo.git","enabled":true,"only_protected_branches":false}'
# **警告**：Atomgit REST API 不稳定（建仓 404/500），git 通道正常；建仓失败时去
# 网页手动建空仓后重试。
```

### 子模块 403 解锁（关键！）

GitLab 19 新建项目默认 `job_token_scope.inbound_enabled=true`，**父项目 job token
无权克隆子模块** → 必须给**子模块项目**加父项目白名单：

```powershell
.\gitlab-api.ps1 `
  -Path "projects/<子模块id>/job_token_scope/allowlist" `
  -Method POST `
  -Body '{"target_project_id":<父项目id>}'
```

方向别反！是给**子模块**项目加**父**项目 allowlist。

### 用户、组、Token

```powershell
# 当前用户
.\gitlab-api.ps1 -Path "user"
# 列出所有 group
.\gitlab-api.ps1 -Path "groups?per_page=20"
# 当前 PAT 自省（确认 scopes/expires）
.\gitlab-api.ps1 -Path "personal_access_tokens/self"
# 创建 PAT（仅管理员/自己）
.\gitlab-api.ps1 -Path "personal_access_tokens" -Method POST `
  -Body '{"name":"workbuddy-ci","scopes":["api","read_repository"],"expires_at":"2027-01-01"}'
```

## 陷阱速记（仅业务层视角；服务层另见 gitlab-service-ops）

- **寻址铁律**：宿主到 GitLab 用 `http://192.168.56.10` 或 `http://127.0.0.1:8080`
  （或 SSH 用 `.56.10` / `-p 1922`）。**用 `.77.10` 必超时**（VirtualBox NAT Network
  在宿主侧无网卡/路由，不是防火墙）。
- **`POST /projects/<id>/pipeline?ref=main` 400**：GitLab 19.2 已知 bug（"would
  have been empty"）。**必须 push 触发**：`git commit --allow-empty -m retry && git push`.
- **`environment:` 关键字报错**：CI yaml 中 `environment:` 字段在 19.2 偶尔报错，
  暂时去掉；升级后复测。
- **时区双层**：UI 时间靠 `gitlab.yml time_zone: Asia/Shanghai`（服务层改），
  job 容器时间靠 runner 挂 zoneinfo（服务层改）。业务层只读——会发现日志时区是
  +0800 还是 UTC 据此判断是否需要让 service-ops 介入。
- **Gitaly 误判**：HTTP 200/302 不代表 Gitaly 健康。**业务层**如果反复 500/仓库
  克隆 502，怀疑 Gitaly——切到 service-ops 跑 `gitlab-ce -Op gitlab-status` 确认。
- **PAT 文件路径**：`.secrets\gitlab_pat.txt`（已脱库）。**别**把 PAT 写到命令行
  或 commit message 里。
- **OAuth / MCP 插件情况（2026-09-04 实测）**：市场里 `codebuddy-plugins-official/gitlab`
  默认指向 SaaS `https://gitlab.com/api/v4/mcp`，且本地 `/api/v4/mcp` 用 PAT 返回
  403（无鉴权 401 = 端点存在），需 OAuth 而非 PAT。**因此本地业务层用 REST API
  本脚本**——完成 OAuth 应用注册后可把插件指向本地实例升格为另一种入口，但当前
  仍以 gitlab-api.ps1 为主。

## 一句话流程

查→`gitlab-api.ps1 -Path ...`（或 `-Pipelines` 等快捷）→ 看 JSON → 完成。  
改→`gitlab-api.ps1 -Path ... -Method POST/PUT -Body '<json>'` → 看返回。  
触发流水线→**改完 push**，不要 API 创建。  
服务异常→换 `gitlab-service-ops`，本技能不处理。