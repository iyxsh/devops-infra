#Requires -RunAsAdministrator
# ⚠️ DEPRECATED(2026-09-03): 平台已迁 VirtualBox，此为 Hyper-V 遗留脚本，不再用于当前环境，仅作档案。替代=scripts/create-virtualbox-net.ps1 + VBoxManage。
<#
  fix-switch.ps1 — 修复 New-VMSwitch 报 0x800700B7（"当文件已存在时，无法创建该文件"）
  根因：HNS（主机网络服务）中残留内部网络对象（WSL2 / Windows 沙盒 / Docker 常见），
        挡住了新内部交换机的微端口注册。
  步骤：
    1) 打印当前 VMSwitch / HNS 网络（留档，供诊断）
    2) 重启 hns + vmms 服务（当前没有运行中的 VM，安全；Default Switch 会自动重建）
    3) 重试 create-nat.ps1
  如果重试仍失败：把本脚本完整输出发给 AI，会根据 HNS 网络列表进一步定位要删除的残留网络。
#>
$ErrorActionPreference = 'Continue'

Write-Host "=== [1/3] 当前 VMSwitch ==="
Get-VMSwitch | Format-Table Name, SwitchType, Id -AutoSize | Out-String | Write-Host

Write-Host "=== [1/3] 当前 HNS 网络 ==="
Get-HnsNetwork -ErrorAction SilentlyContinue | ForEach-Object {
    Write-Host ("    {0} | Type={1} | Id={2}" -f $_.Name, $_.Type, $_.Id)
}

Write-Host ""
Write-Host "=== [2/3] 重启 HNS + VMMS 服务（约 10-20 秒）==="
try {
    Restart-Service hns -Force -ErrorAction Stop
    Write-Host "    hns 已重启"
} catch {
    Write-Host "    hns 重启失败: $($_.Exception.Message)" -ForegroundColor Yellow
}
try {
    Restart-Service vmms -Force -ErrorAction Stop
    Write-Host "    vmms 已重启"
} catch {
    Write-Host "    vmms 重启失败: $($_.Exception.Message)" -ForegroundColor Yellow
}
Start-Sleep -Seconds 8

Write-Host ""
Write-Host "=== [3/3] 重试创建 DevOps 内网 ==="
& "$PSScriptRoot\create-nat.ps1"
$code = $LASTEXITCODE
if (-not (Get-VMSwitch -Name 'DevOps-Switch' -ErrorAction SilentlyContinue)) {
    Write-Host ""
    Write-Host "!!! 仍然失败。请把以上完整输出发回，将根据 HNS 网络列表定位残留对象。" -ForegroundColor Red
} else {
    Write-Host ""
    Write-Host ">>> 成功！DevOps-Switch 已创建。可继续运行 bootstrap.ps1 -SkipBoxes" -ForegroundColor Green
}
