<#
.SYNOPSIS
    修复宿主侧会拖垮 WSL2 DevOps 平台的三件事（审计报告 P0-1 / P0-3 / P1-2）。

.DESCRIPTION
    默认只做"只读体检 + 报告"，任何写操作都必须显式给开关。
    我（AI）无法代跑 wsl.exe —— 它被 WorkBuddy 沙箱的 Program Blacklist 拦截，
    因此本脚本需要你在【管理员 PowerShell】里自己执行。

.PARAMETER Status
    只体检，不改动（默认行为）。

.PARAMETER CleanPortproxy
    删除 8929/2424 上的"自环" portproxy 规则（0.0.0.0:PORT -> 127.0.0.1:PORT）。
    这类规则会占住宿主端口，导致 WSL localhost 转发绑不上 -> GitLab SSH 不可用。
    删除前会把现有规则全文备份到 .backup\portproxy-before.txt。

.PARAMETER WriteWslConfig
    备份现有 .wslconfig，然后写入修正版（vmIdleTimeout=-1 等）。

.PARAMETER RegisterKeepAliveTask
    注册计划任务 DevOps-WSL-KeepAlive：开机/登录时拉起 WSL 发行版并钉住它。
    需要管理员权限。

.EXAMPLE
    .\fix-host.ps1
    .\fix-host.ps1 -Status
    .\fix-host.ps1 -CleanPortproxy -WriteWslConfig -RegisterKeepAliveTask
#>
[CmdletBinding()]
param(
    [switch]$Status,
    [switch]$CleanPortproxy,
    [switch]$WriteWslConfig,
    [switch]$RegisterKeepAliveTask
)

$ErrorActionPreference = 'Stop'
$here      = Split-Path -Parent $MyInvocation.MyCommand.Path
$backupDir = Join-Path $here '.backup'
$wslCfg    = Join-Path $env:USERPROFILE '.wslconfig'
$tplCfg    = Join-Path $here 'wslconfig.template'

function Write-Step($m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "    [OK]   $m" -ForegroundColor Green }
function Write-Warn2($m){ Write-Host "    [WARN] $m" -ForegroundColor Yellow }
function Write-Bad($m)  { Write-Host "    [BAD]  $m" -ForegroundColor Red }

if (-not (Test-Path $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }

# ---------------------------------------------------------------
# 1) 宿主端口体检：哪些"该有"的端口现在没有？
# ---------------------------------------------------------------
Write-Step 'Host port audit (8080/5678/5050/8929)'
$want = 8080, 5678, 5050, 8929
$listen = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue
foreach ($p in $want) {
    $hit = $listen | Where-Object { $_.LocalPort -eq $p }
    if ($hit) { Write-Ok "port $p LISTENING (pid $($hit[0].OwningProcess))" }
    else      { Write-Bad "port $p not listening  <-- platform down" }
}

# ---------------------------------------------------------------
# 2) 陈旧 portproxy（自环）
# ---------------------------------------------------------------
Write-Step 'Stale self-loop portproxy rules'
$ppText = (netsh interface portproxy show v4tov4) -join "`n"
Write-Host $ppText
foreach ($p in 8929, 2424) {
    $pat = "0\.0\.0\.0\s+$p\s+127\.0\.0\.1\s+$p"
    if ($ppText -match $pat) {
        Write-Bad "portproxy self-loop found on $p  (blocks WSL forwarding / GitLab SSH)"
        if ($CleanPortproxy) {
            $bak = Join-Path $backupDir ("portproxy-before-{0}.txt" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
            $ppText | Set-Content -Path $bak -Encoding UTF8
            netsh interface portproxy delete v4tov4 listenport=$p listenaddress=0.0.0.0 | Out-Null
            Write-Ok "deleted rule on $p (backup: $bak)"
        } else {
            Write-Warn2 "not removed (re-run with -CleanPortproxy)"
        }
    } else {
        Write-Ok "no self-loop rule on $p"
    }
}

# ---------------------------------------------------------------
# 3) .wslconfig
# ---------------------------------------------------------------
Write-Step ".wslconfig ($wslCfg)"
if (Test-Path $wslCfg) {
    $cur = Get-Content $wslCfg -Raw
    Write-Host $cur
    if ($cur -match 'vmIdleTimeout') { Write-Ok 'vmIdleTimeout present' }
    else { Write-Bad 'vmIdleTimeout MISSING -> WSL shuts the whole VM down after 60s idle (default 60000)' }
} else {
    Write-Bad '.wslconfig does not exist -> all defaults (incl. vmIdleTimeout=60000) apply'
}

if ($WriteWslConfig) {
    if (Test-Path $wslCfg) {
        $bak = Join-Path $backupDir ("wslconfig-before-{0}.txt" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
        Copy-Item $wslCfg $bak -Force
        Write-Ok "backed up existing .wslconfig -> $bak"
    }
    Copy-Item $tplCfg $wslCfg -Force
    Write-Ok "wrote corrected .wslconfig"
    Write-Warn2 'changes take effect only after:  wsl --shutdown'
}

# ---------------------------------------------------------------
# 4) 计划任务：开机/登录钉住 WSL
# ---------------------------------------------------------------
Write-Step 'Scheduled task DevOps-WSL-KeepAlive'
$task = Get-ScheduledTask -TaskName 'DevOps-WSL-KeepAlive' -ErrorAction SilentlyContinue
if ($task) { Write-Ok "exists, state = $($task.State)" } else { Write-Warn2 'not registered' }

if ($RegisterKeepAliveTask) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
               ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) { throw 'RegisterKeepAliveTask needs an elevated (Administrator) PowerShell.' }

    $wslExe = Join-Path $env:SystemRoot 'System32\wsl.exe'
    $action = New-ScheduledTaskAction -Execute $wslExe -Argument '-d Ubuntu -u root -e /bin/true'
    $trig1  = New-ScheduledTaskTrigger -AtStartup
    $trig2  = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $set    = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                                           -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
    Register-ScheduledTask -TaskName 'DevOps-WSL-KeepAlive' -Action $action -Trigger @($trig1, $trig2) `
                           -Settings $set -RunLevel Highest -Force | Out-Null
    Write-Ok 'task registered (AtStartup + AtLogOn)'
}

# ---------------------------------------------------------------
# 5) hosts 校验（gitlab.local / n8n.local 必须指向 127.0.0.1）
# ---------------------------------------------------------------
Write-Step 'hosts entries'
$hostsFile = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$hl = Get-Content $hostsFile | Where-Object { $_ -notmatch '^\s*#' -and $_.Trim() -ne '' }
foreach ($n in 'gitlab.local', 'n8n.local') {
    $line = $hl | Where-Object { $_ -match "\s$n(\s|$)" }
    if ($line -and $line -match '^\s*127\.0\.0\.1') { Write-Ok "$n -> 127.0.0.1  |  $line" }
    else { Write-Warn2 "$n not mapped to 127.0.0.1 (browser access via $n will fail)" }
}

Write-Host ''
Write-Step 'Done. Next: wsl --shutdown  &&  then run .\bring-up.ps1'
