<#
.SYNOPSIS
  Hyper-V→VMware 迁移后，给迁移过来的 guest 按新网卡名（em0/ens33）重配静态内网 IP。
  仅当 guest 内已装 open-vm-tools 时可用（generic 盒子通常自带）。无 Tools 时请改用
  WSL2（Linux ext4）或 FreeBSD bootonly ISO（UFS）离线改盘，见 SKILL.md §5.2。

.PARAMETER VM        gitlab-ce | n8n（决定 OS 与默认 IP）
.PARAMETER IP         该 VM 的静态 IP，如 192.168.77.10
.PARAMETER GuestUser guest 内用户名（generic 盒默认 vagrant）
.PARAMETER GuestPass guest 内密码（generic 盒默认 vagrant）
.PARAMETER OS         freebsd | linux（不填则按 VM 名推断）
#>
param(
  [Parameter(Mandatory)] [string]$VM,
  [string]$IP,
  [string]$Gateway = "192.168.77.1",
  [string]$DNS1 = "114.114.114.114",
  [string]$DNS2 = "223.5.5.5",
  [string]$GuestUser = "vagrant",
  [string]$GuestPass = "vagrant",
  [string]$OS,
  [string]$VmxDir = "E:\IT\VMwareVMs"
)

$VMRUN = "D:\Program Files (x86)\VMware\VMware Workstation\vmrun.exe"
if (-not (Test-Path $VMRUN)) { Write-Error "vmrun 未找到: $VMRUN"; exit 1 }

$vmx = Join-Path $VmxDir "$VM\$VM.vmx"
if (-not (Test-Path $vmx)) { Write-Error "vmx 未找到: $vmx"; exit 1 }

if (-not $OS) {
  if ($VM -like '*gitlab*' -or $VM -like '*freebsd*') { $OS = 'freebsd' } else { $OS = 'linux' }
}
if (-not $IP) {
  if ($VM -like '*gitlab*') { $IP = '192.168.77.10' } else { $IP = '192.168.77.11' }
}

# ---- 生成 per-OS 修复脚本（占位符后替换，避免嵌套引号问题）----
$freebsdTmpl = @'
#!/bin/sh
set -e
NIC=$(ifconfig -l | tr ' ' '\n' | grep -v '^lo0$' | head -1)
echo ">>> detected NIC: $NIC"
ifconfig "$NIC" inet __IP__ netmask 255.255.255.0
route delete default 2>/dev/null || true
route add default __GW__
sysrc -f /etc/rc.conf ifconfig_${NIC}="inet __IP__ netmask 255.255.255.0"
sysrc -f /etc/rc.conf defaultrouter="__GW__"
printf 'nameserver __DNS1__\nnameserver __DNS2__\n' > /etc/resolv.conf
echo "FIXED $NIC -> __IP__"
'@

$linuxTmpl = @'
#!/bin/bash
set -e
NIC=$(ls /sys/class/net | grep -v '^lo$' | head -1)
echo ">>> detected NIC: $NIC"
cat > /etc/netplan/99-static.yaml <<EOF
network:
  version: 2
  ethernets:
    $NIC:
      addresses: [__IP__/24]
      routes:
        - to: 0.0.0.0/0
          via: __GW__
      nameservers:
        addresses: [__DNS1__, __DNS2__]
EOF
netplan apply
echo "FIXED $NIC -> __IP__"
'@

if ($OS -eq 'freebsd') { $script = $freebsdTmpl; $sudo = '/usr/local/bin/sudo' }
else { $script = $linuxTmpl; $sudo = '/usr/bin/sudo' }

$script = $script `
  -replace '__IP__', $IP `
  -replace '__GW__', $Gateway `
  -replace '__DNS1__', $DNS1 `
  -replace '__DNS2__', $DNS2

$localSh = Join-Path $env:TEMP "$VM-fix-net.sh"
Set-Content -Path $localSh -Value $script -Encoding ascii -NoNewline
Write-Host ">>> 已生成修复脚本: $localSh"

# ---- 拷贝进 guest 并运行 ----
$guestSh = '/tmp/fix-net.sh'
Write-Host ">>> copyFileFromHostToGuest ..."
& $VMRUN -T ws -gu $GuestUser -gp $GuestPass copyFileFromHostToGuest $vmx $localSh $guestSh
if ($LASTEXITCODE -ne 0) { Write-Error "拷贝失败（确认 open-vm-tools 已运行 / 凭据正确）"; exit 1 }

Write-Host ">>> runProgramInGuest (sudo $sudo) ..."
& $VMRUN -T ws -gu $GuestUser -gp $GuestPass runProgramInGuest $vmx $sudo '--' '/bin/sh' $guestSh
if ($LASTEXITCODE -ne 0) { Write-Error "执行失败"; exit 1 }

Write-Host ">>> 验证 guest IP ..."
& $VMRUN -T ws getGuestIPAddress $vmx
Write-Host ">>> 完成：$VM -> $IP (NIC 已按 em0/ens33 重配)"
