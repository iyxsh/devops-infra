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

## ★★★ /cache 持久卷直用（替代 GitLab cache 大目录往返，本仓 ZM 已落地）

> ⚠ **2026-09-20 措辞更正（实证，原文档有事实错误）**：本节此前写作"宿主 `/cache` **bind-mount 直挂**"，
> **不准确**。`[runners.docker] volumes = ["/cache", ...]` 里的**裸路径** `/cache` **不是**宿主 bind mount，
> 而是 GitLab Runner **自建的持久 docker 具名卷**：`runner-<hash>-cache-<hash>-protected`，
> `Type=volume`、Mountpoint `/var/lib/docker/volumes/<卷名>/_data`、标签 `type=cache` / `destination=/cache`。
> **实测判据**（宿主/容器内 `docker inspect` 均可复现）：
> ```bash
> docker inspect <job容器> --format '{{range .Mounts}}{{.Destination}} {{.Type}} {{.Source}}{{"\n"}}{{end}}'
> # /cache volume /var/lib/docker/volumes/runner-6512b...-cache-3c3f...-protected/_data   ← Type=volume，非 bind
> ls -d /cache /home/lifan/devops/cache /home/lifan/devops/data/cache   # 宿主三者皆 NOT EXIST
> ```
> compose 里的 `runner-cache:/cache` 只挂在 **runner 容器**上（实测 0B），**与 job 容器无关，属死配置**。
> ⇒ **功能等价**（跨 job/跨流水线持久、跳过 tar/gzip 往返）✅，但**宿主不可见、不能直接 `rm`/备份/`du`** ✗。
> 想要真·宿主 bind mount 须把 config 改成 `volumes = ["/home/lifan/devops/data/cache:/cache", ...]`
> 并 restart runner；**旧卷内容不会自动迁移 ⇒ 等于冷缓存**（SDK/NDK 重下）。**当前不改**（磁盘 `/` 有 881G 空闲，
> 不是容量问题；真问题是**命名空间无回收**——`cache:key` 一变就留下一个再也无人清理的目录）。

**前提（关键安全点）**：runner `config.toml` 的 `[runners.docker] volumes` 已含 `/cache`
⇒ 一个**持久卷**会被自动挂进每个 job 容器，跨 job / 跨流水线保留。
⇒ **不需要改 runner `config.toml`、不需要动 runner 服务** —— 这是选项1 实施风险为零的根因。
（本仓实测：runner 是容器 `gitlab-runner`，config 在宿主 `/home/lifan/devops/runner/config.toml`，
`volumes=["/cache","/var/run/docker.sock:..."]`，`concurrent=1`，`network_mode="devops_devops-net"`。
该卷 2026-09-20 实测 **14.59GB**，含 `iyxsh/`、`zzm-android-master/`、`zzm-linux-master/` 三个命名空间。）

**手法（ZM 落地）**：在 `ci-setup.sh` 里加一个 `relocate_to_host_cache()`，由 CI 注入 `USE_HOST_CACHE=1`
触发，把重目录**重定位**到持久卷 `/cache` 下的命名空间目录，**跳过 GitLab 的 cache 归档/解档**
（即 trace 里不再出现 `Checking cache for…/Successfully extracted` 与 `Creating cache…/Created cache`，
restore/archive 时段归零）：

```bash
relocate_to_host_cache() {
  [ -d /cache ] && [ -w /cache ] || { log "退回 GitLab cache"; return 0; }   # 兜底：挂载不可写则不动
  local ns="/cache/zzm-${TARGET:-unknown}-${CI_COMMIT_REF_SLUG:-na}"          # 命名空间隔离 = 原 cache:key 语义
  mkdir -p "$ns"
  export CARGO_HOME="$ns/cargo";        mkdir -p "$CARGO_HOME"
  [ -f /usr/local/cargo/config.toml ] && cp -f /usr/local/cargo/config.toml "$CARGO_HOME/config.toml"  # 镜像 USTC 配置带走
  export CARGO_TARGET_DIR="$ns/target"
  [ -d "$CI_PROJECT_DIR/src-tauri" ] && { rm -rf "$CI_PROJECT_DIR/src-tauri/target" 2>/dev/null||true;
                                          ln -sfn "$ns/target" "$CI_PROJECT_DIR/src-tauri/target"; }
  export ANDROID_HOME="$ns/android-sdk";  export ANDROID_SDK_ROOT="$ANDROID_HOME"
  export GRADLE_USER_HOME="$ns/gradle";   export NPM_CONFIG_CACHE="$ns/npm"
  mkdir -p "$ns/gradle-dist"
  [ -d "$CI_PROJECT_DIR/.cache" ] && { rm -rf "$CI_PROJECT_DIR/.cache/gradle-dist" 2>/dev/null||true;
                                       ln -sfn "$ns/gradle-dist" "$CI_PROJECT_DIR/.cache/gradle-dist"; }
}
[ "${USE_HOST_CACHE:-}" = "1" ] && relocate_to_host_cache
```

**配套（gen-gitlab-ci.py）**：对 `config/targets.yml` 里 `host_cache: true` 的 target，
生成的 build job 须 `cache: {}`（**覆盖模板继承的 `cache: *cache_rust`**，否则 GitLab 仍会先 restore 再 archive，
与 /cache 直挂**重复且互相打架**）+ 在 variables 段注入 `USE_HOST_CACHE: "1"`。
⚠ 没有 `host_cache` 的 target 保持原 GitLab cache（不挂 `cache:{}`），避免误伤。

**隔离与命名空间**：`/cache/zzm-<TARGET>-<SLUG>` 前缀的 `zzm-` 保证只 ZM 用，不碰别的项目缓存；
`$TARGET-$CI_COMMIT_REF_SLUG` 与原 `cache:key` 等价，防跨 target/分支互踩。

**注意事项**：
- ★ **首开 host_cache 须接受一次冷启动**：第一次该 namespace 为空 ⇒ sdk/ndk(>6GB) 仍要从 dl.google.com 重下进 `/cache`，
  之后**持久化在该 docker 卷**，后续 job 直接命中（无 restore/archive 往返）。冷启动时长 ≈ 原 archive 那段，但只付一次。
- **`CARGO_HOME` 可重定位、`RUSTUP_HOME` 不可**（镜像 rustup shim 按 RUSTUP_HOME 找工具链）→ 只重定位 CARGO_HOME，工具链留在镜像。
- 镜像里已烘 `cargo/config.toml`（USTC）→ 必须 `cp` 到新 CARGO_HOME，否则 crate 走 crates.io 直连（慢/被墙）。
- 验证判据（真流水线 trace）：① 出现 `/cache 持久卷直用模式：命名空间 /cache/zzm-...`
  （★ 2026-09-20 前的旧文案是「宿主 /cache 直挂模式」，**措辞不准确**；已随 ZM 提交改正，两者指同一机制，见本节顶部更正）；
  ② `grep -c "Successfully extracted cache"` = 0 且 `grep -c "Created cache"` = 0；
  ③ `.apk` / `BUILD SUCCESSFUL` 照常产出；④ `ANDROID_HOME=/cache/...` 命中。

**★ 命名双轨（ZM 与 AAS 的 builder 镜像脚本故意不同源）**：
- **ZM 自有** `ZM/scripts/build-builder-images.sh`：`REGISTRY=gitlab.local:5050/iyxsh/zm`，标签 `builder-tauri-${t}`。
- **AAS 用** `devops-infra/scripts/build-builder-images-wsl2.sh`：`REGISTRY` 默认 `iyxsh/astrologasstar`，标签 `builder-$p`。
- 两脚本**独立维护、不共享**；ZM 的 android 镜像**不**走 AAS 的 wsl2 脚本 ⇒
  该类优化只动 ZM 与 devops-infra 平台脚本，**AstrologAsStar 零改动铁律守住**。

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

## ★★ 再上一层：工具链应共享，而非「项目私有」（2026-09-19 结论）

L1 底座只解决「OS + 通用小工具」。**真正昂贵、真正高频复用的工具链（Rust/Node/JDK/mingw/webkit）
若各自烘进项目 L2，就会到处重复、且新项目无法直接复用。** 本仓实测重复矩阵：

| 工具链 | 安装次数 | 位置 |
|---|---|---|
| Rust（rustup+cargo） | **3** | ZM tauri-linux / tauri-android / tauri-windows |
| Node.js 22 | **3** | 同上三处 |
| webkit2gtk-4.1 + libssl | 2 | ZM linux / windows |
| mingw-w64 | 2 | AAS windows + ZM windows |
| JDK17 + gradle | 1 | ZM android |

⇒ 判定：**「新项目能否直接命中现成镜像」= 不满足**。附带：`docker/Dockerfile.builder-tauri-windows`
在 ZM 仍 `FROM ubuntu:22.04` 自装（**未迁 L1 底座**，属迁移遗漏）。

**方向 = 分层镜像目录（Golden Image Catalog）**，把工具链从"项目私有"升为"平台共享"：

```
L1 base-<distro>      OS + 通用小工具（已有）
L2 tc-<name>          原子工具链：tc-rust / tc-node / tc-jvm / tc-gtk / tc-mingw …（跨项目共享、独立更新）
L3 stack-<profile>    按项目类型预组合：stack-tauri-linux / -android / -windows（按最长公共前缀发布链上每节点）
L4 项目差异层          AAS=lcov / ZM=tauri-tools（保持极薄）
```

命名 `iyxsh/ci-images/<tier>-<name>:<distro>`（双标签：移动 `:u2204` + 不可变 `:u2204-<日期>`）；
配 `ci-images/catalog.yml`（机器可读目录）+ 文件指纹匹配（`src-tauri/`+`tauri.conf.json`→stack-tauri-*，
`Cargo.toml`→tc-rust，`package.json`→tc-node）。**分层优于单一 union 巨镜像**：tc 层变更只失效其子树
（union 巨镜像任一次 apt 更新 ⇒ 全部下游重建）。做法对标 AWS Container Build Lens 镜像层级 /
Coder golden image / Dev Container Features / Buildpacks 自动检测。

落地建议 P0：抽 `tc-rust`+`tc-node` → 三个 ZM builder 改 `FROM` → 顺手把 tauri-windows 迁 L1 底座。
详细设计与三方案对比见 `AIO/.workbuddy/reports/ci-shared-build-env-image-catalog-design-2026-09-19.md`。

---

## ★★★ L1 底座必须「每 OS 家族一份」（2026-09-19 二轮结论，用户验收指出）

**问题**：共享库起初只有 `base-ubuntu-22.04` **一个**底座。但平台上的项目共用了 **8 个
OS 家族**的 builder；其余 5 个（ubuntu-24.04 / debian-12 / fedora-40 / rockylinux-9 /
alpine-3.20）各自 `FROM <原始镜像>` 重装 `cmake/make/g++/git/curl/jq`，层字节互不相同
⇒ **完全无法跨项目去重**，共享库等于只盖了 1/6。用户原话：「AAS 项目下有很多个原始系统
镜像没有纳入共享镜像库」。

**铁律**：`base-<distro>` **每个 OS 家族各建一份** —— 共享范围是「**同 OS 家族**内的跨项目」，
不是「跨发行版」（ubuntu 的层无法给 debian/fedora 复用）。目录清单 = `ci-images/catalog.yml`。

**各家族可复制配方（全部已实证）**：

| distro | 镜像源 | 关键坑 |
|---|---|---|
| ubuntu-22.04 | USTC，`/etc/apt/sources.list` | 老式 list 格式 |
| ubuntu-24.04 | USTC，`/etc/apt/sources.list.d/ubuntu.sources` | **deb822**；http/https 两种写法都要 sed |
| debian-12 | USTC，`/etc/apt/sources.list.d/debian.sources` | deb822；**debian-security 套件路径不同**（`-security` 后缀） |
| fedora-40 | **aliyun**（USTC/TUNA 的 fedora Everything 仓 404） | dnf 家族：`gcc-c++`（非 `g++`）、`xz`（非 `xz-utils`）、`pkgconf`（非 `pkg-config`） |
| rockylinux-9 | **USTC**（TUNA 不镜像 Rocky；baseurl 含 `$contentdir`） | ★★ **不要装 `curl`**：基础镜像预装 `curl-minimal`，与 `curl` 包 **互相 Conflicts**（dnf 报 `problem with installed package curl-minimal … cannot install the best candidate`）；`curl-minimal` 已提供 `/usr/bin/curl`，够用。fedora 系无此问题 ⇒ 两个 dnf Dockerfile **故意不同** |
| alpine-3.20 | **aliyun**（USTC 源包量不足，实测 ~7KB/s） | `build-base` 元包 + 显式 `g++`；`pkgconf` |

dnf/apk 家族通用收尾（**必做**）：`{ [ -x /usr/bin/pkg-config ] || ln -sf /usr/bin/pkgconf /usr/bin/pkg-config; }`
—— 否则 CMake 的 `find_package` 探测不到 pkg-config。

**★ 让上层 builder 变「纯 FROM」的 alias 仓库技巧**：底座已覆盖全部公共包时，把
`devops-infra/docker/Dockerfile.builder-<平台>` 改成仅 `ARG BASE_IMAGE` + `FROM ${BASE_IMAGE}`
（零差异层）。**不要**改业务仓 `.gitlab-ci.yml` 的 `image:` 去指向底座（那要动 AAS 仓，
违「零改动铁律」）；**保留同名 `builder-<平台>` alias 仓库**即可让 CI 无感切换。

判据（**别用 `.Id`**——带 attestation 的底座 `.Id` 是 manifest-list/attestation 摘要，会误判"不同"）：
```
docker image inspect --format '{{json .RootFS.Layers}}' <builder> <base>   # 必须逐层 sha256 相同
```
相同 ⇒ registry CAS 零额外物理占用（实测 debian-12/rocky9/fedora40/ubuntu-24.04 四对**层完全一致 ✅**）。

**构建脚本必须「按平台选底座」**：`scripts/build-builder-images-wsl2.sh` 原先把 `BASE_IMAGE`
**硬编码** `base-ubuntu-22.04` 并注入所有平台 ⇒ 非 ubuntu 平台会拉到错底座。已改为
`declare -A BASE_FOR=([ubuntu-22.04]=base-ubuntu-22.04 [debian-12]=base-debian-12 …)`，
并按平台做「本地命中 → pull → 中止」预检（不静默降级）。

**★ 盘符大小写坑（两个脚本都有）**：Windows→WSL 路径转换是**保留大小写**的
（`sed -E 's|^/([a-zA-Z])/|\1/|'`）⇒ 从 git-bash 用 `/E/...` 调用会得到 `/mnt/E/...`
而 `/usr/bin/bash: … No such file or directory`。**必须用小写盘符 `/e/...`**。

**端到端验证手法（守零改动）**：改完 builder 后，用
`POST /api/v4/projects/:id/jobs/:jid/retry` **重跑 AAS 单个 `build_prod_<平台>` job**
（不建 commit / 不动 ref）。本仓已有先例：job 124/125/126（ubuntu-22.04/windows/android）
就是迁移后用这招验证成功的。

---

## ★★★ L2 工具链层：把「每个项目各装一遍 Rust/Node」升为平台共享（2026-09-20 落地）

> 本条 = 上一节「工具链应共享，而非项目私有」的 **P0 落地**。
> 上一节的判定（「新项目不能直接命中现成镜像」）在 Rust/Node 两项上**已被解决**；
> `tc-jvm` / `tc-gtk` / `tc-mingw` / `stack-*` 仍待做。

**问题**：L1 底座只共享「OS + 通用小工具」。**真正昂贵的工具链仍写在项目 builder 里**，
而且同一套装法**逐字重复**：

| 工具链 | 抽出前重复次数 | 位置 |
|---|---|---|
| Rust（rustup+cargo，USTC dist + USTC crates 稀疏索引） | **3** | ZM `Dockerfile.builder-tauri-{linux,android,windows}` |
| Node v22.14.0（npmmirror tarball + node/npm/npx 软链） | **3** | 同上 |

⇒ 任何新的 Rust/Tauri 项目都要把这些**再抄一遍**；registry 里存 N 份近重复层。

**做法**：在 `devops-infra/ci-images/` 新增两个 `Dockerfile.tc-*`，形成**线性链**：

```
base-ubuntu-22.04  →  tc-rust  →  tc-node  →  builder-tauri-{linux,android,windows}
                      (+Rust)     (+Node)
```

**★ 命名与链式语义（容易误解，务必记住）**：
- Docker 镜像**只能有一个 FROM** ⇒ 「可组合工具链」在 Docker 里只能靠**串起来**实现。
- `tc-<name>` 表示**本层新增**的东西；靠上的层**累积包含**其下的层
  ⇒ **`tc-node` 的实际内容 = base + Rust + Node**，不是「只有 Node」。
- **判断镜像里到底有什么，以 `catalog.yml` 的 `chain` 字段为准**，别信名字。
  （同类惯例：官方 `rust:1-slim-bookworm` 也是在 debian 之上累积。）

**收益机制**：链上每个层只存一份 blob，被**全部下游共同挂载** ⇒
三个 Tauri 目标平台共享同一份 Rust 层与同一份 Node 层 ⇒ 消掉 3×Rust + 3×Node。

**构建纪律**：
1. ★ **顺序不能反**：`bash ci-images/build.sh tc-rust tc-node`
   （`tc-node` 是 `FROM tc-rust`，必须先推送 tc-rust）。`build.sh` 的数组顺序即构建顺序。
2. 下游脚本要**预检**：`ZZM/scripts/build-builder-images.sh` 已加「本地缺 `tc-node`
   就先 `docker pull`，失败即中止（**不静默降级**）」，并打印「先跑 ci-images/build.sh
   tc-rust tc-node」的指引。
3. 下游**不要重复声明** `RUSTUP_HOME` / `CARGO_HOME` / `PATH` / `RUSTUP_DIST_SERVER` ——
   它们由 `tc-rust` 层以 `ENV` 带入并沿链传播；下游只补**平台专属 target**
   （`rustup target add aarch64-linux-android` / `x86_64-pc-windows-msvc`）。
4. ★ 迁移时**只搬家、不改装法**：tc-rust 里的 rustup 命令行、`config.toml` 内容、
   Node 下载 URL 与版本号**逐字沿用**原 builder 的值 ⇒ 行为零差异，便于归因。
5. 下载类工具有个**已知坑**：ZM 原脚本 `docker build` 只写了 `--platform linux/amd64`，
   依赖它「顺带」绕开 attestation。**新的写法一律显式加 `--provenance=false --sbom=false`**
   （platform 仓 `ci-images/build.sh` 与 ZM 脚本已统一）。

**判断「某工具链该抽成 tc-* 还是留在项目层」**：
① 装它贵不贵（百 MB 级 / 需联网编译）② 是不是多个项目都要。**两者都满足才抽**。

### ★★★ 反模式：让 CI 每轮去下载"本该预置"的交叉 target（2026-09-20 实证）

**现象**：ZM `build_prod_android` 从 **163.4s（pipeline #19）** 涨到 **1015s（#20）**，6.2×。
trace 定位到 `tauri android init` 内部的 `rustup target add`：
```
05:05:49.740 info: downloading component rust-std       ← armv7
05:12:41.045 Info Installing target i686-linux-android  ← 411s 后才轮到下一个
```

**根因**：`tauri android init` **默认会 `rustup target add` 全部 4 个 android std target**
（aarch64 / armv7 / i686 / x86_64）。而：
- 本仓 CI 只传 `TAURI_ARGS: "--target aarch64"` ⇒ 另外 3 个**纯死重**；
- 那 3 个**不在 builder 镜像里**（此前为省 ~300MB 特意没烘）⇒ **每次 job 现下**；
- 下载源是 USTC manifest 中指向 `static.rust-lang.org` 的组件 URL，**镜像站抖动时单次可达 411s**。

**判定：与 P0 的 `FROM tc-node` 改造无关** —— 两次运行的 ENV（`RUSTUP_DIST_SERVER=USTC` 已正确继承）
与 target 清单**逐字相同**，唯一差异是下载墙钟时间。**"同配置重跑"是分清噪声/退化的唯一判据**。

**修法（零 MB，优选）**：`tauri android init --ci --skip-targets-install`
（该 flag 在**钉版 2.11.4 已存在**，已实测 `tauri android init --help` 确认）。
aarch64 由 builder 镜像预装 + `ci-setup.sh` 兜底 ⇒ 跳过安装安全。

**次选修法**：把 4 个 target 都烘进镜像（+~300MB 层，一份、可去重）。**不推荐**——
它把"省 300MB"换成"每轮联网"，方向反了；而 `--skip-targets-install` 成本为 0。

★ **通用纪律**：**任何"每轮 job 都要联网拉取"的东西，都是 CI 抖动的来源**。
交叉 target / SDK / 工具链要么**烘进镜像**，要么用 `--skip-*` **彻底关掉**；
最糟的是"半预置"（镜像里有 1 个、其余靠现下）——既有镜像体积成本，又拿不到确定性。

**副产品（顺手修掉的迁移遗漏）**：ZM `Dockerfile.builder-tauri-windows` 此前**漏迁**，
仍 `FROM ubuntu:22.04` 并自己 sed 镜像源 + 重装 ca-certificates/curl/wget/file/xz-utils/
build-essential/pkg-config —— 本次一并迁入 `FROM tc-node`，与另外两个 builder 范式对齐。

### ★★★ 反模式：builder 镜像的 apt 清单抄了别的平台 ⇒ 装进「死包」（2026-09-20 实证）

**现象**：`Dockerfile.builder-tauri-windows` 的 apt 行与 linux 的几乎一样，多带了
`libwebkit2gtk-4.1-dev libssl-dev`（自有 apt 层 **961MB**）。而它**根本用不到**：

| 证据 | 内容 |
|---|---|
| 项目自有 SSOT | `config/targets.yml` 的 windows 目标 `apt:` = `nsis lld llvm clang file wget curl build-essential pkg-config` —— **无 webkit/libssl** |
| 概念 | Windows 端 WebView 由系统 **WebView2** 提供；`cargo-xwin` 走 MSVC SDK/CRT ⇒ **构建期不需要 webkitgtk** |
| 同项目先例 | `Dockerfile.builder-tauri-android` 已按同样理由删过一份 webkit（该文件注释里有记录） |

**修法**：删死包（**不是**抽成 `tc-gtk` 共享）。
★ **判据**：拿 `config/targets.yml` 的 `apt:` 与 Dockerfile 的 `apt-get install` **逐包对差**。
★ **别急着抽 `tc-*`**：`tc-*` 的价值来自**消重**，只有在 **≥2 个真实消费者**时才抽；
单消费者抽层只会**平白加一条失效传播链**。本例删掉死包后 `tc-gtk` 消费者只剩 1 ⇒ **不抽**。

**效果（实测）**：本地镜像 3279.2 → **2538.3MB**（−740.9）；registry 逻辑（压缩）783.2 → **610.4MB**（−172.8）；
自有 apt 层（未压缩）961 → **366MB**；**层 1–7 前缀逐层 sha 未变** ⇒ 改动不波及其它 builder。

**验证（决定性，别只看"构建成功"）**：
1. 关键包仍在：`makensis` / `lld-link` / `clang` / `llvm-config` / `cargo-xwin`；
2. 死包确实不在：`pkg-config --exists webkit2gtk-4.1 libssl ...` 全假 **且**头目录不存在（双证）；
3. **真跑一次交叉编译**：`cargo xwin build --target x86_64-pc-windows-msvc` 产出 `.exe`，
   `file` 判定 `PE32+ executable ... for MS Windows` ⇒ 才算证明「删包不破坏工具链」。

★ **注意镜像是否真被消费**：本例 `builder-tauri-windows` 当时**无 CI 消费面**
（`targets.yml` 的 windows `enabled:false`、base 仍 `ubuntu:22.04`）⇒ 改动**零 CI 回归风险**，
但也意味着「重建它只为 P2 备货 + 回收 registry 空间」。动手前先确认消费面，避免白跑构建。
