# ci-images —— 共享构建环境镜像库（Golden Image Catalog）

> 目标：**同名层只存一份**，且**新项目能直接命中现成镜像**。
> 所有项目的 `builder-*` 镜像都从本仓的基础镜像 `FROM`，
> 避免「每个项目各建一套、相同依赖重复占盘」。

## 〇、当前规模（2026-09-20 三轮：抽出 L2 工具链层）

| 项 | 一轮（旧） | 二轮 | 三轮（现） |
|---|---|---|---|
| 共享底座（L1） | **1**（仅 ubuntu-22.04） | **6**（覆盖全部 OS 家族） | 6 |
| 工具链层（L2） | 无 | 无（仅规划） | **2 ready**：`tc-rust` / `tc-node` |
| 覆盖 OS 家族 | 1 / 6 | **6 / 6** | 6 / 6 |
| 目录清单 | 无 | `catalog.yml`（机器可读 SSoT） | `catalog.yml`（含 chain） |

**二轮为什么必须扩充**：AAS 与 ZM 两项目共用了 **8 个 OS 家族**的 builder，而旧共享库只覆盖
ubuntu-22.04 一个 ⇒ 另外 5 个 OS 家族（ubuntu-24.04 / debian-12 / fedora-40 /
rockylinux-9 / alpine-3.20）各自 `FROM <原始镜像>` 重装 `cmake/make/g++/git/curl/jq`，
层字节各不相同 ⇒ **完全无法跨项目去重**。二轮补齐每个 OS 家族一份底座。

**三轮为什么还要抽 L2**：底座只解决了「OS + 通用小工具」。真正**昂贵且高频复用**的工具链
（Rust / Node）仍写在项目 builder 里，且**同一套装法在 ZM 三个 builder 里逐字重复 3 次**
⇒ registry 存 3 份近重复层，新 Rust/Tauri 项目还得再抄一遍。三轮把它们抽成共享层。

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
Layer 0  <distro> 官方 rootfs           发行版官方     —— 全局共享（每个 OS 家族一份）
Layer 1  ci-images/base-<distro>        本仓维护       —— 全局共享（N 个项目 1 份 blob）
Layer 2  ci-images/tc-<name>            本仓维护       —— 全局共享（工具链：Rust/Node/JDK/…）
Layer 3  <项目>/builder-*（差异层）       各项目自维护    —— 仅差异部分
```

> 每个 **OS 家族**只能与同家族的镜像共享层（ubuntu 的层无法给 debian/fedora 用），
> 所以底座必须按 OS 家族各建一份 —— 这是本仓要「多底座」的根本原因。

### ★ L2 工具链层的链式语义（重要）

Docker 镜像是**线性链**（一个 Dockerfile 只能有一个 `FROM`），所以「可组合」在 Docker 里
只能靠**串起来**实现。本仓的约定：

```
base-ubuntu-22.04  →  tc-rust  →  tc-node  →  builder-tauri-linux / -android / -windows
                     (新增 Rust)  (新增 Node)
```

- `tc-<name>` 表示**本层新增**的工具链；靠上的层**累积包含**其下的层。
- ⇒ `tc-node` 的实际内容 = **base + Rust + Node**（不是「只有 Node」）。
- **判断「某镜像里到底有什么」以 `catalog.yml` 的 `chain` 字段为准**，别只看名字。
- 好处：一条链上每个层只存一份 blob，被所有下游共同挂载。三个 Tauri 目标平台共享
  同一份 Rust 层与同一份 Node 层 ⇒ 消掉 3×Rust + 3×Node。
- ★ **构建顺序**：`base → tc-rust → tc-node`，**不能反**（`tc-node` 是 `FROM tc-rust`，
  必须先推送 tc-rust）。`build.sh` 的数组顺序即构建顺序。
- 若将来出现「只要 Node 不要 Rust」的项目：把 `Dockerfile.tc-node` 改回
  `ARG CI_BASE` + `FROM ${CI_BASE}` 重建即可（一层之差，`catalog.yml` 的 `from` 同步改）。

## 二、变更纪律

> **本层应尽量少变。** 每次改动都会使所有下游 builder 的 Layer1 失效，
> 连带触发其 Layer2 重建；registry 里也会多出一份新旧并列的层。

- 只放**真·公共**项：构建骨架、传输工具、版本控制、脚本运行时。
- **项目专属依赖**（`mingw-w64` / `webkit2gtk` / `rust` / `node` ...）一律留在各自 builder
  （后续抽成 **L2 工具链层** `tc-*`，见 `catalog.yml` 的 `toolchains` 段）。
- 更新基础镜像时，同步重跑受影响项目的 builder 构建。

### 跨 OS 家族的口径差异（迁移复核必读）

| 事项 | 说明 |
|---|---|
| `--no-install-recommends` | 底座加了该参数，历史 builder 未加 ⇒ 迁移后**少若干 Recommends 包**，属**预期非回归**（它只跳 Recommends，不跳 Depends）。复核时先做包集合 diff。 |
| 包名映射 | apt: `g++`/`pkg-config`/`xz-utils` ｜ dnf: `gcc-c++`/`pkgconf`/`xz` ｜ apk: `g++`(build-base)/`pkgconf`/`xz` |
| ★ `curl` 与 `curl-minimal` | **rockylinux:9 不装 `curl`**：基础镜像预装 `curl-minimal`，二者互相 Conflicts（`cannot install the best candidate for the job`）。`curl-minimal` 已提供 `/usr/bin/curl`，够用。Fedora 系无此包 ⇒ 两个 dnf 底座故意不同。 |
| `pkg-config` 命令 | dnf/apk 系装 `pkgconf` 后兜底建 `/usr/bin/pkg-config` 软链，保证 CMake `find_package` 可探测 |
| 镜像源 | apt 系 **USTC**；Fedora **aliyun**（USTC/TUNA 缺 Everything 仓库 404）；Rocky **USTC**（TUNA 不镜像 Rocky）；alpine **aliyun**（USTC 包量不足） |
| deb822 源 | ubuntu-24.04 / debian-12 是 `/etc/apt/sources.list.d/*.sources`，不是老的 `sources.list`，两种写法（http/https）都要 sed |

## 三、用法

```bash
# 全量构建 + 推送（Windows git-bash 直接跑，脚本自行转交 WSL）
bash devops-infra/ci-images/build.sh

# 只构建/推送单个镜像
bash devops-infra/ci-images/build.sh base-ubuntu-22.04

# ★ 工具链层：顺序不能反（tc-node 是 FROM tc-rust）
bash devops-infra/ci-images/build.sh tc-rust tc-node

# 只看清单 / 只本地构建不推
bash devops-infra/ci-images/build.sh --list
PUSH_REGISTRY=0 bash devops-infra/ci-images/build.sh
```

### 下游项目如何引用

```dockerfile
# ① 只需要 OS + 公共小工具的项目
ARG CI_BASE=gitlab.local:5050/iyxsh/ci-images/base-ubuntu-22.04:latest
FROM ${CI_BASE}
# ↓ 只叠加本项目专属依赖
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends <项目专属包> \
 && rm -rf /var/lib/apt/lists/*
```

```dockerfile
# ② 需要 Rust / Node 的项目（Tauri 类）—— 直接吃共享工具链层
ARG CI_TC_NODE=gitlab.local:5050/iyxsh/ci-images/tc-node:latest
FROM ${CI_TC_NODE}
# ↓ 只叠加本项目专属依赖（平台专属 target / 系统库 / 打包器）
```

> 拉私有镜像前须先 `docker login`（`build.sh` / `build-builder-images.sh` 已内置）。
> 只读区（CNB / GitHub 等外部 CI）拉不到 `gitlab.local` ⇒ 那些场景保留自包含 Dockerfile。

## 四、当前镜像清单

> 机器可读版本见 `catalog.yml`（含 L2 `tc-*` 工具链层与 L3 `stack-*` 栈画像的规划状态）。

| 镜像 | OS | 源 | 公共内容 | 采用方 |
|---|---|---|---|---|
| `base-ubuntu-22.04` | ubuntu 22.04 | USTC | build-essential/pkg-config/cmake/git/curl/wget/jq/file/xz-utils/unzip/tar/python3/ca-certificates | AAS×3（ubuntu-22.04/android/windows）、ZM×2（tauri-linux/android） |
| `base-ubuntu-24.04` | ubuntu 24.04 | USTC | 同上（deb822 源） | AAS builder-ubuntu-24.04 |
| `base-debian-12` | debian 12 | USTC | 同上（deb822 源） | AAS builder-debian-12 |
| `base-fedora-40` | fedora 40 | aliyun | gcc-c++/make/cmake/pkgconf/git/curl/wget/jq/file/xz/unzip/tar/python3/ca-certificates | AAS builder-fedora-40 |
| `base-rockylinux-9` | rocky 9 | USTC | 同 fedora 系（dnf 包名） | AAS builder-rockylinux-9 |
| `base-alpine-3.20` | alpine 3.20 | aliyun | build-base/g++/cmake/pkgconf/git/curl/wget/jq/file/xz/unzip/tar/python3/ca-certificates | AAS builder-alpine-3.20 |

### L2 工具链层（ready）

| 镜像 | FROM（链） | 本层新增 | 采用方 |
|---|---|---|---|
| `tc-rust` | base-ubuntu-22.04 | rustup + cargo（minimal/stable；USTC dist + USTC crates 稀疏索引） | ZM builder-tauri-{linux,android,windows} |
| `tc-node` | **tc-rust**（累积含 Rust） | Node.js v22.14.0 + npm/npx（npmmirror） | 同上 |

**规划中（见 `catalog.yml`）——★ 2026-09-20 P1 复测后：全部暂无「≥2 个真实消费者」**：
- L2 工具链层 `tc-jvm` / `tc-gtk` / `tc-mingw` / `tc-android-ndk`
  —— **原拟**把「每个项目各装一遍 JDK/mingw/webkit」升为「平台共享一份」，
  但实测（见 `catalog.yml` 逐项 notes）四个候选**消费者都 ≤1**，按「≥2 真实消费者才抽」
  的纪律**一律保持 planned、暂不抽**：
  - `tc-jvm` 仅 ZM android（1）
  - `tc-gtk` 仅 ZM linux（1）——★ 更正：ZM tauri-windows 那份 webkit 是**死包**，已删除
  - `tc-mingw` 仅 AAS builder-windows（1）——★ 更正：ZM 侧从未装 mingw（走 cargo-xwin/MSVC）
  - `tc-android-ndk` 0 个，且与「ci-setup 自决 SDK 根目录」约束冲突
- L3 栈画像 `stack-cpp` / `stack-tauri-linux` / `-android` / `-windows`
  —— 新项目按类型**直接 FROM**，不必自己拼装。

## 五、与 registry 运维的关系

- **在线 GC**：本实例已启用 registry 元数据库（`database.enabled=prefer`），
  垃圾回收由 registry 自带的在线 GC worker 承担（`BlobWorker` / `ManifestWorker`），
  **无需**也是**不能**用 `gitlab-ctl registry-garbage-collect`
  （该命令在元数据库启用时会拒绝执行）。未引用 blob 在 `reviewafter`（默认 24h）后回收。
- **清理策略**：可在项目级配置 Container Registry cleanup policy（按 tag 规则过期），
  从源头控制增长。
- **体检工具**：`bash scripts/tools/registry-storage-report.sh` —— 一次跑出
  「物理占用 / dead blob / **历史残留层** / 活跃唯一层 / 去重比 / 重复层 Top / GC 队列到期」。
  ★ 口径纪律（写在该脚本文件头）：**物理 ≠ 逻辑**（registry blob 是**全局 CAS**，
  跨仓引用同一层**物理上不浪费**）；`blobs.size` 是**压缩后**且 `sum()` 前须按 digest 去重；
  **只在元数据库量，绝不 `du -sh` registry 全目录**（曾把宿主压到 808MB 可用）。
  实测（2026-09-20，19 个镜像）：逻辑 5803.6MB → 唯一 **32 层 / 2338.3MB**，去重比 **2.41 : 1**。
- ★★★ **「物理 − 活跃唯一层」的差额 ≠ 待 GC 孤儿**（2026-09-20 决定性更正，曾写错过）：
  差额的真实身份是 **「无 tag 历史 manifest 仍在引用的层」** —— 每次 push 覆盖 `:latest`
  都留下一个无 tag 旧 manifest，它仍在 `manifests`/`layers` 表里，
  **在线 GC 永远不会删**（GC 只删不在 `layers`/`config` 里的 blob）。
  ★ 口径：`dead blob = 不在 layers.digest 且不是任何 manifest 的 configuration_blob_digest`；
  ⚠ **`manifest_references` 在本版是空表、且 `child_id` 指向 manifest 而非 blob** ——
  拿它 `left join blobs` 会把**全部** blob 误判成孤儿（踩过）。
  实测：97 blobs/6241MB 中 **dead 仅 1–2 个/KB 级**；而 `manifests=35`/`tags=19`
  ⇒ **16 个无 tag manifest ⇒ 其独有层 34 个 / 3903MB（占物理 63%）**。
  ⇒ **要回收必须显式动手**：① 对无 tag manifest 走 registry 原生
  `DELETE /v2/<name>/manifests/<digest>`（**零功能损失**，它们本来就不可达）；
  ② 或启用 cleanup policy，但**须先开全局 `container_expiration_policies_enable_historic_entries`**
  （实测 = `false`，且各项目 policy 全 `enabled: false`），否则策略只管启用后新建的条目。
- ★ **删 manifest 后层才入 GC 队列（`reviewafter` 24h）** ⇒ 物理占用**先升后降**；
  即时可信的只有活跃唯一层。★★ **看到「物理不降」先查队列里到底有没有符合删除条件的对象**，
  别先假设「还没到期」（曾据此空等 40 分钟）。
