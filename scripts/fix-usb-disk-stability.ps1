<#
.SYNOPSIS
    USB 外置盘（Seagate Basic）掉线防护 / 只读体检 / 还原。

.DESCRIPTION
    背景：E: 盘（PVE 的 pve.vdi 所在）为 USB 外置盘，经 UASPStor(UAS) 驱动工作。
    UAS 在本机偶发 I/O 超时：
      - Windows 系统日志：disk 事件 ID 51「传呼期间在设备 \Device\Harddisk1\DR1 上检测到一个错误」
                         disk 事件 ID 153「已在磁盘 N 的逻辑块地址 ... 处重试 IO 操作」
      - PVE 的 VBox.log：`AsyncCompletion: Task ... completed after 15~18 seconds`（正常为毫秒级）
        -> 随后 VM 停摆，甚至 Guru Meditation -2701 (VERR_VMM_RING0_ASSERTION)。
    表现：E 盘"突然掉线"，PVE 与两台客户机（gitlab-ce / n8n）一起挂掉。

    ★ 重要结论（2026-09-18 实测，勿再走弯路）：
      1) `HKLM\SYSTEM\CurrentControlSet\Services\UASPStor` -> Start=4（Disabled）是【错误做法】。
         它让 Windows 在枚举阶段拒绝加载 UAS -> 该盘【不挂载】(E: 消失) -> PVE 起不来。
         且它是【全局】开关，波及所有 USB 存储设备。官方语义 UASPStor 应为 Running/Start=3。
         （实测：设 4 并重启后设备确实未挂载，需第三方工具修复。）
      2) 设备级 `...\Device Parameters\DisableUAS=1` 在 Windows 11 上【已不被采纳】
         （写入+重启后该盘仍绑 UASPStor，仍在 Enum\SCSI 下）。Windows 未提供"只对某个盘禁用 UAS"的可靠开关。
      3) 因此本脚本【只做安全的电源类加固】+【只读体检】，不再改驱动绑定。

    安全加固项（本脚本实际写入的）：
      - Services\USB\DisableSelectiveSuspend = 1     （禁止 USB 端口选择性挂起）
      - Services\usbstor\Parameters\UaspEnable = 0   （辅；对部分环境告知内核勿用 UAS）
      - powercfg 关闭 USB 选择性挂起（AC/DC）
      - 若发现 UASPStor Start=4，自动纠正为 3       （避免"盘不挂载"事故）
      以上全部【无需重启】即生效。

    治本方向（本脚本只提示，不代执行）：
      - VirtualBox 侧开 host I/O cache：`VBoxManage storagectl pve --name SATA --hostiocache on`
        （宿主缓存可吸收 USB 瞬时停顿，让客户机看不到 15~18s 的 I/O 挂起 -> 不再触发 PVE 卡死）
      - 换主板后置 USB 口 / 优质短线，避开 hub、扩展坞、前置面板（供电纹波是掉线主因之一）。

.PARAMETER Verify
    只读体检：报告驱动绑定、盘枚举位置、电源项状态、近期 disk 错误事件。不做任何修改。

.PARAMETER Restore
    还原：把电源类加固项恢复为 Windows 默认（选择性挂起 = 允许）。

.PARAMETER Vid
    USB 厂商 ID（默认 0BC2 = Seagate）。

.PARAMETER ProdId
    USB 产品 ID（默认 AA15 = Seagate Basic）。
    注意：参数不可命名为 $Pid —— 会撞 PowerShell 内置只读变量 $PID。

.EXAMPLE
    .\fix-usb-disk-stability.ps1            # 应用安全加固
    .\fix-usb-disk-stability.ps1 -Verify    # 只读体检
    .\fix-usb-disk-stability.ps1 -Restore   # 还原

.NOTES
    需以【管理员】运行。编码必须为 UTF-8 with BOM
    （否则 PS 5.1 按 GBK 解中文注释 -> 块注释提前终止 -> 报"缺少右 }"且行号错位）。
#>
[CmdletBinding()]
param(
    [switch]$Verify,
    [switch]$Restore,
    [string]$Vid = '0BC2',
    [string]$ProdId = 'AA15'
)

$ErrorActionPreference = 'Continue'

function Write-Head($t) { Write-Host ""; Write-Host "===== $t =====" -ForegroundColor Cyan }
function Write-OK($t)   { Write-Host "  [OK]   $t" -ForegroundColor Green }
function Write-Warn2($t){ Write-Host "  [WARN] $t" -ForegroundColor Yellow }
function Write-Info($t) { Write-Host "  [INFO] $t" -ForegroundColor Gray }

# ---------- 管理员检查（仅写操作需要） ----------
$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ((-not $Verify) -and (-not $isAdmin)) {
    Write-Host "错误：应用/还原需要管理员权限。请以管理员身份运行 PowerShell。" -ForegroundColor Red
    exit 1
}

# ---------- 只读体检 ----------
function Get-Snapshot {
    # 1. 驱动绑定（唯一可信判据）
    Write-Head "驱动绑定（判定 BOT/UAS 的唯一可信依据）"
    try {
        $drv = Get-CimInstance Win32_SystemDriver -ErrorAction Stop | Where-Object { $_.Name -match 'uaspstor|usbstor' }
        foreach ($d in $drv) {
            Write-Host ("  {0,-10} State={1,-8} Start={2}" -f $d.Name, $d.State, $d.StartMode)
        }
        $uas = $drv | Where-Object { $_.Name -eq 'UASPStor' }
        if ($uas -and $uas.State -eq 'Running') { Write-Warn2 "UASPStor 正在运行 -> 该盘走 UAS 路径（有偶发超时风险）" }
        elseif ($uas) { Write-OK "UASPStor 未运行 -> 该盘应走 BOT 路径" }
    } catch { Write-Warn2 "读取驱动状态失败：$($_.Exception.Message)" }

    # 2. 注册表 Start 值
    Write-Head "服务注册表 Start 值"
    foreach ($svc in @('UASPStor', 'usbstor')) {
        try {
            $v = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$svc" -Name Start -ErrorAction Stop).Start
            Write-Host ("  {0,-10} Start={1}" -f $svc, $v)
            if ($svc -eq 'UASPStor' -and $v -eq 4) {
                Write-Warn2 "UASPStor Start=4 是【危险】配置：会导致该盘不挂载。建议改回 3。"
            }
        } catch { Write-Host ("  {0,-10} (读取失败)" -f $svc) }
    }

    # 3. 盘枚举位置
    Write-Head "磁盘枚举位置"
    try {
        $usbstor = Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Enum\USBSTOR' -ErrorAction SilentlyContinue |
                   Select-Object -ExpandProperty PSChildName
        $seagateInUsbstor = $usbstor | Where-Object { $_ -match 'Seagate' }
        if ($seagateInUsbstor) { Write-OK "已在 Enum\USBSTOR：$($seagateInUsbstor -join ', ')" }
        else { Write-Info "不在 Enum\USBSTOR（仍在 Enum\SCSI 下 -> 走 UAS）" }
    } catch { Write-Warn2 "读取 USBSTOR 失败" }

    try {
        Get-Disk -ErrorAction Stop | ForEach-Object {
            Write-Host ("  Disk{0} | {1} | BusType={2} | Health={3} | Op={4} | SizeGB={5}" -f `
                $_.Number, $_.FriendlyName, $_.BusType, $_.HealthStatus, $_.OperationalStatus, [math]::Round($_.Size / 1GB, 0))
        }
    } catch { Write-Warn2 "Get-Disk 失败：$($_.Exception.Message)" }

    # 4. 电源项
    Write-Head "电源 / 挂起相关设置"
    try {
        $v = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\USB' -Name DisableSelectiveSuspend -ErrorAction Stop).DisableSelectiveSuspend
        if ($v -eq 1) { Write-OK "Services\USB\DisableSelectiveSuspend = 1（已禁用选择性挂起）" }
        else { Write-Warn2 "DisableSelectiveSuspend = $v（未禁用）" }
    } catch { Write-Warn2 "Services\USB\DisableSelectiveSuspend 不存在（默认允许挂起）" }

    try {
        $v = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\usbstor\Parameters' -Name UaspEnable -ErrorAction Stop).UaspEnable
        Write-Host "  usbstor\Parameters\UaspEnable = $v"
    } catch { Write-Info "usbstor\Parameters\UaspEnable 不存在" }

    # 5. 近期 disk 错误事件
    Write-Head "近期 disk 错误事件（Event 51/153 等）"
    try {
        $ev = Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'disk'; StartTime = (Get-Date).AddDays(-3) } -ErrorAction SilentlyContinue
        if ($ev) {
            $ev | Select-Object -First 10 | ForEach-Object {
                Write-Host ("  {0} | ID={1} | {2}" -f $_.TimeCreated, $_.Id, (($_.Message -split "`n")[0]))
            }
            Write-Warn2 "发现 disk 事件 -> 说明近期确有 I/O 报错/重试"
        } else { Write-OK "近 3 天无 disk 提供程序错误事件" }
    } catch { Write-Info "读取事件日志失败或为空" }

    Write-Head "配套建议（VirtualBox 侧，需手动执行）"
    Write-Info "VBoxManage storagectl pve --name SATA --hostiocache on"
    Write-Info "（吸收 USB 瞬时停顿，避免客户机侧 I/O 挂起 15~18s 导致 PVE 卡死）"
}

# ---------- 应用安全加固 ----------
function Apply-Fix {
    Write-Head "[1] DisableSelectiveSuspend = 1"
    New-Item -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\USB' -Force | Out-Null
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\USB' -Name DisableSelectiveSuspend -Value 1 -Type DWord -Force
    Write-OK "已设置"

    Write-Head "[2] usbstor\Parameters\UaspEnable = 0（辅）"
    New-Item -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\usbstor\Parameters' -Force | Out-Null
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\usbstor\Parameters' -Name UaspEnable -Value 0 -Type DWord -Force
    Write-OK "已设置"

    Write-Head "[3] powercfg 关闭 USB 选择性挂起（AC/DC）"
    $sub = '2a737441-1930-4402-8d77-b2bebba308a3'
    $set = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'
    powercfg /setacvalueindex SCHEME_CURRENT $sub $set 0 | Out-Null
    powercfg /setdcvalueindex SCHEME_CURRENT $sub $set 0 | Out-Null
    powercfg /setactive SCHEME_CURRENT   | Out-Null
    Write-OK "已关闭"

    Write-Head "[4] 保护 UASPStor 服务（纠正危险配置）"
    try {
        $v = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\UASPStor' -Name Start -ErrorAction Stop).Start
        if ($v -eq 4) {
            Write-Warn2 "检测到 UASPStor Start=4（危险，会导致盘不挂载）-> 纠正为 3"
            Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\UASPStor' -Name Start -Value 3 -Type DWord -Force
            Write-OK "已纠正为 3"
        } else { Write-OK "UASPStor Start=$v（正常，无需改动）" }
    } catch { Write-Info "UASPStor 服务项缺失，跳过" }

    Write-Head "完成"
    Write-Info "以上均为【电源类】安全加固，不涉及驱动绑定变更，全部立即生效，无需重启。"
    Write-Warn2 "提示：真正治本仍需 ① VirtualBox hostiocache（见 -Verify 末尾建议）；② 换主板后置 USB 口 / 优质短线（避开 hub 与前置面板）。"
}

# ---------- 还原 ----------
function Restore-Defaults {
    Write-Head "[1] 还原 Services\USB\DisableSelectiveSuspend"
    Remove-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\USB' -Name DisableSelectiveSuspend -ErrorAction SilentlyContinue
    Write-OK "已移除（恢复 Windows 默认：允许选择性挂起）"

    Write-Head "[2] 还原 usbstor\Parameters\UaspEnable"
    Remove-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\usbstor\Parameters' -Name UaspEnable -ErrorAction SilentlyContinue
    Write-OK "已移除"

    Write-Head "[3] 还原 USB 选择性挂起（AC/DC 恢复允许 = 1）"
    $sub = '2a737441-1930-4402-8d77-b2bebba308a3'
    $set = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'
    powercfg /setacvalueindex SCHEME_CURRENT $sub $set 1 | Out-Null
    powercfg /setdcvalueindex SCHEME_CURRENT $sub $set 1 | Out-Null
    powercfg /setactive SCHEME_CURRENT   | Out-Null
    Write-OK "已还原"

    Write-Head "[4] 确保 UASPStor 未被错误禁用"
    try {
        $v = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\UASPStor' -Name Start -ErrorAction Stop).Start
        if ($v -eq 4) {
            Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\UASPStor' -Name Start -Value 3 -Type DWord -Force
            Write-OK "UASPStor Start 由 4 纠正为 3"
        } else { Write-OK "UASPStor Start=$v（正常）" }
    } catch { Write-Info "UASPStor 服务项缺失，跳过" }

    Write-Head "完成"
    Write-Info "设备级 DisableUAS 若曾写入，可手动清理（Win11 本就不采纳）："
    Write-Info "  HKLM\SYSTEM\CurrentControlSet\Enum\USB\VID_$Vid&PID_$ProdId\<实例>\Device Parameters\DisableUAS"
}

# ---------- 主流程 ----------
Write-Host "USB 外置盘掉线防护（Seagate Basic, VID_$Vid&PID_$ProdId）" -ForegroundColor White
Write-Host "模式：$(if($Verify){'只读体检'}elseif($Restore){'还原'}else{'应用安全加固'})"

if ($Verify)      { Get-Snapshot }
elseif ($Restore) { Restore-Defaults; Write-Host ""; Get-Snapshot }
else              { Apply-Fix; Write-Host ""; Get-Snapshot }
