#Requires -RunAsAdministrator
<#
  bootstrap.ps1 — 一键引导（在【管理员 PowerShell】中运行一次）
  1) 重建内网（DevOps-Switch + NAT）
  2) 更新宿主机 hosts
  3) 下载两个 box（Windows 约 10GB，可加 -SkipBoxes 跳过）
  4) 创建并初始化 gitlab-ce 虚拟机（首次约 20-30 分钟）

  用法:
    .\bootstrap.ps1            # 全流程
    .\bootstrap.ps1 -OnlyNat   # 只做网络（已建好时快速补跑）
    .\bootstrap.ps1 -SkipBoxes # 跳过 box 下载（已下载过时）
#>
param(
    [switch]$SkipBoxes,
    [switch]$OnlyNat
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot   # Vagrantfile 就在本脚本同目录，不要上跳一级
Set-Location $root

Write-Host "==> 1/6 重建内网 (DevOps-Switch + NAT 192.168.77.0/24)"
& "$PSScriptRoot\scripts\create-nat.ps1"

Write-Host "==> 2/6 更新宿主机 hosts"
& "$PSScriptRoot\scripts\update-hosts.ps1"

$env:VAGRANT_HOME = 'E:\vagrant\home'
$env:VAGRANT_DEFAULT_PROVIDER = 'hyperv'
New-Item -ItemType Directory -Force -Path $env:VAGRANT_HOME | Out-Null

if (-not $SkipBoxes) {
    Write-Host "==> 3/6 下载 Ubuntu Desktop 22.04 box: gusztavvargadr/ubuntu-desktop-2204-lts (hyperv)"
    vagrant box add gusztavvargadr/ubuntu-desktop-2204-lts --version 2607.0.0 --provider hyperv
} else {
    Write-Host "==> 3/6 跳过 box 下载 (-SkipBoxes)"
}

if ($OnlyNat) {
    Write-Host "==> 4-6/6 跳过 VM 创建 (-OnlyNat)"
    exit 0
}

Write-Host "==> 4/6 创建 gitlab-ce 虚拟机（安装 GitLab CE，约 20-30 分钟）"
vagrant up gitlab-ce --provider hyperv

if (-not $SkipBoxes) {
    Write-Host "==> 5/6 下载 Windows box: gusztavvargadr/windows-server-2022-standard (hyperv, ~10GB)"
    vagrant box add gusztavvargadr/windows-server-2022-standard --provider hyperv
} else {
    Write-Host "==> 5/6 跳过 Windows box 下载 (-SkipBoxes)"
}

Write-Host "==> 6/6 完成"
Write-Host "    GitLab: http://gitlab.local:8080 (root，口令见 .secrets/gitlab_root.txt)"
Write-Host "    后续虚拟机: vagrant up n8n / dev-linux / ... 或按需 scripts\vm-power.ps1 start"
