<#
.SYNOPSIS
    set-vm-description.ps1 - 将结构化 JSON 写入 VirtualBox VM Description(VM-META 块)
.DESCRIPTION
    读取本地 JSON 文件(含真实凭证, 应放在 .secrets/vm-meta/, 已被 gitignore),
    包裹哨兵后写入 VM Description。写完后用 vm-meta.ps1 读回验证。
    注意: 写入需 VM 处于 poweroff —— 运行中的 VM 会被 VBoxManage 以
    'machine locked for session' 拒绝。请先优雅关机(.\vm-power.ps1 stop)。
.PARAMETER VM
    虚拟机名 (gitlab-ce | n8n)
.PARAMETER JsonFile
    本地 JSON 文件路径(含真实凭证, 不入库)。schema 见 config/vm-meta/README.md
.EXAMPLE
    .\set-vm-description.ps1 -VM gitlab-ce -JsonFile .secrets/vm-meta/gitlab-ce.json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)] [string] $VM,
    [Parameter(Mandatory = $true)] [string] $JsonFile
)
$ErrorActionPreference = 'Stop'
$VBox = 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe'
if (-not (Test-Path $VBox)) { Write-Error "VBoxManage 未找到: $VBox"; exit 1 }
if (-not (Test-Path $JsonFile)) { Write-Error "JSON 文件不存在: $JsonFile"; exit 1 }

# 校验 JSON 合法再写
$body = Get-Content $JsonFile -Raw
try { $null = $body | ConvertFrom-Json } catch { Write-Error "JSON 解析失败: $_"; exit 1 }

# 检测 VM 状态(写入必须 poweroff)
$raw = & $VBox showvminfo $VM --machinereadable 2>&1
$m = $raw | Select-String '^VMState="([^"]+)"'
$state = if ($m) { $m.Matches[0].Groups[1].Value } else { 'unknown' }
if ($state -ne 'poweroff') {
    Write-Error "VM '$VM' 状态=$state, 必须为 poweroff 才能改描述。请先: .\vm-power.ps1 stop"
    exit 2
}

$full = "# >>> VM-META v1 START >>>`n" + $body.TrimEnd("`n", "`r") + "`n# <<< VM-META v1 END <<<`n"
& $VBox modifyvm $VM --description $full
if ($LASTEXITCODE -eq 0) {
    Write-Output (" >>> 已写入 {0} 描述 ({1} 行)" -f $VM, (($full -split "`n").Count - 1))
} else {
    Write-Error "modifyvm 失败"; exit 1
}
