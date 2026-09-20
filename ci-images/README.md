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

### ★ 「纯 FROM alias」手法（让下游 CI 无感切换）

底座把全部公共包装完后，下游 `builder-*` 的 Dockerfile 只剩两行：

```dockerfile
ARG BASE_IMAGE=gitlab.local:5050/iyxsh/ci-images/base-ubuntu-22.04:latest
FROM ${BASE_IMAGE}
```

**并保留同名的 alias 仓库**（例如 `iyxsh/astrologasstar/builder-ubuntu-22.04` 这个 tag 继续存在、
只是内容变成「底座 + 0 层」）⇒ 下游 CI 里的 `image:` 一行都不用改，就自动吃上了共享底座。
这是「零改动迁移」的关键；删掉旧 tag 会让下游 job 找不到镜像而失败。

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

### ★★ 判定判据（两处最容易凭感觉下结论的地方）

| 要判什么 | 判据 | 反面教训 |
|---|---|---|
| 「下游是不是真的 `FROM` 了共享底座」 | 比 **`RootFS.Layers` 逐层 sha256 相同** ⚠ **别用 `.Id`**（推镜像时带 attestation ⇒ `.Id` 必然不同，会误判成「没用共享层」） | 曾据 `.Id` 得出「AAS builder 没接入」的相反结论 |
| 「这个工具该抽成 `tc-*` 还是留在项目层」 | ① 装它贵 **且** ② **≥2 个真实消费者** —— 两者都满足才抽 | 单消费者抽层只平白加一条失效传播链 |

★ **P1 收口结论（2026-09-20）**：`tc-jvm` / `tc-gtk` / `tc-mingw` / `tc-android-ndk`
的消费者**全部 ≤1** ⇒ **一律保持 planned、不抽**。
两处更正：`tc-gtk` 原以为有正 ROI，实测 ZM-windows 那份 webkit 是**死包**（Windows 端
WebView 由系统 WebView2 提供）已删 ⇒ 只剩 ZM-linux 1 个消费者；`tc-mingw` 同理
（ZM 走 `cargo-xwin`，从未装 mingw）⇒ 仅 AAS 1 个。

### ★★ 下游接入的两种形态（审计时要分两层问）

1. **镜像本体**是否接入共享底座（→ 用上表的 `RootFS.Layers` 判据）；
2. **每个 job 的运行时镜像**是否也在共享库上 —— **后者更容易漏**。
   实例：AAS 共 96 个 job，第一轮只覆盖了 27 个（8 build + golden_diff + …），
   剩下 ~60 个（8 verify + 8 deploy + prepare + release）仍跑在 Docker Hub 的
   `gcc:12` / `curlimages/curl` / `alpine:3.20`。修法见 §三 用法 ③。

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

```yaml
# ③ 不用 Dockerfile 的场景：CI 里的「非构建 job」直接选底座当运行镜像
#    （原先这类 job 混用 Docker Hub 的 gcc:12 / curlimages/curl —— 与本平台无关且要联网拉）
variables:
  CI_SHARED_REGISTRY: "$CI_REGISTRY/iyxsh/ci-images"   # 换实例时项目变量覆盖即可

default:
  image: ${CI_SHARED_REGISTRY}/base-ubuntu-22.04:latest
# verify / deploy / release 类 job 同理直接 image: 该底座
```

> ③ 的价值：build job 的 `builder-*` 本就 `FROM base-*` 派生 ⇒ 非构建 job 改用同一底座后，
> 与 build **共享 registry 底层 blob**（全局 CAS 按 sha256 去重，零额外物理占用），
> 且 runner 本地 `if-not-present` 直接命中 ⇒ 整条流水线**只有一套底层**、不碰 Docker Hub。
> AAS 已于 2026-09-20 全量接入（此前 default/verify/deploy/gene_mrdesc 用 gcc:12 + curlimages/curl、
> sync_release_atomgit 用 alpine:3.20）。

> 拉私有镜像前须先 `docker login`（`build.sh` / `build-builder-images.sh` 已内置）。
> 只读区（CNB / GitHub 等外部 CI）拉不到 `gitlab.local` ⇒ 那些场景保留自包含 Dockerfile。

## 四、当前镜像清单

> 机器可读版本见 `catalog.yml`（含 L2 `tc-*` 工具链层与 L3 `stack-*` 栈画像的规划状态）。

| 镜像 | OS | 源 | 公共内容 | 采用方 |
|---|---|---|---|---|
| `base-ubuntu-22.04` | ubuntu 22.04 | USTC | build-essential/pkg-config/cmake/git/curl/wget/jq/file/xz-utils/unzip/tar/python3/ca-certificates | AAS×3（ubuntu-22.04/android/windows）、**AAS CI 非构建 job×4**（default/verify/deploy/gene_mrdesc）、ZM×2（tauri-linux/android） |
| `base-ubuntu-24.04` | ubuntu 24.04 | USTC | 同上（deb822 源） | AAS builder-ubuntu-24.04 |
| `base-debian-12` | debian 12 | USTC | 同上（deb822 源） | AAS builder-debian-12 |
| `base-fedora-40` | fedora 40 | aliyun | gcc-c++/make/cmake/pkgconf/git/curl/wget/jq/file/xz/unzip/tar/python3/ca-certificates | AAS builder-fedora-40 |
| `base-rockylinux-9` | rocky 9 | USTC | 同 fedora 系（dnf 包名） | AAS builder-rockylinux-9 |
| `base-alpine-3.20` | alpine 3.20 | aliyun | build-base/g++/cmake/pkgconf/git/curl/wget/jq/file/xz/unzip/tar/python3/ca-certificates | AAS builder-alpine-3.20、**AAS CI sync_release_atomgit** |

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

## 五、宿主持久缓存（/opt/ci-cache）—— 与「镜像内预装」互补的另一半

镜像解决「公共工具链不重复装」，但**项目专属的大块数据集**（各项目不同、动辄数百 MB）
不适合塞进共享镜像。这类东西走**宿主持久缓存**：一次预置，所有 job 直接 bind 复用。

```
宿主  /home/lifan/devops/data/ci-cache/          （平台 data 目录，随平台一起备份）
        └── ndk/android-ndk-r25b/                （506MB zip → 解压 1.7GB）
   │  docker-compose.yml: ./data/ci-cache:/opt/ci-cache   （挂进 runner 容器）
   │  runner-config.toml: volumes = ["...", "/home/lifan/devops/data/ci-cache:/opt/ci-cache"]
   ▼
作业容器  /opt/ci-cache/ndk/android-ndk-r25b/    （CI 直接命中，零下载）
```

★ **必须写「宿主绝对路径 : 容器路径」的 bind 形式，不能写单路径 `/opt/ci-cache`**：
socket binding 模式下作业容器由**宿主 daemon** 创建 ⇒ `-v` 的 source 在宿主侧解析；
而 Runner 对单路径卷的语义是「新建/复用一个**空具名卷**」（`/cache` 就是这个机制，
卷名 `runner-<hash>-cache-<hash>-protected`）⇒ 宿主预置的内容**不会**出现在作业容器里。

**实测收益**（AAS `build_prod_android`，2026-09-20）：

| | 命中宿主缓存前 | 命中后 |
|---|---|---|
| NDK 获取 | `wget` 重下 506MB / **54.5s** | `-x` 探测命中 / **~0s** |
| trace 关键字 | `宿主无 NDK 缓存，回退下载 r25b` | `命中 runner 宿主 NDK 缓存` |

**预置方法**（一次性）：
```bash
# 1) 下载（腾讯云镜像，实测 12.4MB/s）
curl -fL --retry 3 --connect-timeout 15 -o ndk-r25b.zip \
  https://mirrors.cloud.tencent.com/AndroidSDK/android-ndk-r25b-linux.zip
# 2) ★ 用容器里的 unzip 解压 —— 宿主 python zipfile 会丢可执行位与符号链接
docker run --rm -v <宿主 ci-cache 目录>/ndk:/w -w /w \
  gitlab.local:5050/iyxsh/ci-images/base-ubuntu-22.04:latest sh -c 'unzip -q -o ndk-r25b.zip'
# 3) 自检：clang 是 symlink 且可执行
ls -l .../android-ndk-r25b/toolchains/llvm/prebuilt/linux-x86_64/bin/clang
```

## 六、与 registry 运维的关系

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

## 七、挂账（待拍板 / 未处置）

| # | 事项 | 成本 / 现状 | 状态 |
|---|---|---|---|
| 1 | 换 rustup/crates 源（USTC → rsproxy.cn / aliyun） | 须重建 `tc-rust` ⇒ **连带 `tc-node` + 3 个 ZM builder 全失效（~20min）**，且 cargo 丢一次暖索引。收益中等 | 待拍板 |
| 2 | 删 16 个无 tag manifest 回收 3903MB | 零功能损失（清单已具）；但`/` 实测 **1007G 用 65G（7%）** ⇒ 磁盘非瓶颈，优先级低 | 待拍板 |
| 3 | 清 `devops_runner-cache` 死配置卷（0B） | 须**同改 compose + 重启 runner** | 待拍板 |
| 4 | CNB 侧 mirror 底座到 `docker.cnb.cool` | 属「网络可达性」问题，**非设计问题** | 待评估 |
| 5 | AAS 仓 `scripts/build-builder-images.sh` 仍是 PVE 旧版（`192.168.56.11:5000`，无 `BASE_IMAGE`） | 现网以本仓 `build.sh` 为准，功能不破 | 遗留死代码 |

> **卫生现状**：卷/容器无残留。剩项：上述 #3 的 0B 死卷、**build cache 27GB（未动**——
> 清了下次重建会变慢，不值当）、`zzm-android-baseline:tmp` 1.31GB、
> `iyxsh/astrologasstar/registry-selftest` 空测试仓。
> 清理一律走 `scripts/tools/docker-hygiene.sh`（默认只读，见其文件头纪律）。

