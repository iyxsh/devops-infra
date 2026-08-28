# stop-env.ps1 — 按需停止环境虚拟机（优雅关机，保留磁盘）
# 用法同 start-env.ps1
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
    if (-not $vm) { Write-Host "[跳过] 未找到 $n"; continue }
    if ($vm.State -eq 'Running') {
        Stop-VM -Name $n
        Write-Host "[停止] $n"
    } else {
        Write-Host "[已停止] $n"
    }
}
