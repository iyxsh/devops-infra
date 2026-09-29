<#
.SYNOPSIS
  GitLab primary/standby failover controller -- keep gitlab.local single domain, route by online status
.DESCRIPTION
  Topology:
    primary (FreeBSD) : 192.168.10.10:80   (nginx -> workhorse, normally online, hosts all repos)
    standby (WSL2)    : localhost:8080      (docker-ce GitLab, started on demand via devops-start.cmd)
  This script does NOT touch either GitLab config, and does NOT reset the pre-existing
  portproxy rules (the WSL2 stack's portproxy-setup.ps1 owns :8080/:8929/:5050/:5678/:8091
  on the Windows LAN IP). It only manages its OWN :80 rule and the gitlab.local hosts entry.
    primary mode : hosts gitlab.local -> 192.168.10.10 (direct, primary serves :80); no proxy.
    standby mode : hosts gitlab.local -> 127.0.0.1 + portproxy 0.0.0.0:80 -> 127.0.0.1:8080.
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

function Set-HostsTo {
    param([string]$Ip)
    $lines = Get-Content -Path $HOSTS
    $kept  = @()
    foreach ($l in $lines) {
        if ($l -match 'gitlab\.local') { continue }   # drop any line mentioning gitlab.local (incl. commented)
        $kept += $l
    }
    while ($kept.Count -gt 0 -and $kept[-1].Trim() -eq '') { $kept = $kept[0..($kept.Count-2)] }
    $kept += ''
    $kept += "# GitLab failover controller ($(Get-Date -Format 'yyyy-MM-dd HH:mm'))"
    $kept += "$Ip  $DOMAIN"
    Set-Content -Path $HOSTS -Value $kept -Encoding ASCII
    Write-Host "[hosts] $DOMAIN -> $Ip" -ForegroundColor Cyan
}

function Set-ProxyTo {
    param([string]$Addr, [int]$Port)
    Remove-GitlabProxy   # only our own rule; never reset the whole table
    netsh interface portproxy add v4tov4 listenaddress=$ProxyListen listenport=$ListenPort connectaddress=$Addr connectport=$Port 2>&1 | Out-Null
    Write-Host "[portproxy] ${ProxyListen}:${ListenPort} -> ${Addr}:${Port}" -ForegroundColor Cyan
}

function Clear-All {
    Remove-GitlabProxy
    $lines = Get-Content -Path $HOSTS
    $kept = @()
    foreach ($l in $lines) { if ($l -match 'gitlab\.local') { continue } $kept += $l }
    Set-Content -Path $HOSTS -Value $kept -Encoding ASCII
    Write-Host '[off] cleared hosts entry and the :80 portproxy rule' -ForegroundColor Yellow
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

switch ($Mode) {
    'status'  { Show-Status; break }
    'off'     { Clear-All; break }
    'primary' {
        Remove-GitlabProxy
        Set-HostsTo $PrimaryAddr
        Write-Host '=> routed to PRIMARY (FreeBSD) -- gitlab.local -> direct :80' -ForegroundColor Green
        break
    }
    'standby' {
        if (-not (Test-Up "http://${StandbyAddr}:${StandbyPort}/")) {
            Write-Host '[WARN] standby not online; start WSL2 platform via devops-start.cmd first.' -ForegroundColor Yellow
        }
        Set-HostsTo '127.0.0.1'
        Set-ProxyTo $StandbyAddr $StandbyPort
        Write-Host '=> routed to STANDBY (WSL2) -- gitlab.local -> 127.0.0.1:80 -> :8080' -ForegroundColor Green
        break
    }
    'auto' {
        if (Test-Up "http://${PrimaryAddr}/") {
            Remove-GitlabProxy; Set-HostsTo $PrimaryAddr
            Write-Host '=> primary online, routed to PRIMARY (FreeBSD)' -ForegroundColor Green
        } else {
            if (Test-Up "http://${StandbyAddr}:${StandbyPort}/") {
                Set-HostsTo '127.0.0.1'; Set-ProxyTo $StandbyAddr $StandbyPort
                Write-Host '=> primary down, standby up, routed to STANDBY (WSL2)' -ForegroundColor Yellow
            } else {
                Write-Host '[FAIL] both primary and standby are down. Start either end first.' -ForegroundColor Red
                Show-Status
            }
        }
        break
    }
}
