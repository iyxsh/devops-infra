# gitlab-backup.ps1 - Daily GitLab backup (FreeBSD)
# Flow: SSH to gitlab-ce -> rake gitlab:backup:create + tar config -> download to <BackupDir>
# Prereq: deploy .secrets\gitlab_backup_rsa.pub to gitlab-ce /root/.ssh/authorized_keys
# Note: remote commands are base64-encoded to avoid PS 5.1 -File argument quoting bugs.
#
# v4 fixes (2026-09-01):
#   * Invoke-Remote now returns the REMOTE command's real exit code, not ssh's own
#     exit code (which was previously masked by the `| ForEach-Object` pipeline, so a
#     failing rake was reported as success).
#   * Null-safe tar discovery: a missing remote .tar no longer crashes with
#     "You cannot call a method on a null-valued expression" (was `$null.Trim()`).
#   * If the remote marker is absent (e.g. ssh itself failed), ExitCode defaults to a
#     sentinel (252) so the caller treats it as a failure instead of silently passing.
#   * Requires gitlab-ce's /usr/local/www/gitlab/shared/* subdirectories to exist
#     (artifacts, lfs-objects, external-diffs, pages, registry, terraform_state,
#      packages, ci_secure_files, agent_plan_content, ai_catalog, dependency_proxy,
#      cache/archive). On FreeBSD pkg installs these are sometimes missing, which makes
#     `rake gitlab:backup:create` abort before writing the .tar.
param(
    [string]$BackupDir = 'E:\backups\gitlab',
    [string]$SSHKey    = "$PSScriptRoot\..\.secrets\gitlab_backup_rsa",
    # 2026-09-03：必须用 host-only 192.168.56.10。natnetwork 192.168.77.10 是
    # guest 出网/互访用的，VirtualBox NAT Network 不在宿主机侧建网卡，宿主直连不到，
    # 只能走端口转发。详见 OPS-GUIDE §4.27（双网卡寻址规则）。
    [string]$Target    = 'root@192.168.56.10'
)

$ErrorActionPreference = 'Stop'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null

if (-not (Test-Path $SSHKey)) {
    Write-Error "Missing SSH Key: $SSHKey (deploy .secrets\gitlab_backup_rsa.pub to gitlab-ce first)"
    exit 1
}

$sshArgs = @('-i', $SSHKey, '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=/dev/null', '-o', 'LogLevel=ERROR', $Target)

# Run a remote command (base64-wrapped) and capture BOTH its stdout lines and its real
# exit code. The caller MUST end $RemoteCmd with "; echo __EXIT_RC_MARKER__\$?" so the
# marker reflects the meaningful command's exit code (a plain redirection such as
# `> file 2>&1` does NOT change $?, so rake's rc is preserved).
function Invoke-RemoteCapture([string]$RemoteCmd) {
    $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($RemoteCmd))
    # Discard ssh stderr. Under $ErrorActionPreference='Stop', ssh's stderr
    # (e.g. the "Permanently added host" known_hosts warning) would otherwise
    # arrive as an ErrorRecord in the pipeline and terminate the script. We rely
    # on the __EXIT_RC_MARKER__ sentinel (252 = not found) to detect real failures.
    $raw = & ssh @sshArgs "echo $b64 | base64 -d | sh" 2>$null
    # Normalize every element to a string. With 2>&1, ssh's stderr (e.g. the
    # "Permanently added host" known_hosts warning) arrives as an ErrorRecord
    # object, and calling .Trim() on it throws "does not contain a method
    # named 'Trim'". Stringifying up front avoids that.
    $lines = @($raw) | ForEach-Object { "$_" }
    $rc = 252   # sentinel: marker not found (ssh likely failed / command did not complete)
    $out = @()
    $found = $false
    foreach ($ln in $lines) {
        if ($ln -match '__EXIT_RC_MARKER__(\d+)$') { $rc = [int]$Matches[1]; $found = $true }
        else { $out += $ln }
    }
    if (-not $found) { Write-Warning "Remote marker not found (ssh may have failed): $($lines -join ' | ')" }
    return [PSCustomObject]@{ Output = $out; ExitCode = $rc }
}

Write-Output "==> Running rake gitlab:backup:create on gitlab-ce"
# Capture rake's OWN exit code via redirection + marker (pipefail is unavailable in /bin/sh).
$res = Invoke-RemoteCapture 'su -l git -c "cd /usr/local/www/gitlab && RAILS_ENV=production bundle exec rake gitlab:backup:create" > /tmp/gitlab-rake.log 2>&1; echo __EXIT_RC_MARKER__$?'
$res.Output | ForEach-Object { Write-Output "  $_" }
# Surface the tail of the rake log for visibility (best-effort).
$tail = Invoke-RemoteCapture 'tail -15 /tmp/gitlab-rake.log; echo __EXIT_RC_MARKER__0'
$tail.Output | ForEach-Object { Write-Output "  rake> $_" }
if ($res.ExitCode -ne 0) { Write-Error "rake gitlab:backup:create failed (rc=$($res.ExitCode))"; exit 1 }

Write-Output "==> Packing GitLab config"
$res = Invoke-RemoteCapture 'tar czf /tmp/gitlab-config.tgz -C /usr/local/www/gitlab config && ls -l /tmp/gitlab-config.tgz; echo __EXIT_RC_MARKER__$?'
$res.Output | ForEach-Object { Write-Output "  $_" }
if ($res.ExitCode -ne 0) { Write-Error "config pack failed (rc=$($res.ExitCode))"; exit 1 }

Write-Output "==> Locating latest backup tar"
$res = Invoke-RemoteCapture 'ls -t /usr/local/www/gitlab/tmp/backups/*.tar 2>/dev/null | head -1; echo __EXIT_RC_MARKER__$?'
$remoteBakRaw = ($res.Output | Where-Object { $_ -and $_.ToString().Trim() } | Select-Object -Last 1)
$remoteBak = if ($remoteBakRaw) { ($remoteBakRaw.ToString().Trim() -split '\s+')[-1] } else { '' }
if ($remoteBak -and $remoteBak -like '*.tar') {
    & scp -i $SSHKey -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "${Target}:$remoteBak" "$BackupDir\gitlab-backup-$stamp.tar" 2>$null | ForEach-Object { Write-Output "  scp> $_" }
    if ($LASTEXITCODE -ne 0) { Write-Warning "scp rake tar failed (rc=$LASTEXITCODE)" }
    Write-Output "==> Downloaded $(Split-Path $remoteBak -Leaf) -> gitlab-backup-$stamp.tar"
} else {
    Write-Warning "No remote backup tar found; skipping download (VHDX export remains the primary backup)"
}

Write-Output "==> Downloading GitLab config tarball"
& scp -i $SSHKey -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "${Target}:/tmp/gitlab-config.tgz" "$BackupDir\gitlab-config-$stamp.tgz" 2>$null | ForEach-Object { Write-Output "  scp> $_" }
if ($LASTEXITCODE -ne 0) { Write-Warning "scp config tgz failed (rc=$LASTEXITCODE)" }

Write-Output "==> Cleaning old remote backups (keep 7 days)"
$res = Invoke-RemoteCapture 'find /usr/local/www/gitlab/tmp/backups -name "*.tar" -mtime +7 -delete; rm -f /tmp/gitlab-config.tgz; echo __EXIT_RC_MARKER__0'
$res.Output | ForEach-Object { Write-Output "  $_" }

Write-Output "Done. Backup dir: $BackupDir"
