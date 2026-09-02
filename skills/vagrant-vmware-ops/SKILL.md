---
name: vagrant-vmware-ops
description: 本地 DevOps 平台从 Hyper-V 迁移到 VMware Workstation 后的全部运维技能：安装 vagrant-vmware 工具链、复刻 192.168.77.0/24 内网、VHDX→VMDK 转换、创建/启动/停止/管理 VMware 虚拟机、vagrant vmware_desktop provider 用法、常见坑（guest 网卡改名、时区、422）。当用户要把 VM 迁到 VMware、用 vagrant 管理 VMware VM、或在 VMware 下排查 DevOps 平台网络/启动问题时使用。
agent_created: true
---

# vagrant-vmware-ops — VMware 平台 DevOps 运维

本技能覆盖 `devops-infra` 工作空间在 **VMware Workstation** 上的全部操作。原 Hyper-V 方案见 `hyperv-vm-boot-troubleshoot` 与 `gitlab-freebsd-reset`（重置/自愈仍适用，只是宿主机从 Hyper-V 换成 VMware）。

## 0. 架构速览（VMware 版）

- 宿主机：Windows 11，VMware Workstation（本机装在 `D:\Program Files (x86)\VMware\VMware Workstation\`，含 `vmware.exe` / `vmrun.exe` / `vmware-vdiskmanager.exe`）
- 常驻 VM：**gitlab-ce**（FreeBSD 14，192.168.77.10，3584MB/2vCPU）、**n8n**（Ubuntu 22.04，192.168.77.11，2048MB/2vCPU，跑 gitlab-runner docker executor + n8n 容器）
- 内网：**host-only VMnet1** 配 192.168.77.0/24，宿主适配器 192.168.77.1，Windows `New-NetNat` 提供 NAT
- VM 磁盘位置：`E:\IT\VMwareVMs\{gitlab-ce,n8n}\*.vmdk`（由 Hyper-V VHDX 经 qemu-img 转换而来）
- 其他环境机（dev/test/prod linux/win）按需用 vagrant `vmware_desktop` provider 从 generic 盒子拉起

## 1. 工具链安装（一次性）

```powershell
# 1) qemu-img（VHDX→VMDK 转换，winget 安装；重启 shell 后入 PATH，否则用完整路径）
winget install cloudbase.qemu-img --accept-package-agreements --accept-source-agreements -e
# 完整路径示例：
# C:\Users\pc\AppData\Local\Microsoft\WinGet\Packages\cloudbase.qemu-img_Microsoft.Winget.Source_8wekyb3d8bbwe\qemu-img.exe

# 2) vagrant vmware 插件（免费）
vagrant plugin install vagrant-vmware-desktop

# 3) Vagrant VMware Utility（插件依赖的后台服务，必须装）
#    版本清单：https://releases.hashicorp.com/vagrant-vmware-utility/index.json （versions 是对象，取最大键）
$ver = '1.0.24'  # 以 releases 页面实际最新为准
curl -L -o "$env:USERPROFILE\vmware-utility.msi" "https://releases.hashicorp.com/vagrant-vmware-utility/$ver/vagrant-vmware-utility_${ver}_windows_amd64.msi"
msiexec /quiet /i "$env:USERPROFILE\vmware-utility.msi" /norestart
net start "Vagrant VMware Utility"
```

> 坑：下载 MSI 用 Windows 绝对路径（如 `C:\Users\pc\...`），Git Bash 的 `/tmp` 与 msiexec 解析不一致会导致「找不到文件」。

## 2. 复刻 DevOps 内网（192.168.77.0/24）

脚本 `scripts/create-vmware-net.ps1`（幂等，可重启后重跑）：

```powershell
# 管理员 PowerShell
.\scripts\create-vmware-net.ps1 -Vmnet VMnet1 -GatewayIP 192.168.77.1 -Subnet 192.168.77.0/24
```

原理：复用 VMware 的 host-only 网络 VMnet1，把宿主侧适配器 IP 设为 192.168.77.1/24，再用 `New-NetNat` 提供 NAT（与 Hyper-V 版 `create-nat.ps1` 同机制）。VM 接入 VMnet1 即用 192.168.77.0/24 网段、网关 .1。

> 坑：VMware 可能在某些重启后复位 VMnet1 的 IP。脚本幂等，异常时重跑即可。若要彻底持久，需在 VMware Virtual Network Editor 把 VMnet1 子网设为 192.168.77.0/24（GUI）。

## 3. Hyper-V VHDX → VMware VMDK（保留数据迁移）

```bash
QEMU="C:/Users/pc/AppData/Local/Microsoft/WinGet/Packages/cloudbase.qemu-img_Microsoft.Winget.Source_8wekyb3d8bbwe/qemu-img.exe"
SRC="E:/data/gitCode/AIO/devops-infra/.vagrant/machines/<vm>/hyperv/Virtual Hard Disks/<file>.vhdx"
# 1) 只读备份原 VHDX（绝不改原盘）
robocopy "<vhdx父目录>" "E:/backups/devops/vm-pre-vmware/<vm>" "<file>.vhdx" /COPYALL /R:1 /W:1
# 2) 两阶段转换：先写到快盘 D: 中转（避开 E: USB 同盘争抢），再拷到目标 E:
"$QEMU" convert -p -f vhdx -O vmdk "$SRC" "D:/vm-migrate/<vm>.vmdk"
robocopy "D:/vm-migrate" "E:/IT/VMwareVMs/<vm>" "<vm>.vmdk" /COPYALL /R:1 /W:1
```

> 坑 / 性能：
> - **E 盘是 USB 磁盘（Seagate Basic）**：qemu-img 若「同盘读写」（读 VHDX 又写 VMDK 都在 E:），因 USB 随机读 + 同盘争抢，实测仅 **2.4 MB/s**（51GB 要 ~6 小时）。**必须两阶段**：VHDX 在 E: 只读、VMDK 先写到快盘 D:（读 E: ~20MB/s、写 D: 快），再 robocopy 到 E: 目标（纯顺序写 ~34MB/s）。总耗时从 ~6h 降到 ~2h。
> - qemu-img 默认产出 `monolithicSparse` VMDK，VMware Workstation 直接可用。
> - VHDX 是 Gen1（BIOS）虚拟机，VMware .vmx 必须 `firmware = "bios"`。
> - **guest 内网卡会改名**：Hyper-V 下 FreeBSD 用 `hn0`、Linux 用 `eth0`；VMware 下的名字**取决于 `ethernet0.virtualDev`**：
>   - `e1000`（本迁移默认）→ FreeBSD 识别为 `em0`、Linux 为 `ens33`；
>   - `vmxnet3`（准虚拟化，需 guest 内装 open-vm-tools 才有驱动）→ FreeBSD `vtnet0`、Linux `ens160`。
>   迁移后用 `em0`/`ens33`，按新网卡名重配静态 IP（见 §5）。`provisioning/common-*.sh` 本就动态探测首块网卡，重跑即适配。

## 4. 创建并管理 VMware 虚拟机

生成 .vmx（脚本 `scripts/new-vmware-vm.ps1`，读 `config/machines.yml`）：

```powershell
.\scripts\new-vmware-vm.ps1 -Names gitlab-ce,n8n -VmDir E:\IT\VMwareVMs -Vmnet VMnet1
```

启动/停止/登录（用 `vmrun.exe`，需 VMware Tools 装在 guest 内才能做 guest 内操作）：

```bash
VMRUN="D:/Program Files (x86)/VMware/VMware Workstation/vmrun.exe"
"$VMRUN" -T ws start "E:/IT/VMwareVMs/gitlab-ce/gitlab-ce.vmx" nogui
"$VMRUN" -T ws stop  "E:/IT/VMwareVMs/gitlab-ce/gitlab-ce.vmx" soft
# guest 内执行（需 open-vm-tools）
"$VMRUN" -T ws -gu root -gp <密码> runProgramInGuest "E:/IT/VMwareVMs/gitlab-ce/gitlab-ce.vmx" "/bin/sh" "-c" "ifconfig vtnet0"
```

SSH 管理通道（gitlab-ce）：`ssh -i C:\Users\pc\gitlab_access root@192.168.77.10`
n8n：`ssh -i <devops-infra>/.vagrant/machines/n8n/hyperv/private_key vagrant@192.168.77.11`

## 5. 迁移后 guest 网络修正（关键）

转换后首次启动，原 `hn0`/`eth0` 静态配置失效（VMware 下变成 `em0`/`ens33`），guest 无 IP。两种修法：

### 5.1 在线修（推荐，需 guest 内已装 open-vm-tools）
Hyper-V→VMware 迁移后 generic 盒子通常**仍带 open-vm-tools**，可直接用 `vmrun` 进 guest 重跑动态探测逻辑（不依赖旧网卡名）：

```bash
VMRUN="D:/Program Files (x86)/VMware/VMware Workstation/vmrun.exe"
VMX="E:/IT/VMwareVMs/gitlab-ce/gitlab-ce.vmx"
# FreeBSD: 用 vagrant 用户 + sudo（generic 盒 vagrant/vagrant，NOPASSWD）
"$VMRUN" -T ws -gu vagrant -gp vagrant runProgramInGuest "$VMX" "/usr/local/bin/sudo" "--" "/bin/sh" "-c" \
 "NIC=\$(ifconfig -l|tr ' ' '\n'|grep -v '^lo0\$'|head -1); ifconfig \$NIC inet 192.168.77.10 netmask 255.255.255.0; route delete default 2>/dev/null; route add default 192.168.77.1; sysrc -f /etc/rc.conf ifconfig_\${NIC}=\"inet 192.168.77.10 netmask 255.255.255.0\"; sysrc -f /etc/rc.conf defaultrouter=192.168.77.1; printf 'nameserver 114.114.114.114\nnameserver 223.5.5.5\n' > /etc/resolv.conf"
# Linux 同理（ens33）: 见 scripts/fix-guest-net.ps1
```

> 一键封装见 `scripts/fix-guest-net.ps1`（参数：VM 名 / IP / 凭据），自动生成 per-OS 修复脚本并 `copyFileToGuest`+`runProgramInGuest`。

### 5.2 离线修（无 VMware Tools 时）
- **Linux (n8n, ext4)**：用 WSL2 挂载离线改 netplan。把 VMDK 用 `qemu-img` 转成 VHDX，`wsl --mount --vhd <x>.vhdx --bare`，在 WSL 里 `mount` 根分区，把 `/etc/netplan/99-static.yaml` 的网卡名改成 `ens33` 并写入 192.168.77.11/24、gateway .1、nameservers，卸载后 `wsl --unmount`。
- **FreeBSD (gitlab-ce, UFS)**：WSL2 无 UFS 写支持。用 `FreeBSD-14.3-RELEASE-amd64-bootonly.iso` 启动该 VM 进 installer shell（`Shell` 菜单），`mount` UFS 根读写，改 `/etc/rc.conf` 的 `ifconfig_em0` 后重启。

### 5.3 验证
`vmrun getGuestIPAddress "$VMX"` 应返回 192.168.77.x；宿主 `ping 192.168.77.1`（NAT）、`ping 114.114.114.114`（外网）；SSH 可达（`ssh -i ... root@192.168.77.10` / `vagrant@192.168.77.11`）。

> 根治：重跑 `provisioning/common-*.sh`（动态探测首块网卡，已写死不依赖 `hn0`/`eth0`），即永久适配新网卡。

## 6. vagrant vmware_desktop provider（盒子式工作流）

Vagrantfile 同时支持 hyperv 与 vmware_desktop。对 dev/test/prod 等**从盒子新建**的机器：

```bash
vagrant up dev-linux --provider vmware_desktop
vagrant ssh dev-linux
vagrant halt dev-linux
```

- generic 盒子（generic/freebsd14、generic/ubuntu2204、gusztavvargadr/*）均有 vmware 变体，vagrant 自动选。
- **注意**：gitlab-ce / n8n 是「转换后的生产 VM」（非 vagrant 盒子）。用 vagrant 拉起同名会得到**全新盒子实例**，与转换后的生产数据无关——生产 VM 请用 §4 的 vmrun 方式管理，勿混用。

## 7. 常见坑速记

| 现象 | 根因 | 处理 |
|---|---|---|
| vagrant up 报找不到 vmware | 缺 `vagrant-vmware-desktop` 或 `Vagrant VMware Utility` | 装齐两者并 `net start "Vagrant VMware Utility"` |
| 转换后 VM 无网络 | guest 网卡改名（hn0→vtnet0 / eth0→ens33） | 按 §5 重配静态 IP |
| VM 时间差 8 小时 | GitLab `gitlab.yml` 时区默认 UTC；runner 容器缺 tzdata | GitLab 设 `time_zone: 'Asia/Shanghai'` + 重启；runner config.toml volumes 挂 `/usr/share/zoneinfo:/usr/share/zoneinfo:ro` + `environment=["TZ=Asia/Shanghai"]` |
| 登录 422「change you requested was rejected」 | GitLab 19 组织作用域登录路由 CSRF bug | nginx 把 `/o/<org>/users/sign_in` rewrite 到 `/users/sign_in`（见 OPS-GUIDE §4.20） |
| VMware 重启后 VMnet1 IP 复位 | VMware 覆盖宿主适配器 IP | 重跑 `create-vmware-net.ps1` |
| qemu-img 命令找不到 | winget 装后 PATH 未刷新 / 用了 `/tmp` 路径 | 用完整路径；新开 shell |

## 8. 技能备份与恢复

技能与脚本均入库 `devops-infra/skills/` 与 `scripts/`，换机后用 `scripts/install-skills.ps1` 一键装回 `~/.workbuddy/skills/`。
