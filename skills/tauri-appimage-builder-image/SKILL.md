---
name: tauri-appimage-builder-image
description: 为 Tauri 2 项目预烘焙「构建器镜像」，把 apt/Rust/Node + Tauri AppImage 工具链（含 appimagetool 的 AppImage runtime）固化进镜像，消除 CI 每轮从 github 重拉工具链的 ≥20min 开销（本仓落地：ZM linux 构建 54min→4.9min，~11×）。当用户说「Tauri 项目 CI 构建很慢 / 卡在 github 下载 / 需要提速构建器镜像」，或要为某 Tauri 项目新建/修复 builder 镜像时使用。
agent_created: true
---

# Tauri AppImage Builder 镜像

把「系统依赖 + Rust + Node + Tauri AppImage 工具链」全部固化进一个镜像，CI 构建 job 直接 `image:` 该镜像，从而整段消除环境安装与 github 重拉工具链的开销。

## 何时用
- 某 Tauri 2 项目的 CI（linux AppImage/deb）单次构建 ≥10min，trace 里大量 `Downloading https://github.com/...`。
- 要为某 Tauri 项目新建/修复 builder 镜像（如 ZZM 的 `iyxsh/zm/builder-tauri-linux`）。
- 构建 job 长时间「卡在 Bundling」不动（多半是 appimagetool 在下载 runtime，见下）。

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

## ★ 排查「job 卡在 bundling」的定位手法
别只看日志停在 `Bundling ...AppImage`。进 job 容器看进程：
1. `ps -eo pid,etimes,stat,comm,args | head` → 找到 `appimagetool`。
2. `top -b -n1` + `/proc/<pid>/stat` 的 `utime+stime`：**若跑了 5min 但 CPU 只耗 0.04s ⇒ 是网络阻塞，不是压缩慢**。
3. `docker exec <c> bash -lc 'grep <inode> /proc/<pid>/net/tcp'`（inode 取自 `/proc/<pid>/fd` 的 `socket:[...]`）→ 看远端 IP；`20.205.243.166:443` 即 github.com。
   - 或直接 `grep -aoE 'https?://[^"]*(runtime|github)[^"]*' <appimagetool 二进制>` 拿到下载 URL。

## ★ 下载兜底：github 直连不可用时的镜像前缀
本机网络实测 `github.com` 会 DNS 解析失败或吞吐极慢。下载脚本应按 **直连 → `https://ghfast.top/<原始URL>` → `https://ghproxy.net/<原始URL>`** 依次重试（镜像前缀式，不需要改 URL 结构）。示例见 `ZZM/scripts/build-builder-images.sh::ensure_tauri_tools`。

## ★ 相关：CI cache key 必须按 target 隔离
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
- `docker run --rm --entrypoint /usr/bin/bash <img> -lc 'ls -la /root/.cache/tauri/; echo $LDAI_RUNTIME_FILE; ls -la /opt/appimage/'` 确认文件名/权限/env 正确。
- 跑一次 CI build job，trace 里 **`grep -c "Downloading https"` 必须为 0，且 `grep -c "Downloading runtime file from"` 也必须为 0**。
- 记录前后 duration 对比（GitLab API `GET /projects/:id/jobs/:jid`）。
