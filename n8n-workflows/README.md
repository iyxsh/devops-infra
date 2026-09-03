# n8n 工作流库

本目录存放 n8n 工作流的 JSON 导出（可迁移 / 版本化）。工作流通过 n8n CLI 或 UI 导入到 n8n VM：宿主侧访问用 `http://n8n.local:5678`（解析到 host-only `192.168.56.11`）或端口转发 `http://127.0.0.1:5679`；guest 内部互访用 `192.168.77.11:5678`。

## 工作流清单

| 文件 | 工作流 | 触发 | 状态 |
|---|---|---|---|
| `health-monitor.json` | 平台健康监控 | 每 5 分钟检查 gitlab.local / n8n.local，失败告警 | 骨架（P2 导入后替换告警节点） |
| `atomgit-mirror-health.json` | Atomgit 镜像健康 | 每 30 分钟查 mirror 状态，失败重试 + 告警 | 待创建（P5，需 GitLab token） |
| `project-create-hook.json` | 新仓库自动配镜像 | GitLab Webhook | 待创建（P5） |
| `ci-deploy-*.json` | CI 部署流水线 | GitLab push / MR | 待创建（P4，需 CI 项目） |
| `env-lifecycle.json` | 环境机启停 | 手动 / 定时 | 待创建（P4） |
| `nightly-backup.json` | 每日备份（已取消，改手动 VirtualBox 导出） | 每日 02:00 | 不再创建（P4 关闭） |

## 导入方法

P2 阶段 n8n 就绪后，在 n8n VM 内：

```bash
# 方式 1：CLI 导入（需要先配置 n8n CLI 访问实例）
docker exec n8n n8n import:workflow --input=/home/node/.n8n/imports/health-monitor.json

# 方式 2：UI 手动导入（推荐，骨架需要人工微调）
# 浏览器打开 http://n8n.local:5678 → 工作流 → 从文件导入 → 选择本目录 JSON
```

## 注意

- 骨架文件的告警节点（webhook）为占位，P2 导入后按需替换为邮件 / 飞书 / 企业微信节点。
- 含凭据的节点（GitLab API token、SSH 私钥）在导出时会被 n8n 抹掉，需在 UI 中重新配置。
