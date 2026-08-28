# gitlab-backup.ps1 — 每日备份 GitLab（宿主机计划任务调用）— FreeBSD 版
# 流程: SSH 到 gitlab-ce 执行 rake gitlab:backup:create + 打包配置 -> 下载到 E:\backups\gitlab
# 前置: 在 gitlab-ce 上生成 ssh key 并放到 .secrets\gitlab_rsa
param(
    [string]$BackupDir = 'E:\backups\gitlab',
    [string]$SSHKey    = "$PSScriptRoot\..\.secrets\gitlab_rsa",
    [string]$Target    = 'vagrant@192.168.77.10'
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null

if (-not (Test-Path $SSHKey)) {
    Write-Error "缺少 SSH Key: $SSHKey（先到 gitlab-ce 生成并拷贝）"
    exit 1
}

$sshOpts = "-i $SSHKey -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
$sshCmd  = "ssh $sshOpts $Target"

# FreeBSD 上以 git 用户执行 rake 备份（备份落在 /usr/local/www/gitlab/tmp/backups）
$bakRake = 'su -l git -c "cd /usr/local/www/gitlab && RAILS_ENV=production bundle exec rake gitlab:backup:create"'

Write-Host "==> 在 gitlab-ce (FreeBSD) 上执行 rake gitlab:backup:create"
Invoke-Expression "$sshCmd '$bakRake 2>&1 | tail -8'"

Write-Host "==> 打包 GitLab 配置（gitlab.yml/database.yml/secrets 等）"
Invoke-Expression "$sshCmd 'sudo tar czf /tmp/gitlab-config.tgz -C /usr/local/www/gitlab config && ls -l /tmp/gitlab-config.tgz'"

Write-Host "==> 下载最新备份与配置包"
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$remoteBak = (Invoke-Expression "$sshCmd 'ls -t /usr/local/www/gitlab/tmp/backups/*.tar 2>/dev/null | head -1'").Trim()
if ($remoteBak) {
    scp $sshOpts "$Target`:$remoteBak" "$BackupDir\gitlab-backup-$stamp.tar"
} else {
    Write-Warning "未找到远端备份文件，跳过下载"
}
scp $sshOpts "$Target`:/tmp/gitlab-config.tgz" "$BackupDir\gitlab-config-$stamp.tgz"

Write-Host "==> 清理远端旧备份（保留 7 天）"
Invoke-Expression "$sshCmd 'sudo find /usr/local/www/gitlab/tmp/backups -name \"*.tar\" -mtime +7 -delete; sudo rm -f /tmp/gitlab-config.tgz'"

Write-Host "完成。备份目录: $BackupDir"
