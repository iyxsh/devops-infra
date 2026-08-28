#Requires -RunAsAdministrator
# update-hosts.ps1 — 把平台内部域名写入【宿主机】hosts，方便浏览器访问
$hosts = @"

# ---- DevOps 平台内部域名（固定 IP）----
192.168.77.10 gitlab.local
192.168.77.11 n8n.local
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
