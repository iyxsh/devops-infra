---
name: vagrant-virtualbox-ops
description: 本地 DevOps 平台在 VirtualBox 上的「平台层」唯一技能：只管 VirtualBox 平台本身——natnetwork/host-only 网络与端口转发、VBoxManage 创建/管理虚拟机、vagrant virtualbox provider 盒子工作流、平台级故障救援（无 Guest Additions 时的 screenshotpng+keyboard 接管通道）。迁移档案（VHDX→VMDK 等一次性历史）见 OPS-GUIDE §4.22-4.25。gitlab-ce/n8n 两台生产 VM 的日常启停与服务健康属服务层（gitlab-service-ops）；应用操作属业务层（gitlab-cli-skills，glab）；先看 devops-ops-runbook §0 路由。当需要改平台网络、创建/迁移 VM、或 SSH 全断需要控制台级救援时使用。
agent_created: true
---

# vagrant-virtualbox-ops — VirtualBox 平台层（网络 / VM / 平台救援）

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
"$VBM" controlvm <vm> keyboardputstring "ufs:/dev/ada0p2"        # 推字符串
"$VBM" controlvm <vm> keyboardputscancode 1c                     # 一次只接受 1 个 hex byte（1c=Enter）
"$VBM" controlvm <vm> changeuartmode1 tcpserver 5000             # 串口（controlvm 专用，对 running VM 生效）
```
- **坑**：`keyboardputscancode` 单次 1 byte（`38 3c` 报 "not a hex byte"）；headless 下键盘可能不稳定到达 TTY，切 `--type gui` 更可靠；Git Bash 传 `"1c"` 用字符串。
- 日常「VM 卡引导」的完整诊断/优雅重启流程 → `gitlab-service-ops` D 节（本技能只管通道，不管服务）。

## 5. 坑表（非迁移类，仍适用）

| 现象 | 根因 | 处理 |
|---|---|---|
| VBoxManage 报 `E:\e\...` 找不到 | Git Bash `/e/...` 被错转 | 用 `E:/...` 盘符风格路径 |
| `guestcontrol` 报 "not ready" | guest GA 过旧（6.0.0 vs 宿主 7.x） | 改 screenshotpng + keyboardputstring/scancode（§4） |
| `changeuartmode1` 不识别 | controlvm 不接受 `uartmode1` | 用 `VBoxManage controlvm <vm> changeuartmode1 ...` |
| n8n 启动卡 "Wait for Network to be Configured" | netplan 写死旧网卡名，systemd-networkd 空等 | `netplan generate` 看可用网卡；netplan 用 `match: {name: "e*"}` 通配；必要时禁用 vboxadd 后 reboot |

## 6. 迁移档案（一次性历史，勿再执行）

VHDX→VMDK（`VBoxManage clonehd`）、guest 网卡改名（hn0→**em0** / eth0→**enp0s3**）、首启动无网络拿控制台（串口/救援 ISO）、E: USB 分块 dd 拷贝、`VERR_IO_CRC`、mountroot `ada0p2`（SCSI da0→SATA ada0）等全部**已归档在 OPS-GUIDE §4.22-4.25**（Hyper-V→VMware→VirtualBox→C: 盘四次迁移实录）。
仅在再次跨平台迁移/换盘时才需回看——日常运维不要在此技能里找这些内容。

## 7. 技能备份与恢复

技能与脚本均入库 `devops-infra/skills/` 与 `scripts/`，换机后用 `scripts/install-skills.ps1` 一键装回 `~/.workbuddy/skills/`。已废弃技能（hyperv-vm-boot-troubleshoot）在 `skills/archive/`，不参与安装。
