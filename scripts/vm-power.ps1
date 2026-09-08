<#
.SYNOPSIS
    vm-power.ps1 - host-level graceful power control for the 2-VM platform
    (gitlab-ce + n8n on VirtualBox).

.DESCRIPTION
    SINGLE SOURCE OF TRUTH for 2-VM platform power control (gitlab-ce + n8n).
    Used by BOTH entry points (no duplicated stop/start logic anywhere):
      1) manual:   .\vm-power.ps1 status | stop | start
      2) manual control only: the host machine's own shutdown/restart is
         handled natively by Windows and is intentionally NOT automated here.
         This script just controls the 2-VM platform gracefully on demand.

    Stop sequence (OPS-GUIDE Sec.2 "stop", ACPI path):
      * for every running VM:  VBoxManage controlvm <vm> acpipowerbutton
      * poll VMState until poweredoff, with a total budget (default 300 s).
      * On timeout -> VBoxManage controlvm <vm> poweroff (LAST RESORT only, so
        a host shutdown is never blocked by a stuck guest).

    All actions are idempotent and logged to C:\ProgramData\VmGracefulStop\
    (kept on C: so the log survives even if the E: USB disk drops during a
    power event).

.EXAMPLE
    .\vm-power.ps1 status
    .\vm-power.ps1 stop
    .\vm-power.ps1 start
    .\vm-power.ps1 stop -WaitSeconds 180
#>
[CmdletBinding()]
param(
    [ValidateSet('stop', 'start', 'status')]
    [string]$Action = 'status',

    # Total budget (seconds) allowed for graceful ACPI stop of all VMs before
    # the poweroff fallback (LAST RESORT) kicks in, so a stuck guest never
    # blocks the operator indefinitely.
    [int]$WaitSeconds = 300,

    [int]$PollSeconds = 5
)

$ErrorActionPreference = 'Stop'

$VMs  = @('gitlab-ce', 'n8n')
$VBox = 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe'
$LogDir  = 'C:\ProgramData\VmGracefulStop'
$LogFile = Join-Path $LogDir 'vm-power.log'

if (-not (Test-Path $VBox)) {
    Write-Output "[vm-power] ERROR: VBoxManage not found at $VBox"
    exit 1
}

function Log([string]$msg) {
    $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line  = "$stamp | $msg"
    try {
        if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Force -Path $LogDir | Out-Null }
        Add-Content -Path $LogFile -Value $line -Encoding UTF8
    } catch {
        # logging must never break a host shutdown
    }
    Write-Output $line
}

function Get-State([string]$vm) {
    # merge stderr to avoid PS5.1 native "2>$null" redirect quirks; the
    # VMState= line is on stdout and showvminfo normally writes no stderr.
    $raw = & $VBox showvminfo $vm --machinereadable 2>&1
    if ($raw) {
        $m = $raw | Select-String '^VMState="([^"]+)"'
        if ($m) { return $m.Matches[0].Groups[1].Value }
    }
    return 'unknown'
}

if ($Action -eq 'status') {
    foreach ($vm in $VMs) {
        Log ("[status] {0,-10} = {1}" -f $vm, (Get-State $vm))
    }
    exit 0
}

if ($Action -eq 'start') {
    foreach ($vm in $VMs) {
        $st = Get-State $vm
        if ($st -eq 'running') {
            Log ("[start] {0} already running (skip)" -f $vm)
            continue
        }
        Log ("[start] {0} (was {1}) : startvm --type headless" -f $vm, $st)
        & $VBox startvm $vm --type headless 2>&1 | Out-Null
    }
    exit 0
}

# ---------------- stop ----------------
Log "[stop] begin (VMs: $($VMs -join ', '), wait budget ${WaitSeconds}s)"

foreach ($vm in $VMs) {
    $st = Get-State $vm
    if ($st -ne 'running') {
        Log ("[stop] {0,-10} state={1} (not running, skip)" -f $vm, $st)
        continue
    }
    Log ("[stop] {0,-10} running -> acpipowerbutton (graceful)" -f $vm)
    & $VBox controlvm $vm acpipowerbutton 2>&1 | Out-Null
}

$deadline = (Get-Date).AddSeconds($WaitSeconds)
for (;;) {
    Start-Sleep -Seconds $PollSeconds
    $running = @($VMs | Where-Object { (Get-State $_) -eq 'running' })
    if ($running.Count -eq 0) {
        Log '[stop] all VMs powered off (graceful ACPI)'
        exit 0
    }
    if ((Get-Date) -gt $deadline) {
        foreach ($vm in $running) {
            Log ("[stop] {0,-10} graceful timeout -> poweroff (LAST RESORT)" -f $vm)
            & $VBox controlvm $vm poweroff 2>&1 | Out-Null
        }
        Log "[stop] done; FORCED poweroff applied to: $($running -join ', ')"
        exit 0
    }
    Log ("[stop] still running: {0} (poll deadline {1:HH:mm:ss})" -f ($running -join ', '), $deadline)
}
