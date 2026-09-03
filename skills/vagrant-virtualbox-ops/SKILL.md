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
- VM 磁盘位置：**`C:\VirtualBoxVMs\{gitlab-ce,n8n}\*.vmdk`**（2026-09-03 双双从 E: 外接 USB 盘迁到 C: 内部 NVMe，根除慢启动/USB 坏块；E: 原盘保留作备份）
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

## 2.1 宿主浏览器访问（host-only 双网卡）
natnetwork 单网卡下，**宿主无法直连 192.168.77.x**（被 Windows 防火墙/路由挡），只能走 §2 端口转发（127.0.0.1:8080/5679）。要让宿主浏览器用 `gitlab.local` / `n8n.local` 直接打开，给每台 VM 加第二张 host-only 网卡：

```powershell
# 管理员 PowerShell（VBoxManage 在 PATH 中）
VBM="C:\Program Files\Oracle\VirtualBox\VBoxManage.exe"
# 1) host-only 适配器配 IP（仅一次，已存在则跳过）
& $VBM hostonlyif ipconfig "VirtualBox Host-Only Ethernet Adapter" --ip 192.168.56.1 --netmask 255.255.255.0
# 2) 给 VM 挂 NIC2=host-only（e1000/82540EM）
& $VBM modifyvm <vm> --nic2 hostonly --nictype2 82540EM --hostonlyadapter2 "VirtualBox Host-Only Ethernet Adapter"
```

- guest 内 NIC2 配静态 IP 且**不设 gateway**（默认路由仍在 natnetwork NIC1）：
  - FreeBSD：`sysrc ifconfig_em1="inet 192.168.56.10 netmask 255.255.255.0"` + `ifconfig em1 inet 192.168.56.10 netmask 255.255.255.0`（e1000→em1）
  - Ubuntu：`/etc/netplan/02-eth1.yaml` 写 `eth1: { dhcp4: no, addresses: [192.168.56.11/24] }`，`sudo netplan apply`（e1000→eth1，altname enp0s8）
- 宿主 `C:\Windows\System32\drivers\etc\hosts` 加 `192.168.56.10 gitlab.local` / `192.168.56.11 n8n.local`。
- 结果：浏览器 `http://gitlab.local/`（302）、`http://n8n.local:5678/`（200）正常；`gitlab` remote 可改回规范 `http://oauth2:TOKEN@gitlab.local/...`（502 根治）。natnetwork NIC1 仍作上网出口，双网卡互不干扰。
- ⚠️ VMDK 文件内嵌 UUID，C: 盘哈希 ≠ E: 原盘哈希属正常，克隆一致性以「VM 正常启动运行」判据，勿用文件哈希比克隆（见 §7 基线哈希）。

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

SSH 管理通道（gitlab-ce）：`ssh -i C:\Users\pc\gitlab_access root@192.168.56.10`
n8n：`ssh -i <devops-infra>/.vagrant/machines/n8n/hyperv/private_key vagrant@192.168.56.11`

> **寻址铁律（OPS-GUIDE §4.27）**：宿主侧一律用 host-only `192.168.56.x`（或端口转发
> `127.0.0.1:1922/2222/8080/5679`）。`192.168.77.x` 是 natnetwork，VirtualBox **不在宿主侧
> 建网卡**，宿主直连必然超时——它只服务 guest 出网与 guest↔guest。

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
- 宿主 ping `192.168.56.10` / `192.168.56.11`（host-only，宿主直连可达）；
- SSH 可达（`ssh -i ... root@192.168.56.10` / `vagrant@192.168.56.11`）；
- guest 内 `ping 114.114.114.114`（出网，走 natnetwork 网关 192.168.77.1）。
  **宿主 ping 192.168.77.x 必然不通，属预期，不是故障。**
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
| 迁移后 `mountroot>` 找不到 da0p2 | Hyper-V VHDX 是 SCSI 控制器 → FreeBSD 叫 `da0`；VirtualBox 是 SATA 控制器 → FreeBSD 叫 `ada0` | `ufs:/dev/ada0p2` 临时挂载；永久修 `/boot/loader.conf` 把 `da0p2` 换 `ada0p2`（fstab 若用 LABEL/UUID 则无需改） |
| `VBoxManage guestcontrol ...` 报 "not ready" | 来宾 GA 旧（如 6.0.0），与宿主 7.2.4 API 差太多 | 改用 `controlvm screenshotpng` + `keyboardputstring`/`keyboardputscancode`（见 §9） |
| `VBoxManage changeuartmode1` 不识别 | controlvm 不接受 `uartmode1`，要用 `changeuartmode1`（且 controlvm 不需独占锁，可对 running VM 操作） | `VBoxManage controlvm <vm> changeuartmode1 tcpserver <port>` |
| `natnetwork modify --port-forward-4 "name:tcp:127.0.0.1:2222:..."` 报 `Invalid port-forward rule` | 语法错；空 hostIP 用 `[]`，guestIP 用 `[ip]` | `--port-forward-4="ssh-n8n:tcp:[]:2222:[192.168.77.11]:22"` |
| n8n 启动卡在 "Wait for Network to be Configured" / 内核软死锁 | netplan 引用旧网卡名（hyper-V 的 eth0），systemd-networkd 永远等待；可能叠加 GA 与宿主版本不兼容的 BUG | 首启动 OK 后立即 `sudo netplan generate` 看哪个网卡可用；用 match 通配 `match: { name: "e*" }` 一次性适配；或先关 `systemctl disable vboxadd`（如果装了 GA）再 reboot |

## 9. 无 Guest Additions 时的接管通道（screenshotpng + keyboardputstring）

当来宾没装 GA（或版本错配）导致 `guestcontrol` 不可用，但 GUI 不愿点进去手动操作时，可用 `controlvm screenshotpng` 拿屏幕 + `keyboardputstring` / `keyboardputscancode` 推键盘进去：

```bash
VBM="/c/Program Files/Oracle/VirtualBox/VBoxManage.exe"
# 1) 看屏幕（生成 PNG，再用 Read tool 多模态看）
"$VBM" controlvm gitlab-ce screenshotpng "D:/vm-migrate/shots/gl.png"
# 2) 推字符串当键敲入
"$VBM" controlvm gitlab-ce keyboardputstring "ufs:/dev/ada0p2"
# 3) Enter / 控制字符用 scancode（每调用一个 hex byte）
"$VBM" controlvm gitlab-ce keyboardputscancode 1c          # 1c = Enter
"$VBM" controlvm gitlab-ce keyboardputscancode 3c          # 3c = F2 (裸 Fx 不会切 TTY)
"$VBM" controlvm gitlab-ce keyboardputscancode 38          # 38 = Alt make (单按 Alt 是无害的；Alt+Fx 需要配合连续按键但 VBox 不接受 multi-byte)
```

**坑**：
- `keyboardputscancode` 一次只接受 1 个 hex byte（多字节如 `38 3c` 报 "not a hex byte"）——组合键 Alt+F2 暂时只能分两次发，且裸 Fx 不会切 Linux TTY。
- 如果 VM 是 `--type headless`（没图形显示），键盘输入可能不稳定到达 TTY（多轮 send 后屏幕仍没动）；切到 `--type gui`（用户用窗口看）后键盘明显可靠。
- Git Bash 终端（含 `1c` 字面）传参要小心：用 `"1c"` 字符串参数，不是数字 0x1c。

**natnetwork 端口转发打通外部访问**（绕过 TTY 输入困难，转 SSH）：

```bash
# 用方括号语法；空 hostIP=[]，guestIP=[] 包裹；走 127.0.0.1 暴露给宿主
VBoxManage natnetwork modify --netname=DevOpsNet \
  --port-forward-4="ssh-n8n:tcp:[]:2222:[192.168.77.11]:22"
# 然后 ssh -p 2222 vagrant@127.0.0.1
```

**E: USB 盘的 Golden Rule**：任何 `>2GB` 文件读/写到 E: 都要么走 §3 的分块 dd，要么先拷到 D: 中转。任何**预分配**类型的拷贝工具（`robocopy /J`、单 `cp` 大流、`vboxmanage clonehd` 直接读 E:）都可能假死或静默损坏。

## 8. 技能备份与恢复

技能与脚本均入库 `devops-infra/skills/` 与 `scripts/`，换机后用 `scripts/install-skills.ps1` 一键装回 `~/.workbuddy/skills/`。
