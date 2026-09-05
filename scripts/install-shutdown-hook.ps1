<#
.SYNOPSIS
    install-shutdown-hook.ps1 - register the VM graceful-shutdown hook as a
    Windows Group-Policy SHUTDOWN script (run as Administrator).

.DESCRIPTION
    Problem: shutting down / restarting the HOST while gitlab-ce + n8n are
    still running = hard power cut for the VMs (unclean FS risk: n8n ext4
    auto-ro E38, gitlab-ce UFS).

    Fix: a Group-Policy "Computer Shutdown" script runs vm-power.ps1 stop
    (graceful ACPI + timeout poweroff fallback) during EVERY host shutdown /
    restart, before services stop.

    What this installer does:
      1. copies scripts\vm-power.ps1        -> C:\VirtualBoxVMs\shutdown-hook\
      2. writes the hook wrapper .cmd        -> %SystemRoot%\System32\GroupPolicy\Machine\Scripts\Shutdown\
      3. registers [Shutdown] in scripts.ini  -> %SystemRoot%\System32\GroupPolicy\Machine\Scripts\scripts.ini
      4. gpupdate /force
      5. prints verification (file list + ini content + vm-power status)

    Rollback (uninstall): remove the .cmd + the [Shutdown] entries (or use
    gpedit.msc -> Computer Configuration\Windows Settings\Scripts\Shutdown).

.EXAMPLE
    # from an ADMIN PowerShell (repo root scripts dir):
    .\install-shutdown-hook.ps1
#>
[CmdletBinding()]
param(
    # Skip gpupdate (useful when testing wiring without admin rights).
    [switch]$SkipGpUpdate
)

$ErrorActionPreference = 'Stop'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Output 'ERROR: run this installer from an ADMINISTRATOR PowerShell (it writes under %SystemRoot%).'
    exit 1
}

$vboxDir   = 'C:\VirtualBoxVMs\shutdown-hook'
$srcScript = Join-Path $PSScriptRoot 'vm-power.ps1'
$dstScript = Join-Path $vboxDir   'vm-power.ps1'
$hookName  = 'stop-vms-on-host-shutdown.cmd'
$gpScriptDir = Join-Path $env:SystemRoot 'System32\GroupPolicy\Machine\Scripts\Shutdown'
$gpIniDir    = Join-Path $env:SystemRoot 'System32\GroupPolicy\Machine\Scripts'
$gpIni       = Join-Path $gpIniDir 'scripts.ini'

if (-not (Test-Path $srcScript)) { Write-Output "ERROR: source script not found: $srcScript"; exit 1 }

# ---- 1. deploy vm-power.ps1 next to the VMDKs (C:, independent of E:) ----
New-Item -ItemType Directory -Force -Path $vboxDir | Out-Null
Copy-Item -Path $srcScript -Destination $dstScript -Force
Write-Output "[1/5] deployed $dstScript"

# ---- 2. hook wrapper .cmd into the GP Shutdown scripts dir ----
New-Item -ItemType Directory -Force -Path $gpScriptDir | Out-Null
$cmd = "@echo off`r`n" +
       "rem Host shutdown hook: gracefully stop gitlab-ce + n8n before Windows powers off.`r`n" +
       "powershell -NoProfile -ExecutionPolicy Bypass -File `"$dstScript`" stop >> `"$vboxDir\gp-hook.log`" 2>&1`r`n" +
       "exit /b 0`r`n"
$hookPath = Join-Path $gpScriptDir $hookName
[System.IO.File]::WriteAllText($hookPath, $cmd, [System.Text.Encoding]::ASCII)
Write-Output "[2/5] wrote hook $hookPath"

# ---- 3. register [Shutdown] entry in scripts.ini (idempotent) ----
New-Item -ItemType Directory -Force -Path $gpIniDir | Out-Null

$ini = New-Object System.Collections.Generic.List[string]
if (Test-Path $gpIni) {
    foreach ($l in Get-Content -Path $gpIni -Encoding Unicode) { $ini.Add($l) }
}

# 3a. drop any stale entries pointing at our hook (its <n>CmdLine + <n>Parameters)
$stale = New-Object System.Collections.Generic.List[int]
foreach ($l in $ini) {
    if ($l -match '^(\d+)CmdLine=stop-vms-on-host-shutdown\.cmd\s*$') {
        $stale.Add([int]$Matches[1])
    }
}
if ($stale.Count -gt 0) {
    $kept = New-Object System.Collections.Generic.List[string]
    foreach ($l in $ini) {
        $drop = $false
        if ($l -match '^(\d+)(CmdLine|Parameters)\s*=.*$') {
            $n = [int]$Matches[1]
            if ($stale -contains $n) { $drop = $true }
        }
        if (-not $drop) { $kept.Add($l) }
    }
    $ini = $kept
    Write-Output "[3/5] removed $($stale.Count) stale hook entr(y/ies)"
}

# 3b. highest index currently used inside [Shutdown]
$maxIdx = -1
$inShutdown = $false
foreach ($l in $ini) {
    if ($l -match '^\s*\[Shutdown\]')   { $inShutdown = $true;  continue }
    if ($l -match '^\s*\[[^]]+\]\s*$')  { $inShutdown = $false; continue }
    if ($inShutdown -and $l -match '^\s*(\d+)CmdLine\s*=') {
        $n = [int]$Matches[1]
        if ($n -gt $maxIdx) { $maxIdx = $n }
    }
}
$newIdx = $maxIdx + 1

# 3c. ensure [Shutdown] section exists, then append our entry at its end
$hasShutdown = $false
foreach ($l in $ini) { if ($l -match '^\s*\[Shutdown\]') { $hasShutdown = $true; break } }
if (-not $hasShutdown) {
    $ini.Add('[Shutdown]')
    Write-Output "[3/5] created [Shutdown] section"
}
$ini.Add(("{0}CmdLine=stop-vms-on-host-shutdown.cmd" -f $newIdx))
$ini.Add(("{0}Parameters=" -f $newIdx))

# scripts.ini is UTF-16 LE (GP engine requirement)
[System.IO.File]::WriteAllText($gpIni, ($ini -join "`r`n") + "`r`n", [System.Text.Encoding]::Unicode)
Write-Output "[3/5] registered in $gpIni (index $newIdx)"

# 3d. write the RUNTIME registry cache that gpscript reads at shutdown
# (same layout gpedit.msc produces). scripts.ini alone is NOT enough: the
# shutdown-script CSE only consumes the registry subtree below.
$regBase = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Group Policy\Scripts\Shutdown'
$regKey  = "$regBase\$newIdx"
if (-not (Test-Path $regBase)) { New-Item -Path $regBase -Force | Out-Null }
if (-not (Test-Path $regKey))  { New-Item -Path $regKey  -Force | Out-Null }
Set-ItemProperty -Path $regKey -Name 'Script'       -Value 'stop-vms-on-host-shutdown.cmd' -Type String -Force
Set-ItemProperty -Path $regKey -Name 'Parameters'   -Value ''     -Type String -Force
Set-ItemProperty -Path $regKey -Name 'ExecTime'     -Value 0      -Type DWord  -Force
Set-ItemProperty -Path $regKey -Name 'IsPowershell' -Value 0      -Type DWord  -Force
Write-Output "[3/5] registry cache: $regKey"

# ---- 4. refresh local policy ----
if (-not $SkipGpUpdate) {
    Write-Output '[4/5] gpupdate /force ...'
    & gpupdate.exe /force | Out-Null
    Write-Output '[4/5] gpupdate done'
} else {
    Write-Output '[4/5] skipped gpupdate (-SkipGpUpdate)'
}

# ---- 5. verification ----
Write-Output ''
Write-Output '[5/5] ---- verification ----'
Write-Output "hook file : $(Test-Path (Join-Path $gpScriptDir $hookName))  $hookPath"
Write-Output "vm-power  : $(Test-Path $dstScript)  $dstScript"
Write-Output 'scripts.ini [Shutdown] entries:'
$inSh = $false
foreach ($l in Get-Content $gpIni) {
    if ($l -match '\[Shutdown\]') { $inSh = $true; continue }
    if ($l -match '^\s*\[')       { $inSh = $false }
    if ($inSh -and $l -match 'CmdLine|Parameters') { Write-Output ("    " + $l) }
}
Write-Output 'registry cache values:'
if (Test-Path "$regBase\$newIdx") {
    $ri = Get-ItemProperty -Path "$regBase\$newIdx"
    Write-Output ("    Script=$($ri.Script)")
    Write-Output ("    IsPowershell=$($ri.IsPowershell)")
} else {
    Write-Output '    (MISSING - gpupdate not run yet?)'
}
Write-Output ''
Write-Output 'Next host shutdown/restart will run:'
Write-Output "    $hookPath"
Write-Output 'Logs: C:\VirtualBoxVMs\shutdown-hook\vm-power.log (+ gp-hook.log)'
Write-Output 'Manual (no reboot needed):'
Write-Output "    powershell -NoProfile -ExecutionPolicy Bypass -File `"$dstScript`" status"
Write-Output "    powershell -NoProfile -ExecutionPolicy Bypass -File `"$dstScript`" stop"
Write-Output 'Verify on next real reboot, then:  Get-Content C:\VirtualBoxVMs\shutdown-hook\gp-hook.log'
