<#
.SYNOPSIS
    把一台 **Windows** 客户端接入 AIO DevOps 平台。

.DESCRIPTION
    判据（docs/CLIENT-AGNOSTIC-ARCHITECTURE.md C1）：
      任意具备 { git, HTTP, 文本编辑器 } 的机器都是合法客户端。
    本脚本只做三件事，且**不需要** python / .secrets / WorkBuddy：
      ① 把平台主机名写进 hosts（指向平台所在机器的局域网 IP）
      ② 配置 git 凭据助手（让 git 记住**你自己的** GitLab token）
      ③ 连通性验证

    ★ 写 hosts 需要管理员权限（C:\Windows\System32\drivers\etc\hosts）。

.PARAMETER PlatformIp
    平台所在机器的**局域网 IP**（即宿主运行 wsl2/portproxy-setup.ps1 时用的那个 IP）。

.PARAMETER Names
    要解析的主机名。默认 gitlab.local n8n.local。

.EXAMPLE
    # 管理员 PowerShell
    powershell -ExecutionPolicy Bypass -File client-setup.ps1 -PlatformIp 192.168.10.7

.NOTES
    接入手册：devops-infra/docs/CLIENT-SETUP.md
    Linux/macOS 客户端请用 scripts/tools/client-setup.sh
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$PlatformIp,
    [string[]]$Names = @('gitlab.local', 'n8n.local')
)

$ErrorActionPreference = 'Stop'

if ($PlatformIp -notmatch '^\d{1,3}(\.\d{1,3}){3}$') {
    Write-Host "[FATAL] 平台 IP 不合法: $PlatformIp" -ForegroundColor Red
    exit 1
}

$hostsPath = Join-Path $env:windir 'System32\drivers\etc\hosts'

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

Write-Host '============================================================'
Write-Host ' AIO DevOps platform - client setup (Windows)'
Write-Host " platform IP : $PlatformIp"
Write-Host " hostnames   : $($Names -join ', ')"
Write-Host '============================================================'

# ---------- 1/3 hosts ----------
Write-Host ''
Write-Host '[1/3] updating hosts ...'
if (-not (Test-Admin)) {
    Write-Host '[FATAL] need Administrator to write hosts.' -ForegroundColor Red
    Write-Host '        re-run PowerShell as Administrator.' -ForegroundColor Yellow
    exit 1
}

$lines = [System.Collections.Generic.List[string]](Get-Content $hostsPath)
$changed = $false

foreach ($n in $Names) {
    # 与主机名做词边界匹配，避免 src-gitlab.local 之类误命中
    $pattern = "(^|\s)$([regex]::Escape($n))(\s|$)"
    $hit = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $raw = $lines[$i]
        if ($raw.TrimStart().StartsWith('#')) { continue }
        if ($raw -match $pattern) {
            $ip = ($raw -split '\s+')[0]
            if ($ip -eq $PlatformIp) {
                Write-Host "      $n already correct ($PlatformIp), skip"
            } else {
                Write-Host "      replace $n : $ip -> $PlatformIp"
                $lines.RemoveAt($i); $i--
                $changed = $true
            }
            $hit = $true
            break
        }
    }
    if (-not $hit) {
        $lines.Add("$PlatformIp`t$n")
        Write-Host "      + $PlatformIp `t $n"
        $changed = $true
    }
}

if ($changed) {
    Set-Content -Path $hostsPath -Value $lines -Encoding ASCII
    Write-Host '      hosts updated.'
} else {
    Write-Host '      hosts unchanged.'
}

# ---------- 2/3 git credential helper ----------
Write-Host ''
Write-Host '[2/3] configuring git credential helper ...'
$helperSet = $false
foreach ($h in @('manager', 'manager-core', 'store')) {
    & git config --global credential.helper $h 2>$null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "      set: credential.helper = $h"
        $helperSet = $true
        break
    }
}
if (-not $helperSet) { Write-Host '      [WARN] could not set helper; git will prompt each time.' -ForegroundColor Yellow }

# ---------- 3/3 connectivity ----------
Write-Host ''
Write-Host '[3/3] connectivity check ...'
$fail = 0
foreach ($n in $Names) {
    foreach ($p in @(8080, 5678)) {
        $code = '000'
        try {
            $r = Invoke-WebRequest -Uri "http://${n}:${p}" -TimeoutSec 6 -UseBasicParsing -ErrorAction Stop
            $code = [string]$r.StatusCode
        } catch {
            if ($_.Exception.Response) { $code = [string][int]$_.Exception.Response.StatusCode }
        }
        if ($code -eq '000' -or $code -eq '') {
            Write-Host "      [FAIL] http://${n}:${p} -> unreachable" -ForegroundColor Red
            $fail = 1
        } else {
            Write-Host "      [ OK ] http://${n}:${p} -> HTTP $code" -ForegroundColor Green
        }
    }
}

Write-Host ''
if ($fail -eq 0) {
    Write-Host '[done] client ready. next:'
    Write-Host '  git clone http://gitlab.local:8080/iyxsh/devops-infra.git'
    Write-Host '  username = your GitLab account; password = **your own** Personal Access Token'
} else {
    Write-Host '[WARN] some endpoints unreachable. check in order:' -ForegroundColor Yellow
    Write-Host '  1) platform is started (run devops-start.cmd on the host machine)'
    Write-Host '  2) host has port forwarding (admin: wsl2/portproxy-setup.ps1)'
    Write-Host '  3) host firewall allows it (docs/CLIENT-SETUP.md section 2)'
    exit 2
}
