---
name: tauri-appimage-builder-image
description: 为 Tauri 2 项目预烘焙「构建器镜像」（linux AppImage 与 android 两类），把 apt/Rust/Node + 平台共享底座 + Tauri AppImage 工具链（含 appimagetool 的 AppImage runtime）固化进镜像，消除 CI 每轮从 github 重拉工具链的 ≥20min 开销与现场 apt/rustup/node 安装（本仓落地：ZM linux 54min→4.9min ≈11×；android ci-setup 413.7s→2.1s）。另含「换镜像后如何正确归因收益」的重跑对照法。当用户说「Tauri 项目 CI 构建很慢 / 卡在 github 下载 / 需要提速构建器镜像 / android 打包很慢 / 换镜像后到底省了多少」，或要为某 Tauri 项目新建/修复 builder 镜像时使用。
agent_created: true
---

# Tauri Builder 镜像（linux AppImage / android）

把「系统依赖 + Rust + Node（+ Tauri AppImage 工具链）」全部固化进一个镜像，CI 构建 job 直接 `image:` 该镜像，从而整段消除环境安装与 github 重拉工具链的开销。

## 何时用
- 某 Tauri 2 项目的 CI 单次构建 ≥10min，trace 里大量 `Downloading https://github.com/...`。
- 要为某 Tauri 项目新建/修复 builder 镜像（如 ZZM 的 `iyxsh/zm/builder-tauri-{linux,android}`）。
- 构建 job 长时间「卡在 Bundling」不动（多半是 appimagetool 在下载 runtime，见下）。
- 某 target 的 job 每次都在 `before_script` 现场装 apt/rustup/node（安卓尤其常见：JDK + NDK 生态）。

## 决定性能的两个事实
1. **编译不是瓶颈**：`cargo release` 通常几分钟；真正吃掉时间的是 **Tauri bundling 阶段从 github 拉工具**（linuxdeploy / 各 plugin / AppRun / **AppImage runtime**），github 出网慢时单次 ≥20min。
2. **环境安装次之**：apt + rustup + node 现装约 6min（缓存后更少）。

## ★★★ 铁律（踩过坑）
- **缓存目录固定为 `/root/.cache/tauri/`**（Tauri 2 = `dirs::cache_dir().join("tauri")`，root 下即 `/root/.cache/tauri`）。把工具 `COPY` 进去并 `chmod 755`。
- **落盘文件名必须与 tauri-bundler 的 `exists()` 查找名逐字一致**（否则该文件仍会重拉）：
  - `AppRun-{arch}`（如 `AppRun-x86_64`）
  - `linuxdeploy-{arch}.AppImage`
  - `linuxdeploy-plugin-gtk.sh`
  - `linuxdeploy-plugin-gstreamer.sh`
  - **`linuxdeploy-plugin-appimage.AppImage` ← 无 arch 后缀**（而下载 URL 是 `.../linuxdeploy-plugin-appimage-{arch}.AppImage`，极易踩坑按 URL basename 命名）。
  - 判据：`tauri-bundler` 源码 `crates/tauri-bundler/src/bundle/linux/appimage/linuxdeploy.rs::prepare_tools()`（tauri 2.11.5 实测）。
  - `{arch}` = `settings.target().split('-').next()`，x86_64 平台即 `x86_64`；linuxdeploy 特殊：i686→i386。
- **★ 第 6 个 github 依赖：AppImage runtime（不在 `/root/.cache/tauri/`）**。新版 appimagetool（`AppImage/appimagetool`，非旧 `AppImageKit` 版）**不再内嵌 runtime**，每次打包都从 `https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-x86_64` 下载 ~944KB 再拼进 AppImage。容器全新 ⇒ 每次都下。**修法**：把 runtime 装到镜像任意路径，并 `ENV LDAI_RUNTIME_FILE=/opt/appimage/runtime-x86_64` —— `linuxdeploy-plugin-appimage` 读该变量并给 appimagetool 传 `--runtime-file`，从而完全跳过下载（变量名已在该插件 README「Optional variables」+ 二进制字符串中确认）。注意 runtime 要放**非** `/root/.cache/tauri/` 之外的独立路径更清晰（放 cache 目录也无害）。
- **push 到 GitLab Container Registry 必须 `docker push --platform linux/amd64`**：Docker 29 + containerd snapshotter 产物是含 provenance/attestation 子清单的 OCI image index，全 index push 报 `blob unknown to registry - sha256:<manifest digest>`（重试无效）。锁单平台清单即成功；`docker rmi` 后 `docker pull` 可验证。
- **Docker 仓库名必须小写**：GitLab 项目 `iyxsh/ZM` 的 registry 路径是 `iyxsh/zm`（GitLab 自动小写）。`docker build -t` 用大写会报 `repository name must be lowercase`。
- **★★★ 绝不在 builder 镜像里 `ENV` 定义「CI 脚本会用 `${VAR:-default}` 回退」的变量** —— 这是本轮挖到的最贵的坑。
  `ci-setup.sh` 写作 `export ANDROID_HOME="${ANDROID_HOME:-$CI_PROJECT_DIR/.cache/android-sdk}"`；
  `${VAR:-default}` **只在变量未定义时**才回退。镜像一旦 `ENV ANDROID_HOME=/opt/android-sdk`，
  回退失效 ⇒ 脚本认定空的 `/opt/android-sdk` 是 SDK 根 ⇒ 判为「未安装」⇒
  **每一轮 job 都把 >6GB 的 SDK/NDK 重下进容器临时层**（既不落 cache 也不入镜像，纯烧 ~146s + 磁盘）。
  - 同类变量：`ANDROID_HOME` / `ANDROID_SDK_ROOT` / `NDK_HOME` / `CARGO_HOME` / `RUSTUP_HOME` / `GRADLE_USER_HOME`。
  - 判据：先 `grep -nE '\$\{?[A-Z_]+:-' scripts/ci-setup.sh`（或该项目的 setup 脚本）列出所有带默认值的变量，
    再 `grep -nE '^ENV' Dockerfile` 比对 —— **交集就是雷区**；命中则改为「刻意不设」并在 Dockerfile 注释里写明原因。
  - 自查命令：`docker run --rm --entrypoint /usr/bin/bash <img> -lc 'echo "[${ANDROID_HOME:-<unset>}]"'`。
  - ★ 一般化：镜像里 `ENV` 的语义是「固定取值」，CI 脚本的 `${VAR:-default}` 语义是「可被外部覆盖」——
    两者叠加会让「默认值」变成「不可覆盖的权威值」，从而静默改变脚本行为。
- **★ 下载一律加吊死防护**：`curl --retry 3 --connect-timeout 15 --speed-limit 10240 --speed-time 45`。
  `--max-time` 只能给整段限时（吊死时白等满额）；**`--speed-limit`+`--speed-time` 才是「连接被吊死」的解药**
  —— 低于 10KB/s 持续 45s 即中止并触发 `--retry`。实测：npmmirror 的 `npmmirror.com → cdn.npmmirror.com`
  302 重定向偶发吊死，同版本同 URL 一次 7.3s、一次 **298s**（0% CPU）；`concurrent=1` 串行流水线会被单点拖死。

## ★ 排查「job 卡在 bundling」的定位手法
别只看日志停在 `Bundling ...AppImage`。进 job 容器看进程：
1. `ps -eo pid,etimes,stat,comm,args | head` → 找到 `appimagetool`。
2. `top -b -n1` + `/proc/<pid>/stat` 的 `utime+stime`：**若跑了 5min 但 CPU 只耗 0.04s ⇒ 是网络阻塞，不是压缩慢**。
3. `docker exec <c> bash -lc 'grep <inode> /proc/<pid>/net/tcp'`（inode 取自 `/proc/<pid>/fd` 的 `socket:[...]`）→ 看远端 IP；`20.205.243.166:443` 即 github.com。
   - 或直接 `grep -aoE 'https?://[^"]*(runtime|github)[^"]*' <appimagetool 二进制>` 拿到下载 URL。

## ★ 下载兜底：github 直连不可用时的镜像前缀
本机网络实测 `github.com` 会 DNS 解析失败或吞吐极慢。下载脚本应按 **直连 → `https://ghfast.top/<原始URL>` → `https://ghproxy.net/<原始URL>`** 依次重试（镜像前缀式，不需要改 URL 结构）。示例见 `ZZM/scripts/build-builder-images.sh::ensure_tauri_tools`。

## ★ 放哪一层：共享底座（L1）还是项目镜像（L2）
三层架构：`L0 发行版 rootfs` → `L1 平台公共底座`（如 `iyxsh/ci-images/base-ubuntu-22.04`）→ `L2 项目差异层`。
- 判据只有一条：**这套依赖有几个项目需要？** ≥2 个 ⇒ 进 L1；只有 1 个 ⇒ 留 L2。
- 反例（别做）：把 `openjdk-17-jdk` 烘进 L1 底座「省事」—— 平台里只有 Tauri-android 需要 JDK，
  而底座的另外 4 个消费者（C++ 的 ubuntu-22.04/windows/android builder 等）全都不需要 ⇒
  白给它们各加 ~500MB。**L1 每加一点，所有下游连带变大**。
- 反例（方向对）：`libwebkit2gtk-4.1-dev` 只有 Tauri 需要 ⇒ 必须在 L2，不能进底座。
- L1 变更纪律：改 L1 ⇒ 所有下游 L2 缓存失效并需重建。故 L1 只放**真·跨项目公共项**且尽量少变。

## ★★ 别忘了算 CI cache 的往返账（本仓 android 占 **71~75%** 的 job 时间）
把工具链烘进镜像只解决「安装」；**另一头是 GitLab cache 的 tar/gzip 往返，往往更大**。
本仓 android 实测（烘镜像**前后都很大**，烘完占比反而更高）：

| job | 场景 | restore | archive | 合计 | 占 job |
|---|---|---|---|---|---|
| 134 | 裸 ubuntu，总 1342s | 210s | 395s | 605s | **45%** |
| 137 | builder 镜像，总 579s | 205.8s | 228.9s | 434.7s | **75.1%** |
| 145 | builder 镜像（同配置重跑），总 462s | 114.3s | 215.2s | 329.5s | **71.3%** |
| 135 | ZM linux，总 362s | 62.7s | 61.4s | 124.1s | **34.4%** |

- 判据：trace 里 `Checking cache for ... / Successfully extracted cache` 与 `Creating cache ... / Created cache`
  的时间戳差就是账单；文件数上千（`found N matching artifact files`）时 tar/gzip 会非常慢。
  ★ 现成工具：`devops-infra` 一份通用脚本 `.workbuddy/tmp/phase-bill.py`（按 `section_start/end` + 里程碑
  输出每段秒数与占比），比手算稳。
- ⇒ 单 runner 的本地环境里，**多 GB 的 cache 目录（android-sdk / target / gradle）更适合 runner 宿主
  bind-mount 卷**（`[runners.docker] volumes = [...]`），restore/archive 归零；GitLab cache 留给小目录。
- ★ 注意同配置重跑时 restore/archive **抖动极大**（205.8s ↔ 114.3s，近 2×）——
  这类"缓存往返"是 **job 总时长抖动的主要来源**，别把它当成优化成效或退化。
- 注意：`cache:key` 含 `$TARGET` 是必需的（防跨 target 互踩），但**按 target 隔离会各自存一份**，
  目录越大越吃亏 —— 隔离与体积要一起算。

## ★★★ 性能归因纪律：换镜像前后，必须用「同配置重跑」把噪声与镜像收益分开
烘镜像后的收益数字**极易被误算**，本仓踩过两次：

1. **同镜像 + 不同 cache 状态 ⇒ 不许记到镜像账上。**
   ZM linux job 114→135 是 **626s→362s**，看似大胜，但两者**用的是同一个** `builder-tauri-linux`
   镜像（同 digest）：差别只是 job 114 `restore_cache` 0.5s（全 miss）+ cargo 冷编译 423s，
   job 135 暖缓存 111s。⇒ 那是 **cache 冷→暖**。
2. **同镜像 + 同 cache 内容 ⇒ 差异是"热效应"，不是镜像。**
   android job 134→137 的 build 段 307.6→128.5s、archive 394.9→228.9s，两次 cache **内容逐字相同**
   （`cargo 17353` / `target 3984` / `sdk 37160` / `gradle 26653↔26655`）⇒ 属
   `gradle build cache` / cargo 增量在**第二轮命中**（gradle 132.3s→16s）、归档速度受
   磁盘页缓存与宿主负载支配。

**判据（照抄即可）**：
- 第一步 **比 cache 文件数**（`found N matching artifact files`）—— 不同就是冷热差；
- 第二步 **同配置重跑一次**（`POST /jobs/:id/retry`，输入完全一致）—— 两次之差就是**噪声量级**；
- 第三步 只有**两次独立运行都稳定**的那一段，才算镜像收益。
  ZM android 实测：`ci-setup` 413.7s → **2.1s / 2.2s**（两次一致，可归因）；
  而 `restore` 205.8s ↔ 114.3s、`archive` 228.9s ↔ 215.2s（不可归因）。

★ **对外报收益时，逐段拆开报，别只报 job 总时长的差值** ——「1340s→462s」里含一次性热效应、
网络事故（如 npmmirror 吊死 298s）与宿主噪声，**整笔记给镜像是错的**。

## ⚠ 做「同配置重跑」实验会污染 `needs` 图下游
`POST /jobs/:id/retry` 重跑一个**被下游 `needs` 依赖**的 job 时，GitLab 会**立刻**把下游作业也重跑，
**不等新 job 产出 artifacts** ⇒ 下游报 `✗ dist/ 不存在（build 未产出 artifacts）`，
再下游（如 deploy）被 skip，整条流水线一度变 **failed**。
- 修法：等新 job 成功后，**按顺序逐个 `retry` 下游**（verify → deploy），流水线可回到 success。
- 更稳的做法：**优先等整条流水线跑完再 retry 该 job**，否则要接受"下游要跟着修"的善后成本。

## ★★ 相关：CI cache key 必须按 target 隔离
若同一 repo 有多个构建 target（如 linux x86_64 + android aarch64），`src-tauri/target/` 的 cache key **必须含 target**（`zzm-rust-$TARGET-$SLUG`），否则两 job 用同一 key + `pull-push` 会互相覆盖 target 目录 ⇒ 每次全量重编（本仓 android 白多 ~20min，job 86 实证）。非构建 job（lint/verify/deploy）不要挂 rust 缓存，省去无谓 restore。

## 步骤
1. 下载 6 个工具到构建上下文（建议放 `<repo>/docker/tauri-tools/`，**gitignore 不入库**；用脚本自动下载 + 镜像兜底）。URL：
   - `https://github.com/tauri-apps/binary-releases/releases/download/apprun-old/AppRun-x86_64`
   - `https://github.com/tauri-apps/binary-releases/releases/download/linuxdeploy/linuxdeploy-x86_64.AppImage`
   - `https://raw.githubusercontent.com/tauri-apps/linuxdeploy-plugin-gtk/master/linuxdeploy-plugin-gtk.sh`
   - `https://raw.githubusercontent.com/tauri-apps/linuxdeploy-plugin-gstreamer/master/linuxdeploy-plugin-gstreamer.sh`
   - `https://github.com/linuxdeploy/linuxdeploy-plugin-appimage/releases/download/continuous/linuxdeploy-plugin-appimage-x86_64.AppImage`
   - `https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-x86_64`（落盘名 `runtime-x86_64`）
   （Windows 侧下载 github 若报证书吊销，加 `--ssl-no-revoke`；大文件用 `-C - --retry 5` 且后台跑避免超时。）
2. Dockerfile（`ubuntu:22.04` + USTC apt + rustup(USTC) + Node(npmmirror)）末尾：
   - `COPY tauri-tools/ /root/.cache/tauri/` + `chmod 755` 5 个 tauri 工具；
   - `COPY tauri-tools/runtime-x86_64 /opt/appimage/runtime-x86_64` + `chmod 755` + `ENV LDAI_RUNTIME_FILE=/opt/appimage/runtime-x86_64`；
   - `ENV APPIMAGE_EXTRACT_AND_RUN=1`。
3. 构建并推送：`docker build --platform linux/amd64 -f <df> -t <reg>/builder-tauri-linux:latest docker/` → `docker push --platform linux/amd64 <reg>/builder-tauri-linux:latest`。
4. 切换 CI：把目标平台的 `base`（或 `TARGET_IMAGE`）改为该镜像；重跑 CI 生成器（若有）。
5. runner 侧 `pull_policy = "if-not-present"` 时，同 daemon 的本地镜像直接被用（免 registry 鉴权）。

## 验收（trust-but-verify）
**① 包集合超集复核（换镜像后必做）** —— 不要口头宣称「新镜像是旧环境的超集」，要跑 diff。
基线 = **该 job 今天实际运行的环境**（如 `ubuntu:22.04` + 其 `APT_PKGS` 清单），先构建成对照镜像，
再比包集合：
```bash
pkgs() { docker run --rm --entrypoint /usr/bin/bash "$1" -lc 'dpkg -l | awk "\$1==\"ii\"{print \$2}"' | sort -u; }
pkgs <基线镜像> > /tmp/pk-base.txt; pkgs <新镜像> > /tmp/pk-new.txt
comm -23 /tmp/pk-base.txt /tmp/pk-new.txt   # 必须为空（空 = 目标 ⊇ 基线）
```
- 判据原理：`--no-install-recommends` **不会跳过 `Depends`** ⇒ 缺失集**必然**只来自 Recommends/Suggests。
- 反例（本仓 E44 血泪）：旧业务 Dockerfile 的 `apt-get install` 没写 `--no-install-recommends`，
  底座写了 ⇒ 迁底座后少了 40 个包（`git→openssh-client→xauth→libx11-*` 一类 Recommends 传递闭包）。
- ★ **纪律：结构变更（换 base）与包集合变更（换包名/加减包）不要混在同一次改动里** ——
  要么保持包集合严格等价，要么单独做一次并单独验证，否则出问题无法归因。

**② 实跑冒烟（不是 `command -v`）**
- linux builder：真跑一次 `cmake -S . -B build && cmake --build build` 出可执行文件；mingw 真产出 PE32+。
- android builder：`java -version` / `javac -version` / `keytool` / `cargo --version` /
  `rustup target list --installed`（须含目标 ABI）/ **真编一次交叉目标**
  （如 `rustc --target aarch64-linux-android --emit=metadata`），并确认 `wget/unzip/curl/file/gcc/make/pkg-config` 在位。
- 镜像内 env 自检：`docker run --rm --entrypoint /usr/bin/bash <img> -lc 'echo "[${ANDROID_HOME:-<unset>}]"'`
  —— 见上方「绝不在 builder 镜像里 ENV 定义带 `:-` 回退的变量」。
- linux AppImage 工具链：`ls -la /root/.cache/tauri/; echo $LDAI_RUNTIME_FILE; ls -la /opt/appimage/`。

**③ 真流水线**
- 跑一次 CI build job，trace 里 **`grep -c "Downloading https"` 必须为 0，且 `grep -c "Downloading runtime file from"` 也必须为 0**。
- 记录前后 duration 对比（GitLab API `GET /projects/:id/jobs/:jid`），并**分阶段**记录
  （cache restore / ci-setup / compile / bundling / cache archive），否则看不出收益来自哪一段。
- 只想抽验单个 job 而不跑整条流水线时：`POST /projects/:id/jobs/:jid/retry`（不动业务仓）。
  ⚠ 但该 job 若被下游 `needs` 依赖，GitLab 会立刻重跑下游且不等 artifacts ⇒ 下游失败，见
  上方「做同配置重跑实验会污染 needs 图下游」；善后 = 等新 job 成功后按序 retry verify → deploy。
