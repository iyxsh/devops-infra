# gitlab-backup.ps1 - Daily GitLab backup (FreeBSD) v3
# Flow: SSH to gitlab-ce -> rake gitlab:backup:create + tar config -> download to E:\backups\gitlab
# Prereq: deploy .secrets\gitlab_backup_rsa.pub to gitlab-ce /root/.ssh/authorized_keys
# Note: remote commands are base64-encoded to avoid PS 5.1 -File argument quoting bugs
param(
    [string]$BackupDir = 'E:\backups\gitlab',
    [string]$SSHKey    = "$PSScriptRoot\..\.secrets\gitlab_backup_rsa",
    [string]$Target    = 'root@192.168.77.10'
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null

if (-not (Test-Path $SSHKey)) {
    Write-Error "Missing SSH Key: $SSHKey (deploy .secrets\gitlab_backup_rsa.pub to gitlab-ce first)"
    exit 1
}

$sshArgs = @('-i', $SSHKey, '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=/dev/null', $Target)

function Invoke-Remote([string]$RemoteCmd) {
    $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($RemoteCmd))
    & ssh @sshArgs "echo $b64 | base64 -d | sh" | ForEach-Object { Write-Host $_ }
    return $LASTEXITCODE
}

Write-Host "==> Running rake gitlab:backup:create on gitlab-ce"
$rc = Invoke-Remote 'su -l git -c "cd /usr/local/www/gitlab && RAILS_ENV=production bundle exec rake gitlab:backup:create" 2>&1 | tail -8'
if ($rc -ne 0) { Write-Error "Backup task failed (rc=$rc)"; exit 1 }

Write-Host "==> Packing GitLab config"
Invoke-Remote 'tar czf /tmp/gitlab-config.tgz -C /usr/local/www/gitlab config && ls -l /tmp/gitlab-config.tgz' | Out-Null

Write-Host "==> Downloading latest backup + config"
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$remoteBakLine = (& ssh @sshArgs "echo $([Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes('ls -t /usr/local/www/gitlab/tmp/backups/*.tar 2>/dev/null | head -1'))) | base64 -d | sh")
$remoteBak = (($remoteBakLine | Select-Object -Last 1).Trim() -split '\s+')[-1]
if ($remoteBak -and $remoteBak -like '*.tar') {
    & scp -i $SSHKey -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "${Target}:$remoteBak" "$BackupDir\gitlab-backup-$stamp.tar"
} else {
    Write-Warning "No remote backup found, skipping download"
}
& scp -i $SSHKey -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "${Target}:/tmp/gitlab-config.tgz" "$BackupDir\gitlab-config-$stamp.tgz"

Write-Host "==> Cleaning old remote backups (keep 7 days)"
Invoke-Remote 'find /usr/local/www/gitlab/tmp/backups -name "*.tar" -mtime +7 -delete; rm -f /tmp/gitlab-config.tgz' | Out-Null

Write-Host "Done. Backup dir: $BackupDir"
