# env-win: Windows 环境机（开发/测试/生产 x Windows Server 2022 Desktop Experience）
# 单网卡架构：唯一网卡连 DevOps-Switch，静态 IP 192.168.77.x + 默认网关（宿主 NAT）
# 这里配置：静态内网 IP + 默认网关 + DNS + hosts + RDP + OpenSSH Server
$ErrorActionPreference = 'Continue'

$ip = $env:MACHINE_IP
$gw = $env:GATEWAY
Write-Output ">>> [env-win] 配置静态内网 IP: $ip (网关 $gw)"

# 唯一网卡：取第一个状态为 Up 的物理网卡（Hyper-V 单网卡）
$adapter = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' -and $_.InterfaceDescription -notmatch 'Loopback' } | Select-Object -First 1

if ($adapter) {
    Write-Output ">>> [env-win] 网卡: $($adapter.Name) (ifIndex=$($adapter.ifIndex))"
    # 删除可能的旧静态配置后重新设置（幂等）
    Remove-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $ip -PrefixLength 24 -Confirm:$false -ErrorAction SilentlyContinue
    Remove-NetRoute -InterfaceIndex $adapter.ifIndex -DestinationPrefix '0.0.0.0/0' -Confirm:$false -ErrorAction SilentlyContinue
    New-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $ip -PrefixLength 24 -DefaultGateway $gw -ErrorAction SilentlyContinue | Out-Null
    Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses 114.114.114.114,223.5.5.5
} else {
    Write-Output "!!! [env-win] 未找到网卡，跳过静态 IP"
}

Write-Output ">>> [env-win] 写入内部域名映射"
$hosts = @"

# ---- DevOps 平台内部域名（固定 IP）----
192.168.77.10 gitlab.local
192.168.77.11 n8n.local
192.168.77.21 dev-linux.local
192.168.77.22 test-linux.local
192.168.77.23 prod-linux.local
192.168.77.31 dev-win.local
192.168.77.32 test-win.local
192.168.77.33 prod-win.local
"@
if (-not (Select-String -Path C:\Windows\System32\drivers\etc\hosts -Pattern 'gitlab.local' -Quiet)) {
    Add-Content -Path C:\Windows\System32\drivers\etc\hosts -Value $hosts -Encoding ASCII
}

Write-Output ">>> [env-win] 开启 RDP（图形界面远程）"
Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 0
Enable-NetFirewallRule -DisplayGroup 'Remote Desktop' -ErrorAction SilentlyContinue

Write-Output ">>> [env-win] 安装 OpenSSH Server（统一管理通道）"
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 -ErrorAction SilentlyContinue | Out-Null
Start-Service sshd -ErrorAction SilentlyContinue
Set-Service -Name sshd -StartupType Automatic -ErrorAction SilentlyContinue

Write-Output ">>> [env-win] 完成"
