---
name: vagrant-virtualbox-ops
description: ⚠️【已退役 · 仅作档案】本地 DevOps 平台在 **VirtualBox** 上的平台层技能：natnetwork/host-only 网络与端口转发、VBoxManage 创建/管理虚拟机、vagrant virtualbox provider 盒子工作流、无 Guest Additions 时的控制台接管救援。**该平台已整体退役**（2026-09-18 起换代到 WSL2 + 原生 docker-ce）——`VBoxManage` 管的两台生产 VM 已不存在，`DevOpsNet` natnetwork 与 host-only `192.168.56.x` 寻址体系全部作废，照做必然失败。现役平台层请用 `wsl2-docker-devops-platform`（脚本在 `devops-infra/wsl2/`）。保留本技能的唯一价值：VirtualBox 平台的操作方法与迁移期排障档案。
agent_created: true
---

# vagrant-virtualbox-ops — VirtualBox 平台层（📜 已退役）

> ## 📜 本技能已随 VirtualBox 平台退役（2026-09-25 标注）
>
> **不要按本技能操作现役平台。** 现役平台是 **WSL2 + 原生 docker-ce**（一个发行版内 4 个容器），
> 没有 VirtualBox、没有 `VBoxManage`、没有 natnetwork/host-only 双网卡、没有端口转发 1922/2222/5679。
>
> | 本技能概念 | 现役对应 |
> |---|---|
> | 两台生产 VM（gitlab-ce / n8n） | 一个 WSL2 发行版 `Ubuntu` 内的 4 个容器 |
> | `VBoxManage startvm/controlvm` | `wsl2\devops-start.cmd` / `devops-stop.cmd`；容器 `docker compose up/stop` |
> | natnetwork `DevOpsNet` 192.168.77.0/24 + host-only 192.168.56.0/24 | 宿主直接 `127.0.0.1` + docker 发布端口 |
> | 端口转发 127.0.0.1:1922/2222/8080/5679 | 不再需要（本机即宿主） |
> | 平台救援（screenshotpng + keyboard 接管） | `wsl --shutdown` 重启发行版；宿主侧取证见技能 §6 |
>
> **现役替代**：`wsl2-docker-devops-platform`。路由见 `devops-ops-runbook` §0。

> **边界**：本技能只管 **VirtualBox 平台本身**（网络、VM 生命周期、平台救援通道）。
> - gitlab-ce / n8n 的**日常启停、服务健康、guest 内配置** → `gitlab-service-ops`（服务层）
> - GitLab **应用数据操作**（流水线/MR/项目…）→ `gitlab-cli-skills`（业务层，glab）
> - 拿不准先看 `devops-ops-runbook` §0 路由决策树。

## 0. 平台架构速览

- 宿主：Windows 11 + **VirtualBox 7.x**（`C:\Program Files\Oracle\VirtualBox\VBoxManage.exe`）。
- 常驻 VM：**gitlab-ce**（FreeBSD 14，.77.10/.56.10）、**n8n**（Ubuntu 22.04，.77.11/.56.11）。
  磁盘 `C:\VirtualBoxVMs\{gitlab-ce,n8n}\*.vmdk`（2026-09-03 自 E: USB 迁 C: NVMe，见 OPS-GUIDE §4.24/§4.25）。
- **双网卡（OPS-GUIDE §4.27 铁律）**：
  - NIC1 = natnetwork `DevOpsNet` `192.168.77.0/24`（网关 .1）→ guest 出网 + guest↔guest；
    **宿主侧无网卡、不可直连**（不是防火墙）。
  - NIC2 = host-only `192.168.56.0/24`（宿主 .1）→ 宿主→guest 直连，无网关。
- 宿主端口转发（natnetwork）：gitlab-web 8080→.10:80、n8n-web 5679→.11:5678、ssh-gl 1922→.10:22、ssh-n8n 2222→.11:22。
- 选型理由（为何 VirtualBox + natnetwork）：见 OPS-GUIDE §4.23（qemu-img 读不了新 VHDX、natnetwork 比 VMnet1+NAT 干净）。

## 1. 网络

### 1.1 natnetwork `DevOpsNet`（复刻 192.168.77.0/24）
```powershell
VBoxManage natnetwork add --netname DevOpsNet --network 192.168.77.0/24 --enable --dhcp off
VBoxManage natnetwork start --netname DevOpsNet
VBoxManage list natnetworks          # 确认 Gateway=192.168.77.1
# 幂等脚本封装：scripts\create-virtualbox-net.ps1
```
- 切换/重装平台后若地址段冲突：清旧 VMware 残留（VMnet1 上的 192.168.77.1、`DevOps-NAT-VMware` NetNat）。

### 1.2 host-only 双网卡（宿主浏览器直连 gitlab.local / n8n.local）
```powershell
# 1) host-only 适配器配 IP（仅一次）
VBoxManage hostonlyif ipconfig "VirtualBox Host-Only Ethernet Adapter" --ip 192.168.56.1 --netmask 255.255.255.0
# 2) 给 VM 挂 NIC2（e1000）
VBoxManage modifyvm <vm> --nic2 hostonly --nictype2 82540EM --hostonlyadapter2 "VirtualBox Host-Only Ethernet Adapter"
```
- guest 内 NIC2 配静态 IP 且**不设 gateway**（默认路由留在 natnetwork NIC1）：
  FreeBSD `ifconfig_em1="inet 192.168.56.10 netmask 255.255.255.0"`；Ubuntu netplan `eth1: {dhcp4: no, addresses:[192.168.56.11/24]}`。
- 宿主 hosts：`192.168.56.10 gitlab.local` / `192.168.56.11 n8n.local`。
- 完整恢复过程见 OPS-GUIDE §4.26。

### 1.3 端口转发（natnetwork，注意 [] 语法）
```powershell
# 空 hostIP 用 []，guestIP 用 [ip]；否则报 "Invalid port-forward rule"
VBoxManage natnetwork modify --netname DevOpsNet --port-forward-4="ssh-n8n:tcp:[]:2222:[192.168.77.11]:22"
```

## 2. VBoxManage VM 生命周期

```powershell
# 创建并注册（SATA 控制器挂 VMDK，网卡 82540EM=e1000 接 DevOpsNet）
VBoxManage setproperty machinefolder "C:/VirtualBoxVMs"
VBoxManage createvm --name <vm> --ostype FreeBSD_64 --register
VBoxManage modifyvm <vm> --memory <MB> --cpus 2 --firmware bios --boot1 disk --boot2 net `
  --nic1 natnetwork --natnetwork1 DevOpsNet --nictype1 82540EM --audio none --usb off
VBoxManage storagectl <vm> --name "SATA Controller" --add sata --controller IntelAhci --portcount 1
VBoxManage storageattach <vm> --storagectl "SATA Controller" --port 0 --device 0 --type hdd --medium "<abs path>\<vm>.vmdk"

# 电源 / 状态
VBoxManage startvm <vm> --type headless          # 拉起（无 GUI）
VBoxManage controlvm <vm> acpipowerbutton        # 优雅关机（首选）
VBoxManage controlvm <vm> poweroff               # 强停（仅紧急）
VBoxManage list runningvms
VBoxManage showvminfo <vm> --machinereadable     # 看 VMState / NIC / 转发规则
VBoxManage controlvm <vm> screenshotpng C:\Users\pc\shot.png   # 无头 VM 截屏看引导画面
```
- **生产 VM 勿用 `vagrant up` 拉起**（会得到全新盒子实例，与生产 VMDK 无关）；VBoxManage 是唯一管理方式。
- 宿主开机不会自动拉起（用户要求手动）；需要自启才 `VBoxManage modifyvm <vm> --autostart-enabled on`。

## 3. vagrant virtualbox provider（环境机盒子式工作流）

dev/test/prod 环境机（按需启停）从 generic 盒子拉起，provider 内置无需插件：

```bash
vagrant up dev-linux --provider virtualbox   # generic/freebsd14、generic/ubuntu2204 等有 vbox 变体
vagrant ssh dev-linux
vagrant halt dev-linux
```
- Vagrantfile 用 `vb.customize` 把 nic1 接 `DevOpsNet` natnetwork（环境机加入平台内网）。

## 4. 平台故障救援（guest 无 GA / SSH 全断时的接管通道）

`guestcontrol` 依赖 Guest Additions；无 GA（或版本错配）时用 **截图 + 键盘注入** 接管：

```bash
VBM="/c/Program Files/Oracle/VirtualBox/VBoxManage.exe"
"$VBM" controlvm <vm> screenshotpng "C:/Users/pc/shot.png"      # 看屏幕（Read 多模态查看）
"$VBM" controlvm <vm> keyboardputstring "ufs:/dev/ada0p2"        # 推字符串（guest 键盘须为 US）
"$VBM" controlvm <vm> keyboardputscancode 1c 9c                  # 可一次传多组 make+break
"$VBM" controlvm <vm> changeuartmode1 tcpserver 5000             # 串口（controlvm 专用，对 running VM 生效）
```
- **键盘码（make+break 成对，可一次传多组）**：Enter=`1c 9c`、Tab=`0f 8f`、Backspace=`0e 8e`、
  Ctrl+A=`1d 1e 9e 9d`、Alt+N=`38 31 b1 b8`、Alt+I=`38 17 97 b8`；
  方向键=扩展码 `e0 <code> e0 <code+80>`（右 `e0 4d e0 cd`、左 `e0 4b e0 cb`、下 `e0 50 e0 d0`、上 `e0 48 e0 c8`）。
- **★ TUI/图形安装器的按钮不在 Tab 焦点链中**：Tab 只在文本框/下拉框间循环，**到不了** Abort/Previous/Next/Install。
  必须用 GTK 助记键 **Alt+&lt;首字母&gt;**（Alt+N=Next、Alt+I=Install、Alt+P=Previous、Alt+A=Abort）触发按钮。
- **★ 屏幕回读优先图形(VGA)安装器**：**不要**用串口 `Serial Console` 引导项——串口只在画面变化时下发增量字节流，
  无重绘触发，当前画面**无法回读**（Ctrl-L、重连均不触发全屏重绘，实测皆失败）。
- **坑修正**：`keyboardputscancode` **支持**一次传多个 hex byte（`1c 9c` 及多组连传均实测正常）；
  旧记录"单次仅 1 byte / headless 键盘不稳定需切 `--type gui`"**有误**——headless 下逐屏驱动 PVE 图形安装器全程稳定。
- **★ 在 VBox 里跑嵌套客户机（PVE/KVM）**：宿主须**禁用 Hyper-V/虚拟平台**（`Microsoft-Hyper-V-All`、
  `VirtualMachinePlatform` 置 Disabled + `bcdedit /set hypervisorlaunchtype off` + 重启），VM 加 `--nested-hw-virt on`；
  否则 PVE 内建 VM 只能退化 QEMU TCG 软件模拟。**判定以 `modifyvm --nested-hw-virt on` 是否报 `VBOX_E_NOT_SUPPORTED` 为准**，
  `list hostinfo` 的 nested 字段可能保守误报 no。
- 日常「VM 卡引导」的完整诊断/优雅重启流程 → `gitlab-service-ops` D 节（本技能只管通道，不管服务）。

## 5. 坑表（非迁移类，仍适用）

| 现象 | 根因 | 处理 |
|---|---|---|
| VBoxManage 报 `E:\e\...` 找不到 | Git Bash `/e/...` 被错转 | 用 `E:/...` 盘符风格路径 |
| `guestcontrol` 报 "not ready" | guest GA 过旧（6.0.0 vs 宿主 7.x） | 改 screenshotpng + keyboardputstring/scancode（§4） |
| `changeuartmode1` 不识别 | controlvm 不接受 `uartmode1` | 用 `VBoxManage controlvm <vm> changeuartmode1 ...` |
| n8n 启动卡 "Wait for Network to be Configured" | netplan 写死旧网卡名，systemd-networkd 空等 | `netplan generate` 看可用网卡；netplan 用 `match: {name: "e*"}` 通配；必要时禁用 vboxadd 后 reboot |
| USB 外置盘"突然掉线"，PVE + 两台 VM 一起挂 | 该盘走 UAS(uaspstor)，偶发 I/O 超时 → PVE 磁盘 I/O 停顿 15~18s | ★ **不要在注册表里死磕驱动绑定**（见下三行）。先做两件安全的：① `VBoxManage storagectl <vm> --name SATA --hostiocache on`（把 USB 抖动与客户机 I/O 解耦，最有效）；② `scripts/fix-usb-disk-stability.ps1`（电源类加固，免重启）。 |
| 想"只对该 USB 盘禁用 UAS" | **Windows 未提供可靠开关** | 设备级 `...\Device Parameters\DisableUAS=1` **Win11 不采纳**（写+重启后仍绑 UASPStor）；官方语义 UASPStor 应 Running/`Start=3`。**放弃此路线**。 |
| 把 `UASPStor` 服务 `Start` 设为 4（想停用 UAS） | ❌ **危险做法** | Windows 在**枚举阶段**就拒绝加载 UAS → 该盘**不挂载、盘符消失**（已实际踩中）；且它是**全局**开关，波及所有 USB 存储。**永远别这么做**；若已是 4，改回 3。 |
| 以为"免重启"就切到 BOT 了（`wmic diskdrive InterfaceType` 由 SCSI→USB） | **假阳性**：UASPStor 已加载进内存，`Start` 改动只影响**下次**加载；`pnputil /scan-devices` 只改了 wmic/Get-Disk 的汇报值 | **判定只看驱动服务**：`Get-CimInstance Win32_SystemDriver \| ? Name -match 'uaspstor\|usbstor'` —— 须 **UASPStor=Stopped / USBSTOR=Running** 才算真切换；wmic/Get-Disk 的 InterfaceType/BusType 按物理总线报 USB，会误导 |
| 用 `pnputil /disable-device` 后重启，该盘/盘符直接消失 | 它给设备节点留下 `ConfigFlags=0x1`（CONFIGFLAG_DISABLED）**挂起**标记，重启后设备不加载 | 重启**前**清标记：设备节点 `ConfigFlags` 置 0。另：`/restart-device`、`/disable-device`、`/remove-device` 一律 **exit=194「需要重新启动系统才能完成配置操作」**，别指望免重启 |
| 自编 `.ps1` 报「缺少右 }」且**报错行号与文件对不上** | `.ps1` 无 UTF-8 BOM，PS 5.1 按 ANSI(GBK) 解中文注释 → 块注释提前终止 | 存为 **UTF-8 with BOM**（`fix-hyperv-bootorder.ps1` 可作参照） |
| PowerShell 报「无法覆盖变量 Pid」 | 参数名 `$Pid` 撞内置只读变量 `$PID` | 改名（如 `$ProdId`） |
| 裸 TCP 探 sshd 收不到 banner（误判 sshd 未起） | 该 sshd 需**先收到客户端版本串**才回应 | 先 `printf "SSH-2.0-probe\r\n" >&3` 再 `head -c 60 <&3`；或用真 ssh 客户端 |

## 6. 迁移档案（一次性历史，勿再执行）

VHDX→VMDK（`VBoxManage clonehd`）、guest 网卡改名（hn0→**em0** / eth0→**enp0s3**）、首启动无网络拿控制台（串口/救援 ISO）、E: USB 分块 dd 拷贝、`VERR_IO_CRC`、mountroot `ada0p2`（SCSI da0→SATA ada0）等全部**已归档在 OPS-GUIDE §4.22-4.25**（Hyper-V→VMware→VirtualBox→C: 盘四次迁移实录）。
仅在再次跨平台迁移/换盘时才需回看——日常运维不要在此技能里找这些内容。

## 7. 技能备份与恢复

技能与脚本均入库 `devops-infra/skills/` 与 `scripts/`，换机后用 `scripts/install-skills.ps1` 一键装回 `~/.workbuddy/skills/`。已废弃技能（hyperv-vm-boot-troubleshoot）在 `skills/archive/`，不参与安装。
