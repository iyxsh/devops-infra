<#
.SYNOPSIS
    AIO DevOps 平台「局域网可达」端口转发（netsh interface portproxy）的建立/查看/清理。

.DESCRIPTION
    背景：WSL2 为 NAT 网络模式（Win11 Build 22000 不支持 mirrored）+ localhostForwarding，
    因此平台端口虽然绑在 0.0.0.0，却**只对 Windows 宿主自己的 localhost 可达**，
    局域网里的其它机器（其它开发者、手机、另一台电脑）一律**不可达**。
    本脚本把宿主 LAN IP 上的若干端口转发进 WSL，使「用别处的机器开发」成为可能。

    ★ 关键技巧：connectaddress 固定写 127.0.0.1 —— 借宿主自身的 localhostForwarding
      再转进 WSL，从而**避开会浮动的 WSL eth0 IP**（每次重启都变，指向它必失效）。

    ★ 零 reconfigure：GitLab 的 external_url 本来就是 http://gitlab.local:8080，
      本脚本**不改它、也不需要 gitlab-ctl reconfigure**。客户端只要能把
      gitlab.local 解析到宿主 IP 即可（见 scripts/tools/client-setup.*）。

    ★ 规则是持久的：netsh portproxy 规则写入注册表 PortProxy 键，Windows 重启后仍在，
      所以正常情况下**只需以管理员运行一次**；换网或 DHCP 重分配后重跑即可。

.PARAMETER HostIp
    转发监听的宿主局域网 IP。默认自动探测「默认路由所在网卡」的 IPv4。

.PARAMETER Ports
    要转发的端口。默认 8080/8929/5050/8091/5678。

.PARAMETER Check
    只读模式：报告当前规则是否覆盖目标端口/地址。**不需要管理员**，供 devops-start.cmd 调用。

.PARAMETER Remove
    删除本脚本的转发规则（按 listenaddress + listenport 精确匹配）。

.EXAMPLE
    # 查看（任意权限）
    powershell -NoProfile -ExecutionPolicy Bypass -File portproxy-setup.ps1 -Check

.EXAMPLE
    # 建立（★ 需管理员 PowerShell）
    powershell -ExecutionPolicy Bypass -File portproxy-setup.ps1

.EXAMPLE
    # 清理
    powershell -ExecutionPolicy Bypass -File portproxy-setup.ps1 -Remove

.NOTES
    前置：宿主局域网 IP 必须**固定**（DHCP 保留或静态），否则换网后转发失效。
    架构背景：devops-infra/docs/CLIENT-AGNOSTIC-ARCHITECTURE.md
    接入手册：devops-infra/docs/CLIENT-SETUP.md
#>
[CmdletBinding()]
param(
    [string]$HostIp,
    [int[]]$Ports = @(8080, 8929, 5050, 8091, 5678),
    [switch]$Check,
    [switch]$Remove
)

$ErrorActionPreference = 'Stop'

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-LanIp {
    # 默认路由所在网卡的 IPv4 = 局域网里其它机器能访问到的那个地址
    try {
        $route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
                 Sort-Object RouteMetric, ifIndex | Select-Object -First 1
        if ($route) {
            $ip = Get-NetIPAddress -AddressFamily IPv4 -InterfaceIndex $route.ifIndex -ErrorAction SilentlyContinue |
                  Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
                  Select-Object -First 1
            if ($ip) { return $ip.IPAddress }
        }
    } catch { }
    return $null
}

if (-not $HostIp) { $HostIp = Get-LanIp }
if (-not $HostIp) {
    Write-Host '[FATAL] 无法自动探测宿主局域网 IP，请显式指定：-HostIp 192.168.x.y' -ForegroundColor Red
    exit 1
}

# 解析现有规则（只取数据行，规避中英文表头差异）
$rules = @{}
try {
    (netsh interface portproxy show v4tov4) 2>$null | ForEach-Object {
        if ($_ -match '^\s*(\d{1,3}(?:\.\d{1,3}){3})\s+(\d+)\s+(\d{1,3}(?:\.\d{1,3}){3})\s+(\d+)\s*$') {
            $rules["$($matches[1]):$($matches[2])"] = "$($matches[3]):$($matches[4])"
        }
    }
} catch { }

# ---------------- Check 模式：只读，供 devops-start.cmd 调用 ----------------
if ($Check) {
    $missing = @()
    foreach ($p in $Ports) {
        $key = "$HostIp`:$p"
        if (-not $rules.ContainsKey($key)) { $missing += $key }
        elseif ($rules[$key] -ne "127.0.0.1:$p") { $missing += "$key (指向 $($rules[$key])，应为 127.0.0.1:$p)" }
    }
    if ($missing.Count -eq 0) {
        Write-Host "  [OK]     局域网可达已就绪：$HostIp -> 127.0.0.1  ($($Ports -join ', '))" -ForegroundColor Green
        exit 0
    }
    Write-Host "  [WARN]   局域网不可达（$($missing -join '; ')）" -ForegroundColor Yellow
    Write-Host "           其它机器的开发者将无法连接本平台。" -ForegroundColor Yellow
    Write-Host "           修复：以**管理员** PowerShell 运行一次" -ForegroundColor Yellow
    Write-Host "                 powershell -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -ForegroundColor Yellow
    Write-Host "           详见 docs/CLIENT-SETUP.md" -ForegroundColor Yellow
    exit 2
}

# ---------------- 写模式：需要管理员 ----------------
if (-not (Test-Admin)) {
    Write-Host '[FATAL] 需要管理员权限（netsh interface portproxy 是系统级配置）。' -ForegroundColor Red
    Write-Host '        请以管理员身份运行 PowerShell 后重跑：' -ForegroundColor Yellow
    Write-Host "        powershell -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -ForegroundColor Yellow
    exit 1
}

Write-Host '============================================================'
Write-Host ' AIO DevOps 平台 - 端口转发（局域网可达）'
Write-Host " 监听: $HostIp  ->  connect: 127.0.0.1（经宿主 localhostForwarding 进 WSL）"
Write-Host " 端口: $($Ports -join ', ')"
Write-Host " 模式: $(if ($Remove) { 'REMOVE' } else { 'ADD' })"
Write-Host '============================================================'

$ok = 0; $bad = 0
foreach ($p in $Ports) {
    $key = "$HostIp`:$p"
    # 幂等：先删旧（不存在时 netsh 会报错，属正常，吞掉）
    & netsh interface portproxy delete v4tov4 listenaddress=$HostIp listenport=$p 2>&1 | Out-Null
    if ($rules.ContainsKey($key)) { Write-Host "  [clean]  旧规则已移除 $key" }

    if ($Remove) {
        $ok++
        continue
    }
    & netsh interface portproxy add v4tov4 listenaddress=$HostIp listenport=$p connectaddress=127.0.0.1 connectport=$p 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) { Write-Host "  [add]    $key -> 127.0.0.1:$p" -ForegroundColor Green; $ok++ }
    else { Write-Host "  [FAIL]   $key (netsh exit=$LASTEXITCODE)" -ForegroundColor Red; $bad++ }
}

Write-Host ''
Write-Host '---- 当前转发规则 ----'
netsh interface portproxy show v4tov4

Write-Host ''
if ($Remove) {
    Write-Host "  [done] 已清理 $ok 条规则。" -ForegroundColor Green
    exit 0
}
if ($bad -gt 0) {
    Write-Host "  [WARN] $bad 条失败，请检查 IP 是否为宿主真实网卡地址（-HostIp 可显式指定）。" -ForegroundColor Yellow
    exit 1
}
Write-Host '---- 下一步 ----'
Write-Host "  ① 防火墙放行（仅私有网络），见 docs/CLIENT-SETUP.md §2"
Write-Host "  ② 每台客户端加一行 hosts:  $HostIp gitlab.local n8n.local"
Write-Host "     （或直接跑 scripts/tools/client-setup.ps1 -PlatformIp $HostIp）"
Write-Host "  ③ 从**另一台机器**验证:  curl -I http://gitlab.local:$($Ports[0])"
Write-Host ''
Write-Host "  ★ 规则持久（写入注册表 PortProxy），Windows 重启后仍在；换网后重跑本脚本。"
exit 0
