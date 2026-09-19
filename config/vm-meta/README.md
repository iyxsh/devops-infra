# VM-META：VirtualBox VM Description 结构化运维元数据

## 目的
把每台 VM 的**连接信息 + 凭证**（终端用户、vagrant 用户、服务登录用户/密码、IP、密钥路径、规格）集中写在 VirtualBox 的 **VM Description** 字段里，做到：

- **VirtualBox GUI 可直接查看**：选中 VM → 设置 → 描述，即见结构化块。
- **项目脚本可机读**：用 `scripts/vm-meta.ps1` 读取，避免在代码/文档里硬编码凭证。
- **不进 git**：真实凭证只存在于宿主磁盘上的 `.vbox` 文件与 `.secrets/vm-meta/*.json`（均被 gitignore）。

## 格式（v1）
VM Description 内容为一个 pretty JSON，用哨兵包裹：

```
# >>> VM-META v1 START >>>
{ ... }
# <<< VM-META v1 END <<<
```

schema 字段：

| 字段 | 说明 |
|---|---|
| `vm` | 虚拟机名 |
| `role` | 用途 |
| `os` | 操作系统 |
| `specs` | `memory_mb` / `cpus` / `chipset` / `firmware` |
| `network` | `nat_ip` / `host_only_ip` / `hostnames` / `web` 等 |
| `accounts` | 各登录账号：`os_root` / `os_vagrant`(n8n) / `gitlab_app`(gitlab-ce) / `n8n_app`(n8n) |
| `accounts.*.auth` | `ssh-key` 或 `password` |
| `accounts.*.ssh_key` | SSH 私钥路径（密钥认证时） |
| `accounts.*.password` | 密码（仅人工兜底；GUI 查看用） |
| `accounts.*.pat_file` / `api_key_file` | 应用令牌文件（在 `.secrets/`，不重复存值） |
| `updated` | 最后更新日期 |
| `note` | 备注 |

## 用法
```powershell
# 读取整块(对象)
.\scripts\vm-meta.ps1 -VM gitlab-ce
# JSON 形式
.\scripts\vm-meta.ps1 -VM gitlab-ce -AsJson
# 取单字段
.\scripts\vm-meta.ps1 -VM gitlab-ce -Field network.host_only_ip
.\scripts\vm-meta.ps1 -VM gitlab-ce -Field accounts.os_root.ssh_key
```

## 更新流程（改密 / 改规格后）
1. 编辑本地源文件 `.secrets/vm-meta/<vm>.json`（含真实凭证，不入库）。
2. 优雅关机：`powershell -File scripts/vm-power.ps1 stop`（写入需 VM 处于 poweroff）。
3. 写描述：`powershell -File scripts\set-vm-description.ps1 -VM <vm> -JsonFile .secrets/vm-meta/<vm>.json`
4. 开机：`powershell -File scripts/vm-power.ps1 start`
5. 验证：`.\scripts\vm-meta.ps1 -VM <vm> -Field updated`

> 也可直接在 VirtualBox GUI 手动改 Description（哨兵与 JSON 结构保持一致即可），脚本仍能读回。

## 安全说明
- VM Description 明文存于宿主 `.vbox` XML，**不进 git 仓库**；`.secrets/vm-meta/*.json` 同样被 gitignore。
- 应用令牌（GitLab PAT / n8n API Key）**不**写在描述里，只记其文件位置（`pat_file`/`api_key_file`），值仍在 `.secrets/`。
- 脚本化访问（guest-exec / bridge / n8n 工作流）走密钥或令牌，不依赖此处密码；密码仅供人工在 GUI 查看与应急。
