# ⚠️ DEPRECATED(2026-09-03): 平台已迁 VirtualBox，此为 Hyper-V 遗留脚本，不再用于当前环境，仅作档案。替代=scripts/create-virtualbox-net.ps1 + VBoxManage。
<#
.SYNOPSIS
    修复 Hyper-V Gen2 虚拟机"启动顺序把 PXE/DVD 排在硬盘之前"导致的无法启动。

.DESCRIPTION
    问题背景（本平台必现）：
      Vagrant 导入的 Gen2 虚拟机，固件默认启动顺序是
        Boot#1 Drive(DVD 驱动器，通常为空)
        Boot#2 Network(PXE)
        Boot#3 Drive(真正的系统硬盘)
      DevOps-Switch 是无 DHCP 的内部交换机，PXE 会一直等 DHCP 响应而永不超时，
      于是 VM 永远走不到"从硬盘启动"这一项 —— 表现为：
        State=Running，但 CPU=0%、Heartbeat 无连接、VHDX 无任何写入、不生成 AVHDX。

    修复：把系统硬盘设为 FirstBootDevice，并（可选）关闭 Secure Boot。

    注意 PowerShell 参数名（踩过的坑）：
      - 正确：Set-VMFirmware -FirstBootDevice <VMHardDiskDrive>
      - 错误：Set-VMFirmware -BootOrder <disk>     （不报错但不生效！）
      - 正确：Set-VMFirmware -EnableSecureBoot Off
      - 错误：Set-VMFirmware -SecureBoot Off       （不报错但不生效！）
      务必在执行后回读 Get-VMFirmware 验证，否则会误以为已修复。

.PARAMETER VMName
    虚拟机名称，默认 dev-win。

.PARAMETER KeepSecureBoot
    若指定，则不改动 Secure Boot 设置（默认为关闭，便于排查引导签名问题）。

.EXAMPLE
    .\fix-hyperv-bootorder.ps1 -VMName dev-win
#>
param(
    [string]$VMName = 'dev-win',
    [switch]$KeepSecureBoot
)

$ErrorActionPreference = 'Stop'

$vm = Get-VM -Name $VMName -ErrorAction Stop
Write-Host "VM=$($vm.Name) State=$($vm.State) Generation=$($vm.Generation)"

if ($vm.State -ne 'Off') {
    Write-Host "正在关闭 $VMName ..."
    Stop-VM -Name $VMName -Force
    Start-Sleep -Seconds 2
}

# 1) 移除空 DVD 驱动器（消除无意义的 DVD 启动项）
$dvd = Get-VMDvdDrive -VMName $VMName -ErrorAction SilentlyContinue
if ($dvd) {
    Remove-VMDvdDrive -VMName $VMName -ControllerNumber $dvd.ControllerNumber -ControllerLocation $dvd.ControllerLocation
    Write-Host "已移除 DVD 驱动器"
} else {
    Write-Host "无 DVD 驱动器"
}

# 2) 确保系统硬盘挂在 SCSI 0:0（标准启动槽）
$hd = Get-VMHardDiskDrive -VMName $VMName -ErrorAction SilentlyContinue
if (-not $hd) {
    throw "虚拟机 $VMName 上没有挂载硬盘，请先确认 VHDX 路径后再执行。"
}
if ($hd.ControllerLocation -ne 0 -or $hd.ControllerNumber -ne 0) {
    $p = $hd.Path
    Remove-VMHardDiskDrive -VMName $VMName -ControllerType $hd.ControllerType -ControllerNumber $hd.ControllerNumber -ControllerLocation $hd.ControllerLocation
    Add-VMHardDiskDrive -VMName $VMName -ControllerType SCSI -ControllerNumber 0 -ControllerLocation 0 -Path $p
    Write-Host "已将硬盘重新挂载到 SCSI 0:0 -> $p"
    $hd = Get-VMHardDiskDrive -VMName $VMName
} else {
    Write-Host "硬盘已在 SCSI 0:0"
}

# 3) 硬盘设为首选启动设备
Set-VMFirmware -VMName $VMName -FirstBootDevice $hd
Write-Host "已设置 FirstBootDevice = 系统硬盘"

# 4) 关闭 Secure Boot（Windows 可无 SB 启动；用于排除引导签名干扰）
if (-not $KeepSecureBoot) {
    Set-VMFirmware -VMName $VMName -EnableSecureBoot Off
    Write-Host "已关闭 Secure Boot"
}

# 5) 回读验证（必须验证，否则可能误判）
$fw = Get-VMFirmware -VMName $VMName
Write-Host "`n=== 验证 ==="
Write-Host "SecureBoot = $($fw.SecureBoot)"
$i = 0
$fw.BootOrder | ForEach-Object {
    $i++
    Write-Host "Boot#$i Type = $($_.BootType)"
}
if ($fw.BootOrder[0].BootType -eq 'Drive') {
    Write-Host "`n[OK] 首选启动项已是硬盘，可以启动虚拟机。"
} else {
    Write-Host "`n[WARN] 首选启动项仍不是硬盘，请检查。"
}
