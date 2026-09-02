---
name: vagrant-virtualbox-ops
description: 本地 DevOps 平台在 VirtualBox 上的全部运维技能：安装/配置 VirtualBox、用 natnetwork 复刻 192.168.77.0/24 内网、VHDX→VMDK 转换（含 qemu-img 读不了新 VHDX 时改用 VBoxManage clonehd）、用 VBoxManage 创建/启动/停止/管理虚拟机、guest 网络修正（em0/enp0s3）、vagrant virtualbox provider 用法、常见坑（USB 盘 CRC/大文件拷贝、首启动无网络、时区、422）。当用户要把 VM 迁到 VirtualBox、用 vagrant 管理 VirtualBox VM、或在 VirtualBox 下排查 DevOps 平台网络/启动问题时使用。
agent_created: true
---

# vagrant-virtualbox-ops — VirtualBox 平台 DevOps 运维

本技能覆盖 `devops-infra` 工作空间在 **VirtualBox** 上的全部操作。原 Hyper-V 方案见 `hyperv-vm-boot-troubleshoot` 与 `gitlab-freebsd-reset`（重置/自愈仍适用，只是宿主机换成 VirtualBox）。

> 选型依据：VirtualBox 的 `VBoxManage clonehd` 能直接读较新的 Hyper-V 动态 VHDX（qemu-img 2.3.0 会报 `Invalid argument` 读不了），且 `natnetwork` 比 VMware 的「VMnet1 host-only + Windows New-NetNat」更干净（网关自带 NAT + 宿主可达，无需在宿主配 NAT）。

## 0. 架构速览（VirtualBox 版）

- 宿主机：Windows 11，VirtualBox（本机装在 `C:\Program Files\Oracle\VirtualBox\`，含 `VBoxManage.exe` / `VBoxHeadless.exe`）
- 常驻 VM：**gitlab-ce**（FreeBSD 14，192.168.77.10，3584MB/2vCPU）、**n8n**（Ubuntu 22.04，192.168.77.11，2048MB/2vCPU，跑 gitlab-runner docker executor + n8n 容器）
- 内网：**VirtualBox natnetwork `DevOpsNet` = 192.168.77.0/24**，网关 192.168.77.1（VirtualBox 内部 NAT，宿主可达、可上外网）
- VM 磁盘位置：`E:\IT\VirtualBoxVMs\{gitlab-ce,n8n}\*.vmdk`（由 Hyper-V VHDX 经 VBoxManage 转换而来）
- 其他环境机（dev/test/prod linux/win）按需用 vagrant `virtualbox` provider 从 generic 盒子拉起

## 1. 工具链安装（一次性）

```powershell
# 1) VirtualBox（含 VBoxManage、VBoxHeadless）。7.x 即可，本机实测 7.2.4
winget install Oracle.VirtualBox -e

# 2) qemu-img（可选，仅当 VBoxManage 不可用时的后备 VHDX→VMDK 手段；winget 装后重启 shell 才入 PATH）
#    注意：winget 装的 qemu-img 是 2.3.0，读不了部分较新 Hyper-V 动态 VHDX（报 Invalid argument）——这种一律改用 §3 的 VBoxManage clonehd。
winget install cloudbase.qemu-img --accept-package-agreements --accept-source-agreements -e

# 3) vagrant virtualbox provider 是内置的，无需额外插件（不像 vmware 要装 utility）
#    仅当你还要用 vagrant 拉「盒子」时才需要 vagrant 本身：winget install vagrant -e
```

> 坑：VBoxManage 是原生 Windows 程序，传路径用 **盘符风格**（`E:/...` 或 `E:\...`），不要用 Git Bash 的 `/e/...`（会被错转成 `E:\e\...`）。

## 2. 复刻 DevOps 内网（192.168.77.0/24）

用 VirtualBox 原生 **natnetwork**（比 VMware 的 host-only+NAT 干净）：

```powershell
# 管理员 PowerShell（VBoxManage 在 PATH 中）
VBoxManage natnetwork add --netname DevOpsNet --network 192.168.77.0/24 --enable --dhcp off
VBoxManage natnetwork start --netname DevOpsNet
VBoxManage list natnetworks        # 确认 Network=192.168.77.0/24, Gateway=192.168.77.1
```

- 网关 192.168.77.1 由 VirtualBox 提供，宿主可直接 `ping 192.168.77.x` 访问 guest，guest 经 NAT 上外网。
- 脚本封装见 `scripts/create-virtualbox-net.ps1`（幂等）。
- **切换平台时务必清理旧 VMware 残留**：删掉 VMware VMnet1 适配器上的 192.168.77.1，并 `Remove-NetNat -Name DevOps-NAT-VMware`，否则与 natnetwork 网关抢同一地址段、路由混乱。

## 3. Hyper-V VHDX → VirtualBox VMDK（保留数据迁移）

首选 **VBoxManage clonehd**（能读新 VHDX；qemu-img 2.3 不行，见 §7）：

```bash
VBM="/c/Program Files/Oracle/VirtualBox/VBoxManage.exe"
SRC="E:/data/gitCode/AIO/devops-infra/.vagrant/machines/<vm>/hyperv/Virtual Hard Disks/<file>.vhdx"
DST="D:/vm-migrate/<vm>.vmdk"      # 先写快盘 D: 中转（避开 E: USB 同盘争抢）
"$VBM" clonehd "$SRC" "$DST" --format VMDK --variant Standard
```

> 两阶段 + 分块拷到 E:（**关键**，否则 E: USB 盘会卡）：
> 1. 转换产物 `.vmdk` 落在 D:（快盘）。
> 2. 再用 **`dd` 128MB 分块** 从 D: 拷到 E:（见 §7 的 `chunked-copy.sh`）。**不要**用 `robocopy /COPYALL`（卡元数据）或 `robocopy /J`（预分配不落盘）或单条 `cp`（大流假死）。
> 3. 拷完做 **head+tail+中段字节比对** 验证（Explorer 显示「满尺寸」可能是预分配假象，不可信）。

- VHDX 是 Gen1（BIOS）虚拟机，VirtualBox 默认 `firmware=BIOS`，无需改。
- **guest 内网卡会改名**：Hyper-V 下 FreeBSD 用 `hn0`、Linux 用 `eth0`；VirtualBox（默认 e1000 网卡 `82540EM`）下 FreeBSD 变 **`em0`**、Linux 变 **`enp0s3`**（可预测命名）或 `eth0`。迁移后必须按新网卡名重配静态 IP（见 §5）。

## 4. 创建并管理 VirtualBox 虚拟机

```bash
VBM="/c/Program Files/Oracle/VirtualBox/VBoxManage.exe"
# 创建并注册（machinefolder 已设为 E:\IT\VirtualBoxVMs 时，.vbox 落在同名子目录）
VBoxManage setproperty machinefolder "E:/IT/VirtualBoxVMs"
VBoxManage createvm --name gitlab-ce --ostype FreeBSD_64 --register
VBoxManage modifyvm gitlab-ce --memory 3584 --cpus 2 --firmware bios --boot1 disk \
  --nic1 natnetwork --natnetwork1 DevOpsNet --nictype1 82540EM --audio none --usb off
VBoxManage storagectl gitlab-ce --name "SATA Controller" --add sata --controller IntelAhci --portcount 1
VBoxManage storageattach gitlab-ce --storagectl "SATA Controller" --port 0 --device 0 --type hdd \
  --medium "E:/IT/VirtualBoxVMs/gitlab-ce/gitlab-ce.vmdk"
```

启动 / 停止 / 查看：

```bash
VBoxManage startvm gitlab-ce --type headless      # 无 GUI 后台启动
VBoxManage controlvm gitlab-ce acpipowerbutton     # 优雅关机（等价 ACPI 按钮）
VBoxManage list runningvms                          # 看在跑的
VBoxManage showvminfo gitlab-ce --machinereadable  # 看配置/网卡
```

SSH 管理通道（gitlab-ce）：`ssh -i C:\Users\pc\gitlab_access root@192.168.77.10`
n8n：`ssh -i <devops-infra>/.vagrant/machines/n8n/hyperv/private_key vagrant@192.168.77.11`

> 无 Guest Additions 时不能用 `VBoxManage guestcontrol` 进 guest。首启动改网络见 §5.2（串口/救援 ISO）。

## 5. 迁移后 guest 网络修正（关键）

转换后首次启动，原 `hn0`/`eth0` 静态配置失效（VirtualBox 下变成 `em0`/`enp0s3`），guest 无 IP、且**不会自动 DHCP**（rc.conf/netplan 写的是旧网卡名的静态配置），所以 SSH 进不去，必须先拿到控制台。

### 5.1 在线修（推荐，需 guest 已能联网 / 有控制台）
若有控制台（串口或救援 ISO 起的 shell），重跑动态探测逻辑（不依赖旧网卡名）：

```bash
# FreeBSD (em0)
NIC=$(ifconfig -l | tr ' ' '\n' | grep -v '^lo0$' | head -1)
ifconfig $NIC inet 192.168.77.10 netmask 255.255.255.0
route delete default 2>/dev/null; route add default 192.168.77.1
sysrc -f /etc/rc.conf ifconfig_${NIC}="inet 192.168.77.10 netmask 255.255.255.0"
sysrc -f /etc/rc.conf defaultrouter=192.168.77.1
printf 'nameserver 114.114.114.114\nnameserver 223.5.5.5\n' > /etc/resolv.conf

# Linux (enp0s3) 用 netplan
cat > /etc/netplan/99-static.yaml <<'YAML'
network:
  version: 2
  ethernets:
    enp0s3:
      addresses: [192.168.77.11/24]
      routes: [{to: default, via: 192.168.77.1}]
      nameservers: {addresses: [114.114.114.114, 223.5.5.5]}
YAML
netplan apply
```

### 5.2 首启动拿控制台（无 Guest Additions）
- **串口（headless 首选）**：`VBoxManage modifyvm <vm> --uart1 0x3F8 4 --uartmode1 tcpserver 127.0.0.1:5000`，启动后用 `nc 127.0.0.1 5000` 连。FreeBSD 默认 ttyu0 是 `off`，需先离线把 `/etc/ttys` 的 `ttyu0` 改为 `on` 或加 `console=comconsole` 到 `/boot/loader.conf`（见 §5.3 离线改法）。
- **救援 ISO**：FreeBSD 用 `FreeBSD-*-bootonly.iso` 进 installer `Shell`；Linux 用 `ubuntu-*-live-server.iso` 进 live shell，挂根分区改 netplan 后重启。
- 一键封装见 `scripts/fix-guest-net.ps1`（在线版：生成 per-OS 脚本 + `VBoxManage guestcontrol`；无 Additions 时退化到 §5.2 手动）。

### 5.3 离线改 rc.conf / netplan（guest 盘可挂载时）
- **Linux (ext4)**：把 VMDK 用 `VBoxManage clonehd --format VHD` 转 VHDX，`wsl --mount --vhd <x>.vhdx --bare`，WSL 内 `mount` 根分区改 netplan，卸载。
- **FreeBSD (UFS)**：WSL2 无 UFS 写支持。用 bootonly ISO 进 shell，`mount` UFS 根读写改 `/etc/rc.conf`。

### 5.4 验证
- 宿主 `ping 192.168.77.1`（网关/NAT）、`ping 114.114.114.114`（外网）；
- SSH 可达（`ssh -i ... root@192.168.77.10` / `vagrant@192.168.77.11`）；
- 重跑 `provisioning/common-*.sh`（动态探测首块网卡，不写死 `hn0`/`eth0`）即永久适配。

## 6. vagrant virtualbox provider（盒子式工作流）

Vagrantfile 用内置 `virtualbox` provider（无需插件）。对 dev/test/prod 等**从盒子新建**的机器：

```bash
vagrant up dev-linux --provider virtualbox
vagrant ssh dev-linux
vagrant halt dev-linux
```

- generic 盒子（generic/freebsd14、generic/ubuntu2204 等）都有 virtualbox 变体，vagrant 自动选。
- **注意**：gitlab-ce / n8n 是「转换后的生产 VM」（非 vagrant 盒子）。用 vagrant 拉起同名会得到**全新盒子实例**，与转换后的生产数据无关——生产 VM 请用 §4 的 VBoxManage 方式管理，勿混用。

## 7. 常见坑速记

| 现象 | 根因 | 处理 |
|---|---|---|
| `qemu-img convert` 报 `Invalid argument` 读 VHDX | qemu-img 2.3.0（winget 装）读不了较新 Hyper-V 动态 VHDX | 改用 `VBoxManage clonehd --format VMDK`（见 §3） |
| 往 E: USB 盘拷大文件卡住/预分配不落盘 | E: 是 USB 盘，单流大拷贝假死；robocopy /J、/COPYALL、单 cp 都中招 | 用 **`dd` 128MB 分块**写（脚本 `chunked-copy.sh`），且别信 Explorer「满尺寸」=完成（预分配假象），要 head+tail 字节比对 |
| `VBoxManage clonehd` 报 `VERR_IO_CRC` | 读源 VHDX 时 E: USB 盘 CRC/链路错误 | 先把 VHDX 用分块 dd（每块重试 6 次）拷到快盘 D:，再从 D: clone，再分块拷 VMDK 回 E: |
| 转换后 VM 无网络、SSH 不上 | guest 网卡改名（hn0→em0 / eth0→enp0s3），且不会自动 DHCP | 按 §5 拿控制台重配静态 IP |
| VM 时间差 8 小时 | GitLab `gitlab.yml` 时区默认 UTC；runner 容器缺 tzdata | GitLab 设 `time_zone: 'Asia/Shanghai'` + 重启；runner config.toml volumes 挂 `/usr/share/zoneinfo:/usr/share/zoneinfo:ro` + `environment=["TZ=Asia/Shanghai"]` |
| 登录 422「change you requested was rejected」 | GitLab 19 组织作用域登录路由 CSRF bug | nginx 把 `/o/<org>/users/sign_in` rewrite 到 `/users/sign_in`（见 OPS-GUIDE §4.20） |
| `VBoxManage` 路径报 `E:\e\...` 找不到 | Git Bash `/e/...` 被错转 | 传 `E:/...` 盘符风格路径 |
| natnetwork 不通 / 与旧 VMware 冲突 | VMnet1 还占着 192.168.77.1 或旧 NetNat 未清 | 移除 VMnet1 的 192.168.77.1、`Remove-NetNat DevOps-NAT-VMware`，仅留 natnetwork |

## 8. 技能备份与恢复

技能与脚本均入库 `devops-infra/skills/` 与 `scripts/`，换机后用 `scripts/install-skills.ps1` 一键装回 `~/.workbuddy/skills/`。
