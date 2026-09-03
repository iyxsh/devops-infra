# vm-snapshot.ps1 — 整机级离线快照（VirtualBox 平台）
#
# 设计（2026-09-03 重新设计）：
#   将运行盘 C:\VirtualBoxVMs\<vm>\<vm>.vmdk 离线克隆到
#   E:\backups\vm\snapshots\<vm>\<时间戳>\<vm>.vmdk（跨盘 C:→E:，避免同盘 50GB 并发 I/O
#   触发 USB CRC 0x80070017，见 EXPERIENCE-LOG E30），并生成 sha256 清单。
#   保留最近 -Keep 份（默认 2）。
#
# 前置：**VM 必须 Off（优雅关机后）**。克隆运行中 VMDK 可能不一致，故非 Off 状态直接跳过
#       （如需强制，自行先 VBoxManage controlvm <vm> acpipowerbutton 关机）。
# 依赖：VBoxManage.exe（默认 C:\Program Files\Oracle\VirtualBox\VBoxManage.exe）。
#
# 用法：
#   powershell -File scripts\vm-snapshot.ps1                 # 对 gitlab-ce / n8n 各做一份
#   powershell -File scripts\vm-snapshot.ps1 -VMs gitlab-ce  # 只做某一台
#   powershell -File scripts\vm-snapshot.ps1 -Keep 3         # 保留最近 3 份
#   powershell -File scripts\vm-snapshot.ps1 -WhatIfRun      # 只打印计划，不实际克隆

param(
    [string[]]$VMs         = @('gitlab-ce', 'n8n'),
    [int]    $Keep         = 2,
    [string] $VBoxManage   = 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe',
    [string] $SrcRoot      = 'C:\VirtualBoxVMs',
    [string] $DstRoot      = 'E:\backups\vm\snapshots',
    [switch] $WhatIfRun
)

$ErrorActionPreference = 'Continue'

if (-not (Test-Path $VBoxManage)) {
    Write-Error "找不到 VBoxManage：$VBoxManage（请确认 VirtualBox 安装路径）"
    exit 1
}

# 从 showvminfo --machinereadable 输出里取字段值。
# 注意两点（2026-09-03 实测踩坑）：
#   ① 键名不一定带引号：简单键是  VMState="running"，含空格/特殊字符的键才带引号
#   ② 用 foreach 而非 Where-Object —— $Matches 只在当前函数作用域可靠，
#      放进 Where-Object 的 scriptblock 里取值会不稳定（PS 5.1 实测）
function Get-VmField([string[]]$Info, [string]$Key) {
    $pattern = '^"?' + [regex]::Escape($Key) + '"?="(.*)"$'
    foreach ($line in $Info) {
        if ($line -match $pattern) { return $Matches[1] }
    }
    return $null
}

# 取主磁盘路径。
# machinereadable 里磁盘行形如：
#   "SATA Controller-0-0"="C:\\VirtualBoxVMs\\gitlab-ce\\gitlab-ce.vmdk"
# 踩坑：① 键名是「控制器全名-端口-设备」，不止 "SATA"；② 路径里的 \ 被转义成 \\
function Get-VmDisk([string[]]$Info) {
    $found = @()
    foreach ($line in $Info) {
        if ($line -match '^"([^"]+)-(\d+)-(\d+)"="(.+\.vmdk)"$') {
            $found += [PSCustomObject]@{
                ctrl = $Matches[1]
                port = [int]$Matches[2]
                dev  = [int]$Matches[3]
                path = ($Matches[4] -replace '\\\\', '\')
            }
        }
    }
    if ($found.Count -eq 0) { return $null }
    $sata = @($found | Where-Object { $_.ctrl -match 'SATA' } | Sort-Object port, dev)
    if ($sata.Count -gt 0) { return $sata[0].path }
    return @($found | Sort-Object dev, port)[0].path
}

foreach ($vm in $VMs) {
    Write-Output "=== ${vm} ==="

    $info = & $VBoxManage showvminfo $vm --machinereadable 2>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "  ${vm}: VBoxManage 读取失败（VM 名是否正确？），跳过"
        continue
    }

    $state = Get-VmField $info 'VMState'
    if ($state -notin @('poweroff', 'saved')) {
        Write-Warning "  ${vm} 当前状态='$state'（非 Off/saved）。克隆运行中 VMDK 可能不一致，跳过。请先优雅关机：VBoxManage controlvm $vm acpipowerbutton"
        continue
    }

    $src = Get-VmDisk $info
    if (-not $src) {
        Write-Warning "  ${vm}: 未找到 .vmdk 磁盘，跳过"
        continue
    }
    if (-not (Test-Path $src)) {
        Write-Warning "  ${vm}: 源 VMDK 不存在 $src，跳过"
        continue
    }

    $ts     = Get-Date -Format 'yyyyMMdd-HHmmss'
    $dstDir = Join-Path (Join-Path $DstRoot $vm) $ts   # PS 5.1 Join-Path 只接受 2 个参数
    $dst    = Join-Path $dstDir "$vm.vmdk"

    Write-Output "  计划: $src -> $dst"
    if ($WhatIfRun) { Write-Output '  (WhatIfRun：已跳过实际克隆)'; continue }

    New-Item -ItemType Directory -Force -Path $dstDir | Out-Null
    Write-Output '  克隆中（37G/25G，跨盘 C:→E:，预计 10~40 分钟）...'
    & $VBoxManage clonehd "$src" "$dst" --format VMDK 2>&1 | ForEach-Object { Write-Output "    $_" }
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "  ${vm}: clonehd 失败，跳过"
        continue
    }

    Write-Output '  计算 sha256 ...'
    $hash = (Get-FileHash -Algorithm SHA256 $dst).Hash
    "$hash  $vm.vmdk" | Out-File -FilePath (Join-Path $dstDir "$ts.sha256") -Encoding UTF8
    [PSCustomObject]@{ vm = $vm; source = $src; clone = $dst; sha256 = $hash; created = $ts } |
        ConvertTo-Json | Out-File -FilePath (Join-Path $dstDir 'manifest.json') -Encoding UTF8
    Write-Output "  sha256=$hash"

    # 保留策略：仅保留最近 $Keep 个时间戳目录
    $vmRoot = Join-Path $DstRoot $vm
    if (Test-Path $vmRoot) {
        $dirs = @(Get-ChildItem -Path $vmRoot -Directory | Sort-Object Name -Descending)
        if ($dirs.Count -gt $Keep) {
            $dirs | Select-Object -Skip $Keep | ForEach-Object {
                Write-Output "  删除旧快照: $($_.FullName)"
                Remove-Item $_.FullName -Recurse -Force -Confirm:$false
            }
        }
    }
}
Write-Output 'Done.'
