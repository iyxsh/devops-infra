<#
.SYNOPSIS
    一键把 WSL2 DevOps 平台拉起来并等到健康（审计报告 P0-1 的运维侧闭环）。

.DESCRIPTION
    流程：wsl --shutdown -> 冷启动发行版 -> 校验 systemd -> 校验 dockerd
          -> docker compose up -d -> 等待健康 -> 探测宿主端口 -> 打印访问地址

    我（AI）无法代跑 wsl.exe（被 WorkBuddy 沙箱 Program Blacklist 拦截），
    请你在【管理员 PowerShell】里自己执行本脚本。

.PARAMETER Distro
    WSL 发行版名，默认 Ubuntu。

.PARAMETER ComposeDir
    发行版内的 compose 目录，默认 /home/lifan/devops。

.PARAMETER NoShutdown
    跳过 wsl --shutdown（只做"补起 docker + 起栈"）。

.PARAMETER ProbeOnly
    只做宿主端口探测，不碰 WSL。

.EXAMPLE
    .\bring-up.ps1
    .\bring-up.ps1 -NoShutdown
    .\bring-up.ps1 -ProbeOnly
#>
[CmdletBinding()]
param(
    [string]$Distro      = 'Ubuntu',
    [string]$ComposeDir  = '/home/lifan/devops',
    [int]   $WaitSeconds = 600,
    [switch]$NoShutdown,
    [switch]$ProbeOnly
)

$ErrorActionPreference = 'Continue'

function Write-Step($m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "    [OK]   $m" -ForegroundColor Green }
function Write-Warn2($m){ Write-Host "    [WARN] $m" -ForegroundColor Yellow }
function Write-Bad($m)  { Write-Host "    [BAD]  $m" -ForegroundColor Red }

function Invoke-InWsl {
    param([string]$Cmd, [switch]$AsRoot)
    $a = @('-d', $Distro)
    if ($AsRoot) { $a += @('-u', 'root') }
    $a += @('-e', 'bash', '-lc', $Cmd)
    $out = & wsl.exe @a 2>&1
    return ($out | Out-String).Trim()
}

function Test-HostPort {
    param([int]$Port, [int]$TimeoutMs = 2500)
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $null = $c.ConnectAsync('127.0.0.1', $Port).Wait($TimeoutMs)
        return $c.Connected
    } catch { return $false } finally { $c.Close() }
}

# ------------- 模式：只探测 -------------
if ($ProbeOnly) {
    Write-Step 'Host port probe'
    foreach ($p in 8080, 5678, 5050, 8929) {
        if (Test-HostPort $p) { Write-Ok "127.0.0.1:$p reachable" }
        else { Write-Bad "127.0.0.1:$p not reachable" }
    }
    return
}

# ------------- 0) 先记录"之前"的端口状态 -------------
Write-Step 'Before: host port state'
$before = @{}
foreach ($p in 8080, 5678, 5050, 8929) { $before[$p] = Test-HostPort $p; Write-Host ("    {0}: {1}" -f $p, $before[$p]) }

# ------------- 1) 冷启动 -------------
if (-not $NoShutdown) {
    Write-Step 'wsl --shutdown (make .wslconfig / systemd take effect)'
    & wsl.exe --shutdown 2>&1 | Out-Host
    Start-Sleep -Seconds 3
}

Write-Step "Start distro '$Distro'"
$null = Invoke-InWsl -Cmd 'echo boot-ok' -AsRoot
Start-Sleep -Seconds 5

# ------------- 2) systemd -------------
Write-Step 'Check systemd in $Distro'
$sys = Invoke-InWsl -Cmd 'systemctl is-system-running 2>/dev/null; echo "---"; for u in /sys/fs/cgroup/system.slice /sys/fs/cgroup/init.scope; do [ -e $u ] && echo "cgroup:$u"; done' -AsRoot
Write-Host $sys
if ($sys -match 'cgroup:') { Write-Ok 'systemd is running' }
else { Write-Bad 'systemd NOT running -> check /etc/wsl.conf [boot] systemd=true, then wsl --shutdown again' }

# ------------- 3) dockerd -------------
Write-Step 'Check dockerd'
$dk = Invoke-InWsl -Cmd 'systemctl is-enabled docker 2>&1; systemctl is-active docker 2>&1; ls -l /var/run/docker.sock 2>&1' -AsRoot
Write-Host $dk
if ($dk -notmatch 'docker\.sock') {
    Write-Warn2 'docker.sock missing -> trying enable + start'
    $r = Invoke-InWsl -Cmd 'systemctl enable --now docker 2>&1; sleep 3; systemctl is-active docker 2>&1; docker version --format "{{.Server.Version}}" 2>&1' -AsRoot
    Write-Host $r
}

# ------------- 4) 起栈 -------------
Write-Step "docker compose up -d  (in $ComposeDir)"
$up = Invoke-InWsl -Cmd "cd $ComposeDir && docker compose up -d 2>&1; echo '--- ps ---'; docker compose ps 2>&1" -AsRoot
Write-Host $up

# ------------- 5) 等健康 -------------
Write-Step "Wait for GitLab /-health up to $WaitSeconds s"
$deadline = (Get-Date).AddSeconds($WaitSeconds)
$healthy  = $false
while ((Get-Date) -lt $deadline) {
    $h = Invoke-InWsl -Cmd "curl -fsS -m 5 -o /dev/null -w '%{http_code}' http://localhost:8080/-/health 2>/dev/null" -AsRoot
    Write-Host ("    gitlab /-/health -> {0}   {1}" -f $h, (Get-Date -Format 'HH:mm:ss'))
    if ($h -match '200') { $healthy = $true; break }
    Start-Sleep -Seconds 15
}
if ($healthy) { Write-Ok 'GitLab health endpoint returned 200' } else { Write-Warn2 'GitLab not healthy yet (first boot can take 5-10 min; keep watching `docker compose logs -f gitlab`)' }

# ------------- 6) 宿主端口复查 -------------
Write-Step 'After: host port probe'
foreach ($p in 8080, 5678, 5050, 8929) {
    if (Test-HostPort $p) { Write-Ok "127.0.0.1:$p reachable from Windows" }
    else { Write-Bad "127.0.0.1:$p still NOT reachable from Windows" }
}

Write-Host ''
Write-Step 'Access'
Write-Host '    GitLab          http://gitlab.local:8080'
Write-Host '    Registry        http://gitlab.local:5050'
Write-Host '    n8n             http://localhost:5678'
Write-Host '    GitLab SSH      ssh -p 8929 git@gitlab.local'
Write-Host ''
Write-Warn2 'If host ports still bad: check Windows Firewall / Hyper-V firewall for the WSL relay,'
Write-Warn2 'and make sure nothing else (old portproxy) owns those ports.'
