# ============================================================
# AIO DevOps 平台看门狗
#   由计划任务 AIO-DevOps-WSL-Watchdog 每 15 分钟调用一次
#   判据：宿主 8080 是否在监听（WSL localhostForwarding 生效时会有 wslrelay.exe 监听）
#   异常则触发 AIO-DevOps-WSL-Boot 把 WSL + docker + 容器重新拉起来
#   位置: C:\Users\pc\devops-watchdog.ps1   （放 C: 盘，避免 E: 掉线导致看门狗失效）
# 注意: 本文件必须保存为 UTF-8 with BOM，否则 PS 5.1 会按 GBK 解码中文而报错
# ============================================================
$ErrorActionPreference = 'Continue'
$log = 'C:\Users\pc\devops-watchdog.log'

function Write-Log([string]$msg) {
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
    Add-Content -Path $log -Value $line -Encoding UTF8
}

# 1) 宿主 8080 是否在监听
$listen = Get-NetTCPConnection -State Listen -LocalPort 8080 -ErrorAction SilentlyContinue
if ($listen) {
    exit 0    # 正常，静默退出（不写日志，避免日志膨胀）
}

Write-Log '8080 无监听 -> 触发 AIO-DevOps-WSL-Boot'
& schtasks.exe /run /tn 'AIO-DevOps-WSL-Boot' | Out-Null
if ($LASTEXITCODE -eq 0) {
    Write-Log '已触发引导任务 (rc=0)'
} else {
    Write-Log ('触发失败 rc=' + $LASTEXITCODE)
}
