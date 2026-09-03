#Requires -RunAsAdministrator
# ⚠️ DEPRECATED(2026-09-03): 平台已迁 VirtualBox，此为 Hyper-V NAT 遗留脚本，不再用于当前环境，仅作档案。替代=scripts/create-virtualbox-net.ps1（natnetwork DevOpsNet）。
<#
  create-nat.ps1 — 在任何宿主机上重建 DevOps 内网（迁移/初始化的第一步）
  内部交换机 DevOps-Switch + NAT（网段 192.168.77.0/24，网关 192.168.77.1）
  幂等：可重复执行
#>
$ErrorActionPreference = 'Stop'

$switchName = 'DevOps-Switch'
$natName    = 'DevOps-NAT'
$subnet     = '192.168.77.0/24'
$gatewayIP  = '192.168.77.1'
$prefix     = 24

Write-Host "==> 1/3 检查内部交换机"
if (-not (Get-VMSwitch -Name $switchName -ErrorAction SilentlyContinue)) {
    Write-Host "    创建内部交换机: $switchName"
    New-VMSwitch -Name $switchName -SwitchType Internal
} else {
    Write-Host "    交换机已存在: $switchName"
}

Write-Host "==> 2/3 配置宿主侧网卡 IP ($gatewayIP)"
# 交换机创建后网卡可能延迟出现，重试等待
$ifIndex = $null
for ($i = 0; $i -lt 10; $i++) {
    $adapter = Get-NetAdapter -Name "vEthernet ($switchName)" -ErrorAction SilentlyContinue
    if ($adapter) { $ifIndex = $adapter.ifIndex; break }
    Start-Sleep -Seconds 1
}
if (-not $ifIndex) {
    Write-Host "!!! 未找到 vEthernet ($switchName)，请检查交换机是否创建成功" -ForegroundColor Yellow
    exit 1
}
Get-NetIPAddress -InterfaceIndex $ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
New-NetIPAddress -InterfaceIndex $ifIndex -IPAddress $gatewayIP -PrefixLength $prefix

Write-Host "==> 3/3 配置 NAT"
if (-not (Get-NetNat -Name $natName -ErrorAction SilentlyContinue)) {
    New-NetNat -Name $natName -InternalIPInterfaceAddressPrefix $subnet
    Write-Host "    NAT 已创建: $subnet -> 网关 $gatewayIP"
} else {
    Write-Host "    NAT 已存在: $natName"
}

Write-Host ""
Write-Host "完成。内网网关: $gatewayIP（虚拟机静态 IP 网段 $subnet）"
