<#
.SYNOPSIS
  GitLab primary/standby failover controller -- keep gitlab.local single domain, route by online status
.DESCRIPTION
  Topology:
    primary (FreeBSD) : 192.168.10.10:80   (nginx -> workhorse, normally online, hosts all repos)
    standby (WSL2)    : localhost:8080      (docker-ce GitLab, started on demand via devops-start.cmd)
  This script does NOT touch either GitLab config, and does NOT reset the pre-existing
  portproxy rules (the WSL2 stack's portproxy-setup.ps1 owns :8080/:8929/:5050/:5678/:8091
  on the Windows LAN IP). It manages its OWN :80 rule, the Windows-side gitlab.local hosts
  entry, AND the WSL2 distro's /etc/hosts gitlab.local entry (the latter so the standby
  GitLab's registry realm stays reachable after promotion -- legacy #3 / E78 follow-up).
    primary mode : hosts gitlab.local -> 192.168.10.10 (both Windows + WSL2); no proxy.
    standby mode : hosts gitlab.local -> 127.0.0.1 (both) + portproxy 0.0.0.0:80 -> 127.0.0.1:8080.
.PARAMETER Mode
    primary : force route to primary (192.168.10.10:80)
    standby : force route to standby (127.0.0.1:8080)
    auto    : probe primary; if up -> primary, else -> standby (warn if standby not running)
    status  : show current hosts / portproxy / health of both ends
    off     : clear hosts entry and the :80 portproxy rule
.EXAMPLE
    .\gitlab-failover.ps1 -Mode auto
    .\gitlab-failover.ps1 -Mode primary
    .\gitlab-failover.ps1 -Mode status
#>
[CmdletBinding()]
param(
    [ValidateSet('primary','standby','auto','status','off')]
    [string]$Mode = 'status',
    [string]$PrimaryAddr = '192.168.10.10',
    [int]   $PrimaryPort = 80,
    [string]$StandbyAddr = '127.0.0.1',
    [int]   $StandbyPort = 8080,
    [int]   $ListenPort  = 80,
    [string]$ProxyListen = '0.0.0.0'
)

$ErrorActionPreference = 'Continue'
$HOSTS  = "$env:SystemRoot\System32\drivers\etc\hosts"
$DOMAIN = 'gitlab.local'

# ---- WSL2-side hosts flip (legacy #3 / E78 follow-up) -----------------------
# Windows hosts (above) governs the Windows host. The WSL2 distro that runs the
# standby GitLab keeps its OWN /etc/hosts with a stale `gitlab.local -> 192.168.10.10`
# that does NOT flip on promotion => standby's registry realm unreachable (split-brain).
# We flip the WSL2 entry in lockstep with the Windows flip, so both resolve identically.
$WslDistro       = 'Ubuntu'
$WslHostsScript = Join-Path $PSScriptRoot 'fix-wsl-hosts.sh'

function WinToWslPath([string]$p) {
    if ($p -match '^([A-Za-z]):(.*)$') {
        $drive = $Matches[1].ToLower()
        $rest  = $Matches[2] -replace '\\', '/'
        return "/mnt/$drive$rest"
    }
    return $p
}

function Wsl-DistroRunning {
    $running = (wsl.exe -l --running 2>$null | Out-String)
    return ($running -match [regex]::Escape($WslDistro))
}

function Sync-WslHosts {
    param([string]$WslMode)
    if (-not (Test-Path $WslHostsScript)) {
        Write-Host "[wsl-hosts] SKIP: script not found at $WslHostsScript" -ForegroundColor Yellow
        return
    }
    if (-not (Wsl-DistroRunning)) {
        Write-Host "[wsl-hosts] SKIP: WSL2 distro '$WslDistro' not running (run devops-start.cmd first to apply the flip)" -ForegroundColor Yellow
        return
    }
    $wslPath = WinToWslPath $WslHostsScript
    $r = & wsl.exe -d $WslDistro -u root -- sh -c "$wslPath $WslMode" 2>&1
    $out = ($r -join "`n").Trim()
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[wsl-hosts] FAILED (exit $LASTEXITCODE): $out" -ForegroundColor Red
    } else {
        Write-Host $out -ForegroundColor Cyan
    }
}

function Test-Up {
    param([string]$Url)
    try {
        $r = Invoke-WebRequest -Uri $Url -TimeoutSec 2 -UseBasicParsing -Method Head -ErrorAction Stop
        return $true
    } catch [System.Net.WebException] {
        if ($_.Exception.Response) { return $true }   # 401/302/404 => service responding
        return $false
    } catch { return $false }
}

function Remove-GitlabProxy {
    netsh interface portproxy delete v4tov4 listenport=$ListenPort listenaddress=$ProxyListen 2>&1 | Out-Null
}

function Backup-Hosts {
    # E76: a previous version truncated $HOSTS to 0 bytes (Set-Content opened it
    # for write and then failed), wiping every mapping on the machine. Never write
    # the live file again without a verified backup we can restore from.
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $bak   = "$HOSTS.bak-$stamp"
    try {
        Copy-Item -Path $HOSTS -Destination $bak -Force -ErrorAction Stop
        return $bak
    } catch {
        throw "[FATAL] cannot back up $HOSTS -> $bak : $($_.Exception.Message) (refusing to modify hosts)"
    }
}

function Test-HostsHas {
    param([string]$Ip)
    if (-not (Test-Path $HOSTS)) { return $false }
    $txt = Get-Content -Path $HOSTS -Raw -ErrorAction SilentlyContinue
    if (-not $txt) { return $false }
    return ($txt -match "(?m)^\s*$([regex]::Escape($Ip))\s+$DOMAIN\s*$")
}

function Set-HostsTo {
    param([string]$Ip)
    $bak = Backup-Hosts
    $lines = Get-Content -Path $HOSTS -ErrorAction Stop
    $kept  = @()
    foreach ($l in $lines) {
        if ($l -match 'gitlab\.local') { continue }   # drop any line mentioning gitlab.local (incl. commented)
        $kept += $l
    }
    while ($kept.Count -gt 0 -and $kept[-1].Trim() -eq '') { $kept = $kept[0..($kept.Count-2)] }
    $kept += ''
    $kept += "# GitLab failover controller ($(Get-Date -Format 'yyyy-MM-dd HH:mm'))"
    $kept += "$Ip  $DOMAIN"

    # Write to a temp file FIRST, then move into place. The live file is never
    # opened for truncation, so a failure can no longer empty it.
    $tmp = "$HOSTS.tmp-$PID"
    try {
        Set-Content -Path $tmp -Value $kept -Encoding ASCII -ErrorAction Stop
    } catch {
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        throw "[FATAL] cannot stage new hosts content at ${tmp}: $($_.Exception.Message)"
    }
    try {
        Move-Item -Path $tmp -Destination $HOSTS -Force -ErrorAction Stop
    } catch {
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        throw "[FATAL] cannot move $tmp -> ${HOSTS}: $($_.Exception.Message)"
    }
    # Verify, and roll back if the write did not actually land.
    if (-not (Test-HostsHas $Ip)) {
        Copy-Item -Path $bak -Destination $HOSTS -Force -ErrorAction SilentlyContinue
        throw "[FATAL] hosts verification FAILED after write; restored backup $bak"
    }
    Write-Host "[hosts] $DOMAIN -> $Ip (verified; backup $bak)" -ForegroundColor Cyan
}

function Test-ProxyTo {
    param([string]$Addr, [int]$Port)
    $all = (netsh interface portproxy show all 2>&1 | Out-String)
    return ($all -match "0\.0\.0\.0\s+80\s+$([regex]::Escape($Addr))\s+$Port")
}

function Set-ProxyTo {
    param([string]$Addr, [int]$Port)
    Remove-GitlabProxy   # only our own rule; never reset the whole table
    netsh interface portproxy add v4tov4 listenaddress=$ProxyListen listenport=$ListenPort connectaddress=$Addr connectport=$Port 2>&1 | Out-Null
    if (-not (Test-ProxyTo $Addr $Port)) {
        throw "[FATAL] portproxy rule did not take effect: ${ProxyListen}:${ListenPort} -> ${Addr}:${Port}"
    }
    Write-Host "[portproxy] ${ProxyListen}:${ListenPort} -> ${Addr}:${Port} (verified)" -ForegroundColor Cyan
}

function Clear-All {
    Remove-GitlabProxy
    $bak = Backup-Hosts
    $lines = Get-Content -Path $HOSTS -ErrorAction Stop
    $kept = @()
    foreach ($l in $lines) { if ($l -match 'gitlab\.local') { continue } $kept += $l }
    $tmp = "$HOSTS.tmp-$PID"
    try {
        Set-Content -Path $tmp -Value $kept -Encoding ASCII -ErrorAction Stop
        Move-Item -Path $tmp -Destination $HOSTS -Force -ErrorAction Stop
    } catch {
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        Copy-Item -Path $bak -Destination $HOSTS -Force -ErrorAction SilentlyContinue
        throw "[FATAL] clear failed: $($_.Exception.Message); restored backup $bak"
    }
    $txt = Get-Content -Path $HOSTS -Raw -ErrorAction SilentlyContinue
    if ($txt -and ($txt -match 'gitlab\.local')) {
        Copy-Item -Path $bak -Destination $HOSTS -Force -ErrorAction SilentlyContinue
        throw "[FATAL] clear verification failed; restored backup $bak"
    }
    Write-Host "[off] cleared hosts entry and the :80 portproxy rule (backup $bak)" -ForegroundColor Yellow
}

function Show-Status {
    Write-Host '===== GitLab primary/standby status =====' -ForegroundColor White
    $p = if (Test-Up "http://${PrimaryAddr}/") { 'UP' } else { 'DOWN' }
    $s = if (Test-Up "http://${StandbyAddr}:${StandbyPort}/") { 'UP' } else { 'DOWN' }
    Write-Host ("  primary (FreeBSD ${PrimaryAddr}:${PrimaryPort}) : $p")
    Write-Host ("  standby (WSL2     ${StandbyAddr}:${StandbyPort}) : $s")
    Write-Host '--- hosts (gitlab.local) ---'; (Get-Content $HOSTS | Where-Object { $_ -match 'gitlab\.local' }) -join "`n"
    Write-Host '--- portproxy (gitlab :80 rule) ---'
    netsh interface portproxy show all 2>&1 | Out-String -Width 200 | ForEach-Object { $_.Trim() } | Where-Object { $_ -match ":${ListenPort}\b" -or $_ -match 'listen' -or $_ -match 'connect' } | Select-Object -First 8
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# E76: mutating modes MUST fail loudly. The old script printed "=> routed to ..."
# even when the hosts write had failed, which made a broken flip look successful.
if ($Mode -ne 'status') {
    if (-not (Test-Admin)) {
        Write-Host '[WARN] not elevated: writing $env:SystemRoot\System32\drivers\etc\hosts and netsh portproxy normally require an administrator prompt.' -ForegroundColor Yellow
    }
}

switch ($Mode) {
    'status'  { Show-Status; break }
    'off' {
        try { Clear-All } catch { Write-Host $_ -ForegroundColor Red; exit 2 }
        Sync-WslHosts 'primary'
        break
    }
    'primary' {
        try {
            Remove-GitlabProxy
            Set-HostsTo $PrimaryAddr
            Sync-WslHosts 'primary'
            if (Test-ProxyTo '127.0.0.1' $StandbyPort) {
                throw "[FATAL] :80 portproxy rule still present after switching to primary"
            }
        } catch { Write-Host $_ -ForegroundColor Red; exit 2 }
        Write-Host '=> routed to PRIMARY (FreeBSD) -- gitlab.local -> direct :80' -ForegroundColor Green
        break
    }
    'standby' {
        try {
            if (-not (Test-Up "http://${StandbyAddr}:${StandbyPort}/")) {
                Write-Host '[WARN] standby not online; start WSL2 platform via devops-start.cmd first.' -ForegroundColor Yellow
            }
            Set-HostsTo '127.0.0.1'
            Sync-WslHosts 'standby'
            Set-ProxyTo $StandbyAddr $StandbyPort
        } catch { Write-Host $_ -ForegroundColor Red; exit 2 }
        Write-Host '=> routed to STANDBY (WSL2) -- gitlab.local -> 127.0.0.1:80 -> :8080' -ForegroundColor Green
        break
    }
    'auto' {
        try {
            if (Test-Up "http://${PrimaryAddr}/") {
                Remove-GitlabProxy; Set-HostsTo $PrimaryAddr; Sync-WslHosts 'primary'
                Write-Host '=> primary online, routed to PRIMARY (FreeBSD)' -ForegroundColor Green
            } elseif (Test-Up "http://${StandbyAddr}:${StandbyPort}/") {
                Set-HostsTo '127.0.0.1'; Sync-WslHosts 'standby'; Set-ProxyTo $StandbyAddr $StandbyPort
                Write-Host '=> primary down, standby up, routed to STANDBY (WSL2)' -ForegroundColor Yellow
            } else {
                Write-Host '[FAIL] both primary and standby are down. Start either end first.' -ForegroundColor Red
                Show-Status
                exit 3
            }
        } catch { Write-Host $_ -ForegroundColor Red; exit 2 }
        break
    }
}
