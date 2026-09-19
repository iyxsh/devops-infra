# ci-images —— 共享 CI 基础镜像（Layer 1 公共底座）

> 目标：**同名层只存一份**。所有项目的 `builder-*` 镜像都从本仓的基础镜像 `FROM`，
> 避免「每个项目各建一套、相同依赖重复占盘」。

## 一、为什么需要这一层

GitLab Container Registry 的存储模型是**单一全局 blob 内容寻址存储（CAS）**：

- 镜像层按 `sha256` 存放于全局 `blobs/`；同 digest 的层跨仓库/跨项目**只落一份物理文件**，
  各仓库以 link 引用（本机实测：38 个 blob / 2.3 GB 物理，承载 ~3.0 GB 逻辑内容）。
- 但它**只在「层字节完全相同」时才去重**。若每个项目的 builder 各自
  `RUN apt-get update && apt-get install ...`，因**包集合 / 安装顺序 / 文件时间戳**不同，
  产物层 digest 就不同 ⇒ 无法合并 ⇒ 相同依赖被重复占盘。

因此把「OS + 镜像源 + 公共工具链」这份固定成本**抽到本仓的基础镜像**，
各项目 `builder-*` 只 `FROM` 它、再叠加自己的差异化依赖：

```
Layer 0  ubuntu:22.04 rootfs          发行版官方     —— 全局共享
Layer 1  ci-images/base-*             本仓维护       —— 全局共享（N 个项目 1 份 blob）
Layer 2  <项目>/builder-*（差异层）     各项目自维护    —— 仅差异部分
```

## 二、变更纪律

> **本层应尽量少变。** 每次改动都会使所有下游 builder 的 Layer1 失效，
> 连带触发其 Layer2 重建；registry 里也会多出一份新旧并列的层。

- 只放**真·公共**项：构建骨架、传输工具、版本控制、脚本运行时。
- **项目专属依赖**（`mingw-w64` / `webkit2gtk` / `rust` / `node` ...）一律留在各自 builder。
- 更新基础镜像时，同步重跑受影响项目的 builder 构建。

## 三、用法

```bash
# 全量构建 + 推送（Windows git-bash 直接跑，脚本自行转交 WSL）
bash devops-infra/ci-images/build.sh

# 只构建/推送单个镜像
bash devops-infra/ci-images/build.sh base-ubuntu-22.04

# 只看清单 / 只本地构建不推
bash devops-infra/ci-images/build.sh --list
PUSH_REGISTRY=0 bash devops-infra/ci-images/build.sh
```

### 下游项目如何引用

```dockerfile
# 各项目 docker/Dockerfile.builder-<x>
ARG CI_BASE=gitlab.local:5050/iyxsh/ci-images/base-ubuntu-22.04:latest
FROM ${CI_BASE}
# ↓ 只叠加本项目专属依赖
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends <项目专属包> \
 && rm -rf /var/lib/apt/lists/*
```

## 四、当前镜像清单

| 镜像 | 内容 | 采用方 |
|---|---|---|
| `base-ubuntu-22.04` | ubuntu22.04 + USTC 源 + cmake/build-essential/git/python3/curl/jq/unzip | AstrologAsStar 的 ubuntu-22.04 系 / ZM tauri-linux（迁移中） |

## 五、与 registry 运维的关系

- **在线 GC**：本实例已启用 registry 元数据库（`database.enabled=prefer`），
  垃圾回收由 registry 自带的在线 GC worker 承担（`BlobWorker` / `ManifestWorker`），
  **无需**也是**不能**用 `gitlab-ctl registry-garbage-collect`
  （该命令在元数据库启用时会拒绝执行）。未引用 blob 在 `reviewafter`（默认 24h）后回收。
- **清理策略**：可在项目级配置 Container Registry cleanup policy（按 tag 规则过期），
  从源头控制增长。
