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

param(
    [string[]]$VMs         = @('gitlab-ce', 'n8n'),
    [int]    $Keep         = 2,
    [string] $VBoxManage   = 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe',
    [string] $SrcRoot      = 'C:\VirtualBoxVMs',
    [string] $DstRoot      = 'E:\backups\vm\snapshots'
)

$ErrorActionPreference = 'Continue'

if (-not (Test-Path $VBoxManage)) {
    Write-Error "找不到 VBoxManage：$VBoxManage（请确认 VirtualBox 安装路径）"
    exit 1
}

function Get-VmField([string[]]$Info, [string]$Key) {
    $line = $Info | Where-Object { $_ -match "^`"$Key`"=`"(.*)`"$" } | Select-Object -First 1
    if ($line) { return $Matches[1] } else { return $null }
}

foreach ($vm in $VMs) {
    Write-Output "=== $vm ==="
    $info = & $VBoxManage showvminfo $vm --machinereadable 2>$null
    if ($LASTEXITCODE -ne 0) { Write-Warning "  $vm: VBoxManage 读取失败（VM 名是否正确？），跳过"; continue }

    $state = Get-VmField $info 'VMState'
    if ($state -notin @('poweroff', 'saved')) {
        Write-Warning "  $vm 当前状态='$state'（非 Off/saved）。克隆运行中 VMDK 可能不一致，跳过。请先优雅关机：VBoxManage controlvm $vm acpipowerbutton"
        continue
    }

    # 定位主磁盘：优先 SATA-0-0，其次 IDE/SCSI 上的首个 .vmdk
    $diskLine = $info | Where-Object { $_ -match '^"(SATA|IDE|SCSI)-\d+-\d+"="(.+\.vmdk)"$' } | Select-Object -First 1
    if (-not $diskLine) { Write-Warning "  $vm: 未找到 .vmdk 磁盘，跳过"; continue }
    $src = $Matches[2]
    if (-not (Test-Path $src)) { Write-Warning "  $vm: 源 VMDK 不存在 $src，跳过"; continue }

    $ts     = Get-Date -Format 'yyyyMMdd-HHmmss'
    $dstDir = Join-Path $DstRoot $vm $ts
    New-Item -ItemType Directory -Force -Path $dstDir | Out-Null
    $dst    = Join-Path $dstDir "$vm.vmdk"

    Write-Output "  克隆: $src -> $dst"
    & $VBoxManage clonehd "$src" "$dst" --format VMDK 2>&1 | ForEach-Object { Write-Output "    $_" }
    if ($LASTEXITCODE -ne 0) { Write-Warning "  $vm: clonehd 失败，跳过"; continue }

    Write-Output "  计算 sha256 ..."
    $hash = (Get-FileHash -Algorithm SHA256 $dst).Hash
    "$hash  $vm.vmdk" | Out-File -FilePath (Join-Path $dstDir "$ts.sha256") -Encoding UTF8
    [PSCustomObject]@{ vm = $vm; source = $src; clone = $dst; sha256 = $hash; created = $ts } |
        ConvertTo-Json | Out-File -FilePath (Join-Path $dstDir 'manifest.json') -Encoding UTF8
    Write-Output "  sha256=$hash"

    # 保留策略：仅保留最近 $Keep 个时间戳目录
    $dirs = Get-ChildItem -Path (Join-Path $DstRoot $vm) -Directory | Sort-Object Name -Descending
    if ($dirs.Count -gt $Keep) {
        $dirs | Select-Object -Skip $Keep | ForEach-Object {
            Write-Output "  删除旧快照: $($_.FullName)"
            Remove-Item $_.FullName -Recurse -Force
        }
    }
}
Write-Output "Done."
