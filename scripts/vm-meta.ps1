<#
.SYNOPSIS
    vm-meta.ps1 - 从 VirtualBox VM Description 读取结构化运维元数据(VM-META 块)
.DESCRIPTION
    单一事实源: 各 VM 的连接/凭证元数据写在 VirtualBox Description 里, 用
      '# >>> VM-META v1 START >>>' / '# <<< VM-META v1 END <<<' 哨兵包裹(便于
      在 VirtualBox GUI 直接查看, 也被本脚本机读)。
    本脚本解析 `VBoxManage showvminfo <vm>` 的人类输出, 提取哨兵间 JSON,
    输出 PSObject / JSON / 单字段。项目内任何需要 VM 连接信息(IP/密钥/账号)
    的脚本都应调用本脚本, 避免把凭证硬编码在代码里。
.PARAMETER VM
    虚拟机名 (gitlab-ce | n8n)
.PARAMETER AsJson
    以 JSON 字符串输出(默认输出 PSObject, 便于管道/进一步处理)
.PARAMETER Field
    取单个字段, 点路径, 例如: network.host_only_ip / accounts.os_root.ssh_key
.EXAMPLE
    .\vm-meta.ps1 -VM gitlab-ce
    .\vm-meta.ps1 -VM gitlab-ce -AsJson
    .\vm-meta.ps1 -VM gitlab-ce -Field network.host_only_ip
    $key = .\vm-meta.ps1 -VM gitlab-ce -Field accounts.os_root.ssh_key
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)] [string] $VM,
    [switch] $AsJson,
    [string] $Field
)
$ErrorActionPreference = 'Stop'
# VBoxManage 输出为 UTF-8；PowerShell 5.1 默认按 OEM 代码页解码会乱码(破坏 JSON 中文)。
# 必须在调用前把外部命令输出编码设为 UTF-8。
$OutputEncoding = [System.Text.Encoding]::UTF8
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$VBox = 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe'
if (-not (Test-Path $VBox)) { Write-Error "VBoxManage 未找到: $VBox"; exit 1 }

$lines = & $VBox showvminfo $VM 2>&1
if ($LASTEXITCODE -ne 0) { Write-Error "showvminfo 失败 ($VM)"; exit 1 }

# 1) 优先按哨兵提取 VM-META 块
$inBlock = $false; $block = @()
foreach ($l in $lines) {
    if ($l -like '# >>> VM-META*') { $inBlock = $true; continue }
    if ($l -like '# <<< VM-META*') { $inBlock = $false; continue }
    if ($inBlock) { $block += $l }
}
# 2) 兜底: Description: 行 到 '* Guest:' / 空行 / 字段行(无哨兵的旧描述)
if ($block.Count -eq 0) {
    $si = -1; $gi = $lines.Count
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($si -lt 0 -and $lines[$i] -eq 'Description:') { $si = $i; continue }
        if ($si -ge 0) {
            if ($lines[$i] -like '* Guest:*' -or $lines[$i] -eq '' -or $lines[$i] -match '^[A-Z][a-zA-Z ]+:') {
                $gi = $i; break
            }
        }
    }
    if ($si -ge 0) { $block = $lines[($si + 1)..($gi - 1)] | Where-Object { $_ -ne '' } }
}
if ($block.Count -eq 0) { Write-Error "未在 $VM 描述中找到 VM-META 块"; exit 1 }

$meta = ($block -join "`n") | ConvertFrom-Json

if ($Field) {
    $val = $meta
    foreach ($p in ($Field -split '\.')) { $val = $val.$p }
    if ($AsJson) { $val | ConvertTo-Json -Compress } else { $val }
} else {
    if ($AsJson) { $meta | ConvertTo-Json -Depth 6 } else { $meta }
}
