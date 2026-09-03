#requires -RunAsAdministrator
<#
.SYNOPSIS
    在 VirtualBox 上幂等复刻 DevOps 内网 192.168.77.0/24（natnetwork DevOpsNet）。
.DESCRIPTION
    创建并启动 VirtualBox natnetwork DevOpsNet=192.168.77.0/24（网关 192.168.77.1，自带 NAT 上网 + 宿主可达）。
    同时清理旧的 VMware 残留（VMnet1 上的 192.168.77.1 与 Windows New-NetNat DevOps-NAT-VMware），避免地址段冲突。
    用法（管理员 PowerShell）：
        .\scripts\create-virtualbox-net.ps1
#>
param(
    [string]$NetName   = 'DevOpsNet',
    [string]$Subnet    = '192.168.77.0/24',
    [string]$Gateway   = '192.168.77.1'
)

$ErrorActionPreference = 'Stop'

# 1) 清理 VMware 残留：移除 VMnet1 上的 192.168.77.1，删除旧 NetNat
Write-Host '>> 清理旧 VMware 网络残留（VMnet1 / DevOps-NAT-VMware）...'
Get-NetAdapter | Where-Object { $_.Name -like '*VMnet1*' } | ForEach-Object {
    $idx = $_.ifIndex
    Get-NetIPAddress -InterfaceIndex $idx -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -eq '192.168.77.1' } |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
}
Get-NetNat | Where-Object { $_.Name -eq 'DevOps-NAT-VMware' } |
    Remove-NetNat -Confirm:$false -ErrorAction SilentlyContinue

# 2) 确保 VirtualBox natnetwork 存在
$vbm = Get-Command VBoxManage -ErrorAction SilentlyContinue
if (-not $vbm) {
    $vboxPaths = @(
        'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe',
        'D:\Program Files\Oracle\VirtualBox\VBoxManage.exe'
    )
    $vbm = $vboxPaths | Where-Object { Test-Path $_ } | Select-Object -First 1
}
if (-not $vbm) { throw '找不到 VBoxManage.exe，请先安装 VirtualBox。' }

$existing = & $vbm list natnetworks 2>$null | Select-String "Name:\s+$NetName"
if ($existing) {
    Write-Host ">> natnetwork $NetName 已存在，跳过创建（幂等）。"
} else {
    Write-Host ">> 创建 natnetwork $NetName ($Subnet)..."
    & $vbm natnetwork add --netname $NetName --network $Subnet --enable --dhcp off
}
# 确保已启动
& $vbm natnetwork start --netname $NetName 2>$null

# 3) 验证
Write-Host '>> 验证：'
& $vbm list natnetworks 2>$null | Select-String "^(Name|Network|Gateway):"

Write-Host "`n完成。DevOps 内网 DevOpsNet=$Subnet 已就绪，网关 $Gateway。" -ForegroundColor Green
