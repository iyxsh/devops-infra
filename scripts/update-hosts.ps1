#Requires -RunAsAdministrator
# update-hosts.ps1 — 把平台内部域名写入【宿主机】hosts，方便浏览器 / git 直接用域名访问
#
# ★ 2026-09-25 重写（原版停留在 VirtualBox 世代，且有一个静默 bug）：
#   1) 【根因修复】原版用 `Add-Content -Encoding ASCII` 追加**中文注释** ⇒ 中文全部变成 `?`。
#      实盘 hosts 里那句 `# ---- DevOps ????????? IP?----` 就是这么来的。
#      现改为 .NET `AppendAllText` + UTF8(no BOM)，中文不再损坏。
#   2) 【地址更正】原版写 host-only `192.168.56.x`，那是 VirtualBox 双网卡方案的地址。
#      现役 WSL2 平台由 docker 把端口发布在**宿主 localhost** 上 ⇒ 域名一律指 `127.0.0.1`。
#      （注意：宿主访问要**带端口** —— GitLab 是 http://gitlab.local:8080，不是 80；
#        n8n 是 http://n8n.local:5678。80 无监听。）
#   3) 【幂等修复】原版见到 `gitlab.local` 就整体跳过 ⇒ 陈旧行（如
#      `# PVE NAT port-forward (was 192.168.56.10)`）会永久残留、无法修正。
#      现改为「按哨兵标记先删旧块、再追加新块」，可反复执行。
#   4) 【清理】6 个环境机条目（192.168.77.21-33）随 Hyper-V/VirtualBox 环境机方案一并退役，
#      不再写入；同时会从 hosts 里移除。

$ErrorActionPreference = 'Stop'

$hostsFile = Join-Path $env:WINDIR 'System32\drivers\etc\hosts'

# 块哨兵：靠它定位「本脚本管理的那一段」，删旧插新
$begin = '# >>> devops-infra managed block >>>'
$end   = '# <<< devops-infra managed block <<<'

$block = @"
$begin
# ---- DevOps 平台内部域名（现役：WSL2 + docker-ce）----
# docker 把端口发布在宿主 localhost ⇒ 域名一律指 127.0.0.1。
# ★ 记得带端口：http://gitlab.local:8080 （GitLab）/ http://n8n.local:5678 （n8n）
127.0.0.1 gitlab.local
127.0.0.1 n8n.local
$end
"@

if (-not (Test-Path $hostsFile)) { throw "找不到 hosts 文件：$hostsFile" }

$lines = Get-Content -LiteralPath $hostsFile
$out = New-Object System.Collections.Generic.List[string]
$inBlock = $false
$removed = 0

foreach ($line in $lines) {
    if ($line.Trim() -eq $begin) { $inBlock = $true; $removed++; continue }
    if ($inBlock) {
        if ($line.Trim() -eq $end) { $inBlock = $false }
        continue
    }
    # 迁移清理：删除旧世代残留（未带哨兵的裸条目 / 已退役的环境机段）
    if ($line -match '^\s*[\d\.]+\s+(gitlab\.local|n8n\.local)\b') { $removed++; continue }
    if ($line -match '^\s*#\s*-+\s*DevOps\s') { $removed++; continue }
    if ($line -match '^\s*[\d\.]+\s+(dev|test|prod)-(linux|win)\.local\b') { $removed++; continue }
    $out.Add($line)
}

# 去掉尾部空行后追加新块
while ($out.Count -gt 0 -and [string]::IsNullOrWhiteSpace($out[$out.Count - 1])) {
    $out.RemoveAt($out.Count - 1)
}
$out.Add('')
$out.Add($block)

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllLines($hostsFile, $out, $utf8NoBom)

Write-Host "宿主机 hosts 已更新：$hostsFile"
Write-Host "  移除旧条目 $removed 行；已写入 gitlab.local / n8n.local -> 127.0.0.1"
Write-Host "  验证：curl.exe -s -o NUL -w '%{http_code}' http://gitlab.local:8080/  （期望 302/200）"
