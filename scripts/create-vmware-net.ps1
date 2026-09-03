#Requires -RunAsAdministrator
# ⚠️ DEPRECATED(2026-09-03): 平台已迁 VirtualBox，此为 VMware 遗留脚本，不再用于当前环境，仅作档案。替代=scripts/create-virtualbox-net.ps1。
<#
  create-vmware-net.ps1 — 在 VMware 上复刻 DevOps 内网（192.168.77.0/24，网关 .1）
  做法：复用 VMware 的 host-only 网络（默认 VMnet1），把宿主侧适配器 IP 改为
        192.168.77.1/24，并用 Windows New-NetNat 提供 NAT（与 create-nat.ps1 同机制）。
  幂等：可重复执行。宿主机重启后若 VMware 把 VMnet1 IP 复位，重跑本脚本即可。
  参数：
    -Vmnet       host-only 网络名（适配器显示为 "VMware Network Adapter <Vmnet>"），默认 VMnet1
    -GatewayIP   网关 IP，默认 192.168.77.1
    -Subnet      子网，默认 192.168.77.0/24
    -NatName     New-NetNat 名称，默认 DevOps-NAT-VMware
#>
param(
  [string]$Vmnet     = 'VMnet1',
  [string]$GatewayIP = '192.168.77.1',
  [string]$Subnet    = '192.168.77.0/24',
  [string]$NatName   = 'DevOps-NAT-VMware'
)
$ErrorActionPreference = 'Stop'
$adapterName = "VMware Network Adapter $Vmnet"
$prefix = [int]($Subnet.Split('/')[-1])

Write-Host "==> 1/3 检查 VMware host-only 适配器: $adapterName"
$adapter = Get-NetAdapter -Name $adapterName -ErrorAction SilentlyContinue
if (-not $adapter) {
  Write-Host "!!! 未找到适配器 $adapterName。请在 VMware Virtual Network Editor 中确认存在 host-only 网络 $Vmnet" -ForegroundColor Red
  exit 1
}
$ifIndex = $adapter.ifIndex
Write-Host "    找到: ifIndex=$ifIndex, 当前状态=$($adapter.Status)"

Write-Host "==> 2/3 配置宿主侧 IP ($GatewayIP/$prefix) 到适配器"
Get-NetIPAddress -InterfaceIndex $ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object {
  if ($_.IPAddress -ne $GatewayIP) {
    Remove-NetIPAddress -InterfaceIndex $ifIndex -IPAddress $_.IPAddress -Confirm:$false -ErrorAction SilentlyContinue
  }
}
$existing = Get-NetIPAddress -InterfaceIndex $ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -eq $GatewayIP }
if (-not $existing) {
  New-NetIPAddress -InterfaceIndex $ifIndex -IPAddress $GatewayIP -PrefixLength $prefix | Out-Null
  Write-Host "    已设置 $GatewayIP/$prefix"
} else {
  Write-Host "    已存在 $GatewayIP/$prefix，跳过"
}

Write-Host "==> 3/3 配置 NAT ($Subnet -> 网关 $GatewayIP)"
if (Get-NetNat -Name $NatName -ErrorAction SilentlyContinue) {
  $cur = Get-NetNat -Name $NatName
  if ($cur.InternalIPInterfaceAddressPrefix -ne $Subnet) {
    Remove-NetNat -Name $NatName -Confirm:$false
    New-NetNat -Name $NatName -InternalIPInterfaceAddressPrefix $Subnet | Out-Null
    Write-Host "    NAT 已重建: $Subnet"
  } else {
    Write-Host "    NAT 已存在: $NatName ($Subnet)"
  }
} else {
  New-NetNat -Name $NatName -InternalIPInterfaceAddressPrefix $Subnet | Out-Null
  Write-Host "    NAT 已创建: $Subnet -> 网关 $GatewayIP"
}

Write-Host ""
Write-Host "完成。DevOps 内网（VMware）网关: $GatewayIP（虚拟机静态 IP 网段 $Subnet，接入 $Vmnet）"
Write-Host "提示：若宿主机重启后网络异常，重跑本脚本即可恢复。"
