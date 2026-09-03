# ⚠️ DEPRECATED(2026-09-03): 平台已迁 VirtualBox，此为 Hyper-V VHDX 备份遗留脚本，不再用于当前环境，仅作档案。替代=VBoxManage exportvm(.ova) 或 clonehd。
# export-vm-config.ps1 — 导出 VM 关键配置为 JSON（配合 VHDX 备份实现"配置+盘"整机复原）
# 背景：E 盘(USB Seagate)存在坏道，Export-VM 复制大 VHDX 可能 CRC 失败；
#       本脚本只导出 VM 定义（几十 KB），恢复时按 JSON New-VM + 挂载备份 VHDX，规避坏道风险。
# 用法：.\export-vm-config.ps1 -VMName gitlab-ce,n8n [-Label 2026-08-30-with-data]
param(
    [string]$VMName,
    [string]$Label = "manual",
    [string]$OutDir = "E:\backups\vm\configs"
)
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
foreach ($vm in $VMName.Split(',')) {
    $v = Get-VM -Name $vm -ErrorAction SilentlyContinue
    if (-not $v) { Write-Warning "VM $vm 不存在，跳过"; continue }
    $mem = Get-VMMemory -VMName $vm
    $cfg = [ordered]@{
        Name = $v.Name
        Generation = $v.Generation
        State = "$($v.State)"
        Memory_MB = [int]($mem.Startup / 1MB)
        DynamicMemory = $mem.DynamicMemoryEnabled
        MemoryMin_MB = [int]($mem.Minimum / 1MB)
        MemoryMax_MB = [int]($mem.Maximum / 1MB)
        CPU_Count = $v.ProcessorCount
        CheckpointType = "$($v.CheckpointType)"
        AutomaticStartAction = "$($v.AutomaticStartAction)"
        AutomaticStartDelay = $v.AutomaticStartDelay
        AutomaticStopAction = "$($v.AutomaticStopAction)"
        Notes = $v.Notes
        NetworkAdapters = @($v.NetworkAdapters | ForEach-Object {
            [ordered]@{ SwitchName = $_.SwitchName; MacAddress = $_.MacAddress; IsLegacy = $_.IsLegacy }
        })
        COM_Ports = @(Get-VMComPort -VMName $vm -ErrorAction SilentlyContinue | ForEach-Object {
            [ordered]@{ Number = $_.Number; Path = $_.Path }
        })
        HardDrives = @($v.HardDrives | ForEach-Object {
            [ordered]@{ Path = $_.Path; ControllerType = "$($_.ControllerType)"; ControllerNumber = $_.ControllerNumber; ControllerLocation = $_.ControllerLocation }
        })
    }
    $file = Join-Path $OutDir "$($v.Name)-$Label.json"
    $cfg | ConvertTo-Json -Depth 5 | Out-File -Encoding utf8 $file
    Write-Host "已导出配置: $file"
}
Write-Host "完成。恢复参考: docs/VM-USAGE-GUIDE.md §7"
