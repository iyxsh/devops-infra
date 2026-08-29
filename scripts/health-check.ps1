<#
.SYNOPSIS
    本地 DevOps 平台健康检查（可挂计划任务做周期性监控）。

.DESCRIPTION
    检查项：
      1. GitLab    http://gitlab.local/                 期望 200/302
      2. n8n       http://n8n.local:5678/healthz        期望 200
      3. 常驻 VM 状态（gitlab-ce / n8n 应为 Running）
      4. 常驻 VM 内存压力（MemoryDemand vs MemoryAssigned，捕捉内存饥饿，如 n8n VM 分配不足拖慢 CI）
      5. 宿主可用内存（低于阈值告警）
      6. E 盘剩余空间（VM/备份所在盘，低于阈值告警）
    结果写入日志并返回退出码：0=全部正常，1=存在异常。

    退出码设计是为了让"计划任务"能在失败时触发动作（发邮件/写事件日志）。

.PARAMETER LogPath
    健康检查日志路径，默认 E:\backups\gitlab\health.log

.PARAMETER MinFreeRamMB
    宿主可用内存告警阈值（MB），默认 500。
    注意：GitLab(4G)+n8n(1.5G) 常驻时，宿主空闲正常水位约 780MB~1.9GB，
    故阈值不可设太高（曾设 800MB 导致基线误报），500MB 才是真正的异常水位。

.PARAMETER MinFreeDiskGB
    E 盘可用空间告警阈值（GB），默认 50

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File scripts\health-check.ps1
#>
param(
    [string]$LogPath     = 'E:\backups\gitlab\health.log',
    [int]   $MinFreeRamMB  = 500,
    [int]   $MinFreeDiskGB = 50
)

$ErrorActionPreference = 'Continue'
$checks = New-Object System.Collections.ArrayList

function Add-Check {
    param([string]$Name, [bool]$Ok, [string]$Detail)
    [void]$checks.Add([PSCustomObject]@{
        Name   = $Name
        Ok     = $Ok
        Detail = $Detail
    })
}

function Get-HttpCode {
    param([string]$Url)
    try {
        $resp = Invoke-WebRequest -Uri $Url -TimeoutSec 12 -UseBasicParsing -ErrorAction Stop
        return [int]$resp.StatusCode
    } catch {
        if ($_.Exception.Response) { return [int]$_.Exception.Response.StatusCode }
        return 0
    }
}

# --- 1. GitLab ---
$code = Get-HttpCode 'http://gitlab.local/'
Add-Check 'GitLab (gitlab.local)' ($code -in @(200, 302)) "HTTP $code"

# --- 2. n8n ---
$code = Get-HttpCode 'http://n8n.local:5678/healthz'
Add-Check 'n8n (n8n.local:5678)' ($code -eq 200) "HTTP $code"

# --- 3. 常驻 VM 状态 ---
try {
    $vms = Get-VM -ErrorAction Stop
    foreach ($n in @('gitlab-ce', 'n8n')) {
        $v = $vms | Where-Object { $_.Name -eq $n }
        if ($v) { Add-Check "VM $n" ($v.State -eq 'Running') "State=$($v.State)" }
        else    { Add-Check "VM $n" $false '未找到该虚拟机' }
    }
} catch {
    Add-Check 'VM 状态' $false "无法读取（需管理员权限）：$_"
}

# --- 4. 常驻 VM 内存压力（需求 vs 分配，捕捉内存饥饿）---
# MemoryDemand 是来宾 OS 实际想要的内存量；若 Demand > Assigned，说明 VM 长期处于
# 内存饥饿（气球驱动挤压 / 交换），会拖慢其上承载的服务（如 n8n VM 里的 CI runner）。
# 即便宿主还有空闲内存，单个 VM 分配不足也会成为瓶颈，故单独监测。
foreach ($n in @('gitlab-ce', 'n8n')) {
    $v = $vms | Where-Object { $_.Name -eq $n }
    if ($v -and $v.State -eq 'Running') {
        $assigned = [math]::Round($v.MemoryAssigned / 1MB)
        $demand   = [math]::Round($v.MemoryDemand / 1MB)
        $ok       = $demand -le $assigned
        $verdict  = if ($ok) { '正常' } else { '饥饿' }
        Add-Check "VM $n 内存压力" $ok "分配${assigned}MB / 需求${demand}MB ($verdict)"
    }
}

# --- 5. 宿主可用内存 ---
$os   = Get-CimInstance Win32_OperatingSystem
$freeRamMB = [math]::Round($os.FreePhysicalMemory / 1024)
Add-Check "宿主可用内存" ($freeRamMB -ge $MinFreeRamMB) "${freeRamMB}MB (阈值 ${MinFreeRamMB}MB)"

# --- 5. E 盘剩余空间 ---
try {
    $d = Get-PSDrive -Name E -ErrorAction Stop
    $freeGB = [math]::Round($d.Free / 1GB)
    Add-Check "E 盘可用空间" ($freeGB -ge $MinFreeDiskGB) "${freeGB}GB (阈值 ${MinFreeDiskGB}GB)"
} catch {
    Add-Check 'E 盘可用空间' $false "无法读取 E 盘：$($_.Exception.Message)"
}

# --- 汇总输出 ---
$failed = @($checks | Where-Object { -not $_.Ok })
$stamp  = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'

$lines = @()
$lines += "=== 平台健康检查 $stamp ==="
foreach ($c in $checks) {
    $mark = if ($c.Ok) { '[OK]' } else { '[!!]' }
    $lines += ("  {0} {1,-26} {2}" -f $mark, $c.Name, $c.Detail)
}
if ($failed.Count -eq 0) {
    $lines += '结论: 全部正常'
} else {
    $lines += "结论: 存在 $($failed.Count) 项异常 -> " + (($failed | ForEach-Object { $_.Name }) -join ', ')
}
$report = $lines -join "`n"

# 写日志（最多保留最近 2000 行，避免无限增长）
try {
    $dir = Split-Path $LogPath -Parent
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    if (Test-Path $LogPath) {
        $old = Get-Content $LogPath -ErrorAction SilentlyContinue
        if ($old -and $old.Count -gt 2000) { $old = $old | Select-Object -Last 1000 }
        ($old + $report + '') | Set-Content -Path $LogPath -Encoding UTF8
    } else {
        ($report + '') | Set-Content -Path $LogPath -Encoding UTF8
    }
} catch {
    Write-Warning "写日志失败：$($_.Exception.Message)"
}

# 用 Write-Output（而非 Write-Host）：结果进输出流，才能被计划任务/管道/重定向捕获
Write-Output $report
Write-Output "日志: $LogPath"

if ($failed.Count -gt 0) { exit 1 } else { exit 0 }
