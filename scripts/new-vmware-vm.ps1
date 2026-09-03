#Requires -RunAsAdministrator
# ⚠️ DEPRECATED(2026-09-03): 平台已迁 VirtualBox，此为 VMware 遗留脚本，不再用于当前环境，仅作档案。替代=VBoxManage createvm/modifyvm。
<#
  new-vmware-vm.ps1 — 为 devops-infra 的机器在 VMware 上生成 .vmx 定义
  读取 config/machines.yml，按名称生成 E:\IT\VMwareVMs\<name>\<name>.vmx。
  默认网络接入 host-only 的 VMnet1（由 create-vmware-net.ps1 设为 192.168.77.0/24）。
  注意：磁盘文件 <name>.vmdk 需先用 qemu-img 由 VHDX 转换得到（见技能文档）。
  参数：
    -Names      要生成的机器名（逗号分隔），默认 "gitlab-ce,n8n"
    -VmDir      虚拟机根目录，默认 E:\IT\VMwareVMs
    -Vmnet      host-only 网络名，默认 VMnet1
    -MachinesYml 机器清单路径，默认 <脚本目录>/../config/machines.yml
#>
param(
  [string]$Names = 'gitlab-ce,n8n',
  [string]$VmDir = 'E:\IT\VMwareVMs',
  [string]$Vmnet = 'VMnet1',
  [string]$MachinesYml
)
$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $MachinesYml) { $MachinesYml = Join-Path $scriptDir '..\config\machines.yml' }
if (-not (Test-Path $MachinesYml)) { Write-Host "!!! 找不到 machines.yml: $MachinesYml" -ForegroundColor Red; exit 1 }

# 轻量 YAML 解析（避免依赖 ConvertFrom-Yaml 模块）：按 "- name:" 切块，提取字段
$text = Get-Content $MachinesYml -Raw -Encoding UTF8
$blocks = $text -split '(?m)^\s*-\s+name:' | Where-Object { $_.Trim().Length -gt 0 }
$machines = @()
foreach ($b in $blocks) {
  $name = ($b | Select-String -Pattern 'name:\s*([^\r\n]+)' | ForEach-Object { $_.Matches.Groups[1].Value.Trim() })
  if (-not $name) { continue }
  $os = ($b | Select-String -Pattern 'os:\s*([^\r\n]+)' | ForEach-Object { $_.Matches.Groups[1].Value.Trim() })
  $mem = ($b | Select-String -Pattern 'memory:\s*(\d+)' | ForEach-Object { $_.Matches.Groups[1].Value })
  $cpu = ($b | Select-String -Pattern 'cpus:\s*(\d+)' | ForEach-Object { $_.Matches.Groups[1].Value })
  $machines += [pscustomobject]@{ name = $name; os = $os; memory = $mem; cpus = $cpu }
}

$nameList = $Names.Split(',') | ForEach-Object { $_.Trim() }

# guestOS 映射（VMware .vmx 取值）
$guestOSMap = @{
  freebsd = 'freebsd-13 64-bit'   # FreeBSD 14 在 VMware 下用 freebsd-13 64-bit 即可正常引导
  linux   = 'ubuntu-64'
  windows = 'windows9-64'
}

foreach ($name in $nameList) {
  $m = $machines | Where-Object { $_.name -eq $name }
  if (-not $m) { Write-Host "!!! machines.yml 中无机器: $name" -ForegroundColor Yellow; continue }
  $dir = Join-Path $VmDir $name
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $vmdk = "$name.vmdk"
  $guestOS = $guestOSMap[$m.os]
  if (-not $guestOS) { Write-Host "!!! 未知 os: $($m.os) (机器 $name)" -ForegroundColor Yellow; continue }

  $vmx = @"
.encoding = "UTF-8"
config.version = "21"
virtualHW.version = "21"
displayName = "$name"
guestOS = "$guestOS"
firmware = "bios"
memsize = "$($m.memory)"
numvcpus = "$($m.cpus)"
cpuid.coresPerSocket = "1"
pciBridge0.present = "TRUE"
pciBridge4.present = "TRUE"
pciBridge4.virtualDev = "pcieRootPort"
pciBridge5.present = "TRUE"
pciBridge5.virtualDev = "pcieRootPort"
vmci0.present = "TRUE"
hpet0.present = "TRUE"
floppy0.present = "FALSE"

# 磁盘（由 VHDX 经 qemu-img 转换得到）
scsi0.present = "TRUE"
scsi0.virtualDev = "lsilogic"
scsi0:0.present = "TRUE"
scsi0:0.fileName = "$vmdk"
scsi0:0.deviceType = "scsi-hardDisk"
scsi0:0.redo = ""

# 网络：host-only 接入 DevOps 网段（VMnet1，192.168.77.0/24）
ethernet0.present = "TRUE"
ethernet0.connectionType = "hostonly"
ethernet0.vnet = "$Vmnet"
ethernet0.virtualDev = "e1000"
ethernet0.addressType = "generated"
ethernet0.wakeOnPcktRcv = "FALSE"
ethernet0.linkStatePropagation.enable = "FALSE"

# CD-ROM / 其他
ide1:0.present = "TRUE"
ide1:0.clientDevice = "TRUE"
ide1:0.deviceType = "cdrom-raw"
ide1:0.fileName = "auto detect"
tools.syncTime = "TRUE"
tools.upgrade.policy = "upgradeAtPowerCycle"
"@
  $vmxPath = Join-Path $dir "$name.vmx"
  Set-Content -Path $vmxPath -Value $vmx -Encoding ASCII
  Write-Host "已生成: $vmxPath (guestOS=$guestOS, mem=$($m.memory)MB, cpu=$($m.cpus), disk=$vmdk)"
}
Write-Host ""
Write-Host "完成。下一步：确认 <name>.vmdk 已转换到位后，用 vmrun 或 VMware 启动。"
