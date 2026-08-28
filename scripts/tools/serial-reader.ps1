# serial-reader.ps1 - Hyper-V VM 串口输出读取器（诊断启动卡死用）
# 用法: .\serial-reader.ps1 -VMName gitlab-ce [-LogPath C:\tmp\serial.log] [-TimeoutSec 900]
# 场景: VM 启动卡死（fsck/rc 阶段）时，用 COM1 管道捕获启动输出定位问题
# 前置: VM 需配置 COM1 -> \\.\pipe\<vmname>-com1（Set-VMComPort）
param(
    [string]$VMName = 'gitlab-ce',
    [string]$LogPath = "$env:TEMP\serial-$VMName.log",
    [int]$TimeoutSec = 900
)

$ErrorActionPreference = 'Continue'
$pipeName = "$($VMName.Replace('-',''))-com1"
"START $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') VM=$VMName pipe=$pipeName" | Out-File -Encoding utf8 $LogPath

$pipe = $null
try {
    $pipe = New-Object System.IO.Pipes.NamedPipeClientStream('.', $pipeName, [System.IO.Pipes.PipeDirection]::In)
    "CONNECTING $(Get-Date -Format HH:mm:ss)" | Out-File -Append -Encoding utf8 $LogPath
    $pipe.Connect(60000)
    "CONNECTED $(Get-Date -Format HH:mm:ss)" | Out-File -Append -Encoding utf8 $LogPath
} catch {
    "CONNECT_FAIL: $($_.Exception.Message)" | Out-File -Append -Encoding utf8 $LogPath
    if ($pipe) { $pipe.Dispose() }
    exit 1
}

$buf = New-Object byte[] 8192
$fs = New-Object System.IO.FileStream($LogPath, [System.IO.FileMode]::Append)
$sw = New-Object System.IO.StreamWriter($fs)
$sw.AutoFlush = $true
$lastWrite = Get-Date
$deadline = (Get-Date).AddSeconds($TimeoutSec)
while ((Get-Date) -lt $deadline) {
    $pipe.ReadTimeout = 3000
    try {
        $n = $pipe.Read($buf, 0, $buf.Length)
        if ($n -gt 0) {
            $s = [System.Text.Encoding]::ASCII.GetString($buf, 0, $n)
            $sw.Write($s)
            $lastWrite = Get-Date
        }
    } catch {
        # 无数据（超时）或 VM 重启导致管道断开
        if (((Get-Date) - $lastWrite).TotalSeconds -gt 60) {
            "IDLE 60s - VM 可能已停止或无输出 $(Get-Date -Format HH:mm:ss)" | Out-File -Append -Encoding utf8 $LogPath
        }
    }
}
"TIMEOUT $(Get-Date -Format HH:mm:ss)" | Out-File -Append -Encoding utf8 $LogPath
$sw.Close()
$pipe.Dispose()
