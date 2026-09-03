#Requires -RunAsAdministrator
# update-hosts.ps1 — 把平台内部域名写入【宿主机】hosts，方便浏览器访问
$hosts = @"

# ---- DevOps 平台内部域名（固定 IP）----
# ---- DevOps 平台内部域名 ----
# 2026-09-03 修正：常驻 VM 必须解析到 host-only 192.168.56.x。
# natnetwork 192.168.77.x 是 guest 出网/互访用的，VirtualBox NAT Network 不在
# 宿主机侧创建网卡，宿主直连该网段必超时，只能走端口转发（8080/5679/1922/2222）。
# 环境机目前未上线，沿用 .77.x 占位；正式创建后需同步改为 host-only 段。
192.168.56.10 gitlab.local
192.168.56.11 n8n.local
192.168.77.21 dev-linux.local
192.168.77.22 test-linux.local
192.168.77.23 prod-linux.local
192.168.77.31 dev-win.local
192.168.77.32 test-win.local
192.168.77.33 prod-win.local
"@

$hostsFile = "$env:WINDIR\System32\drivers\etc\hosts"
if (-not (Select-String -Path $hostsFile -Pattern 'gitlab.local' -Quiet)) {
    Add-Content -Path $hostsFile -Value $hosts -Encoding ASCII
    Write-Host "宿主机 hosts 已更新"
} else {
    Write-Host "宿主机 hosts 已包含映射，跳过"
}
