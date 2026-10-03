# DevOps 平台经验档案（EXPERIENCE LOG）

> **定位**：完整过程档案——记录本平台（Windows 11 宿主 + VirtualBox + GitLab CE FreeBSD pkg + n8n + GitLab Runner systemd）从搭建到当前的全部问题处理过程：现象、根因、修复命令、验证证据、产物文件。
> **速查版**：`OPS-GUIDE.md` §4（每条 3~5 行结论）；本文档按时间线展开细节，供深度复盘、故障复发对照、或直接照做。
> **技能版**：`~/.workbuddy/skills/`（devops-ops-runbook 总入口 / gitlab-cli-skills 业务层（glab，SkillHub 安装）/ gitlab-service-ops 服务层 / gitlab-freebsd-reset L3 重置 / vagrant-virtualbox-ops 平台层），可执行工作流。
> 仓库镜像备份：`devops-infra/skills/`（与仓库同步双端推送，防本地丢失）；已废弃技能归档在 `devops-infra/skills/archive/`（如 hyperv-vm-boot-troubleshoot，不再安装）。

> **密钥更正（2026-09-14）**：本文历史记录中的 `C:\Users\pc\gitlab_access` 私钥已失效/被移除；当前可用密钥为 `C:\Users\pc\.ssh\gitlab_backup_rsa`（ED25519，公钥已注入 guest `/root/.ssh/authorized_keys`），与 `scripts/guest-exec.ps1` 一致。以下历史条目保留原样，仅此统一更正，勿据此旧路径操作。

## 使用方式
- 按日期/主题检索下方目录，跳到对应条目。
- 每条统一格式：**症状 / 根因 / 修复（命令与脚本）/ 验证 / 产物**。
- 所有命令均在对应环境实测通过；脚本路径为 devops-infra 仓库相对路径。

---

## 目录

### 2026-08-29：平台基建与 CI 打通
- [E01 Hyper-V Gen2 启动顺序（dev-win 无法引导）](#e01)
- [E02 PowerShell Direct：无 DHCP 内网的来宾配置通道](#e02)
- [E03 env-win.ps1 自断连接 bug](#e03)
- [E04 平台健康巡检 health-check.ps1](#e04)
- [E05 CI Runner 架构决策：共享 docker runner](#e05)
- [E06 AstrologAsStar 完整 DevOps 流程跑通](#e06)
- [E07 SWE 源码化 + git submodule 改造](#e07)
- [E08 GitLab Release → Atomgit 发行版同步](#e08)
- [E09 n8n 内存扩容：1.5G→4G，concurrent 1→3](#e09)

### 2026-08-30：事故法证与根治
- [E10 VHDX 被删事故法证（46GB 磁盘进回收站）](#e10)
- [E11 GitLab VM 无法引导的深度诊断（救援盘只读挂载）](#e11)
- [E12 SSH 密钥注入：恢复 root 管理通道](#e12)
- [E13 GitLab 自愈机制根治（gitlab_wait + 看门狗，三层方案）](#e13)
- [E14 CI 容器 DNS/TZ 修复（dl.google.com 只解析 IPv6）](#e14)
- [E15 备份架构双轨定稿 + E 盘坏道升级](#e15)

### 2026-08-31：重置重建与技能沉淀
- [E16 root 账号修复：FreeBSD pkg GitLab 的 rails runner 入口](#e16)
- [E17 GitLab 全量清空重置（wipe + DB 重建 + root 重建）](#e17)
- [E18 重置后必补：签名密钥 + 个人 namespace（500/422）](#e18)
- [E19 n8n 自启实证（docker unless-stopped）](#e19)
- [E20 孤儿仓库重导入（@hashed → 新项目）](#e20)
- [E21 技能沉淀：gitlab-freebsd-reset](#e21)

### 2026-09-01：CI 恢复与登录 422
- [E22 子模块 403（job token 白名单方向）](#e22)
- [E23 runner config.toml 基线恢复（注册后全丢）](#e23)
- [E24 NDK 缓存优化（腾讯云镜像 + 宿主卷预置）](#e24)
- [E25 MinGW 交叉编译产物路径错误（CMAKE_SYSTEM_NAME）](#e25)
- [E26 登录 422「The change you requested was rejected」](#e26)
- [E27 Puma 假死（进程在但无监听）](#e27)
- [E28 流水线日志时间差 8 小时（应用时区 + runner 容器 tzdata）](#e28)

### 2026-09-02 ~ 09-04：VirtualBox 迁移、技能收敛、CI 提速与时间同步
- [E29 Hyper-V → VMware 全面迁移（VHDX→VMDK）](#e29)
- [E30 VMware → VirtualBox 切换（VHDX→VMDK）](#e30)
- [E31 gitlab-ce/n8n VMDK 迁 C: + 双网卡寻址定稿](#e31)
- [E32 GitLab 操作拆「业务层 / 服务层」+ runner 本体更正](#e32)
- [E33 业务层改用官方 glab CLI + SkillHub gitlab-cli-skills](#e33)
- [E34 git 操作改走 SkillHub「Git」通用技能](#e34)
- [E35 CI 提速落地（builder 预构建镜像 12.5x）+ 镜像源选型定稿](#e35)
- [E36 gitlab-ce 时钟漂移 47min（无 NTP）+ rails runner OOM 事故](#e36)
- [E37 流水线日志"时间不同步"复核 → runner 行前缀恒 UTC 为设计行为](#e37)
- [E38 n8n ext4 自动 ro 重挂 → runner runner_system_failure（VM 重启 fsck 修复）](#e38)
- [E39 宿主关机前不自动关 VM → 对运行中 guest 强断电（GP shutdown hook 修复）](#e39)
- [E40 流水线"跑很久"排查 → ntpd 停摆时钟再漂 23min（E36 复发）](#e40)
- [E41 ntpd 运行中自杀（panic 阈值）→ 88min 时钟自由漂（E40 二次复发）](#e41)
- [E42 VM Description 结构化凭证集中（VM-META）](#e42)
- [E43 容器镜像仓库「多项目重复存储」治理：blob 全局去重实证 + 共享基础镜像架构 + 在线 GC](#e43)

---

## 2026-08-29

### E01. Hyper-V Gen2 启动顺序（dev-win 无法引导） <a name="e01"></a>
- **症状**：`vagrant up dev-win` 卡 `Waiting for the machine to report its IP address` 120s 超时；VM Running 但 **CPU 0%、Heartbeat 无连接、动态 VHDX 零增长、不生成 AVHDX**。
- **根因**：Vagrant 导入的 Gen2 VM 固件默认启动顺序 `DVD(空) → Network(PXE) → 硬盘`。DevOps-Switch 是**无 DHCP 内部交换机**，PXE 等 DHCP 永不超时 → 永远走不到硬盘启动。（排除 E 盘假设：dev-linux 同在 E 盘可正常启动。）
- **修复**（PowerShell）：
  ```powershell
  $hd = Get-VMHardDiskDrive -VMName dev-win
  Set-VMFirmware -VMName dev-win -FirstBootDevice $hd     # ✅ 注意参数名！
  Set-VMFirmware -VMName dev-win -EnableSecureBoot Off    # ✅ 注意参数名！
  ```
  已固化为 `scripts/fix-hyperv-bootorder.ps1`（含回读验证）。
- **三个高价值坑**：
  1. PowerShell 参数名：`-FirstBootDevice`（不是 `-BootOrder`）、`-EnableSecureBoot`（不是 `-SecureBoot`）——**错名不报错但静默不生效**，必须回读 `Get-VMFirmware` 验证。
  2. PowerShell Direct 凭据：必须 `'.\vagrant'`（带 `.\` 前缀），裸 `'vagrant'` 报 `A remote session might have ended`。
  3. GSI 集成服务名本地化：`Enable-VMIntegrationService -Name '来宾服务接口'`（英文名报找不到）。
- **验证**：静态 IP 192.168.77.31/24、RDP 3389/OpenSSH 22/WinRM 5985 全通、Heartbeat 正常。（ping 不通=Windows 防火墙默认拦 ICMP，TCP 通即三层可达。）
- **产物**：`scripts/fix-hyperv-bootorder.ps1`、`provisioning/env-win.ps1`（幂等化）、OPS-GUIDE §4.13。

### E02. PowerShell Direct：无 DHCP 内网的来宾配置通道 <a name="e02"></a>
- **场景**：VM 启动后尚无 IP，无法 SSH/WinRM。
- **方案**：PowerShell Direct（Hyper-V VM 总线，不依赖网络）注入静态 IP/hosts/RDP/OpenSSH；Hyper-V 上报 IP 后 `vagrant provision` 即可正常走 WinRM。
- **命令示例**：
  ```powershell
  Invoke-Command -VMName dev-win -Credential '.\vagrant' -ScriptBlock {
    New-NetIPAddress -InterfaceAlias '以太网' -IPAddress 192.168.77.31 -PrefixLength 24 -DefaultGateway 192.168.77.1
    Set-DnsClientServerAddress -InterfaceAlias '以太网' -ServerAddresses 114.114.114.114,223.5.5.5
  }
  ```

### E03. env-win.ps1 自断连接 bug <a name="e03"></a>
- **症状**：`vagrant provision dev-win` 退出码 1，WinRM 会话中途断开。
- **根因**：脚本经 WinRM 运行时先 `Remove-NetIPAddress` 拆掉自己正连着的 IP → 瞬间切断 WinRM。
- **修复**：改**幂等**——IP 已正确时**不拆 IP**，仅校正 DNS/默认路由。修复后 `vagrant provision dev-win` EXIT=0。

### E04. 平台健康巡检 health-check.ps1 <a name="e04"></a>
- **产出**：`scripts/health-check.ps1`，6 项巡检：GitLab/n8n HTTP、2 台常驻 VM 状态、宿主内存、E 盘空间、（后加）VM 内存压力（Demand vs Assigned）。
- **注册**：计划任务 `DevOps Platform Health Check`（每 30 分钟，RunLevel Highest）。
- **坑**：脚本内必须用 `Write-Output` 而非 `Write-Host`，否则结果进不了输出流，计划任务捕获不到。
- **后续发现**：13h 断档非 bug（宿主睡眠，计划任务不触发）；新增「VM 内存压力」检测实测精准命中 n8n 饥饿（见 E09）。

### E05. CI Runner 架构决策：共享 docker runner <a name="e05"></a>
- **问题**：AstrologAsStar 原设计 3 台 FreeBSD 机器各装 runner，tag 路由。
- **否决理由**：① 内存墙（宿主 16GB，GitLab 4G + n8n 1.5G 后空闲仅 ~0.8G，环境机放不下）；② 环境机按需启停 → runner 挂机上 job 永久 stuck；③ 多发行版不需要多台 VM，一台 docker runner + 不同镜像即可。
- **定稿**：共享 docker runner（id=2）tags=`docker,linux`，`concurrent=1`；dev/test/prod 用分支规则区分；部署产物发 GitLab Package Registry（容器 job 结束即销毁，原"解压到 runner 本机"无意义）。
- **坑**：job 带不存在的 tag 会**永久 stuck 无提示**。

### E06. AstrologAsStar 完整 DevOps 流程跑通 <a name="e06"></a>
- **项目自身 bug 修复**（与平台无关）：打包路径错（CMake 输出 `lib/linux/Release/` vs 脚本找 `build/lib/*.a`）、头文件笔误（`astro_lib.h` → `include/astrolog_lib.h`）、unit_test 继承 coverage 模板、CMakeLists 未定义测试目标（改产物冒烟校验）。
- **通用 CI 坑**：
  1. `tar -tzf x | head -20` → tar 收 **SIGPIPE(exit 141)**，runner 开 pipefail → 判失败。改：先 `tar -tzf > file` 再 `head`。
  2. `curlimages/curl` 非 root 且无 sudo → `sudo: not found`(127)；非构建 job 用 `before_script: []`。
  3. lcov 让 test 85s→590s+（去无用依赖）。
- **多平台矩阵**：`linux-glibc`(gcc:12) + `linux-musl`(alpine)；产物 `astroproject-<platform>-<arch>.tar.gz` + 包内 **MANIFEST**（PLATFORM/ARCH/LIBC/COMMIT/BUILD_DATE）。
- **apt 镜像**：aliyun 实测不可达(HTTP 000) → 清华 TUNA（gcc:12 是 deb822 格式，sed 须同时匹配 .list 与 .sources）。
- **musl 踩坑**：预编译 libswe.a 引用 glibc 特有 `fseeko64/ftello64`（musl off_t 天生 64 位无 *64 别名）→ `swe/musl_compat.c` shim + `check_symbol_exists(fseeko64)` 条件编译。
- **验证**：Pipeline #19/#25/#32 全绿；build 从 304s+(deb.debian.org) → ~70s(TUNA)。

### E07. SWE 源码化 + git submodule 改造 <a name="e07"></a>
- **动机**：预编译 libswe.a 是自定义函数版 → 改 SWE 官方原版 submodule 源码构建（`add_library(swe STATIC)` 编译 9 个 SWEOBJ 源文件）。
- **关键坑**：
  - submodule 相对 URL 必须 `../swisseph.git`（`./` 会解析成错误多级路径）。
  - **GitLab 跨项目 job token 授权**：CI 拉 submodule 403 `Authentication by CI/CD job token not allowed` → rails runner 配 `Ci::JobToken::Allowlist.new(p5, direction: :inbound).add!(p4)`（ProjectScopeLink **必须带 direction**）。
  - 仓库瘦身：git-filter-repo 在 Windows 会损坏 .git → 改 `rm .git + git init` 重建单提交（ephe/bin/doc 从历史移除，380MB→19MB）。
- **功能一致性验证**：git worktree 对比新旧版本，5/5 场景输出逐字节一致（北京/纽约夏令时/悉尼南半球/伦敦/单星盘）。

### E08. GitLab Release → Atomgit 发行版同步 <a name="e08"></a>
- **根因**：GitLab Release 是平台元数据，push mirror 只同步 git 数据 → Atomgit Releases 页为空。
- **关键发现**：Atomgit API 是 **v5**（`https://api.atomgit.com/api/v5/...`，access_token query 认证），旧脚本探测 `/api/v1/` 全 404 是路径错。
- **同步流程**（已验证）：POST/PATCH `/repos/{owner}/{repo}/releases`（tag_name/name/body/release_status）；附件走 **OBS 直传**：`GET /releases/:tag/upload_url?file_name=x` → 拿 url + headers（x-obs-*）→ PUT 二进制 → callback 自动注册附件；幂等（同名 attach 跳过）。
- **产物**：`scripts/sync-atomgit-release.sh` + CI job `sync_release_atomgit`（alpine:3.20 容器，变量 `ATOMGIT_PAT` masked）。另 PATCH `default_branch: develop` 修正默认分支。
- **create_release 两坑**：① heredoc 在 YAML | 块缩进导致 EOF 不闭合 → 改 printf 逐行构造 JSON；② Release API 的 ref 必须为分支/tag 名，传 commit SHA 报 tag_name missing → 用 `$CI_COMMIT_TAG`。

### E09. n8n 内存扩容：1.5G→4G，concurrent 1→3 <a name="e09"></a>
- **根因**：n8n VM 分配 1536MB / 需求 ~2104MB（内存饥饿）→ CI 慢 + 只能串行的真因。
- **步骤**（等流水线空闲，未杀在跑 job）：
  1. 宿主热抬：`Set-VMMemory -VMName n8n -MaximumBytes 4096MB`（动态内存即时生效，不关机）。
  2. n8n 内改 `/opt/gitlab-runner/config.toml`（挂载 /opt/gitlab-runner → 容器 /etc/gitlab-runner）`concurrent = 1` → `3`。
  3. `sudo docker restart gitlab-runner`（**runner 是 Docker 容器，非 systemd/不在 sudo PATH**：`gitlab-runner restart` 报 command not found）。
  4. 验证：`docker ps` Up + `gitlab-runner verify` 报 `is alive`。
- **验证**：临时分支 parallel:3 sleep job → 3 job 同时 running（concurrent=3 真生效）；整体 CI 耗时约 2h → 40min。

---

## 2026-08-30

### E10. VHDX 被删事故法证（46GB 磁盘进回收站） <a name="e10"></a>
- **事件**：`gitlab-ce` VM 指向的 VHDX 丢失（Exists=False），VM Off、Start-VM 报缺 .vmgs。
- **法证结论**：文件进**回收站** = Shell 删除 API（资源管理器删除/FOF_ALLOWUNDO）；`git clean -fdx`/`rm`/`Remove-Item` 均为永久删除不经回收站 → **排除 git clean**。只删单个 vhdx（.vmcx/.vmrs 完好）→ 定向删大文件。gitlab VHDX 是唯一物理落在 `.vagrant/machines/...` 内的（其余在 `E:\hyperv-vms`），`.gitignore` 双重忽略 → 被当"仓库里超大未跟踪垃圾"清理。时间线：commit 后约 7 分钟删除。
- **根治**：VHDX 一律放 `E:\hyperv-vms\gitlab-ce\`（仓库外），彻底脱离 git 清理范围。
- **取证加固**：开启 PowerShell ScriptBlock 日志(4104) + Security 4663/4688 审计，使未来任何删除可追溯。
- **教训**：VM 磁盘绝不放被 gitignore 的 `.vagrant/` 内。

### E11. GitLab VM 无法引导的深度诊断（救援盘只读挂载） <a name="e11"></a>
- **症状**：Start-VM 报告"成功启动"但来宾从未执行指令：CPUUsage=0、vmwp CPU delta=0、VHDX mtime 冻结、无 ARP 响应。**Heartbeat 显示"确定"是过时缓存，不可信**（真判据是 CPU/写盘）。
- **磁盘 100% 完好（实测）**：Test-VHD=True；VHDX 挂到 n8n(Ubuntu) 副盘(IDE 0:1)，`modprobe ufs` + `mount -t ufs -o ro,ufstype=ufs2 /dev/sdb2` **只读挂载成功**：GPT 分区（sdb1 freebsd-boot/sdb2 UFS 124G/sdb3 swap）、扇区0 完整可引导（pmbr + 0xEE + 55aa）、`/etc/rc.conf` 配置完好。
- **排除项**：内存不足 0x800705AA（改动态内存后仍不执行）；`AutomaticStopAction=Save`（开机是"恢复"非冷启动）→ Remove-VM 重建 VM 对象（VHDX 原封不动）仍不执行；BIOS 顺序改 IDE 优先仍不执行；WSL2 禁止加载内核模块（无 qemu-nbd）；串口控制台 5 次捕获 0 字节（本机不可靠）。
- **对照组**：n8n(Ubuntu, Gen1) 正常启动 → Hyper-V 正常，问题仅限该 FreeBSD 来宾。
- **结论**：非破坏性手段穷尽，来宾仍不执行；数据绝对安全（可只读挂载导出）。

### E12. SSH 密钥注入：恢复 root 管理通道 <a name="e12"></a>
- **救援 VM 网络访问法**（已验证最可靠）：救援盘 IDE 0:0 + gitlab 盘 IDE 0:1(da1) + Default Switch(DHCP) → `Get-NetNeighbor`/`arp -a` 按 MAC 反查 IP（172.23.x.x）→ `ssh vagrant@IP`（裸 box 自带 vagrant/vagrant）。挂载：`fsck -y /dev/da1p2` → `mount /dev/da1p2 /mnt/git`。
- **注入**：宿主 `ssh-keygen -t ed25519` 生成 gitlab_access 密钥对 → 公钥追加进 `/mnt/git/root/.ssh/authorized_keys` → 此后 `ssh -i C:\Users\pc\gitlab_access root@192.168.77.10` 可用（永久管理通道）。
- **注意**：FreeBSD GitLab 的 postgres 只监听 127.0.0.1:5432，宿主探测永远 False，**不是判定依据**。

### E13. GitLab 自愈机制根治（三层方案） <a name="e13"></a>
- **根因**：gitlab rc 默认 `gitlab_wait=120`，但启动时 `bundle install --local` + puma 单进程预载（35-117s），冷启动/强停恢复合计远超 120s → rc 超时退出、puma 未被拉起。
- **三层方案**（已落地 provisioning/gitlab.sh §11 + OPS-GUIDE §4.4）：
  1. `sysrc gitlab_wait=300`（根因修复，rc 等 5 分钟）。
  2. 看门狗 `/usr/local/bin/gitlab-heal-watchdog.sh` + `/usr/local/etc/rc.d/gitlab-heal`（90s 宽限→轮询 127.0.0.1→puma 缺失且无启动进程时幂等 `service gitlab start`，15 分钟兜底；日志 /var/log/gitlab-heal.log）。
  3. rc 脚本后台启动必须 `nohup ... &`（否则 rc 外壳退出 SIGHUP 杀进程）。
- **验证**：优雅重启→2.5min 302；`Stop-VM -Force` 强停→2.5min 302；kill puma 模拟故障→看门狗 40s 内补拉恢复。

### E14. CI 容器 DNS/TZ 修复（dl.google.com 只解析 IPv6） <a name="e14"></a>
- **症状**：android job `wget dl.google.com/android-ndk-r25b-linux.zip` 静默 2.5min 后 exit 4；宿主可连(206)，容器超时(HTTP 000)。
- **根因**：Docker 内嵌 DNS 解析 dl.google.com 只返回 AAAA(IPv6)，容器无 IPv6 路由 → 挂起。
- **修复**：runner config.toml `[runners.docker] dns = ["223.5.5.5","114.114.114.114"]`（强制 IPv4 → 206 0.3s）。
- **同批修复**：`environment = ["TZ=Asia/Shanghai"]`（job 容器默认 UTC 日志时间差 8h）。
- **经验**：容器外网下载超时先查 `getent ahostsv4` 返回族。

### E15. 备份架构双轨定稿 + E 盘坏道升级 <a name="e15"></a>
- **双轨**：整机级 = robocopy VHDX(/J) + export-vm-config.ps1(VM 配置 JSON)；数据级 = GitLab rake（gitlab-backup.ps1 每日）+ n8n backup-n8n.sh（打包 /opt/n8n/data）。文档：docs/VM-USAGE-GUIDE.md。
- **Export-VM 因 E 盘坏道 CRC(0x80070017) 两次失败** → 降级为"磁盘健康时可选"。
- **E 盘坏道**：SMART 3648 读错误 + 持续 bad block；with-data 备份的 rc.conf 全 NUL 损坏（副本 VM 无 IP 的根因是坏道损坏副本文件，不是网络配置）。对策：副本/工作盘放 C 盘(NVMe 健康)。
- **后续定稿（2026-09-01）**：彻底取消脚本与自动任务 → 纯手动两步法（见 OPS-GUIDE §5）：① gitlab-backup.ps1 同步服务数据；② VM Off 后手动 Export-VM（导出目标勿与 VHDX 同盘）。

---

## 2026-08-31

### E16. root 账号修复：FreeBSD pkg GitLab 的 rails runner 入口 <a name="e16"></a>
- **入口**：pkg GitLab **无 `gitlab-rails`/`gitlab-rake` 二进制**；正确入口：
  `su -m git -c 'cd /usr/local/www/gitlab && RAILS_ENV=production bin/rails runner <script>'`
- **坑1 `valid_password?` 被覆盖**（EncryptedUserPassword concern）：除 bcrypt 外还要求 `password_automatically_set=false` 且 `allow_password_authentication?`（受 `password_expires_at` 影响）。只改 encrypted_password 仍登录失败 → `update_columns(encrypted_password: hash, password_automatically_set: false, password_expires_at: nil, ...)`。
- **坑2 改 email 走 Devise reconfirmation**：`u.email=` 只写 `unconfirmed_email`（无 SMTP 永不确认）→ `update_columns(email: ...)` 直接落库。
- **验证**：`VALID=true` + `Gitlab::Auth.find_with_user_password('root',pw,activity: :web)` 返回 root。

### E17. GitLab 全量清空重置（wipe + DB 重建 + root 重建） <a name="e17"></a>
- **流程**（完整脚本见技能 `gitlab-freebsd-reset` Phase A/B）：
  1. 停看门狗 `service gitlab-heal stop` + `sysrc gitlab_heal_enable=NO`（**必须先停**，否则抢着拉起、DROP DB 时连接清不掉）→ `service gitlab stop` → `pkill -9 -f 'bin/web'/'sidekiq'/'gitlab'`。
  2. PG：`pg_terminate_backend` 清连接 → `DROP DATABASE gitlabhq_production` → `CREATE DATABASE ... OWNER git ENCODING 'UTF8' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0`。
  3. `redis-cli flushall`；清 `/usr/local/git/repositories/*`、`public/uploads/*`、`shared/*`、`tmp/{cache,sockets,pids,backups}/*`。
  4. `su -m git -c 'cd /usr/local/www/gitlab && RAILS_ENV=production bin/rails db:migrate'`（rc.d 的 start **不自动迁移**，必须手动）。
- **root 重建关键坑**：
  - 组织模型是 `Organizations::Organization`（不是 `Organization`）。
  - 默认组织 id=**1000**（序列从 1000 起），但 User/PAT 模型 `organization_id` 默认 1 → **必须显式赋真实组织 id**，否则 FK 违例。
  - 弱口令策略 `DIALLOWED_PASSWORDS` 拒常见组合 → 生成 18 位随机强口令。
- **验证**：HTTP `/`→302、`/users/sign_in`→200；API root 可登录、projects=[]（干净态）。

### E18. 重置后必补：签名密钥 + 个人 namespace（500/422） <a name="e18"></a>
- **根因1（登录 500）**：只跑 db:migrate 不跑 db:seed → `application_settings` 多个 attr_encrypted RSA 密钥为 NULL → 登录 `RuntimeError (CI job token signing key is not set)`。这些密钥是**加密属性**（列名 `encrypted_<name>`），**不能** `update_columns(ci_job_token_signing_key:)`（列不存在），必须模型 setter + `save(validate:false)`。缺失项：`ci_job_token_signing_key`/`ci_jwt_signing_key`/`customers_dot_jwt_signing_key`。
- **根因2（dashboard 500/422）**：手动 User.create! 不建个人 namespace 行 → `Validation failed: Namespace can't be blank`。补 `Namespace.new(type:'User', path:username, owner_id:u.id, organization_id:u.organization_id).save(validate:false)` + 确认 `Organizations::OrganizationUser` 存在(access_level=50)。
- **脚本**：技能 `gitlab-freebsd-reset` Phase B2（fix_post_reset.rb）。
- **验证**：curl 真实登录 POST `/users/sign_in` → 302；带 cookie GET `/o/default/dashboard/projects` → 200，标题 "Projects · GitLab"，无 "something went wrong"。（**必须真实 Web 登录验证**——API PAT 走不同路径发现不了这两个 500。）

### E19. n8n 自启实证（docker unless-stopped） <a name="e19"></a>
- **结论**：n8n 是 **docker 容器**（镜像 n8nio/n8n:latest，容器名 `n8n`），`RestartPolicy=unless-stopped` + docker 开机 `enabled`，数据卷 `/opt/n8n/data`→`/home/node/.n8n` 持久化。**真实 `sudo reboot` 验证**：重启后 VM uptime 1min、容器 StartedAt 刷新、`:5678`→200。原"需补 systemd unit"判断有误，无需改。
- **注意（2026-08-31 晚）**：宿主开机自动启动已改为 Nothing（用户要求手动），gitlab-ce/n8n 均不随宿主开机。

### E20. 孤儿仓库重导入（@hashed → 新项目） <a name="e20"></a>
- **背景**：重置为全新 DB（0 projects），但原 10 个仓库（790MB）仍以有效 git 仓库形态留在 `/usr/local/git/repositories/@hashed`（HEAD→main）。
- **执行**：`fix_import.rb`（组织感知版：Projects::CreateService + organization_id=1 + mirror-push 源 @hashed → 新项目 gitaly 目录）。前 4 个因失败尝试残留 orphaned gitaly 目录报 "already a repository on disk" → `cleanup.rb` 精确删除后重跑成功。
- **结果**：5 个有内容项目（id=6~11，91 commits），命名 `recovered-<sha12>`；元数据（名称/成员/Issue/MR）不可恢复。
- **教训**：重导入失败要先清理孤儿 gitaly 目录；源仓库为空要区分「导入失败」与「忠实反映原状」。

### E21. 技能沉淀：gitlab-freebsd-reset <a name="e21"></a>
- 将全量重置流程固化为技能 `~/.workbuddy/skills/gitlab-freebsd-reset/SKILL.md`（含 Organizations 命名空间、org id=1000、valid_password?、Devise reconfirmation、vagrant bug 规避、Phase B2 等全部陷阱）。下次同类需求直接 `Skill gitlab-freebsd-reset`。

---

## 2026-09-01

### E22. 子模块 403（job token 白名单方向） <a name="e22"></a>
- **症状**：build job `get_sources` 阶段 `remote: Authentication by CI/CD job token not allowed from <父> to project #<子>.` + `fatal: ... 403`。
- **根因**：GitLab 19 新建项目默认 `job_token_scope.inbound_enabled=true`。
- **修复**（**方向别反：给子模块项目加父项目白名单**）：
  ```sh
  curl -X POST -H "PRIVATE-TOKEN: $PAT" -H "Content-Type: application/json" \
    -d '{"target_project_id":<父项目id>}' \
    "http://gitlab.local/api/v4/projects/<子模块项目id>/job_token_scope/allowlist"
  ```
- **排查**：`GET /api/v4/projects/<id>/job_token_scope` 看 `inbound_enabled`。

### E23. runner config.toml 基线恢复（注册后全丢） <a name="e23"></a>
- **现象**：重装 runner 注册后 `/etc/gitlab-runner/config.toml` 是默认值，历史修复全部丢失 → CI 各种隐性失败。
- **必须补回基线**：`concurrent=1`（n8n 内存墙）、`request_concurrency=4`（否则日志刷 Request bottleneck）、`dns=["223.5.5.5","114.114.114.114"]`、`pull_policy="if-not-present"`、`extra_hosts=["gitlab.local:192.168.77.10","n8n.local:192.168.77.11"]`、`environment=["TZ=Asia/Shanghai"]`。
- **热重载**：改完**无需 restart**（runner 每 3s 热重载，运行中 job 不受影响，已实测）。排查：`journalctl -u gitlab-runner -n 20` 看 `Configuration loaded`。
- **Gitaly 崩溃坑**：缺 `/usr/local/www/gitlab/tmp/sockets/private` 时 `bind: no such file or directory`，项目创建/推送全挂 → `mkdir -p` + `chown git:www` + `chmod 750`，并写入看门狗脚本（service gitlab start 之前）持久化。

### E24. NDK 缓存优化（腾讯云镜像 + 宿主卷预置） <a name="e24"></a>
- **方案**：宿主 `/opt/ci-cache/ndk/android-ndk-r25b`（腾讯云镜像 `mirrors.cloud.tencent.com/AndroidSDK`，1.7G 已解压）→ CI job 内优先复用宿主，缺失回退镜像下载。
- **镜像选型坑**：TUNA 无 NDK（404）；`dl.google.com` 只解析 AAAA（须 runner dns 强制 IPv4）。
- **效果**：android job 从下载 600MB → 316s 命中缓存。

### E25. MinGW 交叉编译产物路径错误（CMAKE_SYSTEM_NAME） <a name="e25"></a>
- **症状**：windows build 编译 100% 成功（链接出 libastrolog32.a），但 `cp: cannot stat '../lib/windows/Debug/*.a'` 失败。
- **根因**：mingw 只设 CC/CXX，**没声明目标系统** → CMake 按宿主(Linux)判定 `WIN32=FALSE` → `PLATFORM_DIR="linux"` → 产物落 `lib/linux/Debug/`。
- **修复**：mingw 分支追加 `EXTRA_CMAKE="-DCMAKE_SYSTEM_NAME=Windows"`（生成脚本 scripts/gen-gitlab-ci.py）。
- **铁律**：交叉编译必须显式声明 `CMAKE_SYSTEM_NAME`（命令行或 toolchain 二选一）；`WIN32`/`APPLE` 均以该变量为准。（对照：android 正常因 NDK toolchain 内置 CMAKE_SYSTEM_NAME=Android。）

### E26. 登录 422「The change you requested was rejected」 <a name="e26"></a>
- **症状**：登录报 422，提示 The change you requested was rejected。
- **根因（确定性 bug，双实验定稿）**：GitLab 19.2.4 **org 作用域登录路由** CSRF 校验失败——`POST /o/<org>/users/sign_in` **必然** `ActionController::InvalidAuthenticityToken` → 422；无前缀 `POST /users/sign_in` 正常。全新 session（零残留 cookie）实测复现，非浏览器问题。
- **触发路径**：未登录访问 `/o/default` → 302 到 org 前缀登录页 → 提交必 422。根路径 `/` → 无前缀登录页 → 正常。（浏览器残留旧实例 cookie 会叠加，清空浏览器数据可绕过但未根治。）
- **修复（nginx rewrite，保 method/body）**：`/usr/local/www/gitlab/lib/support/nginx/gitlab` 中 `location /` 前插入：
  ```nginx
  location ~ ^/o/[^/]+/users/sign_in$ {
    rewrite ^/o/[^/]+/users/sign_in$ /users/sign_in break;
    client_max_body_size 0; gzip off;
    proxy_http_version 1.1;
    proxy_read_timeout 300; proxy_connect_timeout 300; proxy_redirect off;
    proxy_set_header Host $http_host; proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $remote_addr; proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header Upgrade $http_upgrade; proxy_set_header Connection $connection_upgrade_gitlab;
    proxy_pass http://gitlab-workhorse;
  }
  ```
  改前备份 `gitlab.bak.20260901`；`nginx -t` + `service nginx reload`（平滑，不断会话）。
- **验证**：全新 session 下无前缀与 org 前缀两路径登录均 200/302 成功（复现脚本 `C:\Users\pc\verify_login.py` 场景 A/B）。
- **注意**：升级 GitLab 大版本后复测，官方修复可移除该 location 块。

### E27. Puma 假死（进程在但无监听） <a name="e27"></a>
- **症状**：GitLab 进程活着但 8080/80 无监听、unix socket 不响应 → Web 全超时/502；runner 上传 artifacts 报 `502 Bad Gateway → FATAL: invalid argument`（job 构建成功但上传失败 → 判 failed，retry 即可）。
- **判据**（FreeBSD）：`sockstat -4 -l | grep 8080` 无监听 = 假死（`ss` 在 FreeBSD 不可靠）。磁盘正常（19%）排除空间问题。
- **修复**：`service gitlab restart` 恢复（Puma 新进程）。
- **关联**：Puma 日志曾有 `rb_sys_fail_on_write`（疑似内存压力）；看门狗曾判 unhealthy 未能拉起 → 属独立问题，重启后 API 恢复但 422 依旧（证明 422 是确定性独立 bug）。

### E28. 流水线日志时间差 8 小时（应用时区 + runner 容器 tzdata） <a name="e28"></a>
- **症状**：流水线/job 日志中的时间戳比宿主机慢 8 小时（UTC vs CST+8）；GitLab 页面时间也差 8 小时。
  排查三台机器系统时钟：gitlab-ce / n8n / 宿主机**全部 +0800 一致** → 不是时钟漂移。
- **根因（双层独立）**：
  1. **GitLab 应用层时区 = UTC**：`/usr/local/www/gitlab/config/gitlab.yml` 的 `time_zone` 被注释（默认 UTC）→ Web UI 的 pipeline/job 时间按 UTC 显示。API 返回时间恒为 UTC（带 `Z`），不受影响。
  2. **runner job 容器时间 = UTC**：`/etc/gitlab-runner/config.toml` 已配 `environment=["TZ=Asia/Shanghai"]`，
     但 job 基础镜像（alpine/ubuntu 等）**未装 tzdata**，TZ 变量不生效 → 容器内 `date` 输出 UTC。
     实测：`docker run --rm -e TZ=Asia/Shanghai alpine date` → `+0000`（TZ 无效）；挂载 zoneinfo 后 → `+0800`。
- **修复**：
  ```sh
  # ① GitLab 应用层（gitlab-ce VM）
  cp /usr/local/www/gitlab/config/gitlab.yml{,.bak.20260901}
  sed -i '' "s/^    # time_zone: 'UTC'/    time_zone: 'Asia\/Shanghai'/" /usr/local/www/gitlab/config/gitlab.yml
  service gitlab restart
  # ② runner 容器层（n8n VM）
  sudo cp /etc/gitlab-runner/config.toml{,.bak.20260901}
  # volumes 增加 "/usr/share/zoneinfo:/usr/share/zoneinfo:ro"（保留 TZ=Asia/Shanghai env）
  sudo gitlab-runner restart
  ```
- **验证**：
  - GitLab 层：~~`su -m git -c 'cd /usr/local/www/gitlab && RAILS_ENV=production bin/rails runner "puts Time.zone.name"'` → `Asia/Shanghai`~~
    **⚠️ 2026-09-04 起废弃 rails runner 验证**（低内存 VM 触发 OOM 杀 Puma，见 E36），改为静态读配置：
    `grep -A3 time_zone /usr/local/www/gitlab/config/gitlab.yml` → `Asia/Shanghai`；
  - runner 层：`docker run --rm -e TZ=Asia/Shanghai -v /usr/share/zoneinfo:/usr/share/zoneinfo:ro alpine date` → `+0800`；
    `gitlab-runner verify` → valid。
- **三个坑**：
  1. ~~rails runner 必须 `RAILS_ENV=production`~~（该验证路径整体废弃，理由见 E36）。
  2. GitLab UI 时间以**用户偏好时区**优先（API 无 timezone 参数，需 UI 设置或全局配置兜底），未设偏好才跟随全局。
  3. runner 重装后 config.toml 恢复默认会丢 volumes/TZ（见 E23/§4.17），升级后需复测。
- **产物**：OPS-GUIDE §4.21；备份 `gitlab.yml.bak.20260901`、`config.toml.bak.20260901`。

---

### E30. VMware → VirtualBox 切换（VHDX→VMDK，2026-09-02 当天）
- **背景**：§4.22 的 VMware 方案刚落地，实测发现 qemu-img 2.3.0（winget 装）读不了 n8n 这份较新 Hyper-V 动态 VHDX（报 `Invalid argument`），而 `VBoxManage clonehd` 能读。用户决定改用 VirtualBox（natnetwork 也更干净），全面取消 VMware。
- **根因/决策**：① qemu 2.3 对现代 VHDX 兼容性差 → 改用 `VBoxManage clonehd --format VMDK`；② VMware「VMnet1 host-only + Windows New-NetNat」需宿主配 NAT 且重启易复位 → 改用 VirtualBox natnetwork（网关 .1 自带 NAT）。相关技能 `vagrant-vmware-ops` 重写为 `vagrant-virtualbox-ops`（旧技能双端删除）。
- **执行步骤**：① 同卷 `mv E:\IT\VMwareVMs\gitlab-ce` → `E:\IT\VirtualBoxVMs\gitlab-ce`（瞬时、不碰数据；其余无关 VM 文件夹留在原处）；② `scripts\create-virtualbox-net.ps1` 建 DevOpsNet natnetwork 并清理 VMware 残留；③ gitlab-ce 已转好的 VMDK 经分块 dd 校验完整后留在 `E:\IT\VirtualBoxVMs\gitlab-ce\`；④ `VBoxManage createvm/modifyvm/storagectl/storageattach` 建 gitlab-ce VM（SATA 挂 VMDK、e1000 接 DevOpsNet）；⑤ n8n：clonehd 首次报 `VERR_IO_CRC`（E: USB 读坏块）→ 改用分块 dd 把 VHDX 先拷到 D:，再从 D: clone → D: VMDK，再分块 dd 拷回 E:。
- **关键坑**：E: USB 盘读/写都脆弱——单流大拷贝假死、robocopy `/J`/`/COPYALL` 预分配不落盘、`VBoxManage clonehd` 读源报 VERR_IO_CRC；统一对策是「分块 dd（128MB/块、每块超时重试）」+「先中转快盘 D: 避开 E: 同盘/直读」。
- **待办**：n8n VMDK 落盘后建 n8n VM → 启动两台 VM → 按新网卡名（FreeBSD `em0`/Linux `enp0s3`）重配静态 IP（首启动因无 DHCP 需串口/救援 ISO 拿控制台）→ 验证 SSH/GitLab(:80,302)/n8n(:5678)。详见 OPS-GUIDE §4.23。

---

## 附录 A：常用凭据与通道速查
- root 密码 / API PAT / Atomgit PAT：`devops-infra\.secrets\`（不入库，勿提交）。
- SSH：gitlab-ce `C:\Users\pc\gitlab_access`（root@192.168.77.10）；n8n `.vagrant\machines\n8n\hyperv\private_key`（vagrant@192.168.77.11）。
- API 项目 id：AstrologAsStar=9、swisseph=10、devops-infra=11（iyxsh 组）。
- 宿主 hosts 已注入：gitlab.local→192.168.77.10、n8n.local→192.168.77.11。

## 附录 B：知识库维护约定（重要）
- **新增问题解决后**：① 更新本档案（新增条目，含命令与验证）；② 同步 OPS-GUIDE §4 速查条目；③ 若属可复用工作流，更新/新增技能；④ 技能同步到 `devops-infra/skills/` 并推送双端（Atomgit + GitLab），防本地丢失。
- 本档案与 memory 日志的分工：memory 日志（`.workbuddy/memory/`）为每日流水（30 天后蒸馏），本档案为长期事实载体。

### E29. Hyper-V → VMware 全面迁移（VHDX→VMDK，2026-09-02） <a name="e29"></a>
- **背景**：用户决定全面取消 Hyper-V，把 gitlab-ce / n8n 迁到 VMware Workstation（目标 E:\IT\VMwareVMs），并新建 agrant-vmware-ops 技能。
- **根因定位（反复失败）**：最初 qemu-img 转换在 ~2.44GB / ~2min 处“失败”。排查发现**不是磁盘坏块、也不是 VHDX 损坏**，而是 **PowerShell 工具的 background 任务被 harness 约 2 分钟强杀**（同一进程在 Bash 工具下可存活 >9min）。另一个坑：PowerShell 里 qemu-img ... 2>&1 | ForEach-Object 会抛 “Cannot run a document in the middle of a pipeline” 直接中断转换。
- **解决（可靠长任务）**：外部 exe 长任务一律用 **Bash 工具 run_in_background=true**（可存活并自动通知完成），或用 setsid 完全脱离会话（父 shell 被杀也不影响子进程）。E 盘是 USB 盘，**绝不同盘读写**：VHDX→VMDK 先写到快盘 D: 中转，再 robocopy 到 E: 目标（同盘读写实测仅 2.4MB/s，两阶段后 ~12-30MB/s）。
- **执行步骤**：① scripts\create-vmware-net.ps1 复刻 192.168.77.0/24（VMnet1 host-only + DevOps-NAT-VMware）；② scripts\new-vmware-vm.ps1 -Names gitlab-ce,n8n 生成 .vmx（irmware="bios"/lsilogic/e1000/hostonly VMnet1）；③ qemu-img 转 VMDK 到 D: 中转再 robocopy 到 E:\IT\VMwareVMs\<vm>\；④ mrun 启动，按新网卡名（FreeBSD tnet0 / Linux ns33）重配静态 IP（provisioning 脚本动态探测，重跑即适配）；⑤ 验证 SSH/GitLab(:80)/n8n(:5678)。
- **交付**：新技能 agrant-vmware-ops（已入库 devops-infra/skills/）；install-skills.ps1 与 skills/README.md 已登记。
- **验证**：待转换完成后启动 VM 验证（见 §4.22 验证清单）。

---

### E31. gitlab-ce VMDK 从 E: 外接 USB 盘迁到 C: 内部 NVMe（根除慢启动，2026-09-03） <a name="e31"></a>
- **症状**：gitlab-ce 启动异常慢（≥7 分钟不可达），用户判定「正常启动不该这么久」。SSH/Web 最终能通但首启耗时离谱。
- **根因（VBox 日志实证，双层叠加）**：
  1. **NEM 后端锁死 TSC**：宿主开 Hyper-V/虚拟机平台 → VirtualBox 走 **NEM 后端**，`TM: NEM overrides TSCModeSwitchAllowed` + `enmTSCMode=4 (NativeApi)` → TSC 模式锁死，虚拟时钟无法追赶。
  2. **UASP 慢 USB 盘 IO 瓶颈**：VMDK 在 **E: 外接 USB 盘**（UASP + USB selective suspend 已禁用仍慢）。虚拟时钟追赶时不断回读磁盘 → `TM: Giving up catch-up attempt at a 420 896 014 941 ns lag`（**420 秒滞后**）≈ 慢启动总时长。克隆 37GB 实测 **39m56s ≈ 15MB/s** 坐实 IO 瓶颈。
  - 420s 滞后 = 慢盘启动的**副作用**，非独立时钟缺陷。
- **关键纠偏（用户指出）**：**D: 与 E: 是同一块 4657GB 外接 USB 盘（Disk 1）的两个分区**（Get-Disk：仅 Disk0=NVMe=C: 是内部盘），所以「E:→D:」克隆等于没动、无效；真正能逃离 USB 瓶颈的只有 **C:（内部 NVMe）**。最初那条 E:→D: 克隆被中途停掉清理。
- **修复动作**：
  ```sh
  # 1) 克隆 E: 备份盘 → C: 内部 NVMe（37GB，C: 剩 ~31G；E: 原盘保留备份）
  VBoxManage.exe clonehd --format VMDK "E:\IT\VirtualBoxVMs\gitlab-ce\gitlab-ce.vmdk" "C:\VirtualBoxVMs\gitlab-ce\gitlab-ce.vmdk"
  # 2) SATA 端口 0 换挂 C: 新盘（nonrotational=SSD 提示）
  VBoxManage.exe storageattach gitlab-ce --storagectl "SATA" --port 0 --medium "C:\VirtualBoxVMs\gitlab-ce\gitlab-ce.vmdk" --nonrotational on
  # 3) 弹出救援 ISO + RTC 用 UTC
  VBoxManage.exe modifyvm gitlab-ce --rtcuseutc on   # 并移除 rescue ISO
  # 4) 补 DevOpsNet 转发 gitlab-web 8080→.10:80（原只有 ssh-gl/ssh-n8n/n8n-web）
  VBoxManage.exe modifyvm gitlab-ce --natpf1 "gitlab-web,tcp,127.0.0.1,8080,,80"
  ```
- **诊断技巧**：① 串口 `modifyvm --uart1 0x3F8 4 --uartmode1 file "<path>"`（**语法是 `file` 空格 路径，非 `file:path`**，后者被当设备名 → `VERR_INVALID_HANDLE`）；guest loader.conf 已 `comconsole` → 文本引导日志落文件可读。② `curl telnet://127.0.0.1:PORT` 对 VBox 转发端口会**误报 rc=28**（假阴性），改用 Python `socket.connect()` 或 `Test-NetConnection` 才可靠。
- **验证（全绿）**：SSH 1922 密钥登录（`FreeBSD 14.0-RELEASE`、em0=192.168.77.10、load 0.22、uptime 31min）；GitLab web 8080→.10:80 返回 **302**；n8n 5679 返回 200；新 VBox.log **无 catch-up 滞后**，启动 ~1min（原 ~7min）。
- **关联收尾**：
  - devops-infra 双端 push：`git push atomgit` ✓；`git push gitlab` 首报 `502 upstream connect failed` —— 根因 `gitlab.local` 在 hosts 指向 `192.168.77.10`，宿主经 natnetwork 无法直连 guest IP，只能走转发端口。把本地 `gitlab` remote 改指 `http://oauth2:TOKEN@127.0.0.1:8080/iyxsh/devops-infra.git`（符合「访问 guest 必须走转发」规则）后推送 ✓。
  - 三处同步：OPS-GUIDE §4.24（新增）+ §4.23 VM 位置修正；MEMORY.md；`vagrant-virtualbox-ops` SKILL.md（无 GA 接管通道/故障表/E: USB Golden Rule）。提交 `f84e486`。
- **遗留/可选**：n8n 仍在 E: 外接盘（VMState=running，未迁）；串口 `uartmode1=file:` 诊断残留（无害）；C: 现用 gitlab VMDK 哈希因 VM 运行被 `ERROR_SHARING_VIOLATION` 挡（克隆一致性已由功能验证佐证，可停机后补）；彻底消 NEM 隐患需关宿主 Hyper-V/虚拟机平台（代价 Docker/WSL2 失效）。

---

## E31 · 双网卡寻址规则定稿 + Gitaly 停摆导致备份废卷（2026-09-03）

**触发**：用户发现 `gitlab.local` 解析到 host-only `192.168.56.10`，但机器还有 `192.168.77.10`，质疑「两个是否冲突 / 是否只需要一个」。同时 `gitlab-backup.ps1` 从宿主跑 SSH 必超时。

### 1. 结论：不冲突，两张网卡都不能省

**实测证据**（宿主侧 TcpClient 探测，非沙箱）：

| 目标 | natnetwork `192.168.77.x` | host-only `192.168.56.x` |
|---|---|---|
| gitlab-ce SSH/HTTP | CLOSED/TIMEOUT | **OPEN** |
| n8n SSH/HTTP | CLOSED/TIMEOUT | **OPEN** |

**路由表**（两台都只有 1 个默认网关，host-only 不设网关 → **无双网关冲突**）：

```text
gitlab-ce (FreeBSD): default  192.168.77.1  UGS  em0   <- 仅此一条
                     em0=192.168.77.10   em1=192.168.56.10 (无 gw)
n8n (Ubuntu):        default via 192.168.77.1 dev eth0 <- 仅此一条
                     eth0=192.168.77.11  eth1=192.168.56.11 (无 gw)
```

### 2. 根因纠偏：不是防火墙，是 VirtualBox 根本没建宿主侧网卡

此前 §4.26 记的是「宿主直连 .77.x 被 Win 防火墙/路由挡」——**推测有误**。
真实根因：宿主 `route print` 里**只有** `192.168.56.0/24`（挂在「以太网 2」= VirtualBox
Host-Only Adapter，宿主 = 192.168.56.1），**完全没有 `192.168.77.0/24` 的路由项，
也没有对应适配器**。

VirtualBox 的 **NAT Network 不在宿主机侧创建任何网卡/路由**，它只提供 guest→外网的出向
NAT。宿主想主动进 guest，唯一通道是 **端口转发**。防火墙无从"放行"——包根本发不出去。

**职责划分（不可互换）**：

| 场景 | 地址 |
|---|---|
| 宿主 → guest（SSH/scp/HTTP/git push） | `192.168.56.x` 或转发 1922/2222/8080/5679 |
| guest → 外网（apt/pkg/git clone/CI 拉镜像） | `192.168.77.x`（网关 .1） |
| guest ↔ guest | `192.168.77.x` |

去掉 natnetwork → guest 断外网、CI 全挂；去掉 host-only → 宿主只剩 4 个转发端口，
`gitlab-backup.ps1` 这类需要 scp 的脚本直接失效。**两张都要。**

### 3. 全仓统一（共修正 18 处宿主侧误用 .77.x）

- 脚本：`gitlab-backup.ps1`（`root@192.168.77.10` → `.56.10`，**这就是备份超时的真凶**）、
  `backup-all.ps1`（n8n → `.56.11`）、`update-hosts.ps1`（宿主 hosts 注入改 .56.x）
- 配置：`config/machines.yml` 加 `host_only_subnet` / `host_only_ip` / `port_forwards`
- 文档：`README.md`、`OPS-GUIDE.md`（新增 **§4.27 双网卡寻址规则**）、`VM-USAGE-GUIDE.md`
- 技能：`devops-ops-runbook`（顺带清掉残留的 `Start-VM` / `Export-VM` / `Set-VMFirmware`）、
  `gitlab-freebsd-reset`、`vagrant-virtualbox-ops`
- **保持 `.77.x` 不动**的（属 guest 内部互访，改了反而错）：runner `extra_hosts` /
  `--docker-extra-hosts`、端口转发定义里的 guestIP、netplan/rc.conf 里 NIC1 的静态 IP。

### 4. 附带发现：Gitaly 停摆 → rake 备份产出「废卷」

```text
Dumping database ... [DONE]          <- DB 导出成功
Dumping repositories ...
dial unix /usr/local/www/gitlab/tmp/sockets/private/gitaly.socket: connect: connection refused
create: pipeline: 6 failures encountered      <- 3 项目 + 3 wiki 全失败
```

`service gitlab status` → `The GitLab web server is not running.` / `The GitLab Sidekiq job
dispatcher is not running.` / **`Gitaly is not running.`**（只有 Workhorse 在跑，所以 HTTP
仍能响应，极易误判为"服务正常"）。

**教训**：备份前必须先 `service gitlab status` 确认 **Gitaly running**，否则 tar 里只有
DB、**没有仓库**，是无效备份。已写入 `devops-ops-runbook` §6 前置检查。

### 5. 踩坑：并行 Edit 同一文件会静默丢更新

对 `devops-ops-runbook/SKILL.md` 一次性并行发 4 个 Edit，工具全部返回 "Successfully"，
但用 git 复查发现**只有部分落盘**（另一部分被后续写入覆盖，还触发过一次 `EBUSY`）。
**修复方式：同一文件的多次 Edit 必须串行执行，改完用 `grep` / `git diff` 复查。**

## E32 · GitLab 操作拆「业务层 / 服务层」+ runner 本体实证更正（2026-09-04）

### 背景与需求
用户提出关键区分：① GitLab **服务安装、服务问题及与服务相关的问题**是一类；
② 服务正常时对 GitLab 的**所有应用操作**是另一类——两类应该用**不同的方式与技能**。
市场（workbuddy_marketplace_skill）无 GitLab 专用技能（gitlab/devops/CI/流水线均无命中），
且 codebuddy-plugins-official 的 gitlab 插件是官方 MCP、默认指向 SaaS gitlab.com，本地
`/api/v4/mcp` 用 PAT 返回 403（需 OAuth）→ 决定**自建两个技能**。

### 定稿架构（提交 e0a933c）
- **业务层 `gitlab-ops`**：服务健康 → REST API + git，零 SSH。工具 `scripts/gitlab-api.ps1`
  （PAT 自动从 .secrets/gitlab_pat.txt 注入，快捷 -Pipelines/-Jobs/-Trace）。
- **服务层 `gitlab-service-ops`**：服务本身 → `scripts/guest-exec.ps1` 白名单 Op（L1）+
  `-Repair -Reason -Raw`（L2，审计 logs/guest-exec.log）。分层：L0 API/UI / L1 白名单 /
  L2 Repair / L3 vagrant ssh + VBoxManage 救援。
- 路由入口：runbook 新增 §0（先判断层再动手）；OPS-GUIDE 新增 §4.28。
- **禁止裸 SSH 临场拼命令**（临场命令有误伤 VM 的真实风险且无审计）。

### runner 本体实证更正（重要）
此前多份文档（runbook §5、早期 E 段、VM-USAGE）写「gitlab-runner 是 docker 容器，
重启 `sudo docker restart gitlab-runner`，配置 `/opt/gitlab-runner/config.toml`」。
2026-09-04 实证**全部错误**：
- `systemctl status gitlab-runner` → active，Main PID = `/usr/local/bin/gitlab-runner run
  --config /etc/gitlab-runner/config.toml`（version 19.2.3，`systemctl enable` 自启）。
- 配置在 `/etc/gitlab-runner/config.toml`；`docker ps` 里只有 n8n + runner 派生的 job 容器
  （`runner-*-project-*` 前缀）。
- 更正后操作：重启 `sudo systemctl restart gitlab-runner`；日志
  `sudo journalctl -u gitlab-runner`（"Configuration loaded" 判据）。
- `/opt/gitlab-runner` + docker 版写法 = 重置前（2026-09-01 之前）Docker 版 runner 残留，
  已在 guest-exec 白名单、gitlab-ops/gitlab-service-ops、runbook §5、gitlab-freebsd-reset
  Phase D、OPS-GUIDE §4.28 统一更正；早期 E 段历史记录保留原文。

### 附带验证（服务层全绿）
- 前一夜 n8n 引导卡 `Loading essential drivers...`（SSH 握手超时、截图确认）已**自愈**：
  n8n 容器 Up + web 200 + runner systemd active，config.toml 基线完整，无需人工干预。
- gitlab-ce：web/sidekiq/workhorse/gitaly 全 running，HTTP 302。

### 工具坑（本日新增）
- Bash → powershell.exe 子进程被安全策略拦截（"Invoking PowerShell from Bash bypasses..."）；
  而 PowerShell 工具沙箱无法派生 ssh（$LASTEXITCODE 为 null）。→ guest 命令验证一律走
  **Bash 直连 ssh**（已实证可用）；guest-exec.ps1 内置沙箱自诊断（exit 127 = 沙箱限制非命令失败）。
- install-skills.ps1 在 PS 工具内嵌套 powershell 空输出 → 直接 Copy-Item 复制技能目录；
  技能目录被会话占用时 Remove-Item 报 EBUSY → 用 Copy-Item -Force 覆盖式同步。

## E33 · 业务层改用官方 glab CLI + SkillHub gitlab-cli-skills（2026-09-04）

### 背景与用户洞察
用户连续追问「本地 gitlab-ops 技能是否可被 WorkBuddy 生态里更通用者替代」：
① 内置市场（workbuddy_marketplace_skill）搜 gitlab/devops/git/CI/流水线 = 0 命中；
② 连接器市场（search_plugins connector）~70 候选无 GitLab；专家市场无 GitLab 专属；
③ **SkillHub（find-skills 揭示的开放注册中心 lightmake.site）搜到 15+ GitLab 技能**。
④ 决定性论点：**业务层只在服务健康时用 → 本地上下文（项目 id/runner/流水线）全是
   GitLab API 里的活数据可查，不是死知识 → 通用技能 + 实例配置即可全覆盖**，
   本地自建技能反而重复维护通用 API 速查。此论点成立，推翻此前「本地技能不可替代」判断。

### SkillHub 候选逐一验货结论（下载 zip 看实质）
- 绑定 SaaS/第三方云（本地死路）：gitlab-repos(ClawLink OAuth)、oo-gitlab(OOMOL，仅 gitlab.com)、
  gitlab-workflow(MorphixAI)、gitlab-manager(node 脚本硬编码 gitlab.com)。
- gitlab-api（curl+PAT）：支持自托管但只覆盖仓库文件操作，无 MR/CI/jobs。
- glab 系（**官方 CLI** gitlab-org/cli）：gitlab-agent（自主 agent 激进例程，勿用）、
  glab-cli（精简）、**gitlab-cli-skills（48KB 全命令参考，40+ 子命令，中性文档型 = 选中）**。
- 决策：业务层 = gitlab-cli-skills + glab CLI；**gitlab-ops 技能与 gitlab-api.ps1 退役删除**。

### 落地（提交见后）
- `winget install GLab.GLab`（1.116.0；注意 ID 是 GLab.GLab 非 glab.glab）→
  `C:\Users\pc\AppData\Local\Programs\GLab\glab.exe`（用户级，重开 shell 才进 PATH）。
- 认证：**本地是 HTTP:80 非 HTTPS** → `glab auth login --hostname gitlab.local
  --api-protocol http --git-protocol http --stdin < PAT`（keyring 存 token）。
- `glab config set -g host gitlab.local` 设默认实例（否则默认 gitlab.com → `ci list -R` 404）。
- 实测全绿：`glab repo list`（3 项目自动识别 host）、`ci status`（仓库内）、
  `ci trace <job-id>`（抓日志）、`glab api runners/all`（id=2 docker-runner-n8n online）、
  `glab api projects/.../variables`。README URL 显示瑕疵（repo view）不影响操作。
- 知识保全：gitlab-ops 独有且非活数据的经验（pipeline POST 400 → push、子模块 403
  allowlist glab 写法）已并入 OPS-GUIDE §4.17（3b 条目）；其余活数据（项目 id 表）删除。
- 全仓引用更新：runbook §0/§1/§3、gitlab-service-ops、vagrant-virtualbox-ops、
  OPS-GUIDE §4.28、skills/README、install-skills.ps1（gitlab-ops 移出清单，4 技能）；
  gitlab-cli-skills 不入仓库（SkillHub 用户级技能，README 记录安装法）。
- 平台遗留：AstrologAsStar repo 仍含 Hyper-V 时代 remote（gitlab-local → 192.168.124.5），待清理。

## E34 · git 操作改走 SkillHub「Git」通用技能（2026-09-04）

### 背景与需求
用户发现此前所有 git 操作（commit / 双端 push / branch 管理等）都是临场敲裸命令，
要求沿用 gitlab 的做法：先从 SkillHub 找合适的通用 git 技能，确认后改用，并让涉及
git 操作的工作空间（devops-infra + AstrologAsStar）都遵循该技能。

### SkillHub 排查与选型（30+ git 技能命中）
- `git`（Git v1.0.8，18.2K 下载）：**唯一全面结构化**——576 行 7 模块
  （SKILL.md 主规则 + commands/advanced/branching/conflicts/history/collaboration），
  显式声明「agent 自动应用 Git 纪律而非临场发挥」，win32 支持，含破坏性操作前
  4 项 Safety Checklist（reset --hard/rebase/force push 前自查）。**选中**。
- `git-essentials`（31.5K）：2.8KB 单文件基础命令，太薄。
- `git-workflows`（13.9K）：进阶专项（reflog/worktree/subtree/monorepo），zip 下载
  两次均 452B（限流），且非日常主线必需。
- `git-workflow`（2.9K）：OpenClaw 框架专用（gep_manifest/skill.yaml），不通用。

### 定稿与落地
- 安装：`https://lightmake.site/api/v1/download?slug=git` → `~/.workbuddy/skills/git/`（用户级，
  全局生效，跨项目通用——与 gitlab-cli-skills 同路径模式）。
- 决策理由（与 gitlab-cli-skills 一致）：git 是通用件、无平台绑定、不可本地化私有化；
  本地的特殊性（双端 remote、submodule、-c user.name 覆盖、gitlab 502 时改 127.0.0.1:8080）
  属于「仓库配置/活数据」而非「操作知识」，技能负责纪律与命令，本地配置留在仓库 .git/config。
- 文档更新：runbook §3 知识地图加「任何 git 操作 → Git 技能」路由行（触发重跑 push 语义同步注明）；
  skills/README.md 安装段补 Git 技能来源与用法。
- **用户技能目录现状（9 个）**：devops-ops-runbook / gitlab-cli-skills / git / gitlab-service-ops /
  gitlab-freebsd-reset / vagrant-virtualbox-ops / qqmusic / score-audio-mastering 等。
- 后续：AstrologAsStar 仓库后续 commit/push 均按 Git 技能规范执行（含双端/三端推送）。

## E35 · CI 提速落地（builder 预构建镜像 12.5x）+ 镜像源选型定稿：TUNA 全站死亡 → 华为云/USTC/aliyun（2026-09-04）

### 背景与主线
AstrologAsStar CI 提速主线闭环：8 平台 × 3 档 = 24 jobs 的流水线原 **2h36m**（每 build 平台
apt/dnf 现场装工具链 ~6min+ 是主因，n8n VM 1.4GB RAM 只能 `concurrent=1` 串行）。
提速方案 = **预构建带工具链的定制镜像**：`docker/Dockerfile.builder-<平台>` 预装
cmake/make/g++（win 预装 mingw-w64、android 预装 wget/unzip，NDK 走宿主卷），CI image 引用
`builder-<id>`，runner `pull_policy=if-not-present` + before_script 检测 cmake 跳过双保险。

### 症状与根因（镜像源）
构建 builder 镜像时 **ubuntu-24.04 构建失败**，实测发现 **TUNA 全站死亡**：
- TUNA `mirrors.tuna.tsinghua.edu.cn` http/https 一律 **403**（含 gitlab-runner 源，超时 000）——
  与 2026-08-31 实测 14.61 MB/s 形成鲜明反差，属**近期失效**（镜像站配额/策略调整）。
- 逐源实测结论：**USTC**（中科大）apt 系可用但 alpine 出口仅 ~7KB/s（117KB 的 make 包 17s，
  35MB cmake 需 1h+，卡死不可用）；**aliyun alpine ~104KB/s**（快 15x）；**gitlab-runner 源只有华为云活**
  （gpg key / apt 全结构 / pool 直拉 .deb 均 200，含 `gitlab-runner_19.2.3-1_amd64.deb`）。

### 定稿选型（2026-09-04）
| 用途 | 源 | 备注 |
|---|---|---|
| gitlab-runner（.deb/gpg/apt） | **华为云** `mirrors.huaweicloud.com/gitlab-runner` | 唯一国内活源，勿回切 TUNA |
| apt 系（debian/ubuntu） | **USTC** `mirrors.ustc.edu.cn` | sed 同 TUNA 旧结构（http） |
| apk（alpine） | **aliyun** `mirrors.aliyun.com` | USTC 出口卡死已实测 |
| fedora | **aliyun** | USTC 缺 Everything 仓库 404 |
| AndroidSDK/NDK | **腾讯云** `mirrors.cloud.tencent.com/AndroidSDK` | TUNA 无 NDK 404（原结论不变） |

### 验证
- builder 镜像 8 平台全部构建成功（97.5MB alpine 等），n8n VM 上批量脚本 `build-builder-images.sh`。
- Pipeline #8 **全绿 24 jobs**：总耗时 **12.5min**（对比 #7 的 2h36m，**提速 12.5x**）；
  build 阶段合计 6.4min（原 2h+）。commit `3e9b193` 三端已同步。

### 产物/迁移清单（本次）
- `provisioning/runner.sh`：TUNA → 华为云（gpg key + apt 源两处）。
- `skills/gitlab-freebsd-reset/SKILL.md` Phase D1：pool 直拉 .deb → 华为云 + 选型结论更新。
- `docs/OPS-GUIDE.md`：§4.17 runner 重装段 → 华为云；§4.15 镜像选型历史段加【2026-09-04 更新】
  标注（TUNA 死亡勿回切 + 提速已实施）；§4.15 apt/apk 历史注加失效标注。
- 同步技能到 `~/.workbuddy/skills/` + commit 双端推送。

## E36 · 流水线日志时间不一致 = gitlab-ce 虚拟时钟漂移 47min（无 NTP）+ rails runner OOM 事故（2026-09-04）

### 症状与用户报告
用户发现流水线任务日志时间不一致。检查要求"宿主机、VM 以及日志确保时间一致且长久有效"。

### 诊断：第三层根因（E28 漏检）
- 三机 `date +%s` 对照（epoch 秒数，非仅 +0800 时区）：
  宿主 1788509653 / n8n 1788508898(当时) / **gitlab-ce 1788506093 —— 慢 ~47 分钟**。
- **根因**：gitlab-ce（FreeBSD）`ntpd_enable="NO"` 从未启用 NTP，VirtualBox 虚拟时钟无
  guest additions 时间同步，随宿主负载/暂停长期漂移。E28（2026-09-01）当时只查了
  "+0800 一致"，没查 epoch 绝对值 → 漏检此层。n8n（systemd-timesyncd）与宿主（W32Time）正常。

### 修复（gitlab-ce，已持久化）
1. `/etc/ntp.conf`：ntp.aliyun.com(prefer)/ntp.tencent.com/cn.pool.ntp.org + restrict 收敛（备份 .bak.20260904）。
2. `sysrc ntpd_enable=YES` + **`sysrc ntpd_flags="-g"`**（关键：无 -g 时偏差 >1000s 触发 panic 拒绝启动——
   首次 `service ntpd restart` 即实测 `Clock offset exceeds panic threshold` 退出）。
3. 大步校准：`ntpdate -u ntp.aliyun.com`（ntpd 自身拒绝 >1000s 步进，必须先手动校准）。
4. `service ntpd restart` → `ntpq -p` 首列 `*` 锁定（offset ~-30ms）。
- **验证**：三机 `date +%s` 互差 ≤1s；`sysrc -e ntpd_enable ntpd_flags` → `YES` / `-g`。
- runner 层复核：config.toml `volumes` 含 zoneinfo、`environment=["TZ=Asia/Shanghai"]`，
  job 容器实测 `alpine date` → CST +0800（E28 修复仍在）。

### ★ OOM 事故（本次教训，务必传播）
- 时序：诊断时执行 `su -m git -c '...RAILS_ENV=production bin/rails runner "puts Time.zone.name"'`
  （guest-exec.ps1 旧 timezone Op 的命令）→ 拉起完整 Rails 环境（~1GB+）→ 3.5G 内存 VM 触发
  内核 OOM → **Puma（web server）被杀**（dmesg: `pid 841 (ruby34) was killed: failed to reclaim memory`）
  → nginx 502、GitLab 全挂（Sidekiq/Workhorse/Gitaly 幸存，`service gitlab status` 明示 web not running）。
- **修复**：`service gitlab restart`（~102s）全组件拉起 → HTTP 302 / login 200。
- **规约**：gitlab-ce 上**禁用 rails runner 做验证**；查时区一律静态读 gitlab.yml（配置即事实）。
  guest-exec.ps1 `timezone` Op 已改静态读取 + 新增 `clock`/`ntpd-status`/`ntpd-restart` Op（gitlab-ce、
  n8n 均有 clock）。三机时间巡检命令见 OPS-GUIDE §4.21b。
- **产物**：guest-exec.ps1（Op 修订）、OPS-GUIDE §4.21/4.21b、本档案 E36、ntp.conf.bak.20260904。

## 2026-09-05

### E37 流水线日志时间"还是不同步"复核 → 判定：runner 行前缀恒 UTC 为设计行为，非漂移
### 症状与用户报告
再次报告"流水线任务日志打印的时间不对/不同步"（E21/E36 已修过两轮）。要求先抓流水线日志定位，
优先修时间同步再继续业务。

### 诊断（先抓日志，再逐层实测）
1. **抓日志**：`glab ci list` → `glab ci trace <job>`（例：golden_diff_prod #490 / deploy #498，
   2026-09-05 commit a748a13/9aad735 对应流水线）。job 行前缀如 `2026-09-05T01:47:26.629853Z`
   = gitlab-runner 对**每一行**自动加的 RFC3339 **UTC** 时间戳；对应本地 09:47（+8h 即 CST）。
   job 内容本身没有任何 `date` 打印（AstrologAsStar CI 无时间回显）→ 日志里唯一的时间就是前缀。
2. **三层实测（epoch 秒数对照，命令同 E36）**：宿主 `date +%s` 1788575583 /
   gitlab-ce 1788575584 / n8n 1788575584 —— **互差 ≤1s**，无漂移。
3. 复核既有配置：gitlab.yml `time_zone: 'Asia/Shanghai'` ✓；guest TZ `CST +0800` ✓；
   runner config.toml `volumes=[...zoneinfo...]` + `environment=["TZ=Asia/Shanghai"]` ✓
   （job 容器内 `date` 实测 CST）。

### 结论与判定
- **底层无任何时间问题**：三机 epoch ≤1s、GitLab 应用层/容器层时区均为 Asia/Shanghai。
- 用户看到的"差 8h / 不同步" = **gitlab-runner 日志行前缀恒为 UTC**（`...Z`），这是 gitlab-runner
  的**固有设计**（源码固定 `time.Now().UTC()` 格式化，无配置开关，上游长期 feature request）。
  Web UI 头部/作业时长按服务器（Asia/Shanghai）显示，而每行前缀仍 UTC → 观感"同页两个时间"。
- **处置**：**不要改配置、不要重启服务**。复核 = `-Op clock` 三机 epoch ≤1s 即判定正常；
  前缀 UTC 转换 +8h = CST。若确需日志内本地时间锚点，可在 job script 首行 `echo "[start $(date)]"`
  （非必需，CI 噪音）。

### 验证 / 产物
- 实测记录：三机 epoch、gitlab.yml time_zone、runner config 基线、trace 前缀样例（见上）。
- 产物：本文档 E37 + OPS-GUIDE §4.21 复核注记（指向本条目）。

### E38 n8n ext4 自动 ro 重挂 → runner 全部 runner_system_failure（VM 重启 fsck 修复）
### 症状与用户报告
连续 6 条流水线（#22..#26）全部 `runner_system_failure`，trace 空、jobs started→finished <1s。
后台巡检发现 n8n（Ubuntu）根分区被自动 `ro,relatime` 重挂。

### 诊断（业务层→服务层）
1. `glab ci trace <job>` → 全空；API `failure_reason=runner_system_failure`。
2. 三机 epoch 一致（E37）；运行时基无漂移。
3. `findmnt /` → `/dev/mapper/ubuntu--vg-ubuntu--lv ext4 ro,relatime`（n8n VM 根 ro）；
   磁盘 42% 用、inode 13%，**非容量根因**。
4. `sudo journalctl -u gitlab-runner --since "10:20"` → `error=create job trace: open /tmp/trace…:
   read-only file system` —— **runner 写 job trace 失败** = 根 ro 表现。
5. `sudo dmesg -T | grep -iE "ext4|remount|I/O"` → 关键三链：
   - `10:32:19 blk_update_request: I/O error, dev sda, sector … WRITE` 多扇区 I/O 错误（**EIO**）；
   - `EXT4-fs error (device dm-0): ext4_check_bdev_write_error: … Error while async write back metadata`；
   - `EXT4-fs (dm-0): Remounting filesystem read-only`。
   `tune2fs -l` → `Filesystem state: clean with errors`、`Errors count: 5` 全 EIO。
6. 宿主侧 `df -h /c` 27G free（95%），VBox.log 无明显写失败；判定**VMDK 后端瞬时 write I/O
   失败**（疑似高并发 8 平台 build 拉镜像 + journal flush 写穿 NVMe 排队到 VMDK 写入失败），
   重启后 fsck 自动清除。直接根因 = 写盘瞬时压力在 ro 错误策略下触发自动重挂。

### 修复（非破坏性，VM 单重启）
1. **数据安全**：`Filesystem state: clean with errors` 且 journal 仅 aborted → 5 个 EIO 已记但
   尚有完整 journal 可恢复；不安全 e2fsck；走引导 fsck。
2. 通过 ssh `sudo shutdown -r now`（guest 自重启，VM 进程保留；boot 时 systemd-fsck-root
   自动 `e2fsck -y`）。
3. 引导时间：initramfs "Loading essential drivers" → systemd-fsck → mount rw 共约 ~10 min。
4. 引导后验证（全部 ssh 已恢复）：
   - `findmnt /` → `ext4 rw,relatime` ✓
   - `tune2fs -l /dev/mapper/ubuntu--vg-ubuntu--lv | grep "Filesystem state"` → `clean` ✓
   - `/tmp` 写测试 → `writable` ✓
   - `systemctl is-active gitlab-runner` → `active`；`docker ps` → `n8n Up …`（容器 docker
     unless-stopped 自动拉起）。
5. 流水线 #26 自动恢复（`POST /jobs/:id/retry` 403，但 pipeline 级 retry 触发新运行）→ **success**。

### 风险与建议（防复发）
- **触发条件**：8 平台并发 CI 拉 builder 镜像 + docker overlay 写盘高峰 + journal flush
  → VMDK 后端瞬时写失败 → ext4 errors=Continue/Clean-with-errors → 自动 ro。
- **监控**：现有 `health-check.ps1` 已含宿主 C: 盘巡检（`<10G` 报警）。建议新增：
  - n8n VM 内 `df -h /` 报警 `<5G`；`tune2fs -l` Error count >0 报警。
  - 宿主页添加 `n8n.vmdk` 增长率（异常增长 >1G/小时 提示 docker 镜像泄漏）。
- **缓解（未来）**：
  - `runner concurrent=1` 已是最小，**不可上调**（E33 决策，**仅适用于旧 n8n VM 1.4GB 内存墙**）；
    **E92(2026-10-01) 订正**：当前平台已迁 **FreeBSD 全量主（实测 8GB，非 16GB；16GB 是旧 WSL2 宿主）**，GitLab 原生栈 ~3.5GB + 宿主基件 ~1GB ⇒ CI 可用 ~3.5GB，
    每 CI 容器 ~1.2-1.5GB ⇒ **`concurrent=2` 安全、3 临界、4 有 OOM 风险**（E09 的 concurrent=3 是在独立 4GB n8n VM「仅跑 runner」测的，不可直接套用本机共置场景）。
    故 FreeBSD 全量主应**恢复并发到 RAM 感知的 2（而非 4）** + `request_concurrency=2`（见 E92 / OPS-GUIDE §4.9b），这正是「在主机跑反而更慢」的根因（迁移时把 n8n VM 的 1 并发上限原样搬来）。
  - 阶段性 `docker image prune -af`（保留 builder 基镜像，丢弃派生的 job 容器层）；
  - 必要时 `VBoxManage modifyhd n8n.vmdk --compact` 压缩已分配但未用块（先 VM Off → 压缩 → 启动）。
- **再次发生时的快速判定 + 处置**：
  1. `glab ci trace <job>` 空 + `failure_reason=runner_system_failure` → 跳第 2 步。
  2. `ssh n8n findmnt /` → `ro` 命中本类。
  3. 业务层（glab）`POST /pipelines/26/retry` 或 retry 单 job 不可时（403），**直接优雅重启** n8n VM
     （ssh `sudo shutdown -r now` 或 `VBoxManage controlvm n8n acpipowerbutton`），无需特殊救援：
     -boot-fsck 自动修 → mount rw → 服自动复 → 流水重跑即绿。
  4. 如 fsck 失败才走 L3 救援（载入 live ISO 或 vbox 启动盘）。

### 产物
- 文档：本 E38 + OPS-GUIDE §5（备份之后）追加 "磁盘 ro / ext4 remount" 速查条目。
- 当前状态：n8n VM 干净，runner+n8n 全活，#26 success，无后遗症。

### E39 宿主关机前不自动关 VM → 对运行中 guest 强断电风险（GP shutdown hook 修复）
### 症状与用户报告
"两台 VM 在关闭宿主时还在运行然后就关机了（= 对运行中 VM 直接断电），开机后运行会出现问题。
要求增加动作：关机时先正常关机这两台 VM，再关宿主。"

### 根因
OPS-GUIDE §2 只有**手动**优雅关机命令（ssh / acpipowerbutton），宿主关机/重启流程里**没有任何自动钩子**
→ 直接关宿主 = 对 gitlab-ce / n8n 强断电（E38 n8n ext4 自动 ro 同源风险；gitlab-ce UFS 亦非 clean）。

### 方案（Windows 原生 GP 关机脚本，非 Linux-only VBoxAutostart）
- 单一实现 `scripts/vm-power.ps1`（stop/start/status，幂等；stop = 全 VM acpipowerbutton →
  轮询 VMState 至 poweroff，300s 总预算超时 → poweroff 兜底【保证宿主不被卡死】；日志
  `C:\VirtualBoxVMs\shutdown-hook\vm-power.log`）。宿主钩子与手动调用共用一份，防双份漂移。
- 注册 `scripts/install-shutdown-hook.ps1`（管理员）：
  ① 脚本拷贝 `C:\VirtualBoxVMs\shutdown-hook\`（C: 与 VMDK 同盘，独立于 E: 外接盘）；
  ② hook cmd 入 `%SystemRoot%\System32\GroupPolicy\Machine\Scripts\Shutdown\`（cmd 内
  powershell -File vm-power.ps1 stop >> gp-hook.log）；
  ③ `scripts.ini [Shutdown]`（源存储）；
  ④ **注册表缓存** `HKLM\SOFTWARE\...\Group Policy\Scripts\Shutdown\0`
  {Script, Parameters, ExecTime=0, IsPowershell=0} ← gpscript **关机时实际读这里**。

### 关键坑（注册后必须回读验证）
- 只写 scripts.ini + `gpupdate /force` **不生效**：本地 GP 的 gpscript CSE 不会把手写 ini 转储到注册表
  （实测 gpupdate exit 0 但 `Group Policy\Scripts\Shutdown` 键不存在）→ **必须直写注册表缓存键**。
- WorkBuddy PowerShell 工具通道直接 `& VBoxManage` 无 stdout（工具会话管道捕获问题），Start-Process
  重定向到文件正常；Bash 沙箱直接跑 VBoxManage 正常。真实关机链（cmd→powershell→文件重定向）不受影响。
- PS5.1 native `2>$null` 与 stdout 捕获并存有已知坑 → Get-State 用 `2>&1` 合并。
- 安装器幂等：重复运行会先清 stale 条目再重注册 index 0。

### 验证 / 产物
- 注册回读全绿：文件三处 + scripts.ini `[Shutdown] 0CmdLine` + 注册表 Script/IsPowershell=0。
- ACPI 实跑验证视 CI 空闲执行（Bash 等价链 acpipowerbutton→等待→startvm→健康）；真机确认=下次重启后
  看 `C:\VirtualBoxVMs\shutdown-hook\gp-hook.log` 应含 `[stop] all VMs powered off (graceful ACPI)`。
- 产物：scripts/vm-power.ps1、scripts/install-shutdown-hook.ps1、OPS-GUIDE §2「宿主关机」小节、本 E39。

### ⚠️ E39 已废弃（2026-09-08）
本条目记录的「宿主关机自动优雅关 VM（GPO 关机脚本 / `install-shutdown-hook.ps1`）」方案**已被彻底移除**。最终结论：用户决定**不再要求宿主关机自动关 VM**，仅保留 `scripts/vm-power.ps1` 手动启停脚本；相关脚本（`graceful-host-shutdown.cmd`、`install-shutdown-hook.ps1`、`shutdown-hook\` 目录、`DRYRUN` 标志等）与 GPO/注册表钩子已全部清理。宿主关机/重启改由 Windows 原生方式操作，平台不再介入。现行 VM 电源控制见 OPS-GUIDE §2「VM 电源控制」。

### E40 流水线"跑很久"排查 → 根因 gitlab-ce ntpd 停摆时钟再漂 23min（E36 复发，2026-09-05） <a name="e40"></a>
### 症状与用户报告
"这次的流水线跑了很久貌似不正常"。Pipeline #42 (0cd8486 A9 civil cast) 从 14:05 起 running 近 1h，
最后一个 job 的 updated_at 停在 14:24 不再更新，观感像卡死。

### 诊断（关键手法：跨机时间戳比对定位时钟漂移）
1. `glab api pipelines/42/jobs`：build 阶段 8 平台全被首个 job 1008 堵住（它 running 985s 不动）。
2. runner 端 `journalctl -u gitlab-runner`：job 1008 于 14:47:14 才被 runner 领取、15:03:38 完成
   （duration 983.8s）——与 GitLab API 的 started_at=14:24:29 / finished=14:40:54 **差 22m45s**，
   且两边相对顺序完全一致 → **不是 job 挂起，是两机时钟不一致**。
3. `guest-exec clock`（n8n + gitlab-ce）：gitlab-ce epoch 1788590618 vs n8n 1788591983，
   **慢 22.75min**；`ps aux | grep ntpd` 为空 → **ntpd 停摆**（E36 配置完好：sysrc YES/-g，
   却未随 boot 自启——疑 VM 保存态恢复不跑 rc / 启动失败）。5.8h 漂 23min ≈ 4%/h，与 E36 同速率。
4. 1008 trace 按分钟分桶：06:49 输出 270 行（configure + 全部 Building 进度）后 **14min 零输出**
   （LTO 链接期静默），07:03 一次收尾 —— 偶发性能抖动（n8n VM 2G 内存下 fat-LTO swap 嫌疑），
   非卡死；其后 1009/1010/1011... 各 30-60s 正常（builder 镜像 + ccache 类命中）。
   另：14:49:24 runner→GitLab `PUT jobs/1008 EOF` 一次，14min 后自愈补传（单次偶发）。

### 修复（三层）
- L1 时钟：`service ntpd restart` → ntpd -g 大步校准 14:43:38→15:08:19；ntpq offset +102ms→+6ms 收敛。
- 加固 watchdog：`provisioning/gitlab-heal/gitlab-heal-watchdog.sh`（+ gitlab.sh heredoc 同步）在
  GRACE 90s 后加 **ntpd 未运行则 `service ntpd start`**（幂等）——覆盖 boot 窗口（本次即 boot 后未起）。
  guest 部署走 base64 通道（L2 -Raw `echo <b64> | base64 -d > ...`）；**CRLF 坑**：仓库 .sh 若 CRLF，
  base64 直传会让 FreeBSD sh 报 `Syntax error: end of file unexpected`，须先转 LF。
- 观察：Pipeline #42 无失败 job，让其在 concurrent=1 下自然跑完（time_in_queue 1157-2142s 为排队积压，
  非异常）。

### 验证 / 产物
- ntpq -p 首列 `*` 锁定（203.107.6.88 aliyun），offset ≤20ms；三机 epoch 互差 ≤1s（已校准）。
- watchdog `sh -n` SYNTAX-OK；`grep -c 'ntpd not running'` = 1。
- 下次 VM 重启后验证点：`ps aux | grep ntpd` 非空 且 heal 日志含 `ntpd not running, starting`（若再停摆）。
- 产物：EXPERIENCE-LOG E40、OPS-GUIDE §4.21b 补复发记录、watchdog 双份源（仓库文件 + gitlab.sh heredoc）。

### E41 ntpd 运行中自杀（panic 阈值）→ 88min 时钟自由漂（E40 二次复发，2026-09-05） <a name="e41"></a>
- 触发：A10-1 推送后 CI #44/#45 双流水线排队异常——gitlab-ce 时钟 16:49 vs 真实 18:18 慢 88min。
- **诊断链（新手法）**：runner journalctl 正常快速推进(每 job 7-12s) 而 GitLab API started_at 停滞 →
  对表两机 `date`（宿主/真实 18:18 vs n8n 18:17 ✓ vs gitlab-ce 16:49 ✗）→ 宿主为锚定 n8n 准 gitlab 漂。
  ntpq offset +531s 与 88min 差矛盾 → 查 /var/log/messages 见铁证：
  `16:20 no peer for too long, server running free now` → `16:30 Clock offset exceeds panic threshold. Set system clock by hand`。
- **根因**：peer 失联 ~10min 内时钟漂超 ntpd 默认 panic 阈值(1000s) → **ntpd 自杀退出**（panic 保护：
  运行中偏移过大拒绝自动 step）。此后无人拉起 → 88min 自由漂。E40 watchdog 只守 boot 后 15min 窗口，
  覆盖不到"运行中自杀"。漂移速率异常快（>10min 漂 1000s+）疑 VirtualBox 虚拟时钟（guest 侧无宿主同步，
  gitlab-ce 未装 VBox additions，n8n Ubuntu 有所以准）。
- **修复（两层）**：
  1) ntp.conf `tinker panic 0` —— 禁运行中自杀，允许大步 step 自愈（peer 可靠；-g 仍限启动大步）。
  2) `/usr/local/bin/ntpd-guard.sh` + cron `*/5 * * * * root` —— 进程消失/启动失败兜底拉起，
     覆盖 E40 15min 窗口外（长期守护）。provisioning gitlab.sh 11b 段固化双份源。
- **踩坑**：ntpd restart 失败 = 我手动 `ntpd -d` 前台 debug 进程占 123 端口未退出 → kill 后正常
  （"unable to bind to wildcard address :: - another process may be running"）。
- **验证**：ntpd running(pid)，ntpq `*` aliyun 锁定 offset -108~-174ms；guard 手动跑 no-op（ntpd 在
  不误启）；时钟 18:20 与真实一致。下次复发验证点：/var/log/ntpd-guard.log 应有拉起记录。
- 产物：gitlab.sh 11b 段、EXPERIENCE-LOG E41、OPS-GUIDE §4.21b（panic + guard 基线更新）。

### E42 VM Description 结构化凭证集中（VM-META，2026-09-14） <a name="e42"></a>
- **症状/动机**：OPS-GUIDE 等文档明文写 n8n 密码、guest-exec.ps1 硬编码 IP/密钥；用户希望把两台 VM 的终端/服务登录账号、IP、SSH 密钥、密码集中到一个**既能在 VirtualBox GUI 查看、又能被项目脚本读取**的单一事实源，消除散落硬编码。
- **根因/约束（实测）**：
  1. `VBoxManage modifyvm --description` 写入**必须 VM poweroff**（运行中报 `machine locked for session`）；读(`showvminfo`)随时可用。
  2. `showvminfo` 人类输出的 `Description:` 块换行完整保留，且恒以 `* Guest:` 结束 → 解析人类输出最稳；`--machinereadable` 的 description 多行闭合格式不稳定，弃用。
  3. **PowerShell 5.1 默认按 OEM 代码页解码 VBoxManage 的 UTF-8 输出 → 中文乱码破坏 JSON**（`ConvertFrom-Json` 报 unexpected character）。修复：读取前设 `$OutputEncoding=[System.Text.Encoding]::UTF8`（已固化进 vm-meta.ps1）。
- **修复（产物）**：
  1. `scripts/vm-meta.ps1`：解析 showvminfo → 哨兵(`# >>> VM-META v1 START/END >>>`)提取 JSON → 输出对象/`-AsJson`/`-Field x.y.z`；哨兵缺失时回退 Description→*Guest: 区间。
  2. `scripts/set-vm-description.ps1`：读 `.secrets/vm-meta/<vm>.json`（含真实凭证，gitignore）包裹哨兵写入；先校验 VMState=poweroff 否则拒绝。
  3. `.secrets/vm-meta/gitlab-ce.json` + `n8n.json`（真实凭证，不入库）；`config/vm-meta/README.md`（无密钥 schema 文档 + 用法）。
  4. `guest-exec.ps1` 运行时用 vm-meta 解析 IP/User/Key（失败回退内置字面量，保持健壮）。
  5. OPS-GUIDE 删除明文 n8n 密码、指正 n8n 内存为 2GB、凭据段指向 VM-META；VM-USAGE-GUIDE、machines.yml 加 VM-META 引用说明。
- **流程（实测）**：`vm-power.ps1 stop`(两台优雅关机 ~75s/71s) → `set-vm-description.ps1` 写入 → `vm-power.ps1 start`。读回验证：整块 JSON 中文完整；`-Field network.host_only_ip`=192.168.56.10；跨 VM `-Field accounts.n8n_app.password`=DevOps@2026 均正确；guest-exec -List 正常。
- **安全边界**：真实凭证只存在于宿主 `.vbox` 文件与 `.secrets/vm-meta/*.json`（均 gitignore），仓库无明文密码；应用令牌(PAT/API Key)只在描述里记文件位置，值仍在 `.secrets/`。
- 注意：改密/改规格后，编辑 `.secrets/vm-meta/<vm>.json` → 优雅关机 → set-vm-description → 开机 即可同步 GUI 与项目读取；也可直接在 VirtualBox GUI「设置→描述」手动改（哨兵+JSON 结构保持一致）。

### E43 容器镜像仓库「多项目重复存储」治理：blob 全局去重实证 + 共享基础镜像架构 + 在线 GC（2026-09-19） <a name="e43"></a>
- **问题（用户提出）**：目前每个项目各有镜像仓库；项目一多，多个项目可能用了相同镜像、或镜像里含相同部分
  ⇒ 会否出现多份重复存储？
- **收窄式侦察（本机 registry 实证，非推断）**：
  1. `storage.filesystem` + `database.enabled=prefer`（元数据库已启用）⇒ 磁盘 `blobs/` 是**全局 CAS**，
     `repositories/` 只剩 96K（tag/manifest 关系在 PG，不在盘上）。
  2. 物理 38 blob / 2.32 GB；逻辑（各仓层求和）约 3.0 GB ⇒ **去重已生效，省 ~23%**。
  3. 跨仓共享层实测只有 2 个（`0120c378…` = ubuntu:22.04 rootfs，被 **4 仓**共享；`0125f1d6…` 被 2 仓共享）。
  4. **真·浪费**：`builder-tauri-linux` 含 4 个 ~29 MB **近重复层**（29012935/41/47/48，互差 1–6 字节）——
     同一逻辑层被多次重建产生不同 digest ⇒ 无法去重（~58 MB）；另有**孤儿 manifest 独占 3 blob / 55.3 MB**。
- **根因**：Registry 去重的唯一前提是**层字节完全相同**。各项目各自 `RUN apt-get update && install`，
  包集合/顺序/文件时间戳不同 ⇒ digest 不同 ⇒ 近重复层照样各占一份；且组织上缺一个共享底座。
- **联网调研结论**：
  1. 官方明示 registry **对共享 blob 全局去重**（"the same blob shared between many projects is stored only once"）。
  2. **`gitlab-ctl registry-garbage-collect` 在元数据库启用时会拒绝执行**；17.3+ 改用 registry 自带
     **在线零停机 GC**（`registry.gc.Agent`）。本机实测该 worker 已在跑（`BlobWorker` → "no task available"），
     只是 `reviewafter` 默认 24h，故刚产生的孤儿层尚未回收。
  3. 业界共识（多项目镜像治理）：**共享基础镜像（Layer 1）+ 分层 + 远程层缓存 + 不可变 digest**。
- **落地**：
  1. 新建独立项目 `iyxsh/ci-images`（id=8，private）承载共享基础镜像。
  2. `devops-infra/ci-images/`：`Dockerfile.base-ubuntu-22.04` + `build.sh`（含 `--platform linux/amd64` 铁律）+ `README.md`（分层纪律）。
  3. 构建并推送 `gitlab.local:5050/iyxsh/ci-images/base-ubuntu-22.04:latest`（705 MB 镜像 / 180 MB 压缩）。
     - **决定性证据**：推日志 `20c3783cc497: Mounted from iyxsh/zm/builder-tauri-linux`
       —— ubuntu rootfs 层被**挂载复用**而非重传；新增仅 **+3 blob / +143 MB**。
  4. ZM `docker/Dockerfile.builder-tauri-linux` 改为 `ARG CI_BASE=…/base-ubuntu-22.04` + `FROM ${CI_BASE}`，
     只保留 Tauri 专属依赖；`scripts/build-builder-images.sh` 增加 registry 登录（拉私有 base 必需）。
  5. 文档：OPS-GUIDE §4.29 重写（WSL2 内置 registry + 存储模型 + 在线 GC + 共享底座）。
- **判定 / 边界**：
  - 「多项目重复存储」在**字节层已被 registry 全局去重兜底**；剩余浪费来自 (a) 近重复层 (b) 孤儿 manifest。
  - 共享底座把「真·公共」层收敛为 1 份，**是根治近重复层的正解**；但 base 改动会连带重建下游 L2（变更纪律）。
  - **挂账**：AstrologAsStar 的 8 个 builder 仍各自 `FROM ubuntu:22.04` + 自建 apt 层，尚未迁到共享底座
    （该仓有"保持零改动"约束，待用户拍板）；旧孤儿 blob 待 24h 后由在线 GC 自动回收。
- 产物：`iyxsh/ci-images` 项目、`devops-infra/ci-images/*`、OPS-GUIDE §4.29 重写、本 E43。

### E44 ubuntu 系 builder 迁共享底座：唯一层净减 1.15GB；且「超集」断言被包集合 diff 证伪（2026-09-19） <a name="e44"></a>

- **背景**：E43 建好 L1 底座后，把 AstrologAsStar 的 ubuntu 系三个 builder（`ubuntu-22.04`/`android`/`windows`）迁到 `FROM` 底座。
- **先挖出的潜伏 bug**：`scripts/build-builder-images-wsl2.sh` 读 `$ROOT/docker`，而 **`devops-infra/docker/` 从来不存在**
  （8 个 Dockerfile 全在 `AstrologAsStar/docker/`）⇒ 该脚本按原样跑**必挂**。这解释了「迁 WSL2 后 builder 一直重建不了」。
  已补建目录，并厘清两处**故意不同源**：`devops-infra/docker` = GitLab/WSL2 靶向（可 FROM 底座）；
  `AstrologAsStar/docker` = CNB 靶向（云端够不到本机 registry ⇒ 必须自包含）。
- **收益（本机实测）**：差异层 ubuntu-22.04 仅 +lcov(1.52MB)（旧：自建 441MB apt 层）、
  android = **0**（与底座逐层同 digest）、windows = mingw+posix(1.15GB)（旧：1.56GB 含 cmake/make/g++）。
  ⇒ 唯一层净减 **≈ −1.15 GB**；L1 那个 **437MB 层由 2 仓扩到 5 仓共同挂载**。
- **★★★ 关键教训：别宣称「超集」，去 diff 包集合。** 我一度说「新镜像是旧镜像超集」，被 `dpkg` diff 直接推翻：
  ubuntu-22.04 **少 40 个包**、android 少 27、windows 少 36。
- **根因（不是漏装）**：旧业务仓 Dockerfile 的 `apt-get install` **没写 `--no-install-recommends`**，共享底座写了。
  缺失集 = 老清单 **Recommends 的传递闭包**：`git→openssh-client→xauth→libx11-*`、
  `lcov→libgd-perl→libgd3→libjpeg/png/tiff/webp`、`libc6-dev→libc-devtools/manpages-dev` 等。
- **判定口径（可复用）**：`--no-install-recommends` **不会跳过硬依赖 `Depends`** ⇒ 缺失集**必然**只来自
  Recommends/Suggests ⇒ 编译/链接/测试的库链完整。再叠加「CI 脚本对缺失工具名**零引用**」+「实跑冒烟」
  +「真实流水线绿」，才可判无功能回归。
  本次缺 40 包共 **21.7 MB**；新镜像安装体积 478.2 MB **反比旧镜像 482.1 MB 小 3.9 MB**。
  复核命令：`docker run --rm --entrypoint /usr/bin/bash <img> -lc "dpkg -l|awk 'NR>5{print \$2}'|sort -u"` → `comm -23`。
- **验收（实跑，非 `command -v`）**：cmake 3.22.1+g++ 11.4.0 真实 configure+build 出 `hello=42`；
  mingw 交叉编译出真实 `PE32+ x86-64` exe 且 `Thread model: posix`（旧版需 CI 每轮现装 posix 变体）。
- **真流水线复核**：retry AstrologAsStar 受影响的三条 build job（retry 单 job，**不动仓库**）——
  `build_prod_ubuntu_22_04` **success 30s**（对照旧镜像 26s）。
- **回退快照**（旧镜像 Id，本地仍可 inspect）：`ubuntu-22.04=9918e6ef` / `android=664641d2` / `windows=acb52cfa`。
- 产物：`devops-infra/docker/*`（8 个 Dockerfile，LF）、`scripts/build-builder-images-wsl2.sh`、
  `.gitattributes`（`Dockerfile* eol=lf`）；提交 `69bb3d4` / `6f36a71` / `460d497`。

### E45 runner 容器 DNS「单侧验证」事故：修好 github 解析，却把 apk 打死挂 14min（2026-09-19） <a name="e45"></a>

- **症状**：ZM pipeline #11 的 `verify_prod_linux`（job 117）卡在 `apk add --no-cache bash file unzip python3`
  **14 分钟**（正常 ~5s），`concurrent=1` 串行 ⇒ 整条流水线被拖死，AstrologAsStar 的验证 job 也排不上 runner。
- **根因：这是上一轮**为修 github 解析而做的 DNS 修复**自己引入的**。
  当时把 `[runners.docker] dns` 设为 `["223.5.5.5","119.29.29.29"]`，只验证了「能否解析 github.com」，
  **没验证「国内包源还能不能拉」** ⇒ alpine 默认源 `dl-cdn.alpinelinux.org`（Fastly）路径被打坏。
- **实测矩阵（alpine:3.20，本机 WSL2）**：

  | dns 配置 | github.com 解析 | `apk add bash` |
  |---|---|---|
  | 仅继承（网关 172.18.176.1） | ✗ 失败（nc 5s 超时） | **1s** |
  | 仅 223.5.5.5 | ✓ | **rc=1 直接失败** |
  | 仅 119.29.29.29 | ✓ | **107s** |
  | **网关 + 223.5.5.5** | ✓（1s） | **2s** ← 采用 |

- **修复**：
  1. `wsl2/runner-config.toml.example`：`dns = ["172.18.176.1", "223.5.5.5"]`（网关在前），四组矩阵写进注释。
  2. `wsl2/devops-boot.sh` 新增**步骤 2.5 runner DNS 自愈**：WSL2 NAT 网关 IP 随重启会变，而该行是写死的
     ⇒ 每次启动按 live `ip route` 取默认网关，不一致则备份后重写，并在 `docker compose up -d` **之后**
     显式 `docker restart gitlab-runner`（`up -d` 不会重建已存在的 runner 容器，不重启不生效）。
     已单测：喂假网关 `172.31.99.1` → 正确重写；重复执行**幂等**；其余 51 行配置不变。
  3. live 同步：`/home/lifan/devops/runner/config.toml`（备份 `.bak-20260919-170417`）、`devops-boot.sh`、
     `/usr/local/sbin/devops-boot.sh`；runner 已重启，容器内 config 确认生效。
- **★ 教训（升格为铁律）**：**改 DNS 必须双侧验证** —— 既测外网解析（github），**也**测国内包源拉取（alpine/apt）。
  30 秒内可测完，别拿真实流水线当试验场：
  ```bash
  docker run --rm --dns 223.5.5.5 --dns 119.29.29.29 alpine:3.20 sh -c 'apk add --no-cache bash >/dev/null 2>&1; echo rc=$?'
  ```
- **诊断手法留存**：job「卡住」时先看 trace 的**最后一行 + 时间戳**（本次定位到 `apk add`），
  再在宿主机复现该命令并对比不同网络参数 —— 比盯着 GitLab UI 有效得多。
- 产物：提交 `6b77cbf`；`skills/gitlab-service-ops` 同步补「双侧验证」铁律与 WSL2 换代说明。

---

### E46 本仓建立晋升门禁：既有两处 git 层面缺陷被门禁当场抓出（2026-09-25） <a name="e46"></a>

**背景**：`devops-infra` 长期只有 `main` 单分支且无 `.gitlab-ci.yml`，三级晋升的
「每级流水线必过」在本仓无门禁可依（规则见 OPS-GUIDE §4.31）。补门禁时用「先写判据、
再让判据跑既有存量」的办法，一次性抓出两个此前无人在意的 git 层面缺陷。

**缺陷 1：两份最重要的运维档案被 git 判为二进制（`-text`）⇒ 无法 diff、无法合并**

- 症状：`git ls-files --eol` 显示 `docs/EXPERIENCE-LOG.md` / `docs/OPS-GUIDE.md` 为
  `i/-text`；`git diff` 只显示 `Binary files differ`，**根本看不到改了什么**。
- 根因：文件里混入了**孤立 CR**（不是 CRLF 行尾）—— EXPERIENCE-LOG 28 个、OPS-GUIDE 1 个。
  其中 27 个是 `### E01. 标题<CR> <a name="e01"></a>` 这种形态；另 **2 个更隐蔽**：原文
  写的是转义 `\r`，被解释成 CR 后**吃掉了 `run_in_background` 的前导 `r`**，正文变成
  「Bash 工具 un_in_background」—— 语义已经错了，但肉眼极难发现。
- 判据：孤立 CR 数 ≠ 0 ⇒ FAIL；CRLF 对同样 FAIL。修法必须按语义分派：标题后 → **删除**
  （本文件 30 处标题锚点同行、0 处锚点单独成行，约定明确）；转义吃字 → **还原 `r`**。
  一次性迁移脚本按此逐例打印审计行，29 处全部可回溯。
- 预防：`.gitattributes` 补齐 `*.md/*.yml/*.yaml/*.json/*.rb text eol=lf`，并显式声明
  `*.ps1 text eol=crlf`（Windows 宿主原生化，blob 内仍归一化为 LF）。

**缺陷 2：本地 `bash -n` 8 红 / CI 必绿 —— 判据与 CI 没对齐**

- 症状：门禁对 `provisioning/*.sh`、`wsl2/*.sh` 等 8 个脚本报
  `syntax error near unexpected token $'do\r'` / `unexpected end of file`，但
  `git status` 完全干净。
- 根因：`.gitattributes` 已声明 `*.sh text eol=lf`，**索引里的 blob 是 LF**；而这些文件
  在 Windows 工作区因 `core.autocrlf` / 脚本写入残留了 CRLF。git 的 clean filter 会把
  CRLF 归一化后再比对，所以「`git status` 干净 + blob 干净」同时成立 —— **只有「直接对
  工作区文件跑 bash」会红**。这是典型的「本地红 / CI 绿」，属于最难排查的一类不一致。
- 修法：判据改为对**归一化后的副本**跑 `bash -n`（等价于将要提交的内容），与 CI 对齐；
  「blob 真的带 CRLF」的情形交给行尾检查负责，两者职责不重叠、不重复报警。

**顺带沉淀的两条判据设计（都值得复用到别的仓）**

1. **口令指纹 + 棘轮**：既有明文口令只以 `sha256[:16] + 长度` 入库，于是同一口令出现在
   **新位置**立刻 FAIL，而存量位置由基线清单冻结（只 WARN）。直接抓出 **11 处**存量明文，
   分布在 `README.md` / `bootstrap.ps1` / `docs/*.md` / `provisioning/*.sh` /
   `gitlab-workbuddy-bridge/README.md` —— 一条此前从未盘点过的真实安全债务。
2. **条目编号唯一性**：追加条目最容易撞号。本条 E46 初稿就误写成 E41（只 grep 了
   `### E31.` 点号风格，而文件里还有 `## E45 ·` 风格，真实最大号是 **E45**）。
   门禁现在会精确报出重号，并已抓出历史遗留的 **E31 重复**。

**★ 刻意不做的检查（避免做出「错的」或「装饰性」的门禁）**

- **不检查反引号里的文件路径是否存在**。实测 135 条反引号路径引用中 117 条可解析、
  18 条不可解析；逐条判读后确认那 18 条绝大多数是**历史档案里的旧路径**（EXPERIENCE-LOG
  记录当时的脚本，本就该保留）、**通配符**（`n8n-workflows/wf-0*.json`）、或**跨仓库引用**
  （`scripts/gen-gitlab-ci.py` 属 AAS、`config/targets.yml` 属 ZZM）。做成门禁会产生 18 条
  **错误的**红灯。**先测量 → 再逐条判读 → 才决定不做**，比硬塞一条检查有价值。
- **不把实盘验收并入 CI**（需要 admin PAT，会让最小权限治理倒退）。
- **不做 docs-only 跳过**。AAS 的 `workflow.changes` 白名单是为避免白跑 2 小时构建矩阵；
  本仓全是秒级静态检查，跳过只会让「改文档」这条路径失去门禁。

**验证**：本机复跑三档 `dev/test/prod` 全部 `exit=0`（PASS 76 / WARN 32 / FAIL 0）。

---

### E47 devops-infra 首次走完三级晋升：门禁从「建起来」到「用起来」（2026-09-25） <a name="e47"></a>

**背景**：E46 建好了三段门禁，但**门禁建起来 ≠ 门禁被用起来**。本仓原只有 `main` 单分支，
第 ③ 层「合并必须过流水线」虽在项目设置里为 `true`，却**没有任何一条 MR 会经过它** —— 严格说
是半装饰性的。故必须补出 develop/test/main 三支结构，并走一次真实晋升来证明闭环成立。

**四段流水线全绿**（`projects/5`）：

| 流水线 | ref | 档位 | 结果 |
|---|---|---|---|
| #125 | `develop` | dev | success（`lint_syntax`） |
| #126 | `test` | test | success（`lint_syntax` + `govern_standard`） |
| #127 | `refs/merge-requests/1/head` | **prod** | success（三 job） |
| #128 | `main` | prod | success（12.2s / 13.7s / 9.7s） |

**★ 关键机制确认（此前只在 AAS 上验证过，本次在本仓复现）**：MR 流水线取的是**目标分支的档位**
—— `test → main` 的 MR 跑的是 **prod** 档，不是 test 档。这正是「晋升 MR 即预演 main 的门禁」
的设计意图，无需为 MR 单独定义强度。

**两次踩坑（都是操作层，不是门禁缺陷）**

1. **`Draft:` 前缀让合并被拒**。首版 MR 标题写成 `Draft: 晋升 test -> main`，`PUT .../merge`
   返回 `detailed_merge_status=draft_status`。去掉前缀后一次通过。Draft 是「防误合」闸门，
   与 CI 门禁是**两道独立的锁**；自动化建 MR 时**绝不要带 Draft 前缀**，否则后续合并必然失败。
2. **★ 服务端合并后必须先回本地同步**。合并由服务端完成（`merge_commit_sha=af11eeb4`），而本地
   `main` 仍停在合并前的 `a945c41`。此时若直接 `git push cnb main`，会把 cnb 的 `main`
   **回退到旧提交**（不可逆的镜像倒退）。正确顺序恒为：
   `git fetch gitlab main:main` → 再推其它两端。
   **判据**：任何「GitLab 侧合并 / rebase / cherry-pick」类操作之后，本地分支都是**过期**的，
   推镜像前必须先把服务端事实拉回来。
   另：`git push <remote> test` 会因**本地无 `test` 分支**报 `src refspec test does not match any`；
   跨镜像推分支要用 `develop:test` 这类显式 refspec，或先在本地建出同名分支。

**终态**：三端 `ls-remote` 逐位一致 —— `develop`=`test`=`671f1ea1ca11`，`main`=`af11eeb48df5`；
`verify-role-identities.py` 对项目 1（AAS）与项目 5（devops-infra）各 **55/55 PASS**、
`FAIL 0`、退出码 0。

**顺带固化的两条流程纪律**

- **晋升顺序即安全**：本次先收敛第 ② 层（受保护分支白名单 → `[40]`）**再**发现群组旁门，
  故旁门最坏只能推特征分支。若顺序颠倒，它就是一条直通 develop 的后门（详见 §5.4）。
- **门禁先于分支**：先落 `.gitlab-ci.yml` 并让 `develop` 跑绿，**再**建 `test` 与开合并门禁。
  若先建受保护分支后补 CI，中间窗口里的推送会因「无流水线可依」而被门禁策略挡住。

---

### E48 全仓文档时效性审计：门禁再次抓出缺陷，而这次抓的是「门禁自己」（2026-09-25）

**触发**：用户指出「文档没有更新」。审计范围从「文档」扩到**技能**——因为技能是 agent 的
**现役操作入口**，比文档更"可执行"。

**核心发现：不是「没写文档」，而是三件事叠加**

1. **文档与平台世代脱节**。平台 2026-09-18 换代到 WSL2 + 原生 docker-ce（单发行版 4 容器），
   但 `README.md`、`OPS-GUIDE §1–§3/§5`、`VM-USAGE-GUIDE.md`、`N8N-INTEGRATION-PLAN.md`
   仍在描述 VirtualBox + FreeBSD 双 VM 形态。
2. **★ 技能在把 agent 路由到已退役的工具**（比文档陈旧更危险）。总入口 `devops-ops-runbook`
   的「服务层」指向 `gitlab-service-ops`，而后者整个建立在 `scripts/guest-exec.ps1` +
   `VBoxManage` 之上——这些在现役平台**不存在**。文档陈旧只是"读起来不对"，技能陈旧会
   直接变成**失败的命令**。修法：总入口把「服务层」改指向 `wsl2-docker-devops-platform`
   的 §3/§4/§5（它已完整覆盖容器级操作），三个旧栈技能的 `description` + 正文顶部加退役声明。
3. **规则没有 enforcement**。`OPS-GUIDE §6.2` 白纸黑字写着「`.ps1` 必须 UTF-8 with BOM」，
   但门禁从不检查 ⇒ 普查发现 **5 个 `.ps1` 缺 BOM**，其中包括**现役**的
   `wsl2/optional-autostart/watchdog.ps1`（含 396 个非 ASCII 字节，PS 5.1 下中文必乱码）。
   **一条没人执行的规定等于没有规定** —— 已补成门禁硬检查。

**顺手抓到的三个具体缺陷**

| 缺陷 | 证据 |
|---|---|
| 宿主 hosts 区块标题成了 `# ---- DevOps ????????? IP?----` | `update-hosts.ps1` 用 `-Encoding ASCII` 追加**中文**注释；且「见到 `gitlab.local` 就整体跳过」使陈旧行**永远无法修正** ⇒ 重写为「哨兵块删旧插新 + UTF8(no BOM) + 域名指 `127.0.0.1`」 |
| `bootstrap.ps1:56` 写「GitLab: root / <n8n 的口令>」 | 把 **n8n 口令误记成 GitLab root 口令** —— 既误导又泄漏 |
| `n8n-workflow-deploy` 这个技能**根本不存在** | 三份文档都指向它（真实为 `n8n-workflow-verify` / `n8n-custom-node-deploy`）⇒ 典型死指针 |

**★★ 最重要的教训：门禁用文件系统做判据，会造出「本地绿 / CI 红」**

第一版给 `check_doc_links` 加了「目录链接豁免」，实现是 `os.path.isdir(repo/norm)`。
于是 `[.secrets](.secrets)` 在**本机**因目录存在而通过、在 **CI** 因 `.secrets/` 被 gitignore
（工作区里根本没有该目录）而判**坏链**。MR !7 的 `strict_release` 当场红：

```
[FAIL] README.md 引用了不存在的目标：.secrets
```

**修法（根因）**：判据改为**只依赖 git 追踪状态**——从 `ctx.tracked` 反推全部祖先目录
（`tracked_dirs`），本地与 CI 算出的集合完全相同；本地专属路径匹配再补斜杠归一
（`.secrets` 与 `.secrets/` 等价，否则少写一个斜杠就让本机目录变成 CI 坏链）。

**验证方式也随之升级**：不再只跑本机，而是**在干净克隆里跑** ——
`git clone --branch develop` 到临时目录（`.secrets/`、`logs/`、`wsl2/data/` 天然不存在）
即复现 CI 环境，一次就过，省掉一轮 CI 往返。

> **可迁移判据**：门禁的判据只能来自「版本控制里的事实」或「确定性计算」。
> 凡是 `os.path.isdir` / `os.path.exists` / 本机 PATH 里的工具，都会让门禁在不同环境
> 给出不同结论。**两个环境结论不同的门禁不是门禁。**

**成果（三档全绿 + 三级晋升）**

- `ci_lint`：dev `70/0/0`、test `77/23/0`、prod `78/23/0`（WARN 全为既有 `soft-cred-*` 误报类）
- 文档相对链接 **59** 条 0 坏链；文档索引 **17/17**；必需文件 14/14
- 明文口令棘轮 **8 条 → 3 条**（剩余为历史档案 + 已退役脚本，清单内已写明处置意见）
- 晋升链：`c8c2b12` → dev #139 → MR !6 #140(test) → test #141 → MR !7 #142(prod) **FAILED**
  → 修 `2d8d287` → dev #143 → MR !8 #144(test) → MR !7 重跑 #145(prod) → main #146(prod)
- 终态三端 `ls-remote` 逐位一致：`develop=2d8d287`、`test=845cab7`、`main=a18f07f`

**方法论收获**：门禁的价值不止「挡变更」——**它是一台自动审计机**。本次两条最深的缺陷
（`.secrets` 坏链、`n8n-workflow-deploy` 死指针）都不是人读出来的，是走流水线时被抓出来的。
「先把规则写成可执行的门禁，再靠门禁发现问题」比「人工通读一遍文档」可靠得多。

**补记 · 晋升 C（E48 归档本身 + 门禁链接检查按 markdown 语义剔除代码）**

E48 这次归档又踩到同一个坑的**姊妹形态**：新写的 E48 正文与 `OPS-GUIDE §4.31` **引用**了事故
原文（把 `[.secrets](.secrets)` 作为行内代码贴出来），而 `check_doc_links` 当时只会**逐行扫
markdown 链接**，读不出「这行在代码里」——于是它开始**惩罚那些把问题讲清楚的文档**（prod 档
报 `docs/EXPERIENCE-LOG.md`、`docs/OPS-GUIDE.md` 引用了不存在的目标：`.secrets`）。

根因与修法不变量一致：**判据必须来自确定性计算**。此处补的不是「豁免某个路径」，而是让检查器
先按 markdown 语义**剔除围栏代码块与行内代码**再抽链接：

```python
fenced_re = re.compile(r"^[ \t]*(?:```|~~~).*?^[ \t]*(?:```|~~~)[ \t]*$", re.S | re.M)
inline_re = re.compile(r"`[^`\n]*`")
text = inline_re.sub("``", fenced_re.sub("\n", ctx.read(rel)))
```

> **可迁移判据**：检查器必须懂它要检查的语言的**基本语义**，否则它会惩罚那些把问题讲清楚的文档。

- 晋升链：`b5d05fe` → dev #147 → MR !9 #148(test) → test #149 → MR !10 #150(prod) → main #151(prod)，
  五条流水线全绿（`main#151` 的 `strict_release` + `govern_standard` + `lint_syntax` 均 success）
- 终态三端 `ls-remote` 逐位一致：`develop=b5d05fe`、`test=4c4c596`、`main=ee5c778`

---

### E49 镜像端也走「合并请求」：三端 SHA 从此不再逐位一致（2026-09-25）

**触发**：用户指出「三端均走的是完整流程，而不是推送 main 和 test 方式，而是合并的方式」。

**问题（真实缺陷，不是文档措辞问题）**：此前三端同步的做法是——GitLab 侧走 MR 合并拿到
merge commit，然后把**同一批 commit 用本地直推**送到 cnb / atomgit。

| 远端 | `test`/`main` 实际推进方式 | 缺陷 |
|---|---|---|
| `gitlab` | 服务端 MR 合并（产出 merge commit） | 正常 |
| `cnb` | `git push cnb test:test` / `main:main` | **绕过 cnb 自己的分支保护与合并门禁** |
| `atomgit` | `git push atomgit test:test` / `main:main` | **绕过 atomgit 的合并流程** |

副作用：merge commit 的作者是 GitLab 的合成身份 `Administrator <gitlab_admin_36e3a2@example.com>`，
镜像端历史里因此出现了「非本平台产生、也不属于 `aohke`」的作者。

**改法**：`test`/`main` 在**每一端**都由**该端自己的合并请求**推进；`develop` 保持本地直推。

| 远端 | 工具 | 动作 |
|---|---|---|
| `gitlab` | GitLab API | MR → `PUT merge(sha, should_remove_source_branch=false)` |
| `cnb` | `cnb` CLI | `pulls post-pull` → 轮询 `mergeable_state: mergeable` → `pulls merge-pull` |
| `atomgit` | V5 REST API | `POST /api/v5/repos/:o/:r/pulls` → `PUT .../pulls/:n/merge`（`access_token` 走 **query 参数**） |

**★ 核心代价与判据变更**：镜像端各产**自己的** merge commit ⇒ **`test`/`main` 的 SHA 三端必然
不同**。「三端逐位一致」这条校验随之失效，改为**树（内容）一致**：

```bash
git fetch -q --no-tags <remote> <branch>
git rev-parse FETCH_HEAD^{tree}     # 三端必须全等
```

**试点实测（第 4 轮晋升 `49f01de`，全流程真跑）**

| 分支 | gitlab | cnb | atomgit | 树 |
|---|---|---|---|---|
| `develop` | `49f01de` | `49f01de` | `49f01de` | 三端同 |
| `test` | `291b2d1` | `c8f3eda` | `9834330` | 全为 `690e5c97…` |
| `main` | `d285a6c` | `3292bfb` | `4ca21a9` | 全为 `690e5c97…` |

- GitLab：MR !11（#153 test 档）→ `291b2d1`；MR !12（#155 prod 档）→ `d285a6c`
- cnb：PR #1 → `c8f3eda`；PR #2 → `3292bfb`
- atomgit：PR #1 → `9834330`；PR #2 → `4ca21a9`

六个合并请求全部成功（`merged: true` / `Pull Request successfully merged`）。

**★ 顺带踩到的新陷阱（又一次「按顺序取第一条」的错判据）**：`GET /merge_requests/:iid/pipelines`
的返回里**混入了源分支自己的 push 流水线**（与 MR 头同一 SHA）。脚本「看到 success 就合并」
拿到的是早已完成的 `ref=develop` 那条，而真正的 MR 流水线（`ref=refs/merge-requests/11/head`）
还在 running ⇒ `PUT merge` 返回 `405 Method Not Allowed`
（`detailed_merge_status=ci_still_running`）。

> **可迁移判据**：**要按语义字段精确匹配**（`ref` 含 `merge-requests/<iid>/`），不能按位置或
> 时间取第一条。这与第 4 条同源 —— 判据必须能区分「看起来对」和「真的是它」。

**侦察补充（镜像端能力位形，供后续收口）**

- `cnb`：三支均 `protected: false`（合并请求是纪律而非门禁）；`.cnb.yml` 只挂 `push` 事件
  （PR 事件不触发）；CLI token 缺 `repo-cnb-history:r`（`get-build-logs` 返回 `errcode 10023`）。
- `atomgit`：三支均 `protected: false`；**无 CI 配置**；V5 API 可用。
- 两者 token 目前内嵌在 `git remote` URL（`.git/config` 明文）——已列入待办。

**结论**：镜像同步口径从「把结果推过去」升级为「在每一端各自走一次完整合并」；三端校验从
SHA 比对升级为**树比对**——既能容纳「commit 不同而内容相同」这一新的合法形态，也让
「内容被静默改写」这类真正的事故无处可藏。

### E50 「三分支全保护 + 功能分支」模型收口：devops-infra 流程重设计（2026-09-25）

**触发（用户原话）**：「发现 cnb 的规则严格是对的，正常这三个分支是保护的，只能是合并，
平常开发的规则应该是开发或者修改功能需要一个分支完成后合并到 develop，然后走完整的流程才对。
请修改整个流程和 gitlab 和 atomgit」。

**判定结论**：cnb 用户手动配置的三分支 `required_must_push_via_pull_request` 是正确范本；
gitlab / atomgit 须对齐；并把「develop 直推保真」的旧例外彻底废除，改为
**功能分支 → 合并进 develop → 再走 develop→test→main 三级晋升**，三级在**三端各自走合并请求**。

**① 污染清洗（在逃生口仍开着时完成）**

| 污染点 | 错误 SHA | 清洗后 | 结果 |
|---|---|---|---|
| cnb `test` | `a0e91fd`（探针直推多出一个 merge commit） | `52626ed` | force-reset 成功（`allow_master_force_pushes=true` 逃生口） |
| atomgit `develop` | `6a399e4`（探针空提交） | `1237482` | 先 `DELETE /branches/develop/setting` 卸保护 → force-reset → 再 `PUT-new` 收严 |

清洗后三端 9 个分支/树的 SHA **全部 `4ba1558…`**（内容完全保真，污染只在 commit 层）。

**② 三端分支保护落地状态（收口后）**

| 平台 | develop | test | main | owner 逃生口 |
|---|---|---|---|---|
| `gitlab` | `push_access_level=40` | `40` | `40` | root(50)⊇40 可直推 |
| `cnb` | `required_must_push_via_pull_request=true` | 同 | 同 | owner `allow_master_pushes=true`（用户手动保留） |
| `atomgit` | `no_one_can_push=true` | 同 | 同 | 无（连 owner 也必须 MR） |

- gitlab 三分支 `push=40` 已使非 Maintainer 强制走 MR、root 可逃生 —— 与 cnb 的 owner 逃生语义一致，
  **判定为已对齐，无需改保护等级**（只改文档/流程）。
- atomgit `develop` 由原本 `push_users=[aohke]`（可直推）改为 `pusher=""` ⇒ 三分支全 `no_one_can_push`。
- cnb 用户手动配置即范本，**原样保留不动**。

**③ atomgit 分支保护 API 实测要点（高价值）**

- `PUT /api/v5/repos/:o/:r/branches/setting/new` 是**创建专用**：分支已有保护时返回
  `409 The branch ... already exists`，无法用来「改」现有保护。
- 改现有保护 = **先 `DELETE /branches/:wildcard/setting` 再 `PUT-new`**。
- `DELETE` 是**单分支语义**：删 `develop` 不会级联删 `test`/`main`（实测验证），可放心用。
- 一次 `PUT-new develop` 曾把 `test`/`main` 的保护**重置为宽松默认**（owner 可推）；故改完须
  `GET /protect_branches` 复核三个分支，缺哪个补 `PUT-new` 哪个。

**④ 流程文档重写（3 处）**

- `skills/gitlab-release-promotion/SKILL.md`：铁律第 4 条废除「develop 直推例外」；§1 标准流程改为
  feature 分支驱动（①侦察 ②起分支 ③提交 ④⑤ feature→develop 三端 MR ⑥⑦ develop→test ⑧⑨ test→main
  ⑩树一致校验 ⑪归档）；§5/§6/§8/§9 同步；`develop` 改为**树一致**判据（无 SHA 例外）。
- `docs/OPS-GUIDE.md` §4.31 第 5 条：标题扩为「三固定分支三端全 MR + 功能分支」；补分支保护落地状态表
  与污染清洗记录；原「收口待办（镜像端仍是纪律）」改为「✅ 已完成」。
- 本条目 E50。

**⑤ 结论 / 可迁移判据**

- 「三固定分支全保护 + 功能分支」是单 owner 个人平台下**既严格又可操作**的模型：cnb/atomgit 纯镜像
  一律 MR；gitlab 作为权威源走 MR，owner 逃生口保留以兼容清理/回退。
- **保真判据统一为树一致**（`^{tree}` 全等），commit SHA 三端全部允许不同 —— 不要再按 SHA 判失败。
- atomgit 分支保护「改=删后建」且 DELETE 不级联，是跨平台分支保护里**最反直觉**的一点，务必复核三分支。

**⑥ 分支卫生：功能分支「合并即删源」+ 定期清理安全网（2026-09-25 用户补充）**

**触发（用户原话）**：「发现问题开发分支在合并进 develop 时在仓库还存在此分支，请联网查看最佳实践决定
时合并时删除还是采用定期清理机制，请采用最佳方案修复然后继续下一步。」

**问题**：`feature → develop` 的 MR 合并后，功能分支 `docs/flow-redesign-2026-09-25` 仍留在三端仓库里。
根因是早期所有 MR 统一写了 `should_remove_source_branch=false` —— 对**固定分支晋升**
（`develop→test`/`test→main`）是正确的，但对**功能分支**是错的：功能分支就该合并即删。

**联网核对最佳实践（evidence-based，非拍脑袋）**：

| 机制 | 定位 | 证据 |
|---|---|---|
| **合并即删源** | **主机制** | GitHub 默认开启 *Automatically delete head branches*；GitLab 提供 per-MR「Delete source branch」+ 项目级默认；GitFlow 在 `feature finish` 即删 `feature/*` |
| **定期清理** | **次级安全网** | 只兜底「漏网」的已合并分支（如某端合并时删源失败）；不是主机制 |

**落地（两层都做）**：

1. **主机制 —— 合并即删源**：gitlab `should_remove_source_branch=true`（**仅 feature→develop**）；
   cnb `merge-pull` 无删源 flag ⇒ 合并后 `git push cnb --delete <branch>`；atomgit `prune_source_branch=true`，
   不支持则合并后 `git push atomgit --delete <branch>`。**固定分支晋升一律 `false`，永不删**。
2. **次机制 —— 定期清理**：新增 `scripts/prune-merged-feature-branches.sh`（默认 dry-run，`--apply` 才真删；
   只删已合并进 `develop/test/main` 的**非保护**分支；`PROTECTED_RE` 固定分支黑名单永不碰；
   逐端独立判断）。

**关键易错点（可迁移判据）**：

- **删源开关必须按「源分支是不是功能分支」区分，不能全局统一**。把固定分支晋升也写成 `true`，
  在保护允许时会**删掉 `develop`/`test`/`main`**。
- 清理脚本的固定分支黑名单是最后一道闸；**任何删固定分支的操作一律当 destructive 处置**。
- 我自己的操作教训：功能分支若基于**过期本地 `develop`** 起，MR 会 `detailed_merge_status=conflict`
  （`405 Method Not Allowed`）。修法：`git checkout -B <branch> <remote>/develop` 重置到最新远端再重放改动。

---

### E51 编排内移（P1）：角色 PAT 入 n8n + 双轨事件，四类「成功但没反应」陷阱（2026-09-25）

**背景**：P0 建好了角色身份层（7 个 SA + 三层权限），但平台内 n8n 的 **8 个工作流全部共用 root
全权 PAT**，且与 GitLab **一根线都没接** —— 侦察实测 `allow_local_requests_from_web_hooks_and_services=false`、
项目 5 hooks=0。确定性编排实际扎在宿主 `bridge_cli.py`（病灶 ②）。P1 目标（`ROLE-IDENTITY-DESIGN.md` §9）：
「n8n 与 GitLab 接线（webhook 加速 + 轮询兜底双轨），把宿主 `bridge_cli.py` 的确定性部分搬进平台内」。

**落地（四步）**

| 步 | 动作 | 结果 |
|---|---|---|
| ① | `deploy.py` 增 `ROLE_CREDENTIALS`（triage/dev/review/ops）+ webhook 凭据；root 从字典移除，旧占位符改 `SystemExit` | 5 枚新凭据；漏改即报错 |
| ② | 8 工作流 27 处占位符归位（分诊类→triage、ops 类→ops） | **0 处 root 残留** |
| ③ | 实例开 `allow_local_requests...=true`；项目 5 建 hook ×2 | GitLab 测试投递 → exec 905/906 success |
| ④ | 新增 `wf-11`（角色路由，13 节点）+ `wf-12`（轮询兜底，9 节点） | 双轨 200 + 已发布 |

**★ 四类陷阱（共同特征：**操作返回成功，但真实效果没发生**）**

**① n8n 2.39.6「版本化发布」—— PUT 只写草稿。**
`PUT /api/v1/workflows/:id` 写的是**草稿**（`versionId`），**运行中的是 `activeVersionId`**。
首轮部署 8 个工作流后，`versionId`（新草稿）≠ `activeVersionId`（旧运行版）—— 库里看到新 JSON，
跑起来还是旧逻辑。Public API `POST /:id/activate` 需 `workflow:activate` scope，旧 key 缺 ⇒
`403 insufficient_api_key_scope`（提示 "saved as a draft"）。
**真正的发布入口**是内部 `POST /rest/workflows/:id/activate`，body `{"versionId":"<新versionId>"}`
→ 200，`versionId` 追平 `activeVersionId`。（`/{id}/publish` 端点**不存在**，404。）
→ **自查**：部署后必须逐工作流核对 `versionId == activeVersionId`。

**② n8n API Key 的 scope 可单独改，且**明文值不变**。**
补 scope 走内部 `PATCH /rest/api-keys/<id>` body `{label, scopes:[...]}` → 200，**key 明文值不变**
（不必换 key、不必改 `.secrets/n8n_api_key.txt`）。原 `workbuddy-deploy`(id `HHFu0zegsjqSr7Nj`)
缺 `workflow:activate`，已补齐。

**③ GitLab webhook 事件字段名是复数。**
是 **`issues_events`**，**不是** `issue_events`（同理 `pipeline_events` / `merge_requests_events` /
`confidential_issues_events`）。写单数时 **PUT 返回 200、但事件静默不投递** —— 最难查的一类
「成功但没反应」。修法：`PUT /projects/5/hooks/1 {"issues_events":"true","confidential_issues_events":"true"}`。

**④ 撤「触发标签」必须在链路里**前置**，否则自激循环。**
`wf-11` 第一版把「撤 `new` 标签」放在链路**末端**（分诊评论之后）。后果：`new` 标签在整个链路跑完
才被撤销，而每次标签更新又**再触发一次** issue webhook ⇒ 实测 **#19 收到 4 条重复分诊评论**。
修法：撤标节点**提到评论之前**，并**同一步**同时 `remove_labels:"new"` + `add_labels`
（含幂等哨兵 `wb::n8n-routed`）。重测后评论**恰好 1 条**。
→ **可迁移判据**：任何会改变「触发条件」的写操作，都要在链路里尽早完成，并带幂等哨兵防空转。

**能力边界补充（P1 实测）**：`GET /projects/:id?statistics=true` **要求成员等级 ≥ Reporter(20)**；
`svc-triage`(Planner 15) 的响应**没有 `statistics` 键**（不是零值，是缺键）⇒ 存储取数必须走 ops 凭据
（`svc-qa`，Developer 30）。这修正了「所有角色都能读仓库」的过度概括。

**⑤ n8n Public API 不能删凭据 —— 只能走内部 REST。**
收尾「吊销旧 root 凭据」时，`DELETE /api/v1/credentials/:id` 返回 **`405 DELETE method not allowed`**
（n8n Public API 只暴露凭据的 create/read/update/delete **list**，没有单个 DELETE）。修法：改用内部
REST 会话 `POST /rest/login`（cookie）→ `DELETE /rest/credentials/:id` → `200 {"data":true}`。
登录凭据读 `.secrets/n8n_account.txt`（第 1 行邮箱、第 2 行密码）。同时发现 `--prune-legacy-cred`
原先**没有短路**，会先跑一遍全量部署再吊销（日志淹没结果、且纯属多余）⇒ 改为独立短路动作。
**执行结果**：旧 root 凭据已删，复核仅剩 7 枚（角色 4 + webhook + atomgit + cnb）。
→ **可迁移判据**：同一产品的「Public API」与「内部 REST」能力**不等价**；Public API 缺的能力
（此处是凭据删除）先试内部 REST，再考虑 UI 兜底。

**验收（三条路径全绿）**

| 验收 | 路径 | 证据 |
|---|---|---|
| Test W | webhook | 建 #20 → 分诊评论**恰好 1 条**(`svc-triage`)、标签推进、MR !23(`svc-dev`) |
| Test P1 | 轮询补漏 | 关 hook → 建 #21 → 14s 零动作 → 跑 `wf-12`(exec 928) → 补齐 |
| Test P2 | 轮询 CI 建单 | 跑 `wf-12`(exec 932) → 新单 #22，正文指向 **pipeline 177 / probe/mr-empty** ⇒ 数据驱动 |
| 身份链 | — | `#19`(root) → 评论(`svc-triage`) → 分支 `issue-19` → MR **!22**(`svc-dev`) → 评审评论(`svc-review`) |

**设计要点（可复用）**：`wf-12` 轮询轨**不重写业务逻辑**，而是把查到的对象**合成与真实 webhook
同形的事件体**（`X-Gitlab-Event: Issue Hook` / `Pipeline Hook`）投回 `wf-11`/`wf-02` 的入口 ⇒
两条轨道共用同一套下游链路，**不存在「webhook 版逻辑」与「轮询版逻辑」两份真相**。

**产物**：`n8n-workflows/deploy.py`（角色凭据 + `--prune-legacy-cred`）、`wf-01/02/04/05/06/07/08/10`
（凭据归位）、新增 `wf-11-issue-role-router.json` / `wf-12-poll-fallback.json`、
`.secrets/webhook_secret.txt`；文档 `ROLE-IDENTITY-DESIGN.md` §14 / `n8n-workflows/README.md` /
`OPS-GUIDE.md` ★第 7 条 / 本条目。

**残留**：`bridge_cli.py` 的**非确定性**部分（LLM 分诊 / registry 游标）仍在宿主（R4 部分残留）；
P2 通用化、P3 发布角色自动化未启动。

### E52 发布角色自动化（P3）：`svc-release` 接 HITL 闸门后真执行 merge/tag —— 五类「静默失效」陷阱（2026-09-25）

**背景**：P0 建了 7 个角色身份，其中 `svc-release`(Maintainer 40) 是**全目录唯一高危节点**，
设计稿 §3.1 定死「任何 merge / tag / 写 main 一律走 `wf-08` HITL 审批闸门后才由它执行」。
但 `wf-08` 建成时只做「建单 + 挂起 30 分钟 + 超时催办」，节点注释明写「真正的执行由 WorkBuddy
承担」—— **它从不检测批准、也从不执行**。于是「必经 HITL」只是纪律，`svc-release` 是个
「建好了但没人用」的身份。P3 的目标就是把这段确定性编排搬进平台内。

**落地**：`wf-08` 建单时把 `{kind,target,remove_source}` 以 HTML 注释机读块
`<!-- wb-action: {...} -->` 写进工单描述（渲染后不可见）；新增 `wf-13`（21 节点）消费
GitLab **Note Hook**，人类审批后由 `svc-release` 执行 `merge_mr` / `create_tag`，
把结果与终态标签写回工单。

**★ 五类陷阱（共同特征：工作流报 success、日志无错，但真实世界里什么都没发生）**

**① GitLab 内置 quick action 会把命令评论「吃掉」。** 按直觉用 `/approve` /  `/reject`
作审批指令，结果 POST 评论返回 **HTTP 202** + `{"commands_changes":{},"summary":["无法应用 approve 命令。"]}`
—— 评论**既不落库也不触发 note hook**，整条链路压根没开始。更隐蔽的是 `/approve\n\n正文`：
GitLab 把指令行剥掉、只发布余下正文，于是下游看到的首词根本不是指令。
→ 修法：改用 GitLab **不认识**的命名空间指令 **`/wb-approve` / `/wb-reject`**（实测原样保留、
201、正常触发 hook）。**可迁移判据**：给平台的 bot 设计斜杠指令前，先确认该词不是平台自带
命令；一律加自家前缀（`wb-`）最省事。

**② GitLab Note Hook 不含 `noteable_iid`。** 实测 `object_attributes.noteable_iid = None`；
工单 iid 在**顶层 `issue.iid`**（MR 讨论则在 `merge_request.iid`）。误用 `noteable_iid` ⇒
每条审批意见都被判 `no-iid` 静默丢弃，表现为「execution success 但零动作」——
这是最难查的一类：**没有报错，只有沉默**。
→ 修法：`iid = oa.noteable_iid || body.issue.iid || body.merge_request.iid`。

**③ IF/Switch 节点读 `$json` 读到的是「上游 HTTP 响应」，不是你的计划对象。**
`标记已批准` 是 `PUT /issues/:iid`，它的输出是**工单 JSON**；其后的「动作类型=?」用
`$json.kind` 永远 `undefined` ⇒ 永远走「else」分支（表现为所有动作都被判"不支持"）。
→ 修法：跨节点引用显式命名节点 `$('判定与计划').first().json.kind`。
**可迁移判据**：n8n 里只要一个 HTTP 节点改变了"当前 item"，后续所有判定都必须用
`$('节点名')` 明确指回**数据来源节点**，不要依赖 `$json`。

**④ 守卫（guard）与回执（回执节点）耦合 ⇒ 回执不可达。** 第一版把「kind 是否在白名单内」
放进幂等守卫 `shouldAct`，于是白名单外的动作被守卫**静默拦下**，位于守卫下游的
「汇总：不支持」节点**永远走不到** —— 审批人体验是「我批了，什么都没发生」的黑箱。
→ 修法：守卫只管「是否已处理 / 目标能否解析」；**能力判定**交给下游分支，并写出
`release::unsupported` 回执。**可迁移判据**：任何"拒绝/跳过"路径都必须有一条**可见的回执**，
否则自动化等于静默失败。

**⑤ 占位符注入必须与宿主文件格式"同层"。** `deploy.py` 的占位符替换发生在 `json.loads`
**之前**的纯文本阶段；给 `__APPROVERS__` 注入 `["root"]`（JSON 数组）会让裸双引号撑破
宿主的 JSON 字符串层级 ⇒ `JSONDecodeError`。→ 修法：注入 **JS 数组字面量 `['root']`**
（单引号在 JSON 字符串里合法、在 JS 里也是合法字符串），并对名单里出现引号/反斜杠
直接报错拒绝。**可迁移判据**：文本级注入要选"两边语法都合法"的表示形式。

**★ 两个安全设计（值得复用）**

1. **授权白名单 = 人类账号**：`/wb-approve` 只认 `.secrets/approvers.txt` 里的**人类**
   （本平台 = `root`）。若不加白名单，n8n 自己的回评（`svc-*` 机器人）就能批准自己的动作 ——
   HITL 会退化成"自动化自问自答"。实测：合成 `user.username=svc-triage` 的投递**零效果**。
2. **删源由「源分支性质」派生，不盲信请求参数**：
   `should_remove_source_branch = ['develop','test','main'].indexOf(source_branch) === -1`
   —— 晋升 MR 的源是固定分支 ⇒ 永远 `false`。把「本轮会不会删掉 develop/test/main」
   从人的记忆变成代码（对应 E50⑥ 的机读化）。

**幂等闸**：批准/拒绝即把 `approval::pending` 换成终态标签 ⇒ GitLab 重投、n8n 重放、
人工重复评论都被自然挡住，发布动作不会重复执行（实测批准后重投，标签与评论数均不变）。
前置校验未过（MR 非 `opened` / 流水线未绿）时，标签**退回 `approval::pending`** 并记
`release::blocked`，让审批人修正后 `/wb-approve` 重试 —— 而不是把失败变成终态。

**最小权限**：`__CRED_GITLAB_RELEASE__`(Maintainer 40) 在**全仓只出现在 2 个节点**
（`合并 MR（svc-release）` / `打标签（svc-release）`）；其余读与工单写全走 `svc-triage`。
实测 Planner(15) **可读 MR / branch / issue**（200），故"读"不需要更高权限。这条不变量
已固化成**离线校验项**（占位符零残留 + RELEASE 分布 + 全部 Code 节点过 `node --check`），
不依赖人工检查。

**验收（8/8 全绿）**

| 项 | 手段 | 证据 |
|---|---|---|
| 越权被忽略 | 合成 Note Hook（`svc-triage`）+ `/wb-approve` | 标签零变化 |
| 人类放行生效 | 同工单改用 `root` | `approval::approved` 出现 |
| 不可合并落库 | 目标 MR `!999` 不存在 | `release::blocked` + 退回 `approval::pending` |
| 拒绝生效 | **真实**评论 `/wb-reject` | `approval::rejected`；tag 查询 404（未执行） |
| 白名单外回执 | 真实评论，kind=`promote` | `release::unsupported` |
| **真打 tag** | 真实评论，kind=`create_tag` → `v0.0.0-p3test@main` | tag 200；项目事件 `author=svc-release / action=created` |
| 幂等 | 批准后重投 `/wb-approve` | 标签与评论数不变 |
| **真实合并 MR** | P3 自身功能分支走**完整三级晋升**（三端各开 MR） | MR !31/!32/!33 的 `merged_by` 全为 **`svc-release`**（非 root）；merge_commit `2eea68f9`/`72f80c89`/`c3508fdc`；详见 §15.6 |

**★ 真实晋升取证（判据对齐）**：P3 落地后用**它自己的功能分支**跑了一遍
`feat/... → develop → test → main`，三端各开合并请求，GitLab 侧三级合并**全部经 HITL 闸门
由 `svc-release` 执行**（`merged_by=svc-release`），不是 `root`。每级都有**两条**流水线且全绿：
**MR 流水线**（按目标分支取档）`#194`(dev) / `#196`(test) / `#198`(**prod**) 与**合并后分支的
push 流水线** `#195`(develop) / `#197`(test) / `#199`(main，prod 档三 job 全绿) ——
六条无一遗漏。三端 `develop`/`test`/`main` **树全等 `b2936412`**，而 commit SHA 三端各不相同
（各端产自己 merge commit）—— 这就是「三端各走合并请求」之后唯一正确的保真判据：
**SHA 发散、内容同树**。功能分支合并即删源（三端 0 残留），固定分支合并不删源
（`develop`/`test` 合并后仍在）。

**★ 可复制性（第二轮）**：上述取证文档的回填本身又走了一遍同样流程（`docs/p3-evidence-backfill`
→ MR `!34`/`!35`/`!36`，全部 `merged_by=svc-release`），流水线 `#201`/`#202`/`#203`/`#204`/
`#205`/`#206` 六条全绿，三端树全等 `de004755`。⇒ 这条路径是**可重复的日常动作**而非一次性演示。

> ★ **教训：给证据表填流水线编号，必须区分「MR 流水线」与「合并后分支流水线」。**
> 两者 ref 不同（`refs/merge-requests/<iid>/head` vs `develop`/`test`/`main`）、触发源不同
> （`merge_request_event` vs `push`）、编号相邻 ⇒ 只写单号极易张冠李戴（本文档首版就把 ① 级的
> 编号填成了 develop→test 那条 MR 流水线）。**取证要连 ref 一起写**。

**产物**：`wf-13-approval-release-executor.json`（新建）、`wf-08-approval-gate.json`（改造）、
`deploy.py`（release 凭据 + `__APPROVERS__`）、`.secrets/approvers.txt`；GitLab 第 3 条 hook
（`note_events`）；文档 `ROLE-IDENTITY-DESIGN.md` §15 / `n8n-workflows/README.md` / `OPS-GUIDE.md`。

**残留**：`kind=promote`（跨流水线等待类）未自动化 —— 需要「等流水线转绿」的状态机，
v1 刻意不做；审批意见只有 webhook 单轨（丢投重发即可，幂等闸允许）；**审批单执行完毕后不自动
关单**（`结果落库` 未置 `state_event=close` ⇒ 单永远 `opened`，本轮靠人工关单兜底，v2 一行改动
可修）；`bridge_cli.py` 非确定性部分仍在宿主（R4）；P2 通用化未启动。

---

### E53 一次性脚本收编为通用工具 + 工作项来源分层：两个「每次都要重来」的病根（2026-09-25）

**背景（两个真实痛点，都是用户点出来的）**

1. **晋升脚本每接一个仓库就要模型重写一遍**：`.workbuddy/tmp/` 下堆了 9000+ 行一次性脚本，
   其中 `p3_promote.py` 把「GitLab 项目 id=5 / 令牌路径 / 仓库路径」全写死在文件里。
   换一个仓库（如 `AstrologAsStar`）就得改文件 —— 每次都是模型重新生成，重复且浪费。
2. **人手建的工作项平台完全不管**：`wf-11` 的入口判据是「必须带 `new` 标签」，而**人建 issue
   时不会打 `new`** ⇒ 该 issue 在 n8n 侧零动作；且机器人建的告警单/审批单与人的需求单混在
   同一个列表里，只能靠标题前缀肉眼区分。旧桥接文档还写着「Free 档没有 Service Account，
   只能靠标签判来源」—— 这条前提在 P0 就被实测推翻了，判据没跟上。

**一、三端发布工具（`scripts/tools/release_promote.py`）**

把晋升逻辑收编为**参数化、零硬编码、幂等**的单一入口。关键设计：

| 项 | 做法 |
|---|---|
| 三端识别 | `git remote -v` **按 host 判别**（gitlab / atomgit / cnb），不按 remote 名假设 |
| GitLab 项目 id | `GET /projects/<urlencoded-path>` **反查**（跨实例重建 id 会变） |
| 凭据 | **分层查找**：目标仓 `.secrets/` → **平台仓 `.secrets/`**（`WB_PLATFORM_REPO` 可覆盖） |
| 幂等 | 每步「先查后做」；MR/PR 已存在则复用 |
| 安全 | 合并**默认走 HITL**（触发 `wf-08` → 人类 `/wb-approve` → `wf-13` 以 `svc-release` 执行）；非交互必须 `--yes`；**没有跳过审批的开关** |

**跨仓库实测**：在 `AstrologAsStar`（**没有自己的 `.secrets/`**）里跑 `status`，
自动反查到项目 id=**1**、凭据从平台仓借用、三端 `develop/test/merge` 树全等 `67be1a9f85` ✅。
⇒「每个项目都能用」的目标达成。

**★ 三端规则差异（本轮逐条实测，写进工具）**

| 维度 | GitLab | AtomGit | CNB |
|---|---|---|---|
| 协议 | REST v4，`PRIVATE-TOKEN` 头 | REST v5，`access_token` **走 query** | **CLI**（内置鉴权；手写 Bearer 不被识别） |
| 建单 | `POST .../merge_requests` | `POST .../pulls`（`prune_source_branch`） | `cnb pulls post-pull` |
| 列表 | `?state=opened&source_branch=&target_branch=` | `?state=open`（返回 list） | `--state open`（★ **必须 `-v`** 才是 JSON，默认是 YAML-ish 文本） |
| 合并 | `PUT .../merge`，**先 GET 拿 `sha`** | `PUT .../pulls/:n/merge` `{"merge_method":"merge"}` | `merge-pull --merge-style merge --commit-title <必填>` |
| 删源 | MR 字段 `should_remove_source_branch` | 建 PR 时 `prune_source_branch` | **无 flag** ⇒ 合并后 `git push --delete` |
| 状态 | `state`: opened/merged/closed | `state`: open/merged/closed + `mergeable` | `state`: open/closed + `mergeable_state` |

**二、工作项来源分层与模型分诊（`wf-14` + `triage` op）**

对齐 GitLab 官方 triage-ops（作用域标签 + 机器人解释推理逻辑 + opt-out 逃生口）与
NHI 的 **provenance labeling / machine-readable marking**（标记要**下游机器可判定**、
且能**在复制迁移重排后存活** ⇒ 机读块放正文里）。

- **规范层 `src::human / bot / agent`**，与既有 `wb::intake / auto / n8n` **同时打**（别名不废）；
- **三重判据**（降序）：正文机读块 `<!-- wb-provenance: {...} -->` > `src::*` 标签 > 作者名
  `svc-*`；三项全缺 ⇒ **默认 human**（人建项才是「需要模型看一眼」的那类）；
- **分诊队列 = 标签**：`wf-14` 给人类项打 `triage::pending`，宿主侧 `triage` op 消费 → 模型判定
  → **原子收口** 为 `wb-type::*` + `triage::done`；
- **逃生口 `automation::off` 优先于队列**（对齐 `automation:devops-mapping-disable`）；
- **人—机边界刻意保留**：`wf-11` 入口仍是 `new` 标签 ⇒ **人建 issue 不会自动变成开发任务**，
  必须先经模型判定。

**★ 本轮撞出的三个真陷阱**

1. **端点缺端口 ⇒ 502 静默失败（最贵的一个）**：`bridge_cli.load_server()` 的 GitLab 端点
   回退值是没有端口的 `http://gitlab.local`，而宿主 **80 端口无监听** ⇒ 请求被本机代理接走、
   返回 **502 + HTML**；`_gl` 只看到 `ok=False`，业务代码把它当成「没有数据」，
   表现是「**队列永远为空**」—— 极难排查。修法：端点解析改「环境变量 > `.secrets/devops.env`
   > 默认」，且**默认必须带端口**；`gitlab_mcp_server.py` 同步修。
2. **收口必须原子**：先加 `triage::done` 再撤 `triage::pending` 若中途中断/重放，会留下
   「既 pending 又 done」脏态 ⇒ 重复分诊。修法：`_apply_labels` 在**同一 PUT** 内 add+remove。
3. **人类项与机器人项的评论策略必须不同**：若 `src::bot` 项也留「已受理」说明 ⇒ 平台自己给自己
   刷屏。修法：只有 `human` 留说明，`bot`/`agent` 静默（triage-ops「优先用标签而非评论」）。

**验收（9 项全绿，全部真实 API；详见 `docs/WORKITEM-PROVENANCE-DESIGN.md` §8）**

| 场景 | 结果 |
|---|---|
| 人建零标签 issue #45（author=`root`） | 自动 `['src::human','triage::pending']` + `svc-triage` 受理说明 |
| `wf-11` 不越权 | `issue-45` 分支 **404**、MR **无** |
| 平台自建 #46（`svc-triage` + `wb::n8n`） | `src::bot`、**不排队**、评论数 **0**（静默） |
| `triage` op 队列 | `count=1` 取到 #45（含 `suggested_src` / `src_basis`） |
| 原子收口 | 一次 PUT：`added=[wb-type::noop, triage::done, wb::intake]`、`removed=[triage::pending]` |
| 逃生口 | 带 `automation::off` ⇒ 队列 0；撤掉 ⇒ 回队 1 |
| 幂等 | 已带 `src::*` ⇒ 判 `already-classified`，只分层一次 |

**产物**：`scripts/tools/release_promote.py`（新，~900 行）+ `scripts/tools/README.md`；
`n8n-workflows/wf-14-workitem-provenance.json`（新，6 节点）；GitLab **第 4 条 hook**
（`issues_events` → `/webhook/gitlab-workitem`）；`bridge_cli.py` 新增 `triage` op +
`detect_src` / `label_meta_for` / `_apply_labels` + 端点解析修复；`gitlab_mcp_server.py`
默认端点带端口；文档 `docs/WORKITEM-PROVENANCE-DESIGN.md`（新）/ bridge README（更正旧前提）/
`n8n-workflows/README.md`。

**残留**：`triage::needs-model` 尚未实际启用（当前 `pending` 已足够）；既有平台单的 `src::bot`
只在再次产生事件时才补打（未做一次性回填）；新工作流建单未直接带 `src::bot`（靠 `wf-14` 兜底，
多一次事件往返）；`triage` 队列无优先级排序（人提的与机器人建的目前同序）。

---

### E54 发布晋升迁入 n8n（wf-15 编排大脑）：11 类「静默失败」陷阱 + 三级闭环取证（2026-09-26）

**背景（用户质疑）**：「既然有 n8n，为何此处还要用 py 脚本？」→ 定论：**编排大脑放 n8n**
（`wf-15` 纯 REST 编排，复用 `wf-08` 审批闸门 + `wf-13` 的 `svc-release` 执行器），**py 仅留本地
辅助**（`status`/`verify`/`converge`/`close-cards`）—— 因为 **n8n 容器内没有本地 git**，做不到
三端树精确校验。

`wf-15` 实测修掉的 **11 类缺陷**（初版全部以「success 但停住」或「error 但无有效报错」形式出现）：

| # | 陷阱 | 现象 | 修法 |
|---|---|---|---|
| 1 | `credentials` 位置 | 嵌在 `parameters` 内 ⇒ n8n **静默丢弃** ⇒ 无鉴权头 ⇒ 私仓一律 404 | 必须放**节点顶层** `node.credentials` |
| 2 | 缺 `genericAuthType` | 只给 `authentication: genericCredentialType` 仍不发头 | 必须**同时**给 `genericAuthType`（GitLab/CNB=`httpHeaderAuth`，AtomGit=**`httpQueryAuth`**） |
| 3 | 空数组短路 | 查询返回 `[]` ⇒ 下游 IF/Code **根本不执行** ⇒ 流程「success」却停住 | 查询节点加 `alwaysOutputData: true` |
| 4 | `.first()` 误当数组 | n8n 已把 JSON 数组**拆成 item**，`.first().json` 是**单个对象**；`Array.isArray()` 判空 ⇒ `iid=null` | 一律 `$('节点').all().map(i=>i.json)` |
| 5 | iid 空值 | 「查→判定→建」链中建失败(409)时无 iid ⇒ `/merge_requests//pipelines` 400 | 新增建后定稿查询 `判定 GitLab MR(定稿)`：**建后必查、查不到即 throw** |
| 6 | 重跑重复建单 | 反复触发 ⇒ 重复 MR / 重复审批单 | 加「已有 GitLab MR?」复用闸门 + 建节点 `onError: continueRegularOutput` |
| 7 | 流水线 ref 误判 | 以为 MR 流水线 ref 恒为 `merge-requests/<iid>` | 实测 `GET /merge_requests/:iid/pipelines` 返回**head 提交**的流水线（ref 可能就是 `develop`）⇒ 取首条 `status` |
| 8 | 轮询计数不增长 | `$json.attempt+1` 每轮被 HTTP 节点覆盖 ⇒ 恒为 1 ⇒ **超时保护永不触发**（无限循环） | 计数落 `$getWorkflowStaticData('global')`，键含 `$execution.id` |
| 9 | 引用未执行节点 | 复用分支跳过「开 GitLab MR」后，末节点仍引用它 ⇒ `Node 'X' hasn't been executed` | 末节点只取**必然执行**的定稿节点 |
| 10 | `/pulls/null/merge` | 镜像 PR 未找到仍无条件 merge ⇒ 打到 `null` | 加「有 AtomGit PR? / 有 CNB PR?」闸门 |
| 11 | CNB 头与合并且法 | 建/查/合并 CNB 需同时带 `Content-Type` **与** `Accept: application/vnd.cnb.api+json`（406 文案误导）；合并且 **PUT** + `merge_style`+`commit_title`+`commit_message` | 节点显式加头 / 改 PUT |

**★ 诊断方法论（本轮最大收获）——「执行没出现」有三种截然不同的真相，必须分层判定**：
1. `/api/v1/executions` **默认不列 `running` 执行**（`wf-15` 设计上要跨 wait 循环存活数十分钟）
   ⇒ 直接查 PG `execution_entity`；本轮就因此浪费数轮「触发无反应」的误判。
2. 有执行但 `data:{}` 空 + 无 `lastNode` ⇒ **图构建/启动期**失败。
3. 有执行、有 `lastNode`、报 404/400 ⇒ 才是**节点逻辑/鉴权**问题。

**★ 第二条方法论：n8n 内 401/404 先怀疑「凭据没被应用」，而不是 token 错。** 判据：同一 URL
用 `curl` 直连通、n8n 内 404 ⇒ 凭据根本没上到请求（本例陷阱 1+2）。**另一条独立病根是凭据陈旧**：
`deploy.py` 按名复用凭据、**从不回写 token**，`role-identities.env` 轮换后 n8n 内仍是旧值 ⇒
**表现一模一样的 404**（本轮 `GitLab PAT dev` 即中招，只能删后重建）。

**验收（三级闭环，全程由 n8n 驱动，无模型手搓 curl 推进晋升）**：
- `develop→test`：MR **!48** `merged_by=`**`svc-release`**（`4ac75f5a9d`）；AtomGit PR #32 / CNB PR #33
  收敛；审批单 **#59** 自动置 `release::done` 并关闭。
- `test→main`：MR **!49** `merged_by=`**`svc-release`**（`1f7c302810`）；AtomGit / CNB 同步收敛；
  审批单 **#60** `release::done`。
- **三端 `develop`/`test`/`main` 树全等 `9da2e3b2c169`**；分支流水线 **231/232/233** 全 success；
  **0 open MR、0 pending 审批单**。
- intake：功能分支 `fix/wf-15-n8n-orchestration-2026-09-26`(`e220eb3`) → MR **!47**（root 合并，
  intake 按 `!44` 先例）→ 三端 develop 树 `9da2e3b2c169` → **合并即删源**（gitlab/atomgit 自动
  prune、cnb `git push --delete`，三端 0 残留）。

**残留 / 待改进（按优先级）**：
1. **`cnb_pat.txt` 与真实 CNB API 令牌不符（高）**：该文件现存的是 **git 密码**（与 `~/.cnb/token`
   的 `access_token` 同为 27 字符、形如 `aLVVOR…`），对 `api.cnb.cool` **一律 404**；而 n8n 内的
   `CNB PAT (n8n)` 凭据持有**更早的可用值**（`deploy.py` 只复用不回写 ⇒ 侥幸可用）。⇒ **一旦按文件
   重建该凭据，`wf-15` 的 CNB 段会立刻 404**。须补一枚真 CNB API PAT，同步 `cnb_pat.txt` 与凭据。
   本地走 CNB 的途径：`@cnbcool/cnb-cli`（`~/.workbuddy/binaries/node/cli-connector-packages/...`）。
2. **审批闸门无并发去重（中）**：同一目标 MR 反复触发会生成多张审批单（本轮即出现 #53–#56 四张，
   人工清理）⇒ 建议 `wf-08` 按 `target` 复用未关闭工单。
3. **CI 失败告警去重仅针对「未关闭」单据（中）**：关闭后若同一事件被重放（`wf-12` 轮询兜底补扫）
   会**重建新单**（#51 关闭后立刻冒出同源 #61）⇒ 建议按 `pipeline_id` 全量去重。
4. **`wf-04` 漂移告警自动关单未生效（中）**：手工触发 exec 1569 success 后 #52 仍 open ⇒ 复核关单分支。
5. **MR 合并且方法（低）**：`PUT .../merge` 偶发 **405**（`detailed_merge_status` 已 `mergeable`）——
   流水线刚转绿时 `merge_status` 重算滞后，**重试即成功** ⇒ 工具侧内置一次重试。

**产物**：`n8n-workflows/wf-15-release-promote.json`（**37 节点 / 36 连接**，单根单终）；
`scripts/tools/release_promote.py`（通用三端工具：`status`/`verify`/`promote`/`full`/`tag`/`prune`/
`converge`/`close-cards`，`--merge-mode hitl|direct`）。

### E55 通用晋升工具（py）四处真 bug：「写完未跑」＝ 未验证（2026-09-26）

**背景**：E54 定论「编排大脑放 n8n、py 只做本地辅助」之后，本仓首次用
`scripts/tools/release_promote.py promote` 真跑一次功能分支 intake
（`docs/wf15-n8n-orchestration-evidence-2026-09-26` → `develop`），**连撞三处缺陷** ——
全部是「代码与本文档头部契约不符」或「把参数传给了错误对象」，且都表现为
**静默半失败**或**误报**，`py_compile` 与人眼审读都看不出来。

| # | 位置 | 现象 | 根因 | 修法 |
|---|---|---|---|---|
| 1 | `AtomGit.api()` | 建 PR **HTTP 400** `Invalid header parameter: private-token, required` | query 参数名写成 `token=`，而**本文件头部的平台契约表写的是 `access_token`**（代码与自己的文档不符）。实测：`token=` ⇒ GET **403** / POST **400**，且错误信息**指向 header**，极易误判成「缺 `private-token` 头」 | 改 `access_token=<tok>`（query）。`private-token: <tok>` 头与 `Authorization: Bearer` 亦实测 **200** 可用 |
| 2 | `GitLab.wait_pipeline()` | 40 轮 × 15s **干等 10 分 14 秒**，最后误报 `MR 流水线未成功：none` | 用 `p.ref == "merge-requests/<iid>"` **等值**比较，而 `/pipelines` 返回的真实形态是 **`refs/merge-requests/<iid>/head`**（带 `refs/` 前缀 + `/head` 后缀） | 改**子串包含** `"merge-requests/<iid>/" in ref` —— 与 `wf-15`「判流水线」节点同款判据（E54 陷阱 ⑦ 的同类坑，这次踩在 py 侧） |
| 3 | `CNB.delete_branch()` | `remote: error: refusing to update checked out branch: refs/heads/docs/…`，远端分支**从未删掉** | 把 `self.repo`（**仓库目录**）当远端传给 `git push` ⇒ 等价于 `git push <本机路径> --delete <branch>`，删的是**本机仓库自己**的分支，被「该分支正被 checkout」拒绝。调用点只 `warn` 不 `die` ⇒ **静默半失败** | 传 **remote 名**（`meta["remote"]`，本仓 = `cnb`） |
| 4 | `cmd_prune()` | 明明 CNB 上还挂着 `feat/release-promote-n8n-2026-09-26`，却报「**无非保护分支可清理**」 | 只枚举 **GitLab 一侧**的 `GET /repository/branches`、也只调 GitLab 删分支 ⇒ AtomGit / CNB **完全不在覆盖面内** ⇒ 「三端 0 残留」这条结论在镜像端**从未被真正校验过**（第 3 条的后果因此长期隐形） | 判据仍取 GitLab 的已合并 MR 历史（唯一保留 `source→target` 权威映射的一端），但**枚举与删除逐端做**：`git ls-remote --heads <remote>` 枚举 + 逐端删（GitLab API / AtomGit·CNB `git push <remote> --delete`），末尾做**终态复核**，仍有残留即 `return 1`（不静默成功） |

**方法论（本条目最大价值）**

- **「写完未跑」≠ 完成**：这三处都是**从未被真正执行过**的代码路径 —— E53/E54 那几轮的真实晋升
  走的是 `wf-15` 与手工 API，`promote` 子命令**一直没被端到端跑过**。⇒ **工具交付的验收判据是
  「一次真实端到端跑通」，不是「代码写完 / `py_compile` 通过 / 人眼读过」。**
- **对「误报式失败」保持怀疑**：`MR 流水线未成功：none` 里的 **`none` 本身就是线索** ——
  status 只可能是 `success / failed / canceled / running / none`，出现 `none` 意味着**压根没匹配到
  流水线**，而不是流水线真的失败。看到 `none` 应立刻回头查「过滤器写错了没」。
- **覆盖面缺口比崩溃更危险**：崩溃会立刻暴露，而「只覆盖一端」的工具会**持续输出正确形状的错误结论**（`prune` 打印「无非保护分支可清理」，看起来完全正常）。⇒ 凡结论里出现「三端 / 全部」这类**全称量词**，实现就必须逐端逐一验证，且**终态复核**（`ls-remote` 逐端）要作为返回值参与成败判定。
- **`warn` 级失败必须追到终态**：CNB 删源失败被降级成 `warn`，于是「三端 0 残留」这条结论
  **在 CNB 侧长期不成立**（本轮复核发现 CNB 上 `docs/…` 与更早一轮的
  `feat/release-promote-n8n-2026-09-26` **都还在**）。⇒ 分支卫生的核对判据必须是
  **三端逐一 `ls-remote` 的可判定终态**，不能只看日志里有没有 `warn`。

**验收取证**（修后重跑 `promote docs/… develop --merge-mode direct --yes`）

- 耗时 **27s**（修复前 10m14s 超时）；流水线识别到 **#235 success**（首次命中正确 ref）。
- 三端建单并合并：GitLab MR **!50** ｜ AtomGit PR **#36** ｜ CNB PR **#36**。
- 三端 `develop` 树全等 **`87ed6cfddec6`**；`test` / `main` 保持 **`9da2e3b2c1`** 未动。
- 三端源分支**全部删除**（CNB 侧为补删）：`git push cnb --delete docs/…` 实测 **rc=0 + `[deleted]`**。
- `prune` 三端覆盖验证（**受控构造**）：把已合并的 `feat/release-promote-n8n-2026-09-26` 只重新推到 **CNB + AtomGit**（GitLab 侧不建）⇒ 新实现正确报「残留于 atomgit,cnb」并两端删净，第二次 dry-run 报「三端均无非保护分支可清理」；结束时三端 `ls-remote` 均 **0 非保护分支**。

**残留**：CNB 上仍留 `feat/release-promote-n8n-2026-09-26`（E53 那轮的漏删，同一根因）⇒
用 `release_promote.py prune --apply` 收口。

### E56 晋升 MR「没有可依赖的合并前 MR 流水线」——原因**不是**目标分支（2026-09-26 八臂探针修正）

> **⚠️ 本条曾在同日早先版本写成「MR 流水线只在 `target=develop` 时创建」。该表述已被同日的
> 八臂受控探针**证伪**，现按「现象 → 探针 → 证伪清单 → 现存边界 → 运维结论」重写。
> **保留这段说明不是留痕癖**：旧表述错在把「观察到的时间相关」当成了「原因」，且样本只覆盖
> `develop→test` / `test→main` 两种形态就下了全称结论。下一个人若再照旧句推演，会得出
> 「只要目标是 test/main 就一定没有流水线」这种**错误且可被一次探针推翻**的判断。**

**现象（今天真实、可复现）**：`develop→test` / `test→main` 的晋升 MR 建出来后，
`GET /merge_requests/:iid/pipelines` 通常**只有一条 `source=push`**（与之同 sha 的源分支推送
流水线被关联进来），`GET /pipelines?ref=refs/merge-requests/<iid>/head` 返回 `[]`。

**八臂受控探针（唯一变量法；每臂都是「建分支 → 推一首带真实改动的提交 → 用同一段脚本建 MR」）**

| # | 源（保护状态） | 目标（保护状态） | 结果 | 证据 |
|---|---|---|---|---|
| 1 | `_probe_mr_dev`（未保护） | develop（受保护） | **有** | `#256 merge_request_event` + `#253 push` |
| 2 | `_probe_mr_test`（未保护） | **test**（受保护） | **有** | `#257` + `#254` |
| 3 | `_probe_mr_main`（未保护） | **main**（受保护） | **有** | `#258` + `#255` |
| 4 | `_probe_mr_prot`（**临时保护=40/40**） | **develop**（受保护） | **有** | `#261`（→ `!64`） |
| 5 | `_probe_mr_prot`（受保护） | `_probe_tgt_open`（未保护） | **有** | `#262`（→ `!65`） |
| 6 | `_probe_src_from_test`（未保护，基线=test） | **test**（受保护） | **有** | `#265 merge_request_event` + `#264 push`（→ `!68`） |
| 7 | **`develop`**（受保护） | test（受保护） | **无** | `!66`；`merge_requests/66/pipelines` 只有 `#250 push` |
| 8 | **`develop`**（受保护） | `_probe_tgt_from_test`（未保护） | **无** | `!67`；只有 `#250 push` |

臂 4（临时保护 `_probe_mr_prot` → develop）与臂 2/3/6 是关键：**目标=test/main 时流水线照样生成**。

**被逐一证伪的假设（每条都有流水线号或 API 返回作反证）**

| 假设 | 判决 | 反证 |
|---|---|---|
| 「target=test/main ⇒ 不生成」（**旧 E56 的主张**） | ❌ 证伪 | 臂 2 `#257`（→test）、臂 3 `#258`（→main）、臂 6 `#265`（→test）全部生成 |
| 「目标分支受保护 ⇒ 不生成」 | ❌ 证伪 | 臂 2/3 目标就是 test/main |
| 「源分支受保护 ⇒ 不生成」 | ❌ 证伪 | 臂 4 源 `_probe_mr_prot` 当时 `protected=True`（`/repository/branches` 实测），仍生成 `#261` |
| 「`protect_merge_request_pipelines=True` ⇒ 不生成」 | ❌ 证伪 | 该设置（`GET /projects/5` 实为 `true`）语义是「**源与目标都是受保护分支**时把 MR 流水线**标记为受保护**／`CI_COMMIT_REF_PROTECTED=true`」（GitLab 17.11 起，见 MR !188008 描述），**不改创建与否**；臂 4 正是双受保护且仍生成 |
| 「保护配置差异」 | ❌ 证伪 | `GET /protected_branches`：`main`/`develop`/`test`/`_probe_mr_prot` **四项配置逐字段一致**（push=40 Maintainers、merge=40、`allow_force_push=false`、`code_owner_approval_required=false`） |
| 「①号 workflow 抑制规则（`$CI_COMMIT_BRANCH && $CI_OPEN_MERGE_REQUESTS → when: never`）误伤」 | ❌ 证伪 | 臂 4/5 共用同一源分支 `_probe_mr_prot` 且**同时开着两个 MR**，两个都生成了（`#261`/`#262`）⇒ 该规则在 MR 流水线语境下未生效 |
| 「源分支 tip 同 sha 已有 push 流水线 ⇒ 不生成」 | ❌ 证伪 | `#253 push _probe_mr_dev sha=01c6e2ef0e` 与 `#256 MR !61 sha=01c6e2ef0e` **同 sha 并存** |
| 「空 diff ⇒ 不生成」 | ⚠️ 部分成立、但不足以解释 | 臂 7/8 与 `!54`（`changes_count=None`）确是空 diff；但 `!45`/`!48`/`!52` 建单时源分支 tip **不是**目标祖先（`changes_count=2/1/2`，develop 于 11:17:07 产生合并提交、test 当时停在 10:46:01 的合并提交）⇒ 有真 diff 也没生成 |
| 「无法显式补建」 | ✅ 成立 | `POST /projects/:id/merge_requests/:iid/pipelines` 在极狐 **19.3.1-jh** 返回 **405**；`POST /projects/5/pipeline` 指定 `ref=refs/merge-requests/{66,68}/head` 均返回 400 `You do not have sufficient permission to run a pipeline on …`（对 66 与 68 **返回一致**，故无鉴别力，仅记下） |

**历史反证（把「一直是这样」也排掉）**：全量核对 `projects/5/pipelines` 共 128 条，其中
`merge_request_event` **48** 条。其中 MR **!1 … !43** 的 `develop→test`（13 条）与 `test→main`
（12 条）**全都有 MR 流水线**（如 `!41` 有 `#217`+`#220`、`!43` 有 `#222`），而**从 `!45` 起这两类
MR 一律没有**（`!45/!46/!48/!49/!52/!53/!56/!57/!59/!60/!66/!67`），`feature→develop` 则始终都有。
⇒ 这不是「平台一直如此」，而是**在 `!43`（09:14 本地）与 `!45`（10:20 本地）之间开始的**行为变化。

**现存边界（可用的、经验性的）**

- **`feature→develop`（本轮全部实现 MR）：MR 流水线一定有**，是可靠的合并前门禁；
- **`develop→test` / `test→main`：不能假定有**。要么没有，要么只有一条与源分支同 sha 的
  `push` 流水线被关联进来（`GET /merge_requests/:iid/pipelines` 里 `source=push`）。**照「没有」设计。**

**机制：未定，且不写猜测。** 已排除上表全部候选；GitLab 官方文档无「源为某类分支即不创建」
的限制条款。**排除法不等于定论**，所以本条只把「现象 + 边界 + 排除项」写成事实。

**⚠️ 尚未排除的唯一混淆项**：臂 7/8 恰好都是**空 diff**（`develop` 的 tip 是 `test` 的祖先，
`git rev-list --count gitlab/test..gitlab/develop` = 0），因此「源=develop」与「空 diff」这两个
因子在本轮探针里**没能分开**。定稿判据 = **下一次 `develop` 真领先 `test` 时的晋升 MR 观测**
（若那时出现 MR 流水线 ⇒ 因子是空 diff，本条的「不能假定有」仍需保留为保守约定）。

**运维结论（与机制无关，直接照做）**

1. **合并前**：在**本机**复跑目标档门禁 —— `python scripts/tools/ci_lint.py --tier test|prod`
   （本轮实测 `test` = PASS 84 / WARN 24 / **FAIL 0**，`prod` = PASS 85 / WARN 24 / **FAIL 0**）；
2. **合并后**：由目标分支自己的 `push` 流水线给出该档**正式 CI 证据**（本轮 `#251 test push` /
   `#252 main push` 均 success）。

⇒ 「每级流水线必过」在这两级上的真实含义 = **「合并前本机同档复跑 + 合并后目标分支 push 流水线」**。
**这条不写清，下一次运维一定会误判成「流水线丢了 / 门禁失效」。**

**工具侧连带结论（架构论据不变，理由更正）**

- `wf-15`「判流水线」节点靠**兜底取 `items[0]`**（找不到 `merge-requests/<iid>/` ref 就退回头提交流水线）
  才能在这两级继续 ⇒ 该兜底是**承重结构，不是可选优化**；理由**不是**「target≠develop」，
  而是**「该项流水线不保证存在」**。
- `release_promote.py` 的 `wait_pipeline()` 原本**没有兜底**（且 ref 比较还写错了，见 E55#2）
  ⇒ py 的 `promote develop test` / `promote test main` 必然空等超时。
  ⇒ 这仍是「**编排大脑必须在 n8n、py 只能做辅助**」的硬证据，但论据要改成：
  **py 的等待语义在这两级上没有「必有之物」可等**。

**方法论（本条最大的收获，比机制本身重要）**

- **样本里的「相关」不是「原因」。** 旧 E56 从「feature→develop 有、develop→test 没有」直接跳到
  「目标分支是因子」，漏掉了「源分支形态」「时间窗」两个未控变量。**凡结论含全称量词
  （「只在/target=X 时」），必须用唯一变量探针验证，不能靠若干历史样本归纳。**
- **探针很便宜。** 本轮 8 臂探针（含临时保护一个分支再恢复）总耗时约 15 分钟，一次周转 ~40 秒；
  比反复读文档、翻日志猜机制便宜得多，而且给出的是**可复现的一手证据**。
- **探针必须回滚。** 本轮探针收尾已核实：关闭 8 个 MR（`!61…!68`）、撤销临时保护
  （`GET /protected_branches` 恢复为恰好 `main`/`develop`/`test`）、三端 `ls-remote` 均 **0**
  探针分支（`_probe_*`）。**探针分支绝不允许留在任何一端的远端。**

#### ★ 定稿补充观测（同日稍后，两次独立正面样本 —— 本条的最终口径看这里）

八臂探针留下的那个混淆项（臂 7/8 恰好都是空 diff）在**真实晋升**里被补上了：

| 观测 | MR | 当时源 vs 目标的真实差异 | 结果 |
|---|---|---|---|
| ① | **`!70`** `develop→test` | `develop` 领先 `test` 3 个文件（树 `b1ddc36baf` vs `0155ce804e`） | **有 MR 流水线** `#269`：`ref=refs/merge-requests/70/head`、`source=merge_request_event`、`name="MR !70  develop → test  [档=test]"`；`merge_requests/70/pipelines` = `#269(mr)` + `#268(push develop)`；工具侧**未触发兜底 WARN**（说明是按 `merge-requests/70/` **精确匹配到**的，不是退回头提交） |
| ② | **`!71`** `test→main` | `test` 领先 `main` 同一批改动 | **有 MR 流水线** `#271`（prod 档）success，同样未触发兜底 |

⇒ **「非空 diff 的晋升 MR 会生成 MR 流水线」已获两次正面实测**；而三个**空 diff** 样本
（`!54`/`!66`/`!67`）一致地**不生成**。但 `!45`/`!48`/`!52` 是「有真 diff 也没有流水线」的历史反例，
**故机制仍未定**（不要为了自圆其说而把空 diff 写成唯一原因）。

⇒ **运维口径由此定稿（比旧版更精确，且不依赖机制）**：

| 情形 | 处置 |
|---|---|
| 晋升 MR **有** MR 流水线 | **必须等它 success 再合并** —— 这是最正确的门禁证据 |
| 晋升 MR **没有** MR 流水线 | **不要重跑、不要当失败**：改由「**合并前**本机同档 `ci_lint.py --tier test\|prod`（FAIL 0） + **合并后**目标分支自己的 `push` 流水线」两级判据兜底 |

一句话：**不要假定它有，但有了就用它。** 这正是 `release_promote.py` / `wf-15` 兜底逻辑的正确形态
（先按 `merge-requests/<iid>/` 精确匹配 → 匹配不到才退回头提交流水线并打 WARN）。

### E57 wf-04 漂移探测的两层缺陷：并行 fan-in 让下游读到残缺数据 + 「SHA 判据」与平台铁律相抵（2026-09-26 实测）

**背景**：E54 残留④记的是「`wf-04` 漂移告警自动关单未生效」。本轮把中间态复核做实后，
发现它不是「关单分支没生效」这么简单，而是**两层叠加**：一层真 bug、一层判据与平台铁律相抵。

#### 第一层（真 bug）：并行 fan-in ⇒ `比对` 被重复执行，下游拿到残缺那次

`项目清单 →（并行）查 GitLab HEAD / 查 Atomgit HEAD / 查 CNB HEAD → 比对 → …`

exec 1734 的节点级 runData（**决定性证据**）：

| 节点 | 运行次数 | 各次产出 |
|---|---|---|
| 查 GitLab / Atomgit / CNB HEAD | 各 1 | 全部 200（遥测与「不可达」无关） |
| **比对** | **3** | run0 `unknown,unknown` / run1 `unknown,unknown` / **run2 `drift,in_sync`（完整）** |
| 查已有告警 / 决定动作 / 要建单? / 要关闭? | 各 3 | 三次 `act` **全为 `none`** |

- `比对` 的代码用 `$('查 X HEAD').all()`，在**自身被某一路触发时**另两路尚未产出 ⇒
  `try/catch` 兜住异常返回 `[]` ⇒ `shaOf(undefined)` ⇒ `{ok:false,status:0}` ⇒
  `unknown`「镜像端不可达 atomgit(http 0)」。
- **HTTP 其实是 200**（探针节点 runData 里 `statusCode:200` + 真实 commit id），
  「http 0」只是**没取到数据时的默认值**——这类「编造的遥测」比报错更误导。
- 下游 `决定动作` 读 `$('比对').all()`，取到的是**残缺那次**（run0）⇒ `drift=[] & unknown=2` ⇒
  两个分支都不满足 ⇒ `act='none'` **恒成立** ⇒ 既不建单也不关单。
- ⚠️ 原代码注释已意识到「中间残缺数据」，并用 `!unknown.length` 兜底防误关告警 ——
  但那条兜底在**残缺数据永远存在**的前提下，把「永不误关」变成了「**永不关**」。

**修法（已部署 + 已实测）**：三路探测先汇入一个 **Merge 节点（`numberInputs: 3`，必给）**
再进 `比对`，Merge 会**等齐所有输入**才放行 ⇒ `比对` 只跑 1 次、数据必然完整。
重跑 exec 1736 实测：`合并三端探测` 1 次、**`比对` 1 次且 verdict = `drift,in_sync`（完整）**。

#### 第二层（判据与铁律相抵）：比 commit SHA，而本平台三端 SHA 必然不同

判据是「三端 commit SHA 相等」，但**平台铁律**规定每级晋升在**三端各自开合并请求** ⇒
各端产自己的 merge commit ⇒ **commit SHA 三端必然不同**，**保真判据是「树一致」**。
实测当前 `main`：`gitlab bce5922d` / `atomgit 0ee219a3` / `cnb eb8e7de0` ——
**三个 SHA 全不同，但三端 tree 全等 `aee1a8e13d3d`** ⇒ 按铁律这叫**一致**，wf-04 却报 `drift`。
⇒ 于是 `devops-infra` 在 wf-04 眼里**永远 drift**，`act='close'` 永远不可达（第二层死锁）。

**三端 tree 可得性实测（决定「能不能直接改比树」）**

| 端 | 端点 | 是否有 tree |
|---|---|---|
| GitLab | `GET /projects/:id/repository/commits/:sha` | ❌ 字段表里**无 `tree_id`** |
| AtomGit | `GET /api/v5/repos/:o/:r/branches/:b` | ❌ commit 字段里**无 tree** |
| CNB | `GET /-/git/branches/:b` | ✅ `commit.commit.tree.sha` = `aee1a8e13d3d`（与宿主侧 `git rev-parse` 一致） |

⇒ **跨端「树一致」比对在 n8n 内不可实现**（只有 1/3 端给得出 tree）。
正确位置是**宿主侧** `scripts/tools/release_promote.py verify`（有真 git，且每次晋升后本就会跑）。

**处置（本轮的边界）**

- 第一层**已修并已部署**（纯 bug 修复，语义不变，可回滚：备份 `.workbuddy/wf04.bak.json`）。
- 第二层是**判据语义的设计决策**，未拍板前**不改**；#63 保留 `open` 并加状态说明
  （保留 open 可让 `act='create'` 不触发 ⇒ **不产生每小时重复建单的刷屏**）。
- 三个候选方案：① 收窄为「镜像端**可达性 + 分支存在性**」（wf 可独立完成，最省）；
  ② 把漂移判定**整体交给宿主侧 `verify`**（最准，但需宿主在场）；
  ③ 用**递归 tree 指纹**近似（`GET /repository/tree?recursive=true` 条目 `(path,type,id)` 有序指纹）——
  可绕开「无 tree_id」，但要三端各写一套分页与字段映射，成本最高。

**方法论增量**

- **「http 0 / status 0」这类默认值不是遥测，是噪音**：凡是「取不到就填 0」的写法，
  都会把「结构没取到」伪装成「对端挂了」。⇒ 取不到应当是**第三种状态**（`unknown` + 明确原因），
  不能与「确实不可达」共用字段。
- **兜底分支会把「bug」升级成「静默的功能丧失」**：原注释里那条 `!unknown.length` 防误关的兜底，
  在残缺数据恒存的前提下把「永不误关」变成了「永不关」。⇒ 兜底条件必须能**被外部条件打破**，
  否则它就是把故障从「偶发」变成「永久」。
- **并行 fan-in + 下游读全量 = 必须显式汇合**：n8n 里凡下游要用「多个上游的全部数据」，
  就必须用 Merge（等齐）或链式串接，不能靠运行次数「最后那次会完整」的竞态假设。

### E58 `release_promote.py` 第五处真 bug：CNB `find_pr` 无条件复用「已合并」的历史 PR ⇒ 镜像端整级**静默未推进**（2026-09-26 实测）

**现象**：`promote develop test` 三端**全部报成功**（`✓ CNB PR #44` → `✓ CNB #44 已合并`），
但收尾树核对显示 **CNB `test` = `0155ce804e`（旧）而 GitLab/AtomGit `test` = `b1ddc36baf`（新）**
⇒ 这一级在镜像端**根本没被推进**（工具以非 0 退出码收尾，属「被抓住的半失败」；
若没人看树，就会当成成功）。

**根因（代码级）**：`CNB.find_pr()` 里有一段「可恢复复用」逻辑，**只看 `mergeable_state == "merged"`，
不看这个历史 PR 是否仍代表源分支的最新内容**：

```python
for p in self.list_prs("all")[:20]:          # ❌ 无条件接受历史已合并 PR
    if ... and p.get("mergeable_state") == "merged":
        return p
```

于是**上一轮**的 `develop→test` 已合并 PR（#44，head `ca230d1e`）被当成「本级 PR 已存在」⇒
工具跳过建单、直接对旧 PR 执行 `merge-pull`（对已合并 PR 是**无害的 no-op**）⇒
`CNB test` 原地不动。`GitLab.find_pr()`（`state=opened`）与 `AtomGit.find_pr()`（`state=open`）
**都只匹配 open**，故无此问题 —— **三端不对称是真实风险来源**。

**修法（幂等复用必须绑定内容判据）**：
- 新增 `CNB._remote_tip(branch)` = `git ls-remote <remote> refs/heads/<branch>` 的 tip sha；
- 已合并 PR **只在其 `head.sha == 源分支当前 tip`** 时才复用，否则返回 `None` ⇒ 正常走新建；
- `CNB.pr_state()` 同步加同一判据（同一类缺陷的另一个入口，它决定「是否已合并」的判定）。
- **验证**：`promote develop test --dry-run` 修复前 CNB 显示「复用 #44」，修复后显示「新建」
  （GitLab/AtomGit 亦为「新建」）。

**收口**：为 CNB 补建 `develop→test` PR **#47** 并合并（走工具自己的同一套路径：
`converge develop test`），三端 `test` 树恢复全等 `b1ddc36baf`。

**方法论**：**幂等 / 可恢复逻辑是「静默未完成」的高发区。** 凡是「找到了就认为已完成」的复用判断，
都必须绑定一个**内容判据**（sha / 树 / 时间）；否则它会把「需要新建」误判成「已完成」，
而且**失败面落在镜像端**——恰恰是最不容易被注意的那一端。
另：`py_compile` 通过、三端都打 ✓，都**不等于**三端状态正确 —— **只有收尾树核对是真判据**
（本条正是被「三端树不一致 ⇒ 非 0 退出」这一条兜住的）。

**同轮另修（假告警，非 bug 但同样耗人）**：合并后「删源核对」**立即**查询会误报
`源分支 xxx 仍在（功能分支应删源）` —— 因为项目开了 `remove_source_branch_after_merge`，
删源由 sidekiq **异步**执行。实测：报完告警后不足一分钟复查，三端 `ls-remote` 均为 0。
现改为「**短轮询等待（6×2.5s）→ 显式补删 → 仍在才告警**」，并在成功时打印
`✓ 源分支 … 已删除（功能分支合并即删源）`。

### E59 CI 失败告警按「项目」去重 ⇒ 新故障被静默吸收进远古旧单（2026-09-26 实测）

**现象**：项目里长期只有**一张** CI 失败告警单 `#62`，标题 `[n8n] CI 失败: iyxsh/devops-infra`，
描述里记的是**远古流水线 #217**（`refs/merge-requests/41/head`，凌晨 03:01 创建）。
此后该项目的**任何**流水线失败都不再产生新单 —— 要么被追加成 #62 的评论，要么干脆没有动作。

**根因（去重键取错了维度）**：两个入口的「查已有单」都是
`state=opened & labels=wb::n8n,wb-type::bug & search='[n8n] CI 失败: <项目>' & in=title`：

| 入口 | 工作流 | 节点 |
|---|---|---|
| 实时（hook） | `wf-02` 事件网关 | 查已有 CI 告警 → 已存在? → 追加评论 / 创建告警 |
| 兜底（轮询 10min） | `wf-12` | 查现有 CI 单 → 已存在告警单? → 投喂事件网关 |

去重键 = **项目名**，与「哪一条流水线」无关 ⇒ **「已经有一张该项目的单」被当成了
「这一条已经报过了」**。这是**漏报**（掩盖真实故障），不是刷屏问题。

**为什么此前没暴露**：告警单长期处于 `opened`（#62 从未关过），于是它成了**永久吸收器**；
而当时的判断口径「按未关闭单据去重」还把这件事解释成了「避免刷屏」。

**修法（去重键改为 `(项目, pipeline_id)`）**：

1. `wf-02`「归一化事件」产出 `alertTitle` =
   `` `[n8n] CI 失败: ${project} (pipeline ${pipelineId})` ``；
   「查已有 CI 告警」的 `search` 与「创建 CI 告警」的 `title` 都改用它；
   描述里加机读块 `<!-- wb-ci: project=… pipeline_id=… ref=… sha=… -->`。
2. `wf-12`「构造合成流水线事件」原来**只取最新一条**（`items[0]`）——在按项目去重时"够用"，
   但去重键变细后，同窗口内的其它失败流水线会被**静默漏报**；改为**逐条投喂**（`items.map`），
   重叠窗口造成的重复投喂由 wf-12 自己的「查现有 CI 单」（同一模板）挡掉。
   ⇒ 两处**必须共用同一标题模板**，只改一处会出现「一边建一边挡」的半死状态。

**验证（三段，全部真跑）**：

| # | 动作 | 期望 | 实测 |
|---|---|---|---|
| A | 合成 pipeline hook `id=999001` | 建单（标题含 `(pipeline 999001)`） | PASS → `#76` |
| B | 合成 pipeline hook `id=999002` | **再建一张** ← 旧逻辑在此失败 | PASS → `#77` |
| C | 重发 `id=999001` | 不新建，命中 A 的单 ⇒ 追加评论 | PASS（`#76` notes 0→1，单数不变） |
| D | 清理 | 删测试单，残留 0 | PASS（HTTP 204 ×2） |

| # | 动作 | 期望 | 实测 |
|---|---|---|---|
| E | 推一条**真实**语法错误到功能分支 `_probe_ci_e59` | CI 失败 + hook 自动建单 | 流水线 `#280`（`lint_syntax` failed）→ 自动建 `#78`「…(pipeline 280)」 |
| F | 删 `#78` 冒充"hook 漏报"，手动跑 `wf-12` | 兜底重新投喂并建单 | exec `2024` → 重建 `#79` |
| G | 再连跑 `wf-12` 两次 | 挡重，不重复建单 | PASS（单数不变，pipeline 280 恒为 1 张） |

**收口**：`#62` 在改造后不再匹配任何查询（其标题不含 pipeline 段）⇒ 成为孤儿单，
加收口注记后**关闭**；探测单 `#78/#79/#76/#77` 全删；探针分支 `_probe_ci_e59` 三端 0 残留。

**方法论**：

- **去重键必须包含实体标识**（流水线 id / MR iid / commit sha），**不能只含类别**（项目、分支名）。
  只含类别的去重键会把"同类的新实体"误判成"已处理"，且**失败模式是静默漏报**。
- **「未关闭单据去重」是双刃剑**：它同时压住了刷屏与漏报；当一个长期 open 的单据成为吸收器时，
  噪声下降是**假象**，代价是真实故障不可见。⇒ 判据要写在**实体**上，不要写在"有没有 open 单"上。
- 两个入口共用同一个去重语义时，**模板必须只有一份**（本处落在标题字符串上）；改一处要立刻
  同步另一处，否则会出现"一边建单、一边挡单"的半死状态。
- 验证这种「漏报类」缺陷，**合成事件（A/B/C）比真实故障更可控**：可精确控制唯一变量；
  但真实链路（E/F/G）仍必须跑一次，因为它验证的是 hook 订阅、凭据、激活状态这些合成事件绕不过去的东西。

---

### E60 「单人时代」的运维结论在多客户端场景下**变成危险建议**；P0 网络可达落地（2026-09-26 实测）

**触发**：用户指出「本地宿主机只是**其中一个**开发环境机，可能还有其他开发者使用别处的机器」。
复盘后平台有 5 处硬伤、2 处**阻断**（`docs/CLIENT-AGNOSTIC-ARCHITECTURE.md`），本轮落地 P0（网络可达）。

#### 教训 1：结论必须带前提

`docs/OPS-GUIDE.md` §3「三条硬规则」第 2 条原文：

> **不要造 `netsh portproxy`**。…当前 `netsh interface portproxy show all` 应**为空**；非空即有人画蛇添足，删掉。

它在**单人**场景完全正确；一旦「别的开发者从别的机器开发」，它会**指导人删掉唯一入口**，
且症状是「局域网全断」而**宿主自己一切正常**。⇒ 已改写为**对照表**：

| 形态 | 判定 |
|---|---|
| `listen=127.0.0.1:P → connect=127.0.0.1:P` | ❌ 自环，转发死循环 |
| `listen=<宿主LAN IP>:P → connect=127.0.0.1:P` | ✅ 外部入站，**多客户端唯一入口** |

#### 教训 2：「在我这台机器上正常」是验证盲区

宿主走 `localhostForwarding`，**根本不经过** portproxy 规则 ⇒ 宿主自测**永远看不出**转发坏没坏。
验证必须**在另一台机器上做**，或至少从 WSL 内用宿主 **LAN IP**（而非 `127.0.0.1`）访问。

#### 教训 3：`.ps1` 必须 UTF-8 **带 BOM**（`.cmd` 反之）

- PowerShell 5.1 读**无 BOM** 的 UTF-8 `.ps1` 时按 ANSI(GBK) 解析 ⇒ **中文提示乱码**。
- `.gitattributes` 钉的是**行尾**（`*.ps1 text eol=crlf`），**不管编码** ⇒ BOM 须另行显式加。
- `.cmd` 反过来：**不能**加 BOM（cmd.exe 会把 BOM 当命令，输出「锘」），且须保持 **ASCII-only**。

#### 落地物

| 文件 | 作用 |
|---|---|
| `wsl2/portproxy-setup.ps1` | 建/查/删 portproxy：幂等 `delete`→`add`；`-Check` 只读且**不需管理员**；`-Remove` 清理 |
| `scripts/tools/client-setup.sh` / `.ps1` | 客户端一行接入（写 hosts **幂等替换旧 IP** + 配 git 凭据助手 + 连通性自检） |
| `docs/CLIENT-SETUP.md` | 接入手册（前置固定 IP / 防火墙 / 故障排查 / 黄金验收） |
| `wsl2/devops-start.cmd` | 末尾接 `-Check` 自检（WARN 时提示管理员补建） |
| `wsl2/devops-stop.cmd` | 说明转发规则**刻意保留**（持久化，重启后复用） |

#### 实测（8 项，全过）

| # | 验证 | 结果 |
|---|---|---|
| 1 | 两个 `.ps1` 的 AST 解析 | SYNTAX OK |
| 2 | `sh -n client-setup.sh` | 通过 |
| 3 | `.ps1` 中文输出 | 正常（BOM 生效；无 BOM 必乱码） |
| 4 | 建立转发 | 5 条规则全 `[add]`，`exitcode=0` |
| 5 | **受控探针**（唯一变量 = 8080 规则） | ON→`200`｜删→`502`｜恢复→`200` ⇒ **因果确立** |
| 6 | 宿主经 LAN IP | `192.168.10.7:8080`→200；`:5678/healthz`→200 |
| 7 | WSL（`172.18.191.222`）经 LAN IP | 8080→200；5678→200 |
| 8 | 强制回滚 | 5 条规则齐全 |

#### 明确边界（别夸大）

- **外部机器验证仍待做**（需第二台机器）；**宿主 IP 仍为 DHCP**（P0.1 未做）。
- Windows 对「发往本机 IP」的流量走 **loopback 捷径**，**可能绕过防火墙入站规则** ⇒
  #5–#7 只证明「**转发有效**」，**不**证明「外来机器可达」。这条边界写进了总纲 §6 P0。

#### 可迁移判据

1. 凡写「不要做 X」，必须同时写「**在什么前提下**」；省略前提的禁令会随前提消失而变成陷阱。
2. 同一命令的「反例」与「正例」**形似**时，文档必须摆成**对照表**，不能一句话概括。
3. 「在我机器上正常」不能作为验证 —— 先问「**这条路径我走得到吗**」。

---

### E61 「服务端闭环」缺失让晋升只能靠客户端脚本；wf-02 扩为 MR 事件网关 + wf-15 两处缺陷（2026-09-26 实测）

**触发**：用户质疑 —— 「feature 分支已推到三端，后续全在服务端，为何三级晋升还在用本地脚本？
应该只完善 n8n 流程，客户端只按结果处理。而且不止 feature 分支，项目里别的分支也应走同一条流程。」

#### 侦察定论（全部实测，非推断）

| # | 发现 | 证据 |
|---|---|---|
| 1 | **同一语义两套实现**：py `release_promote.py full`（本地循环三级）与 `wf-15`（服务端编排）逐节点同构；**生产实际走的是 py** | `cmd_full` 源码：`steps=[(br,'develop'),('develop','test'),('test','main')]` 循环 |
| 2 | **wf-15 从未被触发**：入口是 `POST /webhook/release-promote`，而**没有任何东西去 POST 它**（py 不调它，也无事件路由） | 全仓 grep `release-promote`：只有文档与它自己的 json |
| 3 | **根因写在设计注释里**：wf-02 旧注释「issue/note/**MR**/wiki 由 WorkBuddy 侧 `bridge_cli` 负责，这里显式丢弃」——**把 MR 事件交给客户端工具**，服务端于是永远不知道「有分支要晋升」 | wf-02 旧 `归一化事件` jsCode |
| 4 | **hook 事件订阅不全**：项目 5 的 4 条 hook 里 `merge_requests_events` **全为 false**；`gitlab-event-relay` 只订 pipeline | `GET /projects/5/hooks` |
| 5 | **其余 6 个项目 0 条 hook** | 同上 |
| 6 | **wf-08 的 `wb-approval` 是唯一无鉴权的 webhook**（wf-11/13/14/15 都带 `X-Gitlab-Token`） | 12 个工作流 webhook path 全量扫 |
| 7 | py `http()` 在 `HTTPError` 分支直接 `e.read()`，**读体失败（RST）会让整条晋升以 `ConnectionResetError` 崩栈**，真实 HTTP 码被吞 | `release_promote.py:285` |

> **顺带证伪一条误判**：本轮首跑 `full` 曾报 `403`，一度疑为沙箱/portproxy。
> 受控对照证明**都不是**：从 WSL 与 Windows 两侧分别 POST
> `release-promote`（带鉴权）得 **403 `Authorization data is wrong!`**、
> `wb-approval`（无鉴权）得 **200** —— 403 是 n8n headerAuth 的**正常拒绝形态**，
> 且该次为**一次性瞬态**，重跑全绿。

#### 落地改动

1. **wf-02 = 真正的 GitLab 事件网关**（7 → 10 节点）：新增「判定晋升事件」→「晋升事件?」→「触发 wf-15 晋升」。
   判据（唯一变量 = `object_attributes`）：
   - `merged & target=develop` ⇒ `develop→test`
   - `merged & target=test` ⇒ `test→main`
   - `merged & target=main` ⇒ 不触发（终点）
   - `opened & target=develop & 源∉{develop,test,main}` ⇒ `源→develop`（**任意 feat/fix/docs/hotfix 都走同一条**）
   - 其余（含 wf-15 自建的 `develop→test`/`test→main` 的 opened 事件）⇒ 不触发
   - **用 `state` 而非 `action`**：`state` 是持久状态，`action` 是瞬时动词且跨版本取值不一致。
2. **GitLab hook id=2 增订 `merge_requests_events`**（push / pipeline 保持不变）。
3. **wf-15 两处真缺陷**（37 → 40 节点）：
   - `完成回报` 是**四条路径的汇合点**（成功 / 无审批单 / 流水线超时 / 合并超时），却把
     status **写死 `'done'`** ⇒ **超时失败被伪装成成功**（与 E57 同型）。改为**透传上游 status**。
   - `判定 GitLab MR(定稿)` 在「查不到 opened MR」时**直接 throw**，而「查不到」有**两种成因**：
     已无差异（幂等重跑）vs 建 MR 真失败。新增 `查分支差异`（`GET compare?from=dst&to=src`）
     用**确定判据**分开：`commits` 为空 ⇒ 「已同步」早退（`status=already-synced`）；
     有 commits ⇒ 仍 throw（**不掩盖真故障** —— E57 铁律）。
4. **py `http()` 读体兜底**：非 2xx 的响应体读失败不再崩整条流程，保留 HTTP 码交调用方判定。

#### ★ 本次踩到的新坑：n8n 的 fan-out 不是「追加一个数组」

给「归一化事件」加第二个下游时写成 `connections[node].main.append([target])` —— 结果是
**挂到了输出端口 1**（`main` 是**端口数组**：`main[0]` 才是端口 0 的**目标列表**）。
Code 节点只有端口 0 ⇒ **新分支永不执行**，而 n8n 不报错、webhook 照返 200、
**执行记录里连该节点都不出现**。正确写法：`connections[node].main[0].push(target)`。

#### 实测（受控探针，4/4 否定面通过）

| # | 伪造 MR 事件 | 期望 | 实测「判定晋升事件」输出 |
|---|---|---|---|
| P1 | `state=closed, target=develop` | 不触发 | `shouldPromote=false`｜`why=不触发：state=closed 不适用` |
| P2 | `state=merged, target=main` | 不触发 | `shouldPromote=false`｜`why=不触发：已合并进 main（晋升终点）` |
| P3 | `state=opened, target=develop, src=develop` | 不触发 | `shouldPromote=false`｜`why=不触发：opened 但源 develop 是固定分支（回环保护）` |
| P4 | `state=opened, target=test` | 不触发 | `shouldPromote=false`｜`why=不触发：opened 但 target=test ≠ develop（含 wf-15 自建的下级 MR）` |

**自曝一次**：修 fan-out 之前，探针报的是「判定晋升事件 **(未执行)**」。若当时只验「肯定面」
（期望触发 → 确实触发），这个 bug **必然漏掉**（肯定面本就不触发、看不出异常）。
⇒ **探针必须验否定面，且「没执行」与「判定拒绝」必须能在执行记录里区分**。

#### 新增判据（可迁移）

1. **「服务端可完成」≠「服务端在做」**：能力存在（工作流 active）与能力被调用（有事件源）是两件事，
   检查清单必须分开问 —— 第一句先问「**谁触发它**」。
2. **n8n 的 `connections[node].main` 是「端口数组」**：fan-out 要往**同一个 `main[0]`** 里加；
   `append` 一个新数组等于「挂到下一个端口」= **静默不执行**。
3. **删掉客户端那一半之前，先确认服务端那一半真的在跑**；否则「收敛成单一入口」会变成
   「把唯一能用的入口删掉」。

#### 明确边界（未完成，勿夸大）

- **肯定面（真实事件触发）** 留给真实 MR merged 事件验证，不另造带副作用的探针。
- **仅 `iyxsh/devops-infra` 接了 hook**；其余 6 项目既无 hook 也无 atomgit/cnb 仓库映射
  ⇒ **多仓自动晋升未覆盖**（本次只解决「任意分支」）。
- **wf-08 的 `wb-approval` 仍无鉴权**（与另外 4 个 webhook 不一致）—— 未改：改动会波及 py 的
  现有调用路径，需单独评估。
- **py `full` 暂未删除**（对应总纲 P2.4）：先把服务端跑通，再删客户端写路径。

### E62 「级联顺序闸」用 n8n workflow staticData 做跨执行协调 —— 不可靠，移除（2026-09-26 实测）

**触发**：用户结构性洞察 —— 「三端可以并行，但只有 GitLab 端有合并流水线，另外两端没有，
n8n 流程可能有问题。」结合 #2349/#2369 的实测异常展开排查。

#### 先修的两处真缺陷（均为实测，非推断）

| # | 缺陷 | 证据 |
|---|---|---|
| 1 | **`直接合并 GitLab MR` 合并失败被 `onError: continueRegularOutput` 吞掉** ⇒ 失败被伪装成 success + 退化成长轮询（#2325 空转 7 分钟无日志） | n8n-core `workflow-execute.js` 源码：`continueRegularOutput` 对普通节点走 `nodeSuccessData = executionData.data.main[0]`（失败通常空数组 ⇒ 0 个 item ⇒ 下游静默死分支，且执行态仍可能 success）；真实错误只落 `runData[node].error`，而 `完成回报` 是终端节点无外发 ⇒ **失败只能靠执行状态可见** |
| 2 | **极狐 GitLab 19.3.1-jh 的 `PUT /merge_requests/:iid/merge` 强制要求 `sha`**，缺失直接 `400 "SHA must be provided when merging"` | #2349 真实错误体 `messages: 400 - "{\"message\":\"SHA must be provided when merging\"}"`；同款 body + 错 sha 独立探针返 `409 SHA does not match HEAD` ⇒ 端点/鉴权/body 正确；wf-13 早已带 `sha`（`查 MR` GET → `合并 MR` 用 `$json.sha`），py `release_promote.py:412` 亦「先 GET 拿 sha 再带 sha 提交」，唯 wf-15 漏了 |

#### 级联顺序闸根因（承重结论）

为「让上一级镜像端先于下一级收敛」，曾用 workflow `staticData` 跨执行协调：
- 上一级 `标记镜像已收敛` 写 `wf15_mirrors_done:<dst>`；
- 下一级 `等上级镜像收敛` 读它，没读到就 10s 轮询等待（30 次超时窗 ≈ 5 分钟）。

**实测两个致命缺陷**（DB 取证 `workflow_entity.staticData`）：

1. **读取陈旧**：执行启动时一次性把 `staticData` 快照进内存。级联由 GitLab merge 事件即时触发，
   下一级（#2369，07:39:15）启动时上一级（#2361）尚未写 `:test`（它要等自己镜像合并完，≈07:39:18
   才写）。⇒ #2369 内存副本永远缺 `:test`，死循环到超时。
2. **写入互踩（clobber）**：n8n 每个执行结束时把**自身内存副本整列覆盖写回** `staticData` 列。
   #2369（快照无 `:test`）在 07:44:46 结束时，把它那份「无 `:test`」的副本覆盖回写，
   **把 #2361 刚写的 `:test` 踩掉了**。⇒ 当前 DB 的 `wf15MirrorGate` 只剩 `:develop` 与 `:main`，无 `:test`。

**对称证伪**：`#2361`/`#2369` 最终都 `success`，三端 `develop`/`test`/`main` 树逐级全等
（`50697fb1…`）—— 证明「每级无条件合并自己镜像端、级联闸要防的「上一级 no-op」场景在新设计下
**根本不存在**（每级合并不同的 src→dst 分支对）。级联闸是**净负资产**：正常情况也必然拖满 5 分钟超时，
且建立在不可靠原语上。

#### 落地改动

1. **`直接合并 GitLab MR`**：去掉 `onError`（失败以执行态 `error` 可见，E57/E58 铁律）；
   补 `contentType=json`、重试 3×10s；`判合并态` 超时 180→6 次、`等上级镜像收敛` 窗 60→30 次
   （均属旧闸，后随闸门一并删除）。
2. **合并节点统一带 `sha`**（与 wf-13 / py 同款）：`判定 GitLab MR(定稿)` 透传 `gitlabMrSha`，
   `直接合并 GitLab MR` 的 body 用 `sha={{ $('判定 GitLab MR(定稿)').first().json.gitlabMrSha }}`。
3. **移除级联顺序闸**（4 节点）：`等上级镜像收敛`/`上级已收敛?`/`等待(上级收敛)`/`标记镜像已收敛`，
   归一化参数直连查 GitLab MR、镜像汇合直连收尾标记；`完成回报` 改报 `cascadeGate=removed`。
4. **五道静态护栏固化**（wb-validate2.py）：① IF 判据极性（字段自带语义 + port0=前进）② 多入边节点
   禁用隐式 `$json` ③ `$()` 引用支配性 ④ `onError=continueRegularOutput` 合并类节点禁止（带理由白名单）
   ⑤ **GitLab 合并节点必须带 `sha`**（扫全仓 wf-*.json，防同类回归）。

#### 新增判据（可迁移）

1. **「只有一端有门禁」⇒ 该端必须是闸门**：本平台只有 GitLab 跑合并流水线 ⇒ **GitLab 先合**
   （其 merge 事件触发下一级），镜像端后合。这是顺序的唯一正确依据，不是「谁方便」。
2. **n8n workflow `staticData` 不能做跨执行协调**：它是「启动快照 + 结束整列覆盖写回」，并发/级联
   执行会陈旧 + 互踩。需要跨执行共享状态 ⇒ 用外部可原子读写的真源（DB 行 / 文件 append / GitLab 标签），
   或直接从真实副作用（三端分支树）反推，不要依赖内存快照。
3. **`onError=continueRegularOutput` 对「合并」这类承重节点是陷阱**：把真失败伪装成 success +
   静默长轮询，违反「失败必须可见」（E58）。承重合并节点要么让失败冒泡（执行态 error），要么显式外发回报。

#### 明确边界（未完成，勿夸大）

- 整条链 `feat→develop→test→main` 三端树逐级一致已达成（本轮 #2349→#2361→#2369 实测）；
  级联闸移除后的新版本（48 节点）E2E 仍在跑（见监控），重点验证「不再有 5 分钟超时」。
- **仅 `iyxsh/devops-infra` 生效**；wf-08 `wb-approval` 仍无鉴权；py `full` 删除（P2.4）挂账。

### E63 wf-04 四重复合缺陷：Code 沙箱禁 require + Merge(append) 逐到达透传 + AtomGit commit 形态 + 树指纹全局混拼（2026-09-27 实测）

#### 现象

- 执行 2701（02:04Z）`比对` 节点报 `WrappedExecutionError: Module 'crypto' is disallowed [line 5]`，状态 error——上一轮 2608（01:01Z）还 success。
- 摘掉 crypto 后（2705）执行 success，但判定恒 `unknown`（reach 全 False）；继续深挖发现中间轮还会产出**假 drift**。

#### 四重根因（逐一定性）

1. **Code 沙箱禁 `require`**：n8n 2.x Code 节点沙箱禁止 require 原生模块（含 `crypto`）。E57 引入的指纹计算用了它，n8n 重启后沙箱收紧即爆。
   修：纯 JS 数组直比 + FNV-1a 展示哈希（判定不依赖哈希，哈希只给人看）。
2. **Merge(append) 是「逐到达透传」不是「等齐再发」**（本版本 n8n 2.39.6 实测，与直觉相反）：
   `比对` 7 条入线（先直连后改经 Merge）都会让节点执行 7 次，每次只看到已到达分支的数据。
   E62 的「fan-in 必须显式 Merge」在**语义上**仍对（图上表达汇合），但**不能假设 Merge 输出时所有上游已执行**。
   修：`比对` 顶部加**完整性守卫**——7 个上游节点任一 item 数不足清单数即 `return []`；
   仅最后一轮（全数据）产出判定，下游 `查已有告警/决定动作/创建漂移告警` 从 7 次降到**恰好 1 次**。
3. **AtomGit branches API 的 `commit` 是字符串**（GitLab 是对象 `{id,...}`）：`commit.id` 对字符串取值恒 undefined ⇒
   `atReach` 恒 False、树 URL `git/trees/undefined`。修：`commitId()` 双形态兼容（比对代码 + 两个树节点 URL 表达式）。
4. **树指纹按项目逐位配对**：原 `treeOf` 把两项目树**全局拼接**，而 AstrologAsStar 无 AtomGit 镜像 ⇒
   `glRows`（2 项目）与 `atRows`（1 项目）长度永不相等 ⇒ **永久误报 drift**。修：第 i 项目取各树节点第 i 项（HTTP 节点保序）。

#### 事故链（证据）

- 2718 一轮内自愈循环：run[4]（部分数据）误判 drift ⇒ 建**假告警** issue iid=92（树指纹 `678c750634f0` vs `ea80f8211aeb`）；
  run[6]（全数据）判 in_sync ⇒ `要关闭?` 命中 ⇒ 自动评论「三端镜像已同步」并关闭（02:33:19 建 → 02:33:23 关，同轮 4 秒）。
  自愈兜底有效，但噪音单不应产生 ⇒ 守卫根治。
- 终验 2729：比对 7 轮仅第 7 轮非空；devops-infra `in_sync`（三端全可达）、AstrologAsStar `in_sync`（gl+cnb 可达）；
  下游各节点恰好 1 次，创建告警 0 次。

#### 新增判据（可迁移）

1. **n8n Code 节点 = 无 require 沙箱**：凡「标准库里顺手 require」的写法一律改纯 JS；判定逻辑不得依赖展示哈希。
2. **Merge(append) 只保证「汇入」，不保证「等齐」**：下游若引用 `$(其它分支)`，必须自带完整性守卫
   （item 数 ≥ 期望数，不足即返回空），否则中间轮产出的是噪音判定，且会真实触发建单等副作用。
3. **同一字段在不同 git 服务 API 里形态可能不同**（commit 对象 vs SHA 字符串）：跨端取值先做形态归一。
4. **多项目工作流的聚合判定必须逐位对齐项目**，不得全局拼接——镜像矩阵不完备（有的项目缺某端）时全局比对必然误报。
5. **排查路径模板**：v1 API `executions?includeData=true` 拿 runData ⇒ 看「节点执行次数」与「每次输出」⇒
   执行次数 ≠ 1 就是图结构问题（fan-in/守卫），输出内容错才是代码问题。

#### 续（同日）：wf-15 镜像段同型爆炸 + 三端收敛恢复

- **事故**：push 功能分支后 wf-15 三次执行全 error——`开 AtomGit PR` 时镜像端源分支尚不存在
  （shallow clone 推送被拒 `shallow update not allowed`，unshallow 晚了 ~1 分钟）⇒ 4xx 走 continueErrorOutput
  ⇒ **error 端口悬空** ⇒ `查/判定 AtomGit PR` 整链不跑 ⇒ `AG 合并?` 严格引用 `$('判定 AtomGit PR')` 爆炸
  （E57#8「末节点引用被跳过节点」同型）。GitLab 段已照常完成三级合并（svc-release），镜像端三级全落后。
- **修复**：`AG 合并?`/`CNB 合并?` 的 leftValue 加 `isExecuted` 守卫——
  `{{ $('判定 X').isExecuted ? $('判定 X').first().json.xxxOutcome : 'failed' }}`，
  未执行 ⇒ `failed` ⇒ 走 port0 进镜像汇合，完成回报显式报失败（E58 失败可见，不再爆炸）。
- **恢复（用 release_promote.py 平台类幂等补建镜像 PR）**：AtomGit #83/#84/#85、CNB #78(wf-15 遗留)/#79/#80
  建并合，三端 develop/test/main 树全等 `18465525f1`。
- **新判据**：
  1. `continueErrorOutput` 的 error 输出端口**必须显式接线**（或下游全部引用加 `isExecuted` 守卫），
     悬空 = 分支静默死亡 + 下游严格引用爆炸——「错误可见」要求错误落到**可观察的路径**上。
  2. `pr_state(src,dst)` 查到 merged PR ≠ 本内容已合（陈旧 PR 误判跳过，E58 同型）——
     幂等判据必须用**内容指纹**（树 SHA）而非 (src,dst) 存在性。
  3. 恢复半完成态的标准动作：py 工具平台类幂等补建镜像 PR + merge + 树指纹逐环验证；
     wf-15 的「已同步早退」只对 GitLab 段生效，镜像段靠内容判据自证。
  4. 本版 n8n 的 Merge(append) **从不阻塞**：逐到达即透传 ⇒ 「上游失败 ⇒ Merge 缺输入」不会卡死整轮，
     但意味着 Merge 后的节点可能在只有部分输入时就执行——一切 `$('x')` 跨分支引用都须守卫。

#### 续 2（同日）：wf-15 双触发噪音真因 = 判定节点菱形 + Merge 到达时序抖动 ⇒ 405 假事故

- **现象**：真实晋升（`d8289f0d`，三端树收敛 `1de5429b67`）**实际全部成功**（svc-release 合并、流水线全绿），
  但 tier-2/3 的 wf-15 执行标 **error**：`直接合并 GitLab MR` 405 "Method not allowed"；
  且闭环之外多出冗余 MR `!110/!111`（空 diff，已手工关闭）。
- **侦察**：读 2783 runData——`判定 GitLab MR`=2、`开 GitLab MR`=2、`已同步?`=2、`三端就绪`=2、
  `直接合并 GitLab MR`=2（run0=merged 成功，run1=405）⇒ **重复执行级联**，而触发只有 1 次。
  对照 2772（tier-1 success）：`三端就绪` 竟是 **1 次跑 3 items（批量聚合）** ⇒ Merge 行为**随到达时序抖动**。
- **第一因（图结构缺陷）——判定节点菱形**：
  `归一化参数 → 查GitLabMR(复用/新建) → 判定 GitLab MR` 与
  `归一化参数 → 查源分支HEAD → 判定 GitLab MR` 两条入线**都会到达** ⇒ 判定跑 2 次 ⇒ 整链复制。
  判定节点本用 `$('查源分支HEAD')` 跨节点引用取数（n8n 引用**不需要入线**），该线纯属历史遗留。
- **第二因（平台行为）**：Merge(append) 对「已发射过的端口组」的后续到达按透传处理；
  首轮若三路凑巧同 tick 到达则批量聚合（2772 形态），否则逐到达（2783 形态）——**时序抖动，不可依赖**。
- **修复（双修）**：
  1. 拆菱形改**链式串接**：`归一化参数 → 查GitLabMR → 查源分支HEAD → 判定 GitLab MR` 单链；
     `查源分支HEAD` 的 URL 由 `{{ $json.src }}` 改 `{{ $('归一化参数').first().json.src }}`（脱离输入 item 依赖）。
  2. 新增 **`合并放行闸门`**（Code，计数放行）：`$getWorkflowStaticData('global')` 按 `$execution.id`
     累计到达 item 数，`<3` 吞掉（未集齐 GitLab 流水线 + AtomGit + CNB）、`=3` 放行一次、
     之后到达一律吞掉——同时兼容「逐到达」与「批量聚合」两种 Merge 形态，替代对 Merge 语义的信任。
- **验证**：冗余触发冒烟（`src=develop&dst=test` 已收敛）——判定链全单跑 + `already-synced` 幂等早退 + success；
  修复自身随后经真实三级晋升 E2E（闸门在全量路径上被真实执行）。
- **新判据**：
  1. **菱形检测**：节点有多条入线且一条 source 是另一条 source 的上游 ⇒ 必双跑；跨节点 `$('x')` 引用
     不需要连线，为「保证取数」而连的线在本版 n8n 全是**双跑倍增器**。
  2. **fan-in 计数放行**：凡「多条入线汇聚后触发副作用」的节点，前置一个按 item 计数的闸门
     （`staticData[$execution.id]` 累计，集齐放行一次），不信任 Merge 的聚合语义。
  3. **执行 status=error ≠ 业务失败**：2783 的合并实际成功（run0 state=merged）、树已收敛；
     判据永远落地面真值（树指纹 / MR merged_by），error 只作为「有噪音要查」的信号。
  4. Merge 行为**随到达时序抖动**（批量 vs 逐到达）：同图不同执行可能走出不同形态——
     一切「在同一执行里多跑一次会出错」的节点都必须自带幂等/单次性防护。

#### 续 3（同日）：创建节点 error 端口补线 + 修复内容真实晋升全绿

- **补线**：`开 GitLab MR`/`开 AtomGit PR`/`开 CNB PR` 三节点的 error 端口（continueErrorOutput 的 main[1]）
  全部接到各自查询节点——409「Another open merge request already exists」携带的是**可复用信号**，
  汇入 state=all 查询后由三态判定自愈（复用已开 PR→合并）或显式报失败。
- **实战验证**：tier-2 首跑时 AtomGit 409（陈旧 open PR `!89` 遗留）⇒ 车道死 ⇒ 闸门等不齐 ⇒ 安静结束
  （此时 status 仍是 success——**「成功但没做完」是第三种静默失败形态**）；补线重触发后：
  复用 ！113（GitLab）、自愈合并 ！89（AtomGit）、复用 ！85（CNB），tier-3 自动级联。
- **终态**：`22783f8` 三级晋升 ！112/！113/！114 全部 svc-release 合并、**零冗余 MR**（对比修复前每轮 ！110/！111 噪音）、
  三端树 `9fa532dbd6` 全等、流水线 #350/#351/#352 全绿、功能分支三端删净。
- **新判据**：5. **创建节点的 error 端口不是「报错通道」而是「状态机入口」**——409/already-exists 类错误
  汇入查询节点后由幂等判定消化，比「报错即死」更符合收敛语义；「status=success 但车道静默死亡」
  是第三种静默失败（继「图构建期失败」「逻辑失败」之后），排查要看 runData 节点到达数而非 status。


### E64 多仓晋升启用：hook 映射 + 镜像补全 + 多仓映射表（2026-09-27）

**背景**：审计项 #5——自动晋升仅 `iyxsh/devops-infra` 接了 hook，其余 6 仓是盲区。启用后任意仓
push/MR 事件经 wf-02 → wf-15 全自动三级晋升。

**现状矩阵（启用前，退出码判据实测）**：

| 仓库 | GitLab | AtomGit(aohke) | CNB(iyxsh) |
|---|---|---|---|
| devops-infra | 全套+保护 | ✓ | ✓ |
| AstrologAsStar | 全套+保护 | ✗ 缺仓 | 全套 |
| swisseph/ZM/AutoCADAI | 仅 master | ZM✓其余缺仓 | 仅 master |
| ZSK | 仅 main | 仅 main | 仅 main |
| ci-images | 仅 main | ✗ 缺仓 | ✗ 缺仓 |

**落地动作**：
1. **GitLab 补建固定分支+保护**：swisseph/ZM/AutoCADAI 建 develop/test/main（自 master tip）、
   ZSK/ci-images 建 develop/test（自 main tip）；全部落 push=40/merge=40 保护（与 AAS 参照一致）。
2. **镜像补全**：CNB ZM/AutoCADAI/swisseph（自 master）与 ZSK（自 main）经 CLI `git create-branch`
   补 11 分支；AtomGit ZM/ZSK bare-push 补齐；**AtomGit 新建 4 仓**（AAS/swisseph/AutoCADAI/ci-images，
   V5 `POST /user/repos`）并全量推镜像（`refs/heads/*`+`refs/tags/*`，50s）。
3. **wf-15 多仓映射表**：`归一化参数` 增加 `REPO_MAP`（gitlabPath → {gitlabProjectId, atomgitRepo,
   cnbRepo}），未知仓 **throw 显式报错**（禁静默回退默认仓）；13 处 `__GITLAB_PROJECT_ID__`
   部署占位符改为 12 个表达式 `{{ $('归一化参数').first().json.gitlabProjectId }}`（多仓本质阻塞点）。
4. **svc-dev 跨仓成员资格**：wf-15 GitLab 车道用 `GitLab PAT dev (n8n)`（svc-dev），对无成员资格的
   私有仓 GitLab 返回 **404 Project Not Found**（不是 401！）；补 Developer(30) × 6 仓（AAS 原有）。
5. **六仓接入 event-relay hook**（push+MR+pipeline），hook 投递经 `_smoke-hook` 草稿分支实测：
   wf-02 正确收到 ci-images 事件、project 提取正确、按草稿规则跳过。

**坑与判据**：
1. **存在性判据必须用退出码**：`git ls-remote URL 2>&1 | wc -l` 会把 `remote: Repository Not Found.`
   的 stderr 行计入 ⇒ 误判「存在」。正确形态：`git ls-remote ... >/dev/null 2>&1 && echo 存在`。
2. **CNB 仓库创建无开放 API**（POST /user/repos 与 POST /{repo} 均 404）⇒ `iyxsh/ci-images`
   需 web 端手工建仓（挂账）。
3. **CNB 建分支走 CLI `git create-branch --repo --name --start-point`**（HTTP body 字段名
   branch/branch_name 均报 `branch is required`）；AtomGit 走 bare-push 最稳。
4. **GitLab 对「无成员资格的私有仓」返回 404 而非 403**——多仓 404 先查成员资格再查路径。
5. GitLab 批量建仓/推镜像后**瞬时抖动**（HTTP 000 超时但服务端已执行，DELETE 重试得 404 即证据）：
   批量操作后对 000/超时先重试再下结论。
6. WF 冒烟副作用治理：对非 devops-infra 冒烟会真开 MR ⇒ 用 `_` 草稿分支验 hook 投递（零晋升）、
   冗余触发验映射（幂等早退），MR 面事后核查并关闭。

**挂账**：CNB 建 `iyxsh/ci-images`（web 手工）；AtomGit AAS/swisseph/AutoCADAI/ci-images 的
CNB 侧无变化（本来就有仓）；镜像端分支保护未逐仓落地（gitlab 已落）；各仓 CI 档位对 develop/test/main
的门禁覆盖未审计（首次真实晋升时暴露）。

### E65 无线跨频段「新建 TCP」被网关丢弃：ping 通 ≠ TCP 通（2026-09-28 实测）

**现象**：宿主 Windows 连 **CMCC-RCf7_5G（5GHz）**，FreeBSD 连 **CMCC-RCf7（2.4GHz, ch1）**，
ICMP/ARP 全通但任何「新建 TCP」（22/80）从宿主侧 12s 超时。

**双侧受控取证**：宿主 `pktmon` 见 Windows 确发 SYN（dst MAC 正是 FreeBSD wlan0 `5c:93:a2:ba:28:15`，重传 27 次）；
FreeBSD `tcpdump -i wlan0` **一条 SYN 都没收到** ⇒ 丢点在网关的跨频段隔离，不在两端主机。

**硬件死结**：FreeBSD 无线 NIC = Atheros AR9565，**2.4GHz-only**（`dmesg: 5GHz radio: 0x0000`；
`ifconfig wlan0 list chan` 仅 1–13；扫描零个 5G AP）⇒ 永远进不了宿主的 5G SSID。
出路：①宿主改连 2.4G ②FreeBSD 走有线 ③网关关「AP 隔离/无线客户端隔离」④换 5GHz USB 网卡。

**★ 判据**：`ping` 通 **绝不** 等价 TCP 通；该机默认路由与 `192.168.10.0/24` 子网路由都走 wlan0（WiFi 优先），
re0 有 IP `192.168.10.10` 但**无子网路由**（双网卡同网段只剩一条 subnet route）；
实测只有有线 `.10` 的 22/80 可用（1–3ms）。收尾用 `rc.local` 把 default + 子网路由都挂 re0（有线优先）。

### E66 FreeBSD 主机立为主：root 口令对齐（方向＝主对齐备）+ 资产编译 NO_MINIFY 正解（2026-09-28 实测）

**主备对齐**：主机 FreeBSD GitLab root 口令对齐备机（`<GITLAB_ROOT_PW>`，见 `.secrets/` 凭据保险箱，本文不落明文）（**备机零改动**）。
备机账号体系 = **仅 root**（`iyxsh` 是 group id=2，非用户）；对齐即 root 一个。
主机登录址 `192.168.10.10`（有线优先）。登录验证法：`curl -c/-b` 先取 `authenticity_token` 再 POST
`/users/sign_in` ⇒ **302**；直接 POST 无 token 得 **422**（是 CSRF 拦截，非口令错）。

**★ 资产两段论（最易误判）**：`sprockets` 与 `webpack` **分开判**。`.sprockets-manifest-*.json` 存在 **≠** 可用；
还须 `public/assets/webpack/{manifest.json,vue3_migration.json}` 在，否则 `/users/sign_in` **500**
（`Gitlab::Vue3Migration::ManifestLoadError`）。

**★ 低配编译正解 = `NO_MINIFY=true`**（`config/webpack.config.js` 的 `minimize: IS_PRODUCTION && !NO_MINIFY`）
⇒ 关掉 terser ⇒ 不再派生 worker-farm 子进程。terser 默认 `parallel=CPU−1`，8GB 机器上主进程 + 3 worker
各自持 2–4GB 堆**必爆**；**堆参数堆到 8192+swap 是打错方向（实测 4 次全败）**。
配 `NO_SOURCEMAPS/NO_COMPRESSION` + heap 6144 + 停 PG/redis，约 6 分钟成。
`WEBPACK_COMPILE_CONCURRENCY=1` 只限顶层并行，**不限 terser 的 worker-farm**。

**root 权限范式**：在此机执行一律 `doas -u` 非 `su`；以 `doas -u git` 跑 rails runner 必须把 `.rb` 与口令文件
临时放 `/usr/local/www/gitlab/tmp/` 并 `chown git`，**用后即删**（`/root` 是 700，git 用户读不到）。

### E67 备机→主机 7 项目全量迁移完成 + gitlab.local 单域名故障转移访问层（2026-09-28 实测）

**终态**：备机(WSL2 19.3.1-jh.0, localhost:8080) → 主机(FreeBSD 19.4.1, 192.168.10.10)，
7/7 项目（AAS/swisseph/ZM/AutoCADAI/devops-infra/ZSK/ci-images）Project Export/Import 全部导入成功
（目标 ≥ 源，兼容性成立；方向定为备→主 ⇒ 备机无需升级）。工具 `.workbuddy/tmp/migrate_v2.py`，
导出 tarball 留存 `.workbuddy/tmp/migration/`。详 `docs/FREEBSD-PRIMARY-MIGRATION-PLAN.md` §十。

**★ 判据与坑**：
1. **主端 `import_sources` 默认空数组** ⇒ 导入直接 **403**；须 `PUT /api/v4/application/settings`
   设 `{"import_sources":["gitlab_project"]}`。
2. **Project Import 是管理类端点，PAT 须含 `admin_mode` scope**（仅 `api` 也 403）。
   GitLab 19 默认禁 API 密码认证 ⇒ 一切 API 走 PAT。两端 PAT 存 `migration_secrets.json`。
3. **FreeBSD 原生安装无 `gitlab-rails`**：签 PAT 走 `doas -u git env BUNDLE_GEMFILE=/usr/local/www/gitlab/Gemfile
   ... bundle exec rails runner -e production /tmp/x.rb`（备机 omnibus 才有 `docker exec gitlab gitlab-rails`）。
4. **urllib multipart 上传 ~13MB tarball 会 hang**（进程不死）⇒ 上传改 **curl 子进程**；
   导出首轮 `none` ≠ 失败（进行中），`none/failed` 之外均继续轮询。
5. **WSL relay**：`wsl.exe --exec /usr/bin/bash` 被 relay 换成 Windows PortableGit bash ⇒ 失败；
   正确形态 `wsl.exe -d Ubuntu -u root -- sh -c "..."`。
6. **PowerShell 5.1**：无 BOM `.ps1` 含中文注释按 GBK 误解码 ⇒ 解析崩；`.ps1` 须 ASCII-only（或 UTF-8 BOM）。

**访问层**（`wsl2/gitlab-failover.ps1`，域名 `gitlab.local` 不变）：
`primary`＝hosts→192.168.10.10 直连 :80（常态）；`standby`＝hosts→127.0.0.1 + portproxy 0.0.0.0:80→127.0.0.1:8080
（先 `devops-start.cmd` 拉起备机）；`auto`＝探活自动切；`status/off`。
**只删自身 :80 规则绝不 `portproxy reset`**（保护 WSL2 栈 8080/8929/5050/5678/8091 规则）。
健康判据＝`http_code != 000` 即 UP（302/401/404 均算在线；主端 `/-/health` 从 Windows 返回 404 是
external_url/Host 头差异非故障）。`kill` 在 Git Bash 下被路径化 ⇒ 用 PowerShell `Stop-Process -Id`。

**剩余开放项**：P4 Runner executor 改造（docker→shell/custom）、P5–P8（registry/n8n/同步链/演练）、
备机降级冷备（单写者收敛）。

### E68 isolated-vm FreeBSD 定论 + n8n 主机修复闭环（2026-09-28 傍晚）

**用户决策规则**：isolated-vm 不改源码即可正常运行 ⇒ 不需要 GitLab fork 仓；只有改造适配需要改代码才保留。

**源码分析定论**：isolated-vm 7.0.1 平台守卫全查——`suspend.h` 缺 `__FreeBSD__` 分支但 `#else` 为空操作
（仅 catastrophic 线程挂起路径，不影响正常执行）；`environment.cc` GetStackBase 已有 `__FreeBSD__` 分支用
`pthread_attr_get_np`（上游已适配）；其余（platform_delegate/run_with_timeout/executor/scheduler）平台无关。
CI 曾实证：pipeline 400（FreeBSD shell runner 编译+冒烟全绿，runner 报 arch=amd64 os=freebsd）。

**决定性实证**：n8n 自带 isolated-vm 7.0.1 直接 `node-gyp rebuild`（Node 24.21.0，node-gyp v13，
`doas -n node-gyp` 以 root 写 build/Release）→ **零源码改动编译成功**（isolated_vm.node 17.6MB，
仅 -Wfinal-dtor-non-final-class 良性警告）；冒烟 Isolate/createContextSync/evalSync/compileScriptSync 全过。

**★ "IsolatePool failed to create any bridges" 真因**＝n8n 自带的 isolated-vm **从未编译**
（全系统无任何 .node 二进制），**非 C++ 不兼容**。编译后 `Registered runner "JS Task Runner"` 即成功。

**n8n 主机启动三关**：
1. 缺 SQLite ⇒ 正解不是 `npm i sqlite3`，用主机 PG18（n8n 库已预置存在：13 工作流/8 凭据）。
2. `Deployment key 'signing.hmac' cannot be read` ⇒ 手动启动自动生成了**新**加密钥；原始钥在
   `/usr/local/etc/n8n.env`（rc.d env 文件）。**必须走 service 启动**，不要手动裸跑。
3. rc.d 正式运行：`sysrc n8n_enable=YES`、daemon(8) `-u n8n` 监管、env=/usr/local/etc/n8n.env、
   日志 /var/log/n8n.log。终态：Editor accessible、healthz 200、:5678 监听、status 正确。

**rc.d status 误报坑**：`command=/usr/sbin/daemon` 但 pidfile 指向 node 子进程 ⇒ status 按 procname
匹配不上报 "not running"；补 `procname="/usr/local/bin/node"` 修复。

**本次踩坑（自记）**：
- SSH 必须 `iyxsh`（00-bootstrap：PermitRootLogin no + authorized_keys 在 iyxsh 名下）；
  `_ssh.py` 默认 host 已由 192.168.10.9 修正为 192.168.10.10。
- 手动试跑曾误 `ALTER ROLE n8n` 改口令 ⇒ 已恢复 env 原值；误生成的 `/home/iyxsh/.n8n/config` 已删。
- 主机无 `/usr/local/etc/doas.conf` 但 `doas -n` 免密可 root；`setsid` 不在 doas PATH ⇒
  长任务用 `nohup ... & ` 分离 + 轮询日志文件。
- GitLab 删项目 = HTTP 202 + 项目改名 `*_deletion_scheduled-<id>`，宽限期后自动清除。

**仓库处置**：`iyxsh/isolated-vm-freebsd`（id=8）已按用户规则删除（deletion_scheduled）。
#527（Runner+CI 流水线验证）关闭；**#528（主机 Container Registry + 备机镜像迁移）待做**。

### E69 n8n 主机/备机服务引用对齐（主备匹配，2026-09-29）

**用户强约束（本轮）**：主机 n8n 只引用主机服务，备机 n8n 只引用备机服务，**禁止交叉接线**。

**根因**：主机 n8n（13 工作流 / 8 凭据）是从 WSL2 备机 dump **整体克隆导入**的，导入后未改写服务地址 ——
全部 13 个工作流仍引用 `gitlab.local:8080`（备机端口）与 `n8n.local`（歧义）。主机 GitLab 实际在 :80、
n8n 在 :5678、Registry 在 :5050，属典型「同构克隆未改址」导致的交叉接线。

**审计（实测）**：
- 主机：13/13 工作流含 `gitlab.local`/`n8n.local`；改写后 `192.168.10.10` 引用共 **144 处**，stale 0。
- 备机：审计快照 13/13，**0 处**引用主机 IP（对备机 `gitlab.local:8080` 本就正确），不交叉。

**★ n8n REST API 关键约束（本轮踩坑，可复用）**：
1. `PUT /rest/workflows/:id` → **404**（此 n8n 构建未路由 PUT）；改用 `PATCH`。
2. **ACTIVE 工作流的 PATCH 只持久化元数据（name 等），节点体/URL 改动被静默忽略**；必须先
   `POST /rest/workflows/:id/deactivate` 再 `PATCH`，节点改动才落库。
3. `POST /rest/workflows/:id/activate` **必须在 body 带 `{"versionId":"<新取>"}`**，否则 400 `versionId Required`。
4. 正确闭环：`deactivate` → `PATCH(全量,含节点改动)` → `GET` 取新 `versionId` → `activate(versionId)`。
5. 登录字段 = `emailOrLdapLoginId`（非 `email`）；鉴权 Cookie = `Set-Cookie` 中的 `n8n-auth`。

**修复**：`align_host_n8n.py`（落 `.workbuddy/tmp/`）以变更前 pristine 备份 `host_wf_backup/<id>.json` 为源，
按「端口优先、再裸主机名」有序字符串替换后走上述闭环重激活：
- `gitlab.local:8080→192.168.10.10:80`、`gitlab.local:5050→192.168.10.10:5050`、
  `n8n.local:5678→192.168.10.10:5678`、`gitlab.local→192.168.10.10`、`n8n.local→192.168.10.10`。
- wf-13 引用了不存在的**孤立凭据** `NnoE0Zkm7v9Xp1Xk` → 替换为 `llVHiHYG1Nv9uC74`（GitLab PAT release）；
  属 workflow JSON 内陈旧 ID，非迁移缺口。

**结果（现场复验）**：主机 13/13 active、`192.168.10.10` 引用 144、stale(`gitlab.local`/`n8n.local`/`NnoE0Zkm7v9Xp1Xk`) = 0；
备机 13/13、主机 IP 引用 = 0。主备各自匹配，零交叉。

**访问说明（影响 #528）**：本轮主机 :22 SSH 实际 `Connection refused`（sshd 未在预期端口监听/被阻），
审计与修复改走 n8n REST API（:5678 在线）。**#528 主机启用 Container Registry 需改主机 GitLab 配置并重载，
依赖主机 shell 访问** —— 当前控制端对主机 :22 不通，须先确认主机可达路径再动。

### E70 FreeBSD 主机 CI 闭环：RUNNER_TAG 覆盖 + pyyaml + BOM 豁免 + 口令脱敏（2026-09-29）

**背景**：主机（FreeBSD）唯一 runner 是 `freebsd-shell`（executor=shell，tags=`shell/freebsd`，无 docker），
而 `.gitlab-ci.yml` 默认 `RUNNER_TAG=docker` ⇒ 所有 job 挂 `tag_list=['docker']`，主机无匹配 runner ⇒
GitLab 对 runner 的 job-request 返回 **204（不匹配）**，流水线永久 pending。

**根因链（逐层实测）**：
1. pipeline 卡 pending 期的 502 Bad Gateway 全部落在 GitLab 启动窗口（syslog 08:13），为**瞬时自愈**非根因；
2. 直连 `POST /api/v4/jobs/request`（runner token）复现 **204** ⇒ 标签不匹配实锤（诊断法：204=标签不匹配、
   401=链路通无 token、502=上游坏）；
3. 修复：项目变量 `RUNNER_TAG=freebsd` 覆盖默认值（设计预留覆盖点），shell executor 忽略 `image:` 后 job 直跑宿主；
4. job FAIL ①：宿主缺 pyyaml ⇒ ci_lint.py 退化结构校验**误报 `.cnb.yml` 括号未配平** ⇒ `pkg install py312-pyyaml`；
5. job FAIL ②：`wsl2/gitlab-failover.ps1` 纯 ASCII 无 BOM 被误判 ⇒ ci_lint.py BOM 规则与同文件
   「BOM 或 ASCII-only」设计意图冲突 ⇒ **豁免纯 ASCII .ps1**（仅「含非 ASCII 且无 BOM」才 FAIL）；
6. tier=test govern 关 FAIL：`EXPERIENCE-LOG.md` / `FREEBSD-PRIMARY-MIGRATION-PLAN.md` 含明文 GitLab root 口令
   且不在基线 ⇒ **脱敏为 `<GITLAB_ROOT_PW>` 指向 `.secrets/`**（不加基线——基线只冻结存量，新泄露必须修）。

**闭环路径**：`feat/multi-repo-promotion`(ad9caac+0fb710b) → !133→develop(926caea8) → !134→test → !136→main(77e3b8f)；
`fix/redact`(c2c5998) → !135→develop → !134 重跑绿 → test → !136 绿 → main。三档 CI 全绿，main 口令 0 处。

**可复用判据**：项目变量覆盖 `RUNNER_TAG`；宿主 pyyaml 是 ci_lint 完整解析前置；runner 取 job 直连探测三态
（204/401/502）；文档明文口令 = govern 硬 FAIL，修法是脱敏而非加基线。n8n wf-15 自动晋升会
「移除验证标记，重新收敛」改写文件 ⇒ 三固定分支 SHA 不同但内容一致（树一致判据不受影响）。

### E71 #528 主机 Container Registry 上线 + 备机 19 镜像迁移 + 冷备收敛（2026-09-29）

**Registry 上线（192.168.10.10:5050）**：
- `pkg install gitlab-registry`（4.41.0_3），rc 服务 `gitlab_registry`（运行用户 `git`，`sysrc gitlab_registry_enable=YES`）；
- config `/usr/local/etc/gitlab-registry/config.yml`：filesystem driver，rootdirectory=`/usr/local/www/gitlab/shared/registry`
  （目录既有，`git:www` 700）；**★ 必须显式 `database: enabled: false`** —— 缺省会试图连 PostgreSQL
  （`user=git db=git`）导致 crash-loop；
- 证书复用 `/usr/local/www/gitlab/config/registry.crt|key`（CN=gitlab-issuer 自签，2026→2036）：
  registry 侧作 `auth.token.rootcertbundle`，GitLab 侧 `gitlab.yml` `registry.key` 作 JWT 签名私钥；
- **gitlab.yml registry 块（★ 重复键陷阱）**：production 内已有**注释掉的 `registry:` 模板块**（解析为 null），
  另插新块会形成重复键，YAML「保留最后一个键」⇒ `production.registry` 仍是 null（静默！）。正解＝
  **原地替换模板**。schema 五键：`enabled/host/port/api_url/key/issuer`。改后 `service gitlab restart`（分钟级中断）；
- 端到端：`/jwt/auth?service=container_registry` 用 root PAT 签 JWT（~2.5KB），registry `/v2/` 返回 401 +
  `Www-Authenticate: Bearer realm="http://gitlab.local/jwt/auth"`。

**★ registry API scope 类型（可复用）**：`scope=registry:<repo>:pull` 会签出 `access=[]` 空权 JWT
（registry 拒 UNAUTHORIZED）；**仓库级操作必须 `scope=repository:<repo>:pull`**；`registry:` 仅用于
catalog（`scope=registry:catalog:*`）。

**19 镜像迁移（skopeo，两阶段 hosts 翻转）**：
- 冲突：备机 registry realm 硬编码 `gitlab.local:8080`，主机是 `gitlab.local`（:80）——WSL2 内
  `/etc/hosts` 同名只能指一边；
- 解法：**阶段 A**（备机拉到本地 OCI 目录）hosts 置 `127.0.0.1`（realm 打备机）；**阶段 B**（推主机）
  还原 `192.168.10.10`。零侵入：不碰 docker daemon、不重启备机容器；
- 清单：AAS builder×8 + ci-images base×6/tc×2 + ZM tauri×3，每仓 `latest`，共 5.5G
  （主机层去重落盘 2.5G）。19/19 OK 0 失败。

**A 冷备执行**：备机 `docker compose stop`（5 容器优雅停）→ `wsl --shutdown`；主机不受影响
（:80→200、:5050→401）。恢复 = `wsl2/devops-start.cmd`。

**B Windows Docker 客户端端到端验证**：`daemon.json` 增 `insecure-registries: ["gitlab.local:5050",
"192.168.10.10:5050"]` → login → pull（digest 校验一致）→ run 容器输出 Ubuntu 22.04.5 ✓；
验证后清理（rmi + logout，registry 来源镜像 0 残留），**insecure-registries 保留**（平台客户端常驻配置）。

### E72 P4 主机 docker runner：podman + Linuxulator 全链路（2026-09-29）

**用户拍板**：主机构建路径必须**自含 docker runner**，与 WSL2 备机路径平行、互不依赖（主备匹配铁律延伸）。

**方案**（FreeBSD 无 docker）：`pkg install podman`（5.8.6）+ `linux_enable=YES`（linux.ko/linux64.ko）
+ `pf_enable=YES`（CNI ipMasq 依赖 pf）→ 自写 rc 脚本 `podman_service` 起
`podman system service --time=0 unix:///var/run/podman.sock`（**Docker 兼容 API**），socket
`chown root:gitlab-runner && chmod 660` → 注册 runner **id=2 `freebsd-docker-podman`**：
`executor=docker` + `--docker-host unix:///var/run/podman.sock` + 默认镜像
`gitlab.local:5050/iyxsh/ci-images/base-ubuntu-22.04:latest` + `extra_hosts=gitlab.local:192.168.10.10`
+ `pull_policy=if-not-present` + **`network_mode="host"`**。

**三坑（可复用）**：
1. **helper 镜像平台缺失**：gitlab-runner 经 Docker API 拉 helper 时默认平台 freebsd/amd64，
   镜像索引无此平台 ⇒ 硬失败。正解：所有镜像 `podman pull --os=linux` 预拉进本地库，`if-not-present` 命中。
2. **CNI attach 缺陷**：exec 阶段 500「IP already allocated to the same container」——清
   `/var/lib/cni/results`、重建网络均无效（新容器仍复现），属 podman-on-FreeBSD 的 CNI 路径缺陷。
   正解：runner config `network_mode = "host"` 一行绕过 CNI（CI 容器无需端口发布）。
3. **register 交互 PANIC**：gitlab-runner 19.4 的 register 缺 `--non-interactive` 必进交互模式，
   非终端下 EOF PANIC（表现为 SSH 命令离奇 SIGTERM）。补旗标一次通过。

**验收**：ZSK 流水线 #413（pages job，tag=docker，纯文件复制）由 `freebsd-docker-podman` 接单 →
**success 6.7s**。主机双 runner 在线：`freebsd-shell`（devops-infra，RUNNER_TAG=freebsd）+
`freebsd-docker-podman`（ZSK/AAS/ZM 容器构建，tag=docker）。AAS/ZM 项目变量补设
`CI_SHARED_REGISTRY=gitlab.local:5050`（builder 镜像引用解析前置）。

**归档**：`freebsd/podman_service`（rc 脚本）、`freebsd/containers-registries.conf`、
`freebsd/gitlab-runner-config.toml.example`（token 占位）。

**待验证（挂账）**：AAS/ZM 真实构建流水线未在 podman 上跑过（android/rust builder 重，主机 RAM 需观察），
留首次真实开发推送时验证。

### E73 ZM 首跑验证：podman 真实构建全矩阵通过 + 两个平台级发现（2026-09-29）

**验证靶选择**：原计划 AAS，但 AAS 受「强制零变更 + CI 工作仅限 ZM 与 devops-infra」铁律约束
（且 AAS job 级 rules 锁定 `push` 源，API 触发源为 `api` 会得到空流水线）⇒ 改用 ZM develop
（rules 只看分支不看源，API 可触发完整 dev 矩阵）。

**结果（pipeline #421，全部落在 freebsd-docker-podman）**：9/10 job 成功 —
build linux(679s 首跑)/web(26s)/android(1311s)、verify linux(159s)/web(164s)/android(152s)、
deploy linux/web/android 全绿；linux 重跑仅 194s（cargo cache 命中）。**Rust aarch64 交叉编译、
AppImage/deb/APK/AAB 打包在 FreeBSD Linuxulator 上真实可用**。内存全程安全（wire 峰值 ~2G，free 最低 ~240MB，
android 构建完成后回落 free 2.6G）。流水线终态 canceled 系主动取消 hang 的 dual_engine_dev（见发现②）。

**发现① 产物上传 413**：首次 build_dev_linux 构建成功但 artifact 上传 413 —— 主机 nginx 已是
`client_max_body_size 0`，根因是 **GitLab 应用设置 `max_artifacts_size` 默认 100MB**
（debug AppImage+deb 超限）⇒ API `PUT /application/settings?max_artifacts_size=2048` 修复后上传通过。

**发现②（★ 已知问题）musl node 在 Linuxulator 挂起**：dual_engine_dev（python:3.12-alpine）的
`node test_engine.js` 挂起 28+ 分钟无输出（load ~1.2 busy-spin）。**glibc 镜像内 node 正常**
（builder-tauri-linux 的 npm/tauri 全程跑通），判定为 musl 二进制与 FreeBSD Linuxulator 的兼容性问题。
处置：dual_engine 类 job 需换 glibc 基础镜像，或加 `allow_failure: true`/标注仅限 glibc runner；
后续 ZM CI 调整时一并处理（本期不动 CI 文件）。

**运行时配套（主机侧，本轮落地）**：
- 预拉扩展：dev 矩阵所需 9 镜像全部 `podman pull --os=linux` 入库（含 docker.io 的 alpine/python/curl）；
- `registries.conf` 增加 `unqualified-search-registries = ["docker.io"]`（短名解析必需，rc=125 根因）
  与 `docker.io → docker.m.daocloud.io` mirror（直连超时；daocloud/1ms 可达，dockerproxy 不可达）；
- ZM dev 档 builder（tauri-linux/tauri-android 各 1.95G）与外部小镜像已入库，`if-not-present` 全命中。

**结论**：P4 挂账「AAS/ZM 真实构建首跑」对 ZM 已完成——podman 路径承载 ZM 全矩阵构建可行；
AAS 因零变更铁律不做 CI 验证（其 builder 镜像与 ZM 同链路，风险已覆盖）。

### E74 WSL2 启停脚本修复：GitLab 就绪探针判据错误（2026-09-30）

**现象**：`devops-start.cmd` 每次都表现成启动失败，`BOOT-RESULT: PARTIAL (docker=1 gitlab=0)`。
**根因**：`devops-boot.sh` 只用 `/-/health` 返 200 判定 GitLab 就绪，而本 jihihu 构建该端点**恒返 404**
（已知 nginx 路由怪象）⇒ 循环必跑满 600s、`gl_ok=0` ⇒ 误报。同期报告里 8080/5050/5678 全在 LISTEN、
GitLab 组件全 `run:`、n8n 200 —— **GitLab 其实早就好了**。
**修复**：判据改为 `/users/sign_in` **或** `/-/readiness` 返 200。重启后 `BOOT-RESULT: OK`，耗时 **3m06s**
（原空转 600s）。
**★ 关键**：`/-/readiness` 实测**也是 404**，所以判据**必须带 `sign_in`**，只认 readiness 仍会失败。
附带修正 `devops-start.cmd` 用 `-u root -- sh -c "..."`（避 `--exec bash` 被 relay 换掉的坑）、
`devops-stop.cmd` 在 docker 守护进程不在时优雅跳过。
**教训（测试假象）**：从 Git Bash 测 `/usr/bin/docker not found` 是 **MSYS 路径转换**造成的，
加 `MSYS_NO_PATHCONV=1` 后正常 —— 别把测试环境假象当成脚本缺陷。

### E75 次级数据面同步 + P8 切换演练（2026-09-30）

- **CI 变量必须节点感知**：主机 `RUNNER_TAG=freebsd`（只有 freebsd-shell runner），备机是 docker runner
  ⇒ 盲抄会让备机升主后**全部流水线挂死**。节点相关键走 gitignored `STANDBY_VAR_OVERRIDES` 改写；
  `CI_SHARED_REGISTRY=gitlab.local:5050` 是域名型，原样复制。
- **Registry 假阳性（我自己造的）**：把取 digest 的异常吞成空串并跳过比较 ⇒ 19/19 全空也报 CONSISTENT。
  真因是镜像为 **OCI 格式**，Accept 头漏了 `application/vnd.oci.image.manifest.v1+json` ⇒ 404。
  修正后 19 个 tag 全取到 digest、0 不可验证、两端**逐字节相同**。取不到 digest 必须计为 UNVERIFIABLE。
- **元数据在 CE 上无法周期同步**：Export/Import 只能新建项目、不能原地更新 ⇒ 改为漂移报告+快照。
- **备机 registry realm 不可解析**（`gitlab.local:8080` 指向主机）⇒ 直取 `127.0.0.1:8080/jwt/auth`。
- **发现活的 split-brain**：备机 14 个 remote_mirror 全 `enabled=True`（被动端在推 atomgit/CNB）
  ⇒ demote 归零，现 `violations=0`。新增 `scripts/tools/ha_switch.py`（status/demote/promote/drill）。

### E76 hosts 截断事故：报成功实失败的静默失败（2026-09-30）

**现象**：`gitlab-failover.ps1 -Mode standby` 打印 `routed to STANDBY`，但 `gitlab.local` 实际无法解析。
**根因**：`Set-Content` **先 truncate 再失败**（"流不可读"）⇒ hosts 变 **0 字节**，本机全部域名映射丢失；
而 `netsh` 却真的加上了 `:80` portproxy ⇒ 一半成功一半失败的假象。
**修复**：写前备份 `hosts.bak-<ts>` → 临时文件 `Move-Item` 原子替换 → 写后回读校验（不符自动回滚）→
失败 `exit 2` → portproxy 同样校验 → 未提权告警。
**二次教训**：我最初只补了 2 条映射，查到既有备份 `hosts.bak-20260917` 才发现**丢了 17 条**
（Joomla 本地站点 / docker internal / 旧 VM 域名）⇒ 必须**先找备份再恢复**，不能凭印象重建。

### E77 HITL 审批闸门修复：角色身份层整体缺失 + 版本未发布（2026-09-30）

**现象**：`POST /webhook/wb-approval` 返 `{"message":"Workflow was started"}`，但 devops-infra 不产审批卡。
**三层根因**（逐层剥开，每层都是真因，缺一不可）：

1. **角色身份层在主机上整体缺失**：E67 用「项目 Export/Import」迁移，**用户与 PAT 不在导出范围内**。
   实测主机上只有 `root` / `GitLabDuo` 两个用户，7 个 svc-* 全部不存在 ⇒ 4 个旧 PAT 全 401
   ⇒ wf-08 建卡 401、wf-13 的 `merged_by == svc-release` 判据**永远不可能成立**。
   修复：`provision-role-identities.py --apply --project 3`（GITLAB_URL 指向主机），7 个 SA + 令牌重建，
   成员等级正确（triage 15 / dev 30 / review 20 / qa 30 / docs 30 / sec 25 / release 40）。
2. **project id 未对齐**：E69 只改了 host:port，**没改 project id**。10 个工作流硬编码 `/projects/5`
   （备机时代 = devops-infra，主机上 id 5 = **ZM**）⇒ 卡会建进 ZM、工作项全找不到。
   修复：`scripts/tools/n8n_align_project_ids.py --old 5 --new 3 --apply`（41 处，含备份+回读校验）。
3. **★ 改完没发布，等于没改**（最隐蔽的一层）：`PATCH` 只保存**新草稿版本**，`activeVersionId` 仍指向
   旧版 ⇒ 实际执行的还是旧版。表现为「改了却不生效」，且旧版打 project 5（ZM）而 svc-triage 在 ZM
   无成员 ⇒ 私有项目返回 **404 Project Not Found**。
   修复：必须再 `POST /rest/workflows/{id}/activate {"versionId": <新>}`，并回读校验
   `activeVersionId == versionId`。工具已内置该步骤与 `--publish-pending` 补救模式。

**★ n8n API 形态（本次实测，均与旧认知有出入）**：

| 操作 | 公共 API `/api/v1` | 内部 API `/rest`（需 `/rest/login` 拿 `n8n-auth` cookie） |
|---|---|---|
| 改工作流 | `PATCH` 可用，但 **ACTIVE 态只存草稿** | `PATCH /rest/workflows/{id}` **ACTIVE 态也能持久化节点** |
| 停用/启用 | `deactivate` 在本实例 **403**（API Key 权限不足） | `POST /rest/workflows/{id}/activate {"versionId"}` 可用 |
| 改凭据 | PUT/PATCH **405** | `PATCH /rest/credentials/{id}` 200（回读不返回明文，靠 `updatedAt` 变化佐证） |
| 删凭据 | DELETE **405** | `DELETE /rest/credentials/{id}` 200 |
| 列表 | `/api/v1/workflows` 含 nodes | `/rest/workflows` **不含 nodes** ⇒ 必须逐个 GET 详情才能扫描 |
| runner 类比 | — | `/runners/all` 的 `tag_list` 返回 **None**，详情端点才给真值 |

**★ 401 vs 404 的语义陷阱**：GitLab 对私有项目的**匿名/无权限**访问返回 **404 Project Not Found**
（隐藏存在性），而令牌无效是 **401**。所以「401 变 404」不等于「修好了」——可能是**令牌头根本没发出**。

**验证**：`wf-08` 端到端实测建成审批卡 **#97**（project_id=3），并命中幂等复用
（`dedup: true`、复用在途单不重复建单）。测试凭据与测试卡已清理。

**遗留**：project 8（`isolated-vm-freebsd-deletion_scheduled-8`）已标记删除，API 再删返 400
「已标记」，需等 GitLab 延迟删除自动清理（或 rails 控制台强删）；备机两个 runner
（`docker-executor` / `docker-executor-2`）均带 `docker` 标签且 `run_untagged=true`，属冗余非故障。

### E78 wf-13 合并时机修复：405 竞态导致审批单卡死（2026-09-30）

**现象**：wf-13 收到 `/wb-approve` 后直接合并 MR，但常返回 **405 Method Not Allowed / Branch cannot be merged**，
审批单标签停在 `release::executing` 卡死、需人工 `/wb-approve` 重试——这正是 E77 期间 #99/#102 卡单的**深层根因**
（E77 只补了角色身份层与版本发布，没修合并时机）。

**根因（405 竞态）**：项目开启 `only_allow_merge_if_pipeline_succeeds=True`，MR 自身的 head 流水线
（`refs/merge-requests/<iid>/head`）**尚未注册/未跑完**时调用 `PUT /merge`，GitLab 即拒绝合并。
旧 wf-13 只判 `state == opened` 就动手，完全没看流水线状态。

**修复（给 wf-13 加有限轮询重试，与 wf-15 的 wait 循环同构）**：

- 新增 6 节点：`查 MR 流水线`（GET `.../merge_requests/<iid>/pipelines`）→ `判流水线`（Code：
  只在 ref 含 `refs/merge-requests/<iid>/head` 的**最新**流水线 `status == 'success'` 时置 `mergeReady=true`；
  无流水线/running/pending 置 `ciWait=true`；failed/canceled 置 `ciBlocked=true`）→ `可合并?`(`mergeReady`) →
  `合并 MR（svc-release）` → `合并生效?`(`state=='merged'`) → `可重试?`(`!timedOut`) → `等待(流水线)`(15s) 回连 `查 MR`。
- 计数用 `$getWorkflowStaticData('global')['wf13_poll_'+$execution.id]`，上限 **MAX=12**（15s×12≈180s），超时转 `ciBlocked`。
- `合并 MR` 节点加 **neverError**：405/409 不再抛错卡单，而是进入重试循环（按数据判定成败）。
- `合并 MR` 的 `jsonBody` 改用显式引用 `$('判流水线').first().json.mrSha/sourceBranch/mrIid`
  （原 `$json.sha` 在插入中间节点后会取到错误来源）。

**★ 附带修正 `devops.env` 端点漂移**：该文件仍残留 WSL2 备机值 `GITLAB_HOST=gitlab.local:8080`、`GITLAB_PROJECT_ID=5`，
而现役主机是 `192.168.10.10:80` + project `3`。不修会导致 `deploy.py` 把现役正确端点**覆盖成死端点**。
已改为 `192.168.10.10:80 / 192.168.10.10:5050 / 192.168.10.10:5678 / 3`，并注释「主备切换须同步本文件」。

**部署三步**（铁律，缺一不可）：`deploy.py` 部署（公共 API PUT，产生草稿）→
`n8n_align_project_ids.py --publish-pending --apply` 发布（内部 `activate {"versionId"}`）→
回读校验 `activeVersionId == versionId`。校验通过：27 节点、URL 仍是 `192.168.10.10:80/projects/3`。

**验证（真实 HITL 三级晋升，全部 `merged_by=svc-release`）**：
- `fix/wf13-ci-race → develop` !157（CI 秒级已 success，直接合并成功）
- `develop → test` !158
- `test → main` !159 —— **关键**：MR 创建时 head 流水线仍在 running，wf-13 在 t=0/15/31s 持续等待，
  **t=46s 才合并成功**，确凿证明等待循环生效（旧版会在 t≈0 立即 405 卡单）。
- 三分支树一致 `57603c0d7bbc…`（develop=test=main），feature 源分支已删，本地收口到 main。
- 审批卡标签正确流转 `approval::pending → approval::approved + release::done`。

**硬知识**：① GitLab MR pipelines 端点 `GET /projects/:id/merge_requests/:iid/pipelines` 在 19.x 可用，
  须按 ref 子串 `refs/merge-requests/<iid>/head` 定位 head 流水线。② n8n 合并类节点**必须 neverError**，
  否则 405/409 会让整条工作流抛错、审批单卡死。③ 部署脚本占位符（`__GITLAB_HOST__` 等）的源 `devops.env`
  是现役平台唯一真相，漂移会静默写坏现役配置，主备切换时务必同步。

### E79 WSL2 /etc/hosts 主备翻转同步（legacy #3 / E78 follow-up，2026-09-30）

**现象（legacy #3 后续）**：`gitlab-failover.ps1` 翻转主备时，只动 **Windows 侧** `System32\drivers\etc\hosts`
的 `gitlab.local` 条目，而 **WSL2 distro（`Ubuntu`）自己的 `/etc/hosts` 仍残留 `gitlab.local -> 192.168.10.10`**
（现役 FreeBSD 主机 IP）。稳态下正确；但备机被激活（standby）时这一行不跟着翻，导致 WSL2 内
`gitlab.local` 仍解析到已降级的 `192.168.10.10`，而本机 GitLab 容器 advertise 的 registry realm
`gitlab.local:8080/jwt/auth` 在 WSL2 内不可达 —— 隐性 **split-brain**（registry 拉镜像失败）。

**根因**：主备翻转是「Windows hosts + portproxy」两步，WSL2 侧 hosts 从未纳入翻转闭环；且 WSL2 的
`/etc/hosts` 由 `wsl.exe` 托管，不能假设其自动与 Windows 一致。

**修复**：新增 `wsl2/fix-wsl-hosts.sh`（gitlab-failover.ps1 的 WSL 侧执行体），并在 `gitlab-failover.ps1`
的 `primary` / `standby` / `auto`（两处）/ `off` 五处翻转点各加 `Sync-WslHosts 'primary'|'standby'`：

- `fix-wsl-hosts.sh primary` → `gitlab.local -> 192.168.10.10`（指向 FreeBSD 主机）；
  `fix-wsl-hosts.sh standby` → `gitlab.local -> 127.0.0.1`（指向本机 WSL2 容器）。
- **幂等**：只动 `gitlab.local` 那一行（含注释残留一并去掉），其余 entries 原样保留。
- **原子写回**：临时文件 `->` 覆盖（`cat "$TMP" > "$HOSTS"`），避免 E76 式「先截断后失败」把 hosts 写 0 字节。
- **回读校验**：写完后 `getent hosts gitlab.local` 比对，不符则 WARN + `exit 1`（绝不静默放过）。
- **防御**：distro 未运行（`wsl.exe -l --running` 不含 `Ubuntu`）或脚本缺失时 `SKIP` 并黄字提示，
  不阻断 Windows 侧翻转主流程。

**设计要点（对接既有铁律）**：
- `WinToWslPath` 把 `PSScriptRoot` 的 Windows 路径转 `/mnt/<drive>...` 再丢给 `wsl.exe -d Ubuntu -u root -- sh -c`，
  避免 MSYS 路径转换造假象（E 系列教训）。
- `Sync-WslHosts` 捕获 `$LASTEXITCODE`，非 0 红字报失败，但**不** `exit`（翻转主流程继续）。

**验证（真实环境，已实测通过）**：
- `fix-wsl-hosts.sh standby` 在 WSL2 内把 `gitlab.local` 改为 `127.0.0.1`，`getent` 回读一致；
- 二次幂等跑同模，行数不增、内容不变；`--dry-run` 只打印不写。
- `gitlab-failover.ps1 status` 冒烟通过，五处翻转点均在 distro 运行时正确触发 WSL 侧同步、未运行时 SKIP。

**部署形态**：随 `gitlab-failover.ps1` 一并随仓下发；无需单独流水线（纯 shell + PowerShell，CI 仅 lint 语法）。
主备切换时 Windows 与 WSL2 两侧 `gitlab.local` 解析同源一致，消除 registry realm 不可达的隐性 split-brain。

**硬知识**：① WSL2 的 `/etc/hosts` 由 `wsl.exe` 注入、不与 Windows hosts 自动同步，翻转主备须**显式**同步两侧。
② 改 `/etc/hosts` 必须**原子覆盖 + 解析回读**，否则 split-brain 比「解析不到」更难排查。③ PowerShell 调 WSL 走
`wsl.exe -d <distro> -u root -- sh -c "<posix-path> <args>"`，路径须先转 `/mnt/...`，且 distro 未运行要 SKIP 而非报错。

### E80 wf-15 发布晋升编排 REPO_MAP 项目 id 错配修复（E69 主备迁移遗留，2026-09-30）

**现象（E79/E78 同根因）**：E79/E78 三级晋升时 wf-08 审批卡始终不自动生成，被迫 root 手动合并兜底（`merged_by=root` 而非 `svc-release`），标准 HITL 链路断裂。查 wf-15（发布晋升编排，id `M7NQJ0Yrrsq39Zv9`）执行记录，发现 `exec` 自 `2026-09-29T19:17` 起**几乎全部 `error`**，首个 GitLab 调用节点 `查 GitLab MR(复用/新建)` 即 404 `Project Not Found`。

**根因**：E69 主备迁移「只改 host:port 未改 project id」的遗留。wf-15 `归一化参数` 节点 `REPO_MAP` 把仓库名映射到 `gitlabProjectId`，但 **7 个仓错了 6 个**：

| 仓库 | 旧(错) | 实际 | | 仓库 | 旧(错) | 实际 |
|---|---|---|---|---|---|---|
| iyxsh/devops-infra | 5 | **3** | | iyxsh/AutoCADAI | 4 | 4 ✓ |
| iyxsh/AstrologAsStar | 1 | **7** | | iyxsh/ZSK | 6 | **1** |
| iyxsh/swisseph | 2 | **6** | | iyxsh/ci-images | 8 | **2** |
| iyxsh/ZM | 3 | **5** | | | | |

wf-15 拿 devops-infra 去打 `projects/5`（ZM 的 id），而 **n8n 的 GitLab PAT 无 ZM 权限** → GitLab 对无权限项目返回 404 → 工作流首节点即崩，建卡节点永远到不了。base URL `192.168.10.10:80` 本身正确（已验证 `projects/3`=devops-infra 且 n8n 能连通）。

**修复（三步法，已发布 + 回读校验）**：
1. GET 活工作流（双备份 `wf15_live_backup.json` / `wf15_v1_backup.json` 落 `.workbuddy/tmp`）；
2. 仅改 `归一化参数` 的 `REPO_MAP` 数字（不动逻辑、不动 atomgit/cnb 映射）；
3. PUT `/api/v1/workflows/M7NQJ0Yrrsq39Zv9`（剔除只读字段 `id/active/versionId/meta` 后本版本才接受）→ `POST .../activate` 发布。

**验证**：`activeVersionId` 与新版本一致（发布生效）；线上 `REPO_MAP` 回读已是正确 id；复刻 wf-15 首调用 `projects/3/merge_requests?...` → **HTTP 200**（不再 404）。

**影响**：该错配使全平台 7 仓晋升自动化自上次主备迁移后一直处于 404 损坏态；本次修复恢复标准 HITL 链路（wf-08 建卡 → `/wb-approve` → wf-13 以 `svc-release` 合并）。E79/E78 已手动收口不变（彼时自动化本应走 `svc-release`，但 tree 已一致，无需回做）。

**硬知识**：① n8n `/rest` 仅接受会话 cookie，`/api/v1` 用 API Key；PUT 工作流须剔除只读字段（`id/active/versionId/meta`）否则 400/405。② 主备迁移改 host:port 必同步校 project id（E69 教训复现）。③ n8n 的 GitLab PAT 按实例授权，无权限项目会返回 **404 而非 403**——404 未必是地址错，也可能是鉴权范围不足。④ 升级 n8n 工作流必须「PATCH/PUT → activate 发布 → 回读 `activeVersionId` 校验」三步，否则改了不生效。

---

## E90 自动合并（MWPS）失效三层根因根治 + CI ccache（2026-09-30 晚）

**现象（用户报告）**：PD-1c 晋升重试 !44 且仍用命令合并——自动合并未生效；流水线较之前慢数分钟。

**根因三层（全部实证）**：
1. **CE 无 `/projects/:id/approvals` 端点（404）** ⇒ wf-15 旧「判审批配置」fail-safe 恒人工（E89 已改读 HITL_MODE 变量修复）。
2. ★ **MR 创建时流水线尚未注册 ⇒ GitLab 静默丢弃 `merge_when_pipeline_succeeds` 标志**。!48 实证：MR `created_at=13:01:25.341`，流水线 `created_at=13:01:28.555`（3.2s 窗口）——即便 wf-15 建 MR 时带了 mwps=true，GitLab 也不持久化。这是「E89 逻辑正确却仍 mwps=False」的真凶。
3. `only_allow_merge_if_pipeline_succeeds=True` 据陈旧/缺失 head_pipeline 报 405，同时卡 MWPS 与 wf-13 主动合并。

**修复（已全部落地并验证）**：
- AAS(7)：`PUT /projects/7 only_allow_merge_if_pipeline_succeeds=false`（回读 False）。
- 生产 wf-15（192.168.10.10:5678）：`需要人工审批?` false 分支插入「**等流水线注册**(wait 20s) → **设自动合并(MWPS)**（`PUT /merge_requests/:iid/merge` body `{"merge_when_pipeline_succeeds":true}`，onError=continue 容忍 405/406/已合并）→ 查 MR 合并态」。PATCH→activate→回验 `activeVersionId==versionId`；备机(localhost:5678)回灌同版 JSON 保持 0/13 镜像。
- **端到端验证**：feat/ci-ccache-cache 新 sha(2ed6fe5) 推送 ⇒ wf-02→wf-15 ⇒ !48 `mwps=True` **由新节点全自动补挂（零手动干预）**，`detailed=ci_still_running` 武装等待流水线。

**流水线变慢根因**（main 档 #396=446s(09-25)→#519=787s(09-30)，+76%）：`.gitlab-ci.yml` 零缓存全量重编 + 单 docker runner 并发=1 排队翻倍（#518 test sum_queued=7726s vs sum_dur=959s）。

**ccache 落地（feat/ci-ccache-cache，分支 MR !48）**：改 `scripts/gen-gitlab-ci.py`（yaml 是生成物不可直改）三处：① `.build_template` 加 `cache: key=ccache-${PLATFORM}-${ARCH}-${TIER}` paths `.ccache/`；② script 引导 ccache——★ **apt 兜底必须 `-o APT::Cache-Limit=268435456`**：builder 镜像 apt 源为 USTC 全量索引，默认 25MB MMap 报 `Dynamic MMap ran out of room`（pipeline #521 实测）且被 `|| true` 静默吞掉；③ cmake 注入 `CMAKE_C/CXX_COMPILER_LAUNCHER=ccache` + 构建后 `--show-stats`。三档 ci_lint 0 FAIL。

**硬知识**：
- MWPS 是「创建时刻快照」：MR 创建早于流水线注册 ⇒ 标志必被丢弃 ⇒ **任何「建 MR 时带 mwps=true」的自动化都不可靠，必须建后延时补挂**。
- n8n 双实例甄别：生产=gitlab.local 解析目标(192.168.10.10):5678；备机=localhost:5678（0/13）。`/api/v1/workflows/:id` 读 active/versionId；`POST /rest/workflows/:id/activate {"versionId"}` 发布（versionId 从 v1 API 取，PATCH 响应里可能没有）。
- n8n `/rest/executions/:id` 与 `/api/v1/executions/:id` 均不含 runData（2.x 惰性存储）⇒ 执行期取证改走「API 复现节点调用」而非执行详情。
- GitLab 无独立 MWPS 端点（`PUT .../merge_when_pipeline_succeeds` = 404）；正确姿势 `PUT .../merge` 带 `merge_when_pipeline_succeeds:true`（须带正确完整 sha，否则 409）；流水线已成功时该调用直接执行合并。

---

## E91 FreeBSD 全量主 `pf` 模块缺失 → podman CNI 无法 NAT → CI 全量不可用（2026-10-01，E90 ccache 验证的阻断项）

**现象**：AAS(7) 流水线 #529 全部 job 在 prepare 阶段 `system failure`：`adding cache volume: ... cni plugin bridge failed: The pf kernel module must be loaded to support ipMasq networks`（runner `freebsd-docker-podman` HGTF0B3lg 重试 3× 失败）。MR !50（`feat/ci-ccache-cache→develop`，`mwps=True`）因此 `detailed=ci_must_pass` 无法自动合并。用户同时报告「构建时主机终端屏幕打印」。

**根因（调研 podman 官方 FreeBSD 安装文档 + issue #16333 实证）**：容器联网在 FreeBSD 上**硬性依赖 PF 防火墙做 NAT(ipMasq)**。podman CNI bridge 给 cache 权限容器做 ipMasq 时必须加载 `pf`；`pf` 未加载/未启用时 CNI 直接失败。关键判据：devops-infra #527 成功（无 `cache:` 不挂卷但仍靠 pf 出网——说明 #527 跑时 pf 还在）/ AAS #529 失败（#522 曾成功 ⇒ pf 在 #522 之后因宿主重启或状态变化丢失）。即 **pf 未持久化**是反复震荡的根。不仅 cache：任何容器 `apt-get` 出网也需 pf ⇒ pf 缺失 = 整条 CI 不可用。

**修复（宿主侧，FreeBSD 全量主控制台执行 —— podman 官方做法，非裸 kldload）**：
1. `cp /usr/local/etc/containers/pf.conf.sample /etc/pf.conf`
2. 编辑 `/etc/pf.conf`：设 `v4egress_if` / `v6egress_if` 为出网网卡（如 `vtnet0`/`em0`，先 `ifconfig` 确认面向 LAN/互联网的接口）。
3. `service pf enable`（写 `pf_enable=YES` 到 rc.conf）+ `service pf start`。
4. 防重启丢失：`sysrc kld_list+="pf"`（或 `/boot/loader.conf` 加 `pf_load=YES`）；如需把容器端口从宿主 localhost 重定向进容器，再加 `sysctl net.pf.filter_local=1` 并写入 `/etc/sysctl.conf.local`，且 `/etc/pf.conf` 含 `nat-anchor "cni-rdr/*"`。
验证：`kldstat | grep pf` 非空；`pfctl -s state` 可见 podman 网络 NAT 状态；重试 AAS 流水线 #529 → cache 卷挂载成功、ccache 命中率统计输出、!50 原生 auto-merge 合入。屏幕打印随之消失（runner 不再刷 pf 失败）。

**硬知识**：
- FreeBSD podman 容器联网 = PF NAT 硬依赖；样例 `/usr/local/etc/containers/pf.conf.sample` 已含 NAT + `cni-rdr` 重定向锚点，直接 cp+改两个变量即可，不要手搓规则。
- `pf_enable=YES`（→ rc.conf）是持久化正确姿势；裸 `kldload pf` 重启即丢 → CI 会莫名再次挂（本事件真凶）。
- 用户所见「主机终端打印」= gitlab-runner 进程在 FreeBSD 控制台输出（含 pf 失败重试），runner 在宿主前台运行未完全 daemon 化，非独立故障。

**遗留**：#522 成功后验 merged_by=svc-release；级联 develop→test→main MWPS 首验；builder 镜像烘焙 ccache（省每 job ~36s apt 兜底）；runner 并发扩展；!46/!47 文档 MR 处置；wf-13/15 JSON 归档入 git。

---

### E92 FreeBSD 下流水线时长系统性提速方案（2026-10-01，联网调研 + 本仓实测）

**背景**：用户报告「流水线慢了很多」「在主机跑应该更快才对」。此前已做 ccache 注入（E90/E91），但 #529 因 pf 缺失卡在 prepare，ccache 从未真正跑过。本轮联网调研（GitLab cache 文档 / ccache best practice / runner `concurrent` 调优 / podman FreeBSD 性能）+ 本仓 `.gitlab-ci.yml` 实测结构，给出**系统性**方案（不止 ccache）。

**侦察（实测数据）**：
- job 矩阵：33 `build_*`（11 平台 × 3 档）+ 33 `verify_*` + 3 `golden_diff_*` + 2 prep = **~71 job**，全部挤在**单个 `concurrent=1` 的 `freebsd-docker-podman` runner** 上串行。
- `verify_*` 已用 `needs:` 指向对应 `build_*`（跨阶段并行已就位）；`golden_diff_*` `needs:[]` 立即跑。结构合理，**唯一瓶颈 = 并发=1**。
- runner 模板 `freebsd/gitlab-runner-config.toml.example`：`concurrent=1`、无 `request_concurrency`、cache 无压缩调优。
- **历史反差**：E09 在 **独立 4GB n8n VM（仅跑 runner，GitLab 在别处）** 把 `concurrent 1→3`，CI **2h→40min**；而当前 **实测 8GB 的 FreeBSD 全量主（非 16GB；16GB 是旧 WSL2 宿主）** 却仍 `concurrent=1`，且 GitLab 与本机共置 —— 迁移时把 n8n VM 的内存墙上限原样搬来，**这是「在主机反而更慢」的真凶**（注意 E09 的 3 并发不能直接套本机共置场景）。

**根因定论（按影响排序）**：
1. **并发回归（RAM 感知应回到 2，实测仅 1）**：主导。71 job 串行，单 runner 排队翻倍。FreeBSD 全量主实测 **8GB** − GitLab 原生栈 ~3.5GB − 宿主基件 ~1GB ≈ CI 可用 ~3.5GB，每 CI 容器 ~1.2-1.5GB ⇒ **`concurrent=2` 安全、3 临界、4 OOM**（E09 的 4GB n8n VM「仅跑 runner」场景不可直接套用本机共置）。
2. **pf 模块缺失（E91）**：阻断型。prepare 阶段 system failure，整条流水线挂，ccache/build 全跑不到。
3. **ccache 已注入未生效**：等 pf 修复后自然激活；当前每 job 还白跑 ~36s `apt-get install ccache` 兜底。
4. **cache 归档无压缩调优**：33×512M~1G ccache 归档 tar/untar 有开销（本地盘 GitLab 仍默认压缩传输）。
5. **android NDK 600MB 下载兜底**：单 job 最慢一环（脚本已优先查 `/opt/ci-cache/ndk`，未命中才下）。

**提速方案（系统性，非仅 ccache）**：
- **T0（前提）pf 修复**：E91 四步，宿主控制台执行，解锁整条 CI。
- **T1（最大杠杆）恢复 runner 并发（RAM 感知）**：FreeBSD 全量主实测 **8GB**（FREEBSD-PRIMARY-MIGRATION-PLAN §一），GitLab 原生栈 ~3.5GB + 宿主基件 ~1GB ⇒ CI 可用 ~3.5GB；每 CI 容器 ~1.2-1.5GB ⇒ **`concurrent=2` 安全、3 临界、4 有 OOM 风险**。约 2× 提速（对比原 1），单行改动。⚠️ 以 `sysctl hw.physmem` 在宿主实测为准；若宿主已升 16GB 可上 3~4。需在 FreeBSD 宿主 `config.toml` 实盘生效（无 SSH，用户执行）；本例模板已同步改为 2。
- **T2 ccache 增强（已落地 gen-gitlab-ci.py）**：加 `CCACHE_BASEDIR`/`CCACHE_COMPILERCHECK=content`/`CCACHE_MAXSIZE=512M`；下一步把 ccache **烘焙进 builder-* 镜像** → apt 兜底整段零开销（省 33×36s≈20min）。
- **T3 cache 压缩传输**：runner `environment` 加 `CACHE_COMPRESSION_LEVEL=fastest`/`CACHE_COMPRESSION_FORMAT=zip`/`CACHE_TRANSFER_BUFFER_SIZE=20MB`（模板已加）。
- **T4 阶段/needs**：verify/golden 已优化，无需动；并发恢复后自然并行。
- **T5 烘焙 NDK**：android NDK 放 FreeBSD 宿主 `/opt/ci-cache/ndk` 或烘焙进 builder-android 镜像，灭 600MB 下载兜底。
- **T6（可选/范围）矩阵瘦身**：11 平台×3 档若部分（fed40/rocky9/alp320）少消费，可改定时夜间跑，不挡 MR 流水线。
- **T7（过度）多 runner 分片**：注册第 2 个同 tag runner 或按档分片；优先级低于 T1。

**预期收益**：T0+T1 后 build 阶段 33 job 由串行变 2 并行 → 关键路径 ~2× 缩短（保守；若实测宿主内存充裕上调 concurrent 则更多）；T2/T5 灭重复 apt/下载兜底；T3 小幅优化归档。综合首跑仍受矩阵规模约束，但重跑（ccache 命中）接近线性加速。

**已落地（本轮）**：
- `gen-gitlab-ci.py` ccache 增强（BASEDIR / COMPILERCHECK / MAXSIZE=512M）。
- `freebsd/gitlab-runner-config.toml.example`：`concurrent=1→2`（RAM 感知，8GB 宿主默认安全值）+ `request_concurrency=2` + cache 压缩 env。
- OPS-GUIDE §4.9b / EXPERIENCE-LOG L718：「concurrent=1 不可上调(E33)」**订正**为 FreeBSD 8GB 宿主应恢复 RAM 感知的 `concurrent=2`（3 临界/4 OOM；16GB 是旧 WSL2 宿主，E09 的 3 并发在独立 n8n VM 测得不可直接套用），消除记忆不一致。

**待决（用户宿主侧执行）**：
- FreeBSD 全量主跑 E91 四步（pf）+ 把 `config.toml` 的 `concurrent` 改为 2、`request_concurrency=2`（RAM 感知 8GB 宿主安全值；改完 `gitlab-runner restart` 或等热重载）。
- 执行后告知，我重试 AAS !50 流水线验证 ccache 命中 + 原生 auto-merge + 并发提速。

## E93 FreeBSD podman cache 命名卷 permission container 死锁 → cache_dir 主机化根治（2026-10-01）

**现象**：pf（E91）与 concurrent（E92）修复后，AAS 流水线 #529-#533 仍大面积 `runner_system_failure`。job trace 在 prepare 阶段即死：
`ERROR: Preparation failed: adding cache volume: set volume permissions: running permission container ... ocijail: mounting {"source":"<volume>/_data","type":"nullfs"}: source path does not exist`。

**排查弯路（记档防重蹈）**：
1. 误判①「job 级 `cache:` 块触发」→ 删光后依旧（broad grep 证实 yml 无任何 cache 块）。
2. 误判②「`disable_cache=true` 能解决」→ 实盘已翻转并 restart，#533 依旧同样报错。
3. 误判③「镜像未预拉、pull 路径触发」→ 10 张 builder/base 全量 `podman pull` 后 #533 重跑依旧。
4. 破案线索：同一 pipeline 内**部分 job 成功部分失败**；`podman volume ls` 有 20+ 卷但 `/var/db/containers/storage/volumes/` 目录只有 8 个旧卷（旧卷 dir 链接数=3 即 `_data` 存在）。

**源码级根因定论**（gitlab-runner `executors/docker/internal/volumes/manager.go`）：
- `addCacheVolume` 分支序：`DisableCache==true` → **仍创建卷**（仅改为每 build 一次性 TemporaryName 命名卷）→ `CacheDir != ""` → **createHostBasedCacheVolume（宿主 bind，无命名卷无 permission container）** → 否则 reusable 命名卷。⇒ **`disable_cache` 根本不跳过卷创建**，只是改命名方式——这解释了失败卷名全带 per-build uuid。
- `permissionSetter` 对非 Windows daemon **无条件创建**（`setupDefaultExecutorOptions` 仅按 OSType 分派），`privileged`/rootless 均非开关 ⇒ permission container 必跑。
- 死锁机理：**FreeBSD podman(ocijail) 对新建命名卷不落 `_data` 目录**，而 cache-init permission container 恰是第一个试图 nullfs 挂 `<volume>/_data` 的容器 ⇒ `source path does not exist` ⇒ 必死。旧卷 `_data` 是历史成功期（podman 旧行为/偶发竞态）留下的，故「老卷过、新卷挂」。

**根治（平台级，runner 配置一行）**：
```toml
[runners.docker]
  disable_cache = false        # 必须 false（true 反而走临时命名卷分支）
  cache_dir = "/srv/ci-volcache"   # /builds 与 /cache 全改宿主 bind，绕开命名卷+permission container
  volumes = ["/srv/ci-ccache:/ccache:rw"]   # ccache 持久化照旧
```
部署配套：`mkdir -p /srv/ci-volcache /srv/ci-ccache && chmod 777 ...`（bind 源先建）；builder/base 镜像预拉（离线可构建）。

**验证**：pipeline #535（MR !50）job 顺利越过 prepare（syslog 连续 helper 容器推进无 crash 循环；concurrent=2 双槽被 instance 共享 runner 的其他项目 job 占用属正常排队）。此前 #530/#531/#533 的失败均为本死锁。

**附带发现与订正**：
- TOML 陷阱（两次撞上）：runner 19.4.0 自带 `disable_cache=false`/`volumes=["/cache"]` 行，脚本化改配置必须「改写既有行」，插入同名键 ⇒ `FATAL: Key ... has already been defined` 拒启。
- API 陷阱：project 按 ID 调（`/projects/7/...`），路径式 `iyxsh%2FAstrologAsStar` 在本实例 404；feature 分支直接 POST pipeline 被 workflow:rules 拒（400），须走 `POST /projects/7/merge_requests/50/pipelines` 触发 MR 流水线。
- 本机 egress=re0 为 default route；dmesg 里 wlan0 DOWN/UP 抖动不涉路由，非故障。
- 模板 `freebsd/gitlab-runner-config.toml.example` 已按最终态重写（含 E93 全套注释与部署清单）。

## E94 CI job token 继承流水线用户 ⇒ 子模块 403（2026-10-01）

**现象**：AAS !50（feat/ci-ccache-cache）由 wf-15 以 `svc-release` 自动合并后，develop 流水线 #538 全部 28 job 死于 get_sources：`remote: Insufficient permissions to pull from the repository of project #6`（swisseph 子模块，403），晋升 MR !51 卡 `ci_must_pass`。

**破案线索**：同日 MR 流水线 #535（触发者 root）子模块克隆成功；仅 develop/test/main 等**分支流水线**全灭。差异变量＝流水线触发用户。

**根因定论**：GitLab CI job token 权限**继承自触发流水线的用户**；svc-release 在 swisseph(project 6) 无成员身份 ⇒ 403。job token 白名单（p6 allowlist 已含 p7）与此无关，属于第二套独立机制。E90 的 `merged_by=svc-release` 判据使 svc-release 成为全平台分支流水线的常态触发者 ⇒ 任何含子模块的仓库都会踩中。

**修复**：`svc-release`(uid=9) 加 swisseph Reporter（access_level=20）→ #538 重试 28/28 全绿 → !51 原生 mwps 自动合并。

**通则（平台级）**：凡被 svc-* 账号合并/触发的仓库，其**全部子模块目标仓库**必须授予对应 svc 账号 Reporter；新增子模块或新增 svc 账号时同步检查。

**API 陷阱（附记）**：受保护分支（develop/test/main）的流水线无法用 `POST /pipeline?ref=<branch>` 手动补触发——workflow 规则 `$CI_COMMIT_BRANCH && $CI_OPEN_MERGE_REQUESTS → when: never` 会拦（这些分支恒为开放晋升 MR 的源分支）；只能靠真实 push 或 job/pipeline retry。


---

## E106 统一项目任务卡「恢复链」——卡只进不出的断链根治（2026-10-02）

**现象**：AAS 统一卡 #10 记录 pipeline 616 失败，但该流水线早已全绿，卡片仍永久停在失败态。

**铁证链（全部 API 实测，非推测）**：

| 时刻 UTC | 事件 | 证据 |
|---|---|---|
| 10:40:37 | job #3970 `golden_diff_test` **failed**（script_failure，C5 断言漂移） | GitLab `GET /projects/7/jobs/3970` |
| 10:51:55 | wf-02 webhook 执行 **6904**（`mode=webhook`，**实时**）→ 建卡 #10 | n8n executions API |
| 11:04:47→11:05:35 | job retry，新 job **success** | GitLab jobs API |
| 11:05:35 | pipeline 616 整体 **success**（26 job 全绿） | GitLab `GET /projects/7/pipelines/616` |
| 事后 | **#10 仍 `opened` + `notes=0`** | GitLab issues API |

**根因**：wf-02「CI 失败?」IF 条件 `isPipeline==true AND status=='failed'`。恢复事件（`status==success`）命中 false 分支，而该分支在 `connections` 里是**空数组** ⇒ 直接丢弃。全流程无「恢复即回收」节点。

**改造**：挂 IF 原先为空的 false 分支，接恢复链
```
CI 失败?(false) → CI 恢复判定 → 查恢复统一卡 → 查恢复卡评论 → 恢复评论构造 → 恢复执行
```
- **挂 false 分支而非新增 fan-out**：不给「归一化事件」加第 3 条分支，规避 E104「单节点 fan-out 第二分支丢 item」。
- **判定用 Code 不用 IF**：E104 —— IF/Switch 经 REST API 新建/PUT 的 `leftValue` 运行时不被求值，一律走 false。
- 只认 `success/canceled/skipped/manual`；`running/pending/created` 静默丢弃。
- 卡不存在则丢弃（绝不为「成功」凭空开卡）。
- 动作 = 追加 ✅ 恢复评论 + 打 `ci::resolved` 标签；卡保持 `opened`（一项目一常驻卡语义）。

**v1 幂等闸空转（实测抓出）**：首版闸门遍历 `.all()` 想拿评论数组，但接线里**没有查评论步骤**，拿到的是卡对象 ⇒ 闸门从未生效。实测表现：同一 pipeline 重投两次，notes 1→2 重复评论。修法=插入「查恢复卡评论」HTTP 节点显式拉 notes；修复后连发两次 notes 稳定。

> **教训**：指纹幂等闸的前提是「闸门的数据源真的到位」。光看代码里写了 `if (指纹匹配) return []` 没用——得确认它遍历的东西真是那些指纹。

**wf-16 定位调整**：用户判定 15min 轮询不可接受。实测确认 webhook 是主链路（建卡延迟 ~11s、`mode=webhook`，job retry 场景必然覆盖）→ wf-16 降级纯兜底，cron `*/15`→`*/45`（ID 亦已变：旧 `LEiWJHj36US9cgGt` Not Found，现 `skRqFqD3uXBn82kB`）。去重闸已使重发幂等，降频不损正确性。

**历史卡治理**：
- p7 #10：清验证期测试数据 → 补正式归档评论（引用 job #3970 → retry → success 全链证据）→ `ci::resolved`。
- p3 #158：撤销自动化误打的 `wb-type::noop` + `triage::done`（它是常驻卡本体非事件单，终态标签会让机器无法区分「卡已废弃」与「卡上事项已办结」）；卡内 3 条 CI 记录定性为**假指纹测试探针**（pipeline 999903/999904/999905 + `uni-sha-0X` 非 40 位 SHA，API 404）。

> ★ **标签增删必须在同一次 `PUT` 内完成**：先 remove 摘掉 `wb-type::unified-task` 再 add 失败，卡片会失去统一卡身份 ⇒「查统一任务卡」按标签查不到它，find-or-create 会另开新卡，原卡永久「隐身」。

**API 坑补充**：
1. `/rest/*` 内部 API **只认 cookie 会话**，不认 `X-N8N-API-KEY`（后者在 activate/deactivate 上 403）。用 `.secrets/n8n_account.txt` 两行（邮箱/密码）POST `/rest/login` 换 cookie。
2. GitLab `GET /projects/:id/hooks` 的事件订阅是 `*_events` **布尔字段**（`pipeline_events`/`push_events`…），**不是** `events` 字典——按 `events` 读会全部落空，误判「未订阅」。
3. 内部 `activate` 端点是 `POST /rest/workflows/{id}/activate {versionId: <当前>}`（E84）；PATCH 只存草稿。

**验证**：恢复链生产实测 notes 0→1 + `ci::resolved`（10s 内）；幂等实测连发两次 notes 稳定；失败链回归发 failed 事件仍能追加评论；仓库同步 13 项断言全 PASS；ci_lint 101/101 PASS。

**闭环**：!217（feature→develop）→ !218（develop→test）→ !219（test→main），全部 `merged_by=svc-release`，三端树一致 `cf9fdaf9`，开放 MR 归零。

---

## E95 流水线故障自动处理机制深查（2026-09-30）

**定论**：pipeline_events webhook 已达 n8n，但 wf-02 的 CI 失败分支**只建告警 issue（去重追加评论），零处置** —— 无重试/无分类/无自愈/无解除。

**实证**：#542（AAS main）`golden_diff_prod` 失败挂 1h+ 无自动处理；告警 issue #139–#144 全部人工修复且**事后不自动关闭**（流水线已绿 issue 仍开）。

**故障类别学样本**（C1–C7 的来源）：瞬态类（可重试）／基础设施类（E91 pf、E93 cache 卷，重试无用须修配置）／权限类（E94 子模块 403，须授角色）／竞态类（E90 405·MWPS 丢失）／业务类（golden diff、编译错，须人或AI 分析）。

**API 陷阱**：n8n 2.x REST 登录字段 = `emailOrLdapLoginId`；workflow 列表端点**不含 nodes**，须逐个取详情。

---

## E96 AAS #542 flaky 诊断翻绿（2026-09-30）

**排查链**（逐层实测）：同树 dev 档过、prod 档挂 → 脚本仅差 `TIER`（未实际使用）→ 本地 Windows 复现正常（region: USA, New York）→ 同 job 同断言先 `[ok]` 后 FAIL → **job retry #3702 同 commit 全绿（39s，bind-mount ccache 热缓存生效）** ⇒ 确证 **flaky**，#542 翻 success。

**通用判据**：**同 commit 的 job retry 能翻绿 ⇒ flaky 确证**（重试是flaky 的判别式，非修复手段）。

**挂账**：golden 冒烟 FAIL 应回显实际输出（`$CY`）便于诊断；CI 编译警告被 `>/dev/null` 吞掉无法治理。

**API 陷阱**：`GET /jobs?name=` 过滤在本实例**不生效**（返回全量）；MR `head_pipeline` 长期 None 时用 MR-pipelines 端点补触发。

---

## E97 合并违规纠偏 + 平台晋升链根治（2026-09-30）

**用户纠偏（铁律）**：合并必须走平台链路（wf-02 → wf-15/wf-13 → svc-release），**AI 不得用手动 curl 命令合并**。判据：`merged_by == svc-release`。

**根因三连**：
1. 除 AAS 外的项目**缺 `HITL_MODE` 变量** ⇒ wf-15 fail-safe 走人工审批 ⇒ 晋升卡挂起；
2. **auto 分支缺流水线自愈**：`head_pipeline=None` 时设 MWPS 报 400，被 `onError=continueRegularOutput` **静默吞掉**（沉默失败模式实锤）；
3. v2/v3 设计文档**未登记 `docs/README.md`** ⇒ dev 档不查、test 档 `govern_standard` 爆 FAIL。**门禁有效，欠账暴露。**

**修复**：7 项目全量设 `HITL_MODE=auto`；wf-15 补「查MR流水线→判→缺则补触发(root 凭据防 E94)→等 20s→MWPS」；补登文档索引。**首次全程零手动闭环**（约 1 分钟，三分支树一致）。

**API 陷阱**：wf-15 webhook 鉴权头 = `X-Gitlab-Token`（值在 `.secrets/webhook_secret.txt`，owner REST 不回凭据值）；**GitLab commits API 不返回 `tree_id`** ⇒ 树一致判据必须用 `git rev-parse <branch>^{tree}`。

---

## E98 v3 P0+P1 落地 + 链路二次自证（2026-09-30）

- 双 ghost 任务创建（AAS + 平台，HOURLY出队；**rrule 最低粒度 = 小时，15min 不可行**），prompt 自包含。dry_run 预览 11 项待分诊（E97 链产物 + 真实失败案例 = 现成评估集）。
- **wf-02 改造**（去 project=3 硬编码 → 归属项目穿链 + `wb-ci-fingerprint` 机读块）。
- **桥接世代校正**：`gitlab_mcp_server.py` 默认 URL `:8080`→`gitlab.local`(:80)；`bridge_cli.py` N8N_BASE `127.0.0.1:5679`→`192.168.10.10:5678`。
- **链路二次自证** ⇒ **平台链路已是默认合并路径**。

---

## E99 E96 挂账清偿：golden 冒烟可诊断化（2026-09-30）

- **AAS CI 修复**：`golden_diff` job 编译输出 `>/dev/null` → `tee` 落日志 + `tail` 控噪 + 警告计数；`set -eo pipefail`（**tee/tail 管道会丢真实退出码**）；冒烟 FAIL 全部附实际输出。
- ★ **生成器陷阱**：`gen-gitlab-ci.py` 的 golden job 脚本是 **f-string**，shell `{ ...; }` 必须双写 `{{ }}`，否则 SyntaxError 且 **yml 保持旧版静默不更新**。⇒ **改生成器后必须核验 yml 含新标记**（本次靠文件时间戳对账发现）。
- **小瑕疵**：wf-15 自愈与原生流水线注册竞态可产生**双流水线**（同 sha 同跑）—— 无害但浪费 runner 配额（`concurrent=2` 敏感）。

---

## E100 ghost 首轮验收 + wf-15 防重补丁（2026-09-30）

- **ghost 首轮 PASS**：队列 11→0 全消费。真实失败案例的 RCA 质量达设计预期 —— C5 分类正确、**证据链实取 job trace**、状态感知（识别已自愈）、护栏合规（零写动作 + ghost 声明 + 审计脚注）；陈旧审批卡正确 noop。
- **wf-15 自愈防重**：补「等 8s → 查MR流水线(复查) → 判 → 仍缺失才补触发」第二判定环（GitLab 原生注册 ~3s 窗口 < 8s 等待）。
- ★ **n8n 补丁模式固化**：新节点**复制现有节点 json**（保credentials 引用）+ uuid 重生成 + 连线重排 + PATCH（body=`name/nodes/connections/settings`）+ activate + 回读校验。**幂等护栏：补丁节点已存在则中止**。
- n8n 允许跨层级引用任意上游节点，`$('判MR流水线')` 可引用非直接上游，无需改名。

---

## E101 挂账三连清偿（2026-09-30）

- **stale 告警清理**：hub 24 个 `[n8n] CI 失败` issue 逐个核实后**带审计注记**关闭（已翻绿 / 被后续绿链取代 / 根因已修 / 过保留期）。**今后告警实时落归属项目不再积压。**
- **凭据外置**：`n8n_e89_hitl.py` 里一键放行 token 硬编码改读 `.secrets/wb_click_token.txt`（不入码）。`.secrets/` 确认 gitignore。
- **P2 propose 档设计入库**：① autofix MR 必须带 `requireApproval=true` **显式覆盖** `HITL_MODE=auto`（wf-15 判据链第 1 优先级）＝「开臂不动合」闸门；② 防回环三闸；③ **实现缺口 = bridge_cli 需新增 3 ops**。

---

## E102 P2 propose 档编码实施（2026-09-30）

**bridge_cli 3 ops 落地**：
- `retry_job`（C1）：**仅 failed 态可重试**，svc-triage 身份，dry 支持；
- `set_mwps`（C2）：PUT `/merge`；**autofix MR 一律拒绝**（开臂不动合）；**head_pipeline 缺失拒绝**（盲挂必 400 静默吞，E95 教训内建）；
- `open_fix_mr`（C5）：`fix/autofix-*` 分支 + 提交 + MR（审计块）；**不自触发合并链**；单项目单日上限 5；分支已存在即拒（迭代 ≤3）。

**防回环闸①**：`sync` 对 `fix/autofix-*` 的 MR 事件不入队。**wf-02 闸门补丁**：push 路径跳过 autofix 分支（防push+MR-open 双触发双审批卡）；MR-open 对 autofix 输出 `requireApprovalJson='true'`（**字面量规避 n8n 模板 null 渲染**）。**wf-15 零改动**。

**API 陷阱**：commits API `?sha=develop` 偶发返回**错误 ref 的 HEAD**（显示 main 的 merge commit）⇒ 以 `git fetch + git rev-parse` 为准。

---

## E103 §12.4 首单验收 —— 受控案例制造 + 平台链第 6 次闭环（2026-09-30）

- **制造受控案例**：功能分支新增 `docs/AUTOFIX-SMOKE-CASE.md`（双重身份 = 真实知识 + **故意不登 README 构成 C5 登记类**）。平台链全自动：wf-02 建 MR → svc-release 合并 → 流水线 success，~45s。
- ⚠️ **操作瑕疵（重要）**：`PUT description` 是**覆盖**非追加，原描述丢失。⇒ **以后一律用 note + close，不要 PUT description。**
- ★ **镜像漂移确认真实且扩大**：gitlab 三分支已推进，但 **cnb 与 atomgit 三分支全停在更早的 commit**（双端均缺最近两次晋升）。根因：E97 以来六次闭环**全为 gitlab 单端**，双镜像端 MR 未跟进。
  **通用判据：三端同步不是「推了就行」，每次晋升都要三端各自走 MR。**

---

## E104 §12.4 Gap3 根因定位 + 根治（2026-10-01）

**双重 n8n 陷阱（非业务 bug）**：
1. **IF/Switch 的 `conditions[].leftValue` 经 REST API 新建/PUT（bare `={{ }}`）时运行时不被求值** ⇒ 一律走 false；
2. **单节点 fan-out 到两分支时，第二分支收不到 item**。

两者叠加 ⇒ `if-autofix`（API 新建 + judge-promote 第二分支）**从未触发** ⇒ autofix MR 永不挂卡。

**验证链**：合成 MR-open 喂 live wf-02 → `if-promote`（UI 建/第一分支）能触发 wf-15、`if-autofix`（API 建/第二分支）永不触发 wf-08；replica 单分支跑通、双分支才坏 ⇒ **坐实 fan-out 第二分支丢失**。

**根治**：路由弃 IF/Switch，改**单 Code 节点 router** 算出 `url`/`body` + 下游单个 httpRequest（`url={{$json.url}}` / `jsonBody={{$json.body}}`）。生产验证：合成 NORMAL 走 wf-15、合成 AUTOFIX 走 wf-08，**双路均 OK**。

> **通则：n8n 里判逻辑一律用 Code 节点；扩链路优先挂「原本为空的分支」而非新增 fan-out。**
> 详见 skill `n8n-silent-failure-diagnosis`。

---

## E105 wf-13 双缺陷（根因级）（2026-10-01）

**① 重试环断链**：`可重试?` 读 `$json.retry`，但合并失败后流入 item 是**合并 HTTP 响应**（无 `retry` 字段，`retry` 在 `判流水线` 的输出里）⇒ 恒 false，**12 次轮询环从未启动**。
修法= 新增 Code 节点「合并响应整形」（合并生效? false → 整形 → 可重试?），**不动 IF 节点**以规避 E104。

**② waiting 自愈死锁**：判定与计划**只认 `approval::waiting`**，而 `汇总：无法合并` 写的是 `release::waiting`（`approval::waiting` 全平台无人生产 = 死代码）⇒ 卡进 waiting 后 wf-12 重投被 not-actionable拦、人工再投也被幂等守卫挡，**谁也救不回**。
修法 = `hasWaiting` 补认 `release::waiting`。

> ★ **教训：标签的生产者/消费者必须成对核对**（用 `label_map.py` 全平台扫生产者与消费者）。
> 只查消费者会漏掉「生产者写A、消费者认 B」这类静默死锁。

**v3 P0.1 一项目一卡**（用户拍板「不要每次建新单」）：CI 分支重构为「查统一任务卡 → find-or-create → 执行」。生产实测：两条合成事件 → **恰好 1 张卡 + 1 条追加评论** ✓。

**流水线报错静默丢失根因（exec 6460）**：旧节点用字符串模板手拼 JSON body，sha/ref 特殊字符炸 JSON（`Unterminated string at position 818`）⇒ 失败事件没建单。
**修法：Code 节点构造 JS 对象 + `jsonBody={{$json.body}}`，结构上免疫特殊字符。**

**测试载荷坑**：webhook 节点的 `headers` 是 **HTTP 请求头**，`X-Gitlab-Event` 必须放真实 HTTP 头；body 直接放事件体（勿再包一层）。

**n8n 版本激活有「延迟生效」现象**：部署后新版本可能要等一个触发周期才跑新代码 ⇒ **部署后验证要等一个周期，别立刻下结论**。

---

## E107 架构拍板：取消每项目会话，改为 AIO 单会话多项目并发（2026-10-02）

**用户纠偏（AI 走偏的典型）**：误以为 WorkBuddy 服务不正常，另起 `codebuddy --serve`(:8787) → **全端点 502 `upstream connect failed`**。
真相：**桌面版一直正常**（11 个进程在跑），另起的实例是孤立的，它要找的 upstream 就是桌面版内的运行时。
⇒ **「起错了」不等于「服务坏了」**。另起独立实例前先确认既有实例的边界。

**关键认知订正（两条硬证据）**：
1. `~/.workbuddy/tasks/<uuid>/1.json` 内容与**当轮TaskCreate 第 1 项逐字相同** ⇒ `tasks/` 存的是 **TaskList 任务清单**，不是会话；
2. `tasks/software-zm-round4/` =某项目 30 项任务，**目录名可自定义语义名** ⇒「一项目一任务」的先例本就存在。

（`POST /api/v1/jobs` 契约确实存在且带 `cwd`，但那是 **CLI 独立部署**路径，桌面版场景用不上。）

**决策**：只保留 AIO 一个会话，代价是必须同时扛多项目并行 + 多问题并发。
**落地**：`.workbuddy/PROJECT_REGISTRY.yaml`（项目台账单一真值源）+ `.workbuddy/MULTI-PROJECT-DISPATCH.md`（并发规范：T1–T5 铁律 / 三级并行 L1-L3 / 写锁协议 / 上下文隔离）。
详见 skill `multi-project-dispatch`。

---

## E109 多项目并行实测 + 平台级权限缺口（2026-10-02）

**L1 跨项目并行实战验证通过**：同一轮内并行处理 3 个项目（两个 fetch 对齐 + 一个改动提交 + 权限批量修复），**零互扰、零上下文串味**。

★ **两个「我判断错了」的纠正（都用数据推翻自己）**：
1. **别只看本地 `git branch` 就断言远端缺分支** —— AutoCADAI/swisseph 本地只见 master，但远端 develop/test/main **齐备且已保护(push=40)**，缺的只是本地克隆没拉。
2. **别用字节数判「内容增删」** —— Markdown 折叠使字节数与内容量脱钩（ZSK MEMORY.md 字节 23529→22070 但要点 **78→93 条**，差点误判成「删减/回退」）。**判据用要点条数。**

★★ **平台级缺口（E109 铁律）**：ZSK push 被 wf-02 **正确判定**（`shouldPromote=True`），但 **wf-15 报 404 Project Not Found，MR 静默不建**。
根因：**svc 账号矩阵只覆盖 p3/p7**，p1/p2/p4/p5 只有 root、p6 仅 svc-release。
**症状极具误导性** —— 判据全对，只是 wf-15 挂了，看起来像"平台链路坏了"。

> ★ **新建 GitLab 项目必须同时铺 svc 账号，否则永远走不了平台自动晋升链。**
> 固定 uid：svc-triage=3(30)、svc-dev=4(30)、svc-review=5(20)、svc-qa=6(30)、svc-release=9(**40**，受保护分支要 Maintainer)。
> ⚠️ `POST /projects/:id/members` 的 `user_id` **必须传数字 uid**（传用户名报 404 User Not Found）；对尚未成为成员的用户，`PUT` 也会 404 ⇒ **必须 POST 新增**。

**旧拓扑残留**：部分项目 remote 仍指 `gitlab.local:8080`（旧实例，**现 502**）+ 旧 token；现行平台在 **80 端口**。
替换 token **必须用 Python 正则** `re.sub(r'(https?://[^:/@]+:)[^@]+(@)')` —— sed 的字符类会被 PAT 里的 `.` 截断只换前半段。

**排障纪律**：★ **别用 GitLab Events API 判「事件有没有发生」**（有延迟/分页，我曾据此误判"无 push 事件"，真相在 n8n exec 7203 = Push Hook）。**以 n8n 执行详情为准。**

---

## E108 统一项目任务卡废除 → 事件派发信封 + FreeBSD 控制台刷屏根治（2026-10-02）

### A. 架构变更：统一卡废除

用户拍板：AIO 改单会话多项目并发后，**统一项目任务卡失去意义** —— 它只是公告板，不是任务本体。

**wf-02 15 → 9 节点**：删 9 个（查统一任务卡 / 查卡评论 / CI 路由 / CI 执行 + E106 整条恢复链 —— **无卡可回收故一并撤**）；新增 3 个派发节点。接线：

```
CI 失败?(true) → 读事件队列(GET) → CI 派发判定(Code) → 写入队列(PUT)
```

**落点**：`.dispatch/ci-events.jsonl`（JSONL，一行一事件），位于 **dispatch-events 分支（不受保护）**。

**五个实测坑（逐个有 exec 记录为证）**：

1. **节点顺序反了** —— Code 里读 `$(上游节点)` 但上游排在它之后 ⇒ `hasn't been executed`。
   **通则：Code 里用 `$(上游)` 取数据，该节点必须真在上游；写完必核对「引用关系」与「连线顺序」。**
2. **单花括号 URL** —— 写成 `{encodeURIComponent(...)}`，n8n 只认 `{{ }}` ⇒ 字面量发出 ⇒ 404。
   ⇒ 路径在部署脚本侧预编码成 `%2F` 硬编码。
3. **`ref` 是必填查询参数** —— files API 漏了 ⇒ `400 ref is missing`。
4. **受保护分支会正确 Forbidden** —— n8n 用 svc-triage(30) 而 develop 需 Maintainer(40)。
   ★ **保护在正常工作，不绕过、不提权** ⇒ 改放不受保护的专用分支；
   这也让运行时数据不必占用受保护分支的权限预算（不破坏最小权限）。
5. **双重 base64** —— files API 返回的 `content` 本身是 base64，n8n 可能再解一层
   ⇒ 追加时把上一行 base64 文本当正文又写一遍，**文件被污染**。
   修法：`looksBase64()` 自适应归一 + 过滤污染行 + **纯 JS base64 编码**（不赌沙箱是否注入 Buffer）。

**验证**：端到端 6s 落盘（全字段正确）；同 event_id 重投 2 次零重复；本地回归覆盖
base64 输入 / 明文输入 / 幂等拦下 三场景全 PASS。

### B. FreeBSD 控制台刷屏根治

**现象**：无人登录（`0 users`、8 个 getty 在跑）时控制台仍被刷满。

**实测定位（非推测）**：

- `dmesg | grep -c "prctl option 35"` = **1292 条，占内核日志 93%**（另一类 `prctl option 1398164801` 102 条）；
- 噪音源 = **linuxulator 模拟的容器内命令**（basename / uname / git-lfs / rm / true）每次调
  `prctl(PR_SET_NAME)` 打一条 unsupported；
- 另一类：runner 的 **ANSI 转义**日志进 `/var/log/messages`；
- 宿主实测 `hw.ncpu=4`、`hw.physmem=8446173184`（≈7.9GB）。

★ **E88 的诊断是错的**：`/etc/sysctl.conf` 里早有 `compat.linux.debug=1`，注释写着
"silence linuxulator prctl noise" —— **实测无效**，它只管 linuxulator 调试总开关，
**不覆盖 PR_SET_NAME 这条路径**。该行保留（无害）但不再指望。

**修法**：`kern.log_console_output=0` —— **只关「内核消息打到控制台」，日志记录照常**。
**受控探针双向验证**：置 0 期间 dmesg 行数不变；再用已缓存镜像跑 podman ⇒
dmesg **+5 行**、最近 40 行含 24 条 prctl ⇒ **屏幕清净 + 故障后可查证，两者兼得**。
备份 `/etc/sysctl.conf.bak-e108`。

> ★ **通则：治噪音先分辨「记录通道」还是「输出通道」。** 只关输出通道可在不丢可查证性的
> 前提下治刷屏；直接清日志 / 关记录是破坏性的。

**写配置防坑**：多层 shell 转义（paramiko → sh -c → printf）会把命令打散（首次 rc=2 失败），
改用 **SFTP 直写文件 + doas cp 安装**，一次成功。

---

## E110 ZSK 文件读不出（EACCES）根因＝外接盘坏块（2026-10-03）

**症状**：`assets/data/math-chapters-numtheory-basic.js`（100846 B）用 Python/Node 读报
`EACCES`，导致 `check_kb.js` 整体中断（EIO）。但 `cat` / `head` **能正常读出内容**。

**逐层定位（受控探针）**：

| 手段 | 结果 | 推论 |
|---|---|---|
| `stat` | 权限 0644、links=1、无 flags | **不是权限** |
| `cp` | `error reading: Input/output error` | 另存也不行 |
| `dd bs=1k count=20` | 成功 9.3 MB/s | 小块正常 |
| `dd bs=1k`（全量） | **只得 86016/100846 B**，速率掉到 **9.3 kB/s** | **磁盘坏块** |
| 逐 4KB 扫 | offset **86016 处 0 records**，前后正常 | 坏区边界明确 |
| 同目录 `git show > _probe.js` | 100846 B **可读** | 目录正常 ⇒ **inode 级损坏** |
| `mv` 改名 | `Permission denied` | 坏区影响**元数据操作** |

**修复（内容零损失）**：删损坏文件 → 清理 stale `.git/index.lock`（前序命令崩在锁上，
age=74s 且 0 个 git 进程 ⇒ 判定 stale）→ **`git checkout-index -f`** 从索引重建
（⚠️ `git checkout` 在「内容与 HEAD 一致」时**拒绝重写**，必须用 `-f`）→ `core.autocrlf=true`
会转成 CRLF，字节级归 LF 后与 git blob **完全一致**（100846 B）。

**终态**：全仓扫描 109 个文件 **0 个不可读**；`check_kb.js` **全绿 PASS**
（并同时验证 E109 提交的正则修复 + 反向孤儿检测生效：「引用 20 / 磁盘 20 ｜ 无孤立文件」）；
工作区 `git status` 干净。

> ★ **通用判据**：
>
> 1. **「不同工具读同一文件结果不同」⇒ 大概率不是权限问题** —— `cat` 能读而 Python/Node 不能时，
>    别在 ACL 上空转，去测**读取模式与物理扇区**（`dd` 分块读 + 计时，速率掉 3 个数量级 = 坏区特征）。
> 2. **`Permission denied` 也可能是坏块伪装** —— `mv` / `cp` / `rm` 全报权限错但 `stat` 正常时，**别信 errno**。
> 3. 文件级坏块的标准修法 = **从 VCS 重建**（`rm` → `git checkout-index -f`）。

---

## E111 给无 CI 的仓库建第一道门禁（swisseph）+ 工具方言与 pipefail 两条通则（2026-10-03）

### 背景
台账复查发现 **swisseph / AutoCADAI / ci-images / isolated-vm 四个项目无 `.gitlab-ci.yml`**，
违反「门禁先于分支」铁律。swisseph是平台里唯一「有真实编译产物却零门禁」的仓，风险最高，先补。

### 门禁按项目性质定制（不套模板）
本仓是 Swiss Ephemeris C 源码（35 .c / 23 .h + Makefile），唯一交付物 `libswe.a`：

| 档 | 范围 | 检查 |
|---|---|---|
| lint | 所有分支 | gmake 编译 / 产物存在 / 编译器告警计数 / 行尾体检 |
| govern | test+main | 头文件自洽 / 无凭据 / 体积 200MB / README |
| strict | main | `-Werror` 零告警 |

**终态：pipeline #672 SUCCESS，三档全绿**；三级晋升 `!5→!6→!7` 全 `merged_by=svc-release`。

### ★★ 我连着四次判错根因（教训值最大）

| 轮次 | 我判的根因 | 实测真相 |
|---|---|---|
| exec 4059 | CRLF ⇒ 归LF 62 文件 + 改 .gitattributes + 行尾改阻断 | ❌ 三处全无效 |
| exec 660 | 还是 CRLF（SSH 看字节 + API 查 blob 都显示 LF）⇒ 困惑 | ❌ 字节确实是 LF |
| exec 665 | strict 档是 `ar: warning` 误抓 | ⚠️ 判据要改，但只是附带 |
| exec 667 | 不知道 ⇒ 猜「grep 无匹配返回非 0」 | ⚠️ 方向对，但用假设浪费一轮 |

**真根因**：FreeBSD 上 `/usr/bin/make` 是 **BSD make**（不支持 `ifeq`/`else`/`endif`），
`/usr/local/bin/gmake` 才是 **GNU Make 4.4.1**。
那些 `Invalid character` / `Invalid line` 噪音是**BSD make 解析 GNU 语法的抱怨**，不是文件坏了。
实测 `gmake -n` 同一目录 rc=0。

### ★★★ 两条可复用通则（比门禁本身更有价值）

**1. 报错出现工具的「看不懂」类噪音（Invalid character / Invalid line / syntax error）时，
先确认用的是不是该工具的方言。** BSD make vs GNU make、GNU sed vs BSD sed、bash vs sh
都有这类差异。**同一目录换另一个实现空跑一次，往往一步到位。**

**2. 在 `pipefail` 环境下「用 grep 统计」必须显式处理『无匹配』这一正常态。**
grep 无匹配返回 1 是 POSIX 语义，但在 pipefail 下连带整条管道失败 ⇒ 脚本静默中断。
探针实测（FreeBSD bash 5.3.20）：

| 条件 | 有匹配 | 无匹配 |
|---|---|---|
| `set -e` | rc=0 | rc=0 |
| `set -eo pipefail` | rc=0 | **rc=1** |
| `set -eo pipefail` + `\|\| true` | rc=0 | rc=0 |

### ★ runner 的 description 不是 tag（导致 job 永远 pending）
初稿把 runner 描述当 tag 写进 CI，**流水线永远 pending 且不报错** ——
看着有门禁，实际从不执行，比没有门禁更危险。

| runner | description | **真实 tag_list** |
|---|---|---|
| #1 | freebsd-shell | `['shell', 'freebsd']` |
| #2 | freebsd-docker-podman | `['docker']` |

★ **列表级 API `GET /runners/all` 的 `tag_list` 返回 null**，必须查
`GET /runners/{id}` 详情才看得到。

### 顺带修正的三处判据盲区
- **判编译失败不能只 grep `error:`** —— 漏了 make 自身的 `Fatal errors encountered`
  （**无冒号、大写 F**）与 `Invalid line`/`Invalid character`，
  会把「make 已罢工」读成「编译无 error」，白绕一圈。
- **判「代码有告警」要按工具名收窄** —— `ar: warning: creating libswe.a` 是 binutils
  建库时的常规提示（延迟创建符号表），不是代码问题，但含 `warning:` 会被抓到
  ⇒ **strict 档误判会卡住晋升**。
- **别用 bash 的 ANSI-C 引用**（`$'\r'` 这类）在 GitLab YAML 折叠 + `/bin/sh` 组合下会被截断，
  表现为「脚本解析失败、零输出、exit 1」。改用 `$(printf '\r')`。

### 方法论教训
**能用探针确定的，别用假设。** 我为「CRLF vs 方言」这个歧义白改了两轮文件内容
（归 LF 62 个文件、改 .gitattributes、行尾 WARN↔阻断反复切），
最后一个 5 行探针脚本（上传到 runner 跑）就定了案。
**改内容前先用「另一个实现」验证假设。**

完整实战清单已沉淀为 skill `ci-gate-first`。
