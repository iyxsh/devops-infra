# backup-all.ps1 — 平台统一备份入口（VirtualBox 平台，2026-09-03 设计）
#
# 顺序执行（避免 E: 盘并发 I/O 触发 USB CRC 0x80070017）：
#   1) 数据级（应用数据，可在线）：
#        - GitLab：scripts/gitlab-backup.ps1  -> E:\backups\gitlab
#        - n8n   ：SSH 进 n8n VM 导出工作流 + 数据卷 -> E:\backups\n8n（best-effort）
#   2) 整机级（离线，需 VM Off）：scripts/vm-snapshot.ps1 -> E:\backups\vm\snapshots
#        （默认跳过；传 -IncludeMachine 才做，且 vm-snapshot 自身会拒绝 Running 状态）
#
# 用法：
#   powershell -File scripts\backup-all.ps1                 # 仅数据级
#   powershell -File scripts\backup-all.ps1 -IncludeMachine # 数据级 + 整机级（需先关机两台 VM）

param(
    [switch]$IncludeMachine,
    [string]$N8nSSHKey = "$PSScriptRoot\..\.vagrant\machines\n8n\hyperv\private_key",
    [string]$N8nTarget = 'vagrant@192.168.56.11'   # host-only；勿用 192.168.77.11（宿主不可达）
)

$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot

Write-Output "=== [1/2] 数据级备份 ==="

# --- GitLab ---
Write-Output "--> GitLab 应用数据"
& "$root\gitlab-backup.ps1"
if ($LASTEXITCODE -ne 0) { Write-Warning "  gitlab-backup.ps1 返回非零（详见上方输出）" }

# --- n8n（best-effort，owner 未初始化时导出可能为空）---
Write-Output "--> n8n 工作流 / 数据卷"
$n8nDst = 'E:\backups\n8n'
New-Item -ItemType Directory -Force -Path $n8nDst | Out-Null
if (Test-Path $N8nSSHKey) {
    $sshArgs = @('-i', $N8nSSHKey, '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=/dev/null', '-o', 'LogLevel=ERROR', $N8nTarget)
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    # 在 n8n VM 内：导出工作流 JSON + 打包 /opt/n8n/data 数据卷
    $remote = "docker exec n8n n8n export:workflow --all --output=/opt/n8n/data/workflows.json 2>/dev/null; cd /opt/n8n && tar czf /tmp/n8n-data.tgz data 2>/dev/null; echo __N8N_RC__\$?"
    $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($remote))
    $raw = & ssh @sshArgs "echo $b64 | base64 -d | sh" 2>$null
    $rc  = 1
    $raw | ForEach-Object { if ($_ -match '__N8N_RC__(\d+)$') { $rc = [int]$Matches[1] } }
    if ($rc -eq 0) {
        & scp -i $N8nSSHKey -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "${N8nTarget}:/opt/n8n/data/workflows.json" "$n8nDst\workflows-$stamp.json" 2>$null
        & scp -i $N8nSSHKey -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "${N8nTarget}:/tmp/n8n-data.tgz" "$n8nDst\n8n-data-$stamp.tgz" 2>$null
        Write-Output "  n8n 备份已写入 $n8nDst"
    } else {
        Write-Warning "  n8n 导出返回非零（可能 owner 未初始化或 docker 未就绪），跳过 n8n 数据级备份"
    }
} else {
    Write-Warning "  未找到 n8n SSH 私钥 $N8nSSHKey，跳过 n8n 数据级备份"
}

if ($IncludeMachine) {
    Write-Output "=== [2/2] 整机级离线快照（VM 须 Off）==="
    & "$root\vm-snapshot.ps1"
} else {
    Write-Output "=== [2/2] 整机级离线快照：跳过（默认不执行；加 -IncludeMachine 且先关机两台 VM 后运行）==="
    Write-Output "    查看全部备份：powershell -File scripts\list-backups.ps1"
}

Write-Output "Done."
