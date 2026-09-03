# ⚠️ LEGACY(2026-09-03): 本脚本用 Hyper-V Get-VM/Start-VM 管理环境机（dev/test/prod），但当前 2-VM 平台已迁 VirtualBox 且环境机未置备。如需启用须改写为 VBoxManage。保留作档案。
# start-env.ps1 — 按需启动环境虚拟机（Hyper-V 直接管理，秒级，不依赖 vagrant）
# 用法:
#   .\start-env.ps1                    # 启动全部 6 台
#   .\start-env.ps1 dev                # 启动 dev 两台的 linux+win
#   .\start-env.ps1 dev win            # 只启动 dev-win
#   .\start-env.ps1 all linux          # 启动全部 3 台 linux
param(
    [string]$Env = 'all',   # dev | test | prod | all
    [string]$Os  = 'all'    # linux | win | all
)

$map = @{
    'dev'  = @('dev-linux', 'dev-win')
    'test' = @('test-linux', 'test-win')
    'prod' = @('prod-linux', 'prod-win')
}

$names = if ($Env -eq 'all') { @($map.Values | ForEach-Object { $_ }) } else { @($map[$Env]) }
if ($Os -ne 'all') {
    $names = @($names | Where-Object { $_ -match $Os })
}

foreach ($n in $names) {
    $vm = Get-VM -Name $n -ErrorAction SilentlyContinue
    if (-not $vm) {
        Write-Host "[跳过] 未找到虚拟机 $n（首次需先 vagrant up $n）"
        continue
    }
    if ($vm.State -ne 'Running') {
        Start-VM -Name $n
        Write-Host "[启动] $n"
    } else {
        Write-Host "[已在运行] $n"
    }
}

Write-Host ""
Write-Host "提示: Linux 用 RDP(3389) 或 SSH 访问，Windows 用 RDP(3389) 访问，地址见 config/machines.yml"
