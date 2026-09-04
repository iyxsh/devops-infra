---
name: hyperv-vm-boot-troubleshoot
description: (ARCHIVED) Hyper-V 时代的 VM 引导故障诊断技能。平台已于 2026-09-02 迁移 VirtualBox，本技能仅供历史参考，**不会安装到技能目录、不会被加载**。内容保留以免丢失：Get-VM/Set-VMFirmware/PowerShell Direct 等全部命令在现行 VirtualBox 平台均已不适用（现行对应技能 = gitlab-service-ops / vagrant-virtualbox-ops / OPS-GUIDE §4.23-4.25）。
agent_created: true
---

# ⚠️ ARCHIVED — Hyper-V 平台已废弃（2026-09-02 迁移 VirtualBox）

> 本技能**不再安装、不再使用**，仅作档案保留。正文如下（原文未改）。

# Hyper-V 虚拟机不启动诊断与修复

## 何时使用

当 Hyper-V VM 满足下列**组合特征**时使用本技能：

- `Get-VM` 显示 `State=Running`，但 **CPU 接近 0%**
- `Heartbeat` 集成服务显示 **"无连接"**（英文：No Contact）
- 动态 VHDX **大小不增长、mtime 不变、不生成 AVHDX**
- Vagrant 报 `Hyper-V failed to determine your machine's IP address within the configured timeout`

> 关键判据：**"磁盘零写入"是判断是否真启动的决定性证据**。
> CPU 短暂上冲（读引导加载器）后回落到 0%，并不代表启动成功。

## 根因（最常见，且极易误判）

**Gen2 VM 的固件启动顺序把 PXE 排在硬盘之前：**

```
Boot#1 Drive(DVD 驱动器，通常为空)
Boot#2 Network(PXE)          ← 卡在这里
Boot#3 Drive(真正的系统硬盘)
```

在**无 DHCP 的内部交换机**上，PXE 会无限等待 DHCP 响应、永不超时，
于是 VM 永远走不到"从硬盘启动"这一项 —— 表现为假 Running。

### 先排除的错误假设

不要一开始就怀疑磁盘性能/外接 USB 盘。用同盘上的另一台 VM 做对照：
**若同盘的 Linux VM 能正常启动，就排除磁盘因素**。

## 诊断步骤

```powershell
# 1. 看启动顺序到底绑定了什么（重点看 Boot#1 是 DVD 还是硬盘）
$fw = Get-VMFirmware -VMName <vm>
$fw.BootOrder | ForEach-Object { $_.BootType }

# 2. 磁盘挂在哪（注意槽位，标准启动槽是 SCSI 0:0）
Get-VMHardDiskDrive -VMName <vm> | Select ControllerType, ControllerNumber, ControllerLocation, Path

# 3. 确认是否真的在写盘（两次采样对比 mtime / 大小）
Get-ChildItem "<vhdx 目录>" | Select Name, Length, LastWriteTime
```

## 修复（关键：参数名！）

```powershell
$hd = Get-VMHardDiskDrive -VMName <vm>
Set-VMFirmware -VMName <vm> -FirstBootDevice $hd     # ✅ 正确
Set-VMFirmware -VMName <vm> -EnableSecureBoot Off    # ✅ 正确
```

### ⚠️ 参数名陷阱（静默失效，最坑）

| 正确 | 错误（**不报错但不生效**） |
|---|---|
| `-FirstBootDevice $hd` | `-BootOrder $hd` |
| `-EnableSecureBoot Off` | `-SecureBoot Off` |

**务必执行后回读验证**，否则会误以为已修复（曾因此在错误方向上浪费大量时间）：

```powershell
$fw = Get-VMFirmware -VMName <vm>
$fw.SecureBoot
$fw.BootOrder | ForEach-Object { $_.BootType }   # 第一项必须是 Drive
```

若磁盘不在 `SCSI 0:0`，先移除再以**显式绝对路径**挂回（切忌用可能为 `$null` 的变量做 Path，
否则会摘掉磁盘却挂不回去，导致 `HD count=0`）：

```powershell
Remove-VMHardDiskDrive -VMName <vm> -ControllerType SCSI -ControllerNumber 0 -ControllerLocation <旧>
Add-VMHardDiskDrive    -VMName <vm> -ControllerType SCSI -ControllerNumber 0 -ControllerLocation 0 -Path "<绝对路径>"
```

## 无 DHCP 时如何配置来宾（PowerShell Direct）

来宾启动后尚无 IP，无法用 WinRM/SSH。用 Hyper-V 的 **VM 总线通道**（不依赖网络）注入配置：

```powershell
# 1. 宿主侧启用 Guest Service Interface（名称随系统语言本地化！）
Enable-VMIntegrationService -VMName <vm> -Name '来宾服务接口'      # 中文系统
# Enable-VMIntegrationService -VMName <vm> -Name 'Guest Service Interface'  # 英文系统

# 2. 注入配置 —— 凭据必须带 .\ 前缀，否则会话直接断开
$cred = New-Object PSCredential('.\vagrant', (ConvertTo-SecureString 'vagrant' -AsPlainText -Force))
Invoke-Command -VMName <vm> -Credential $cred -ScriptBlock {
    New-NetIPAddress -InterfaceIndex (Get-NetAdapter | ? Status -eq 'Up' | select -First 1).ifIndex `
                     -IPAddress 192.168.77.31 -PrefixLength 24 -DefaultGateway 192.168.77.1
}
```

**踩坑**：
- 用户名用 `'vagrant'` 会报 `A remote session might have ended`；用 `'.\vagrant'` 才正常。
- 集成服务名在中文系统上是 `'来宾服务接口'`，用英文名会报"找不到具有给定名称的集成组件"。
- 来宾首次启动需数分钟，Heartbeat 转为 **"确定"/OK** 后才可连接，要带重试。

来宾拿到 IP 后，Hyper-V 会通过 KVP 上报，此时 `vagrant provision` 等工具即可正常走网络通道。

## 附带陷阱：provisioning 脚本自断连接

经 WinRM 运行的脚本**不要移除自己正连接着的 IP**，否则瞬间切断会话：

```powershell
# ❌ 会自杀：Remove-NetIPAddress 拆掉 WinRM 正在用的 IP
Remove-NetIPAddress -InterfaceIndex $i -IPAddress $ip
New-NetIPAddress    -InterfaceIndex $i -IPAddress $ip -PrefixLength 24

# ✅ 幂等写法：IP 已正确时只校正 DNS/路由，不动 IP
$already = Get-NetIPAddress -InterfaceIndex $i -AddressFamily IPv4 | ? IPAddress -eq $ip
if (-not $already) { New-NetIPAddress ... }
Set-DnsClientServerAddress -InterfaceIndex $i -ServerAddresses 114.114.114.114,223.5.5.5
```

## 验证清单

- [ ] `Get-VM` → State=Running 且 **CPU 持续 >0%**
- [ ] Heartbeat → **"确定"/OK**
- [ ] 动态 VHDX **大小或 mtime 有变化**
- [ ] `Get-VMNetworkAdapter` 能看到来宾 IP
- [ ] 目标端口可达（RDP 3389 / SSH 22 / WinRM 5985）
- [ ] Windows 来宾 ping 不通属**正常**（防火墙默认拦 ICMP），以 TCP 端口为准
