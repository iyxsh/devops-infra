<#
.SYNOPSIS
    guest-exec.ps1 —— 对 gitlab-ce / n8n 两台 VM 执行操作的**唯一受控入口**。

.DESCRIPTION
    背景（2026-09-04 定稿，规范见 OPS-GUIDE §4.28「操作分层」）：
      常规运维**不允许手写 SSH 命令**。临场拼写的命令有误伤 VM 的真实风险
      （误停服务、误删目录、误改 rc.conf / config.toml 等），且事后无法追溯是谁、
      因为什么执行了什么。本脚本把经过验证的动作固化为**具名 Op**，调用方只传名字，
      从根本上消除拼写错误与越权动作，并全程落审计日志。

    分层（越靠前越优先；能不上 SSH 就不上 SSH）：
      L0  宿主侧脚本 / GitLab 与 n8n 的 Web UI 与 REST API  —— 完全不需要 SSH
      L1  本脚本 -Op <白名单名>                              —— 常规运维主通道
      L2  本脚本 -Repair -Reason "..." -Raw "<cmd>"          —— 白名单外的修复动作
      L3  vagrant ssh / VBoxManage 救援                      —— VM 起不来、SSH 不通

.EXAMPLES
    .\guest-exec.ps1 -List
    .\guest-exec.ps1 -Target gitlab-ce -Op gitlab-status
    .\guest-exec.ps1 -Target n8n       -Op docker-ps
    .\guest-exec.ps1 -Target gitlab-ce -Repair -Reason "Puma 假死，按 runbook §2 重启" `
                     -Raw "service gitlab restart"
#>
[CmdletBinding()]
param(
    [ValidateSet('gitlab-ce', 'n8n')]
    [string]$Target,

    [string]$Op,

    [switch]$List,

    # 修复逃生舱：白名单外命令必须同时给出开关与理由
    [switch]$Repair,

    [string]$Reason,

    [string]$Raw,

    # 需要参数的 Op（命令模板含 {0}/{1}… 占位符）用 -Arg 依次传参，例如
    #   -Op n8n-workflow-toggle -Arg 'ABC123','false'
    # 仅对白名单模板做字符串格式化，不接受任意命令（-Raw 仍是唯一逃生舱）。
    [string[]]$Arg,

    [int]$ConnectTimeout = 15,

    [string]$LogPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'logs\guest-exec.log')
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------- 目标与白名单
# 宿主侧一律走 host-only 192.168.56.x（natnetwork 的 .77.x 在宿主不可达，
# 详见 OPS-GUIDE §4.27）。
$Targets = @{
    'gitlab-ce' = @{
        IP   = '192.168.56.10'
        User = 'root'
        # 2026-09-14 修正：原 'C:\Users\pc\gitlab_access' 私钥已失效/被移除；
        # 经实测 'C:\Users\pc\.ssh\gitlab_backup_rsa' 可登入 guest（authorized_keys 接受）。
        Key  = 'C:\Users\pc\.ssh\gitlab_backup_rsa'
        Desc = 'GitLab CE (FreeBSD 14, pkg 19.2.4)'
        Ops  = [ordered]@{
            'status'         = 'uptime; uname -a'
            'gitlab-status'  = 'service gitlab status'
            'heal-log'       = 'tail -n 40 /var/log/gitlab-heal.log'
            'disk'           = 'df -h'
            'mem'            = 'swapinfo -h; sysctl -n hw.physmem hw.usermem'
            'sockstat'       = 'sockstat -4 -l | head -20'
            'net'            = 'ifconfig | grep -w inet'
            'pkg-gitlab'     = 'pkg info | grep -i gitlab'
            # 时区检查：静态读 gitlab.yml（配置即事实）。勿改回 rails runner——
            # 低内存 VM 上会拉起完整 Rails 环境触发 OOM 杀 Puma（2026-09-04 实测事故）
            'timezone'       = 'grep -A3 "time_zone" /usr/local/www/gitlab/config/gitlab.yml | grep -v "^#" | head -2; date "+%Y-%m-%d %H:%M:%S %z"'
            'clock'          = 'date "+%Y-%m-%d %H:%M:%S %z epoch=%s"; echo "-- ntpd:"; ps aux | grep ntpd | grep -v grep; ntpq -p 2>/dev/null | head -6'
            # ↓ 以下为受控「写」动作：均已在 runbook 中验证，可安全重复执行
            'gitlab-restart' = 'service gitlab restart'
            'heal-restart'   = 'service gitlab-heal restart'
            'ntpd-status'    = 'service ntpd status; ntpq -p 2>&1 | head -6'
            'ntpd-restart'   = 'service ntpd restart'
            # ↓ Container Registry（2026-09-08 新增）：FreeBSD pkg 版 GitLab 的 registry
            #   是否可用，取决于 gitlab.yml 是否配置 + 是否有 registry 进程监听。
            #   只读巡检，无副作用。
            'registry-cfg'    = 'grep -n -A 14 "^  registry:" /usr/local/www/gitlab/config/gitlab.yml || echo "(no registry: section)"'
            'registry-listen' = 'echo "-- listening 5000/5050:"; sockstat -4 -l 2>/dev/null | grep -E ":5000|:5050" || echo "  (none)"; echo "-- registry process:"; ps aux | grep -i registry | grep -v grep || echo "  (none)"; echo "-- registry binary:"; ls -la /usr/local/bin/registry /usr/local/sbin/registry 2>/dev/null || echo "  (not found)"'
        }
    }
    'n8n' = @{
        IP   = '192.168.56.11'
        User = 'vagrant'
        Key  = Join-Path (Split-Path -Parent $PSScriptRoot) '.vagrant\machines\n8n\hyperv\private_key'
        # 注意（2026-09-04 实证修正）：gitlab-runner 是 systemd 服务（二进制
        # /usr/local/bin/gitlab-runner，配置 /etc/gitlab-runner/config.toml），
        # 不是 docker 容器；docker ps 里只会有 n8n + runner 派生的 job 容器。
        Desc = 'n8n VM (Ubuntu; n8n=docker 容器; gitlab-runner=systemd 服务,docker executor)'
        Ops  = [ordered]@{
            'status'         = 'uptime; uname -a'
            'docker-ps'      = 'sudo docker ps --format ''table {{.Names}}\t{{.Status}}\t{{.Ports}}'''
            'docker-images'  = 'sudo docker images'
            'n8n-logs'       = 'sudo docker logs --tail 40 n8n'
            'runner-status'  = 'systemctl status gitlab-runner --no-pager | head -12'
            'runner-logs'    = 'sudo journalctl -u gitlab-runner -n 40 --no-pager'
            'runner-config'  = 'sudo cat /etc/gitlab-runner/config.toml'
            'disk'           = 'df -h'
            'mem'            = 'free -h'
            'net'            = 'ip -br addr'
            'clock'          = 'date "+%Y-%m-%d %H:%M:%S %z epoch=%s"; timedatectl | grep -E "Time zone|synchronized|NTP"'
            # ↓ 受控「写」动作
            'runner-restart' = 'sudo systemctl restart gitlab-runner'
            'n8n-restart'    = 'sudo docker restart n8n'
            # ↓ Container Registry 连通性巡检（2026-09-08 新增）：外部 registry 跑在
            #   n8n 本地（gitlab-registry 容器 :5000），/v2/ 应返回 401（token auth 生效）。
            #   只读，无副作用。
            'registry-ping'   = 'curl -s -o /dev/null -w "registry localhost:5000 http=%{http_code} (401=auth on)\n" --max-time 5 http://localhost:5000/v2/ || echo "registry unreachable"; sudo docker ps --filter name=gitlab-registry --format "{{.Names}} {{.Status}}"'
            # ↓ n8n 应用层（2026-09-12 新增，配合 docs/N8N-INTEGRATION-PLAN.md）：
            #   查/导/装/启停工作流也走白名单，避免临场拼 docker exec。含 {n} 的用 -Arg 传参。
            #   注意：n8n data 卷 = guest 的 /opt/n8n/data ↔ 容器内 /home/node/.n8n，
            #   故 imports/ exports/ 目录两侧同名可见。
            'n8n-version'     = 'sudo docker exec n8n n8n --version'
            'n8n-cli-help'    = 'sudo docker exec n8n n8n --help 2>&1 | sed -n "1,90p"'
            'n8n-workflows'   = 'sudo docker exec n8n n8n list:workflow'
            'n8n-compose'     = 'sudo cat /opt/n8n/docker-compose.yml'
            'n8n-cfg'         = 'sudo docker exec n8n env | grep -E "^(N8N_|EXECUTIONS_|WEBHOOK_)" | sed "s/KEY=.*/KEY=<redacted>/;s/TOKEN=.*/TOKEN=<redacted>/;s/PASSWORD=.*/PASSWORD=<redacted>/" | sort'
            'n8n-imports-ls'  = 'ls -la /opt/n8n/data/imports/ 2>/dev/null || echo "(no imports dir)"'
            'n8n-import'      = 'sudo docker exec n8n n8n import:workflow --separate --input=/home/node/.n8n/imports/'
            'n8n-export-all'  = 'mkdir -p /opt/n8n/data/exports && sudo docker exec n8n n8n export:workflow --all --output=/home/node/.n8n/exports/all.json && ls -la /opt/n8n/data/exports/'
            # 需 -Arg：{0}=子命令（如 export:workflow / publish:workflow）
            'n8n-help'        = 'sudo docker exec n8n n8n {0} --help 2>&1 | sed -n "1,60p"'
            # 需 -Arg：{0}=工作流 ID
            'n8n-workflow-get'    = 'mkdir -p /opt/n8n/data/exports && sudo docker exec n8n n8n export:workflow --id={0} --output=/home/node/.n8n/exports/{0}.json >/dev/null 2>&1; echo "--- file: /opt/n8n/data/exports/{0}.json ---"; sudo cat /opt/n8n/data/exports/{0}.json'
            # 需 -Arg：{0}=工作流 ID, {1}=true|false
            'n8n-workflow-toggle' = 'sudo docker exec n8n n8n update:workflow --id={0} --active={1}'
        }
    }
}

# ---------------------------------------------------------------- 连接信息从 VM-META 解析(单一事实源)
# 各 VM 的 IP / 账号 / 密钥集中在 VirtualBox VM Description 的 VM-META 块
# (格式见 config/vm-meta/README.md)。运行时用同目录 vm-meta.ps1 读取, 避免把
# 连接信息硬编码在本脚本。若解析失败(如 VBoxManage 不可用), 回退到上方字面量兜底。
$metaScript = Join-Path $PSScriptRoot 'vm-meta.ps1'
if (Test-Path $metaScript) {
    foreach ($t in $Targets.Keys) {
        try {
            $mj = & $metaScript -VM $t -AsJson 2>$null
            if ($mj) {
                $m = $mj | ConvertFrom-Json
                $Targets[$t].IP = $m.network.host_only_ip
                $acct = if ($t -eq 'gitlab-ce') { $m.accounts.os_root } else { $m.accounts.os_vagrant }
                $Targets[$t].User = $acct.user
                $Targets[$t].Key  = $acct.ssh_key
            }
        } catch {
            Write-Warning ("vm-meta 解析 {0} 失败, 回退内置字面量: {1}" -f $t, $_.Exception.Message)
        }
    }
}

# ---------------------------------------------------------------- 审计日志
function Write-Audit {
    param([string]$Line)
    $dir = Split-Path -Parent $LogPath
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    Add-Content -Path $LogPath -Value "$stamp | $Line" -Encoding UTF8
}

# ---------------------------------------------------------------- ssh 解析
# PowerShell 会话的 PATH 里常常没有 ssh（Git Bash 里有，PS 里没有），
# 故显式解析，避免 "The term 'ssh' is not recognized"。
function Resolve-Ssh {
    $c = Get-Command ssh -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    # 注意：某些会话里 $env:ProgramFiles 为空，直接 Join-Path 会报
    # "Cannot bind argument to parameter 'Path' because it is null"，故逐项判空。
    $candidates = @()
    if ($env:SystemRoot)   { $candidates += "$env:SystemRoot\System32\OpenSSH\ssh.exe" }
    if ($env:USERPROFILE)  { $candidates += "$env:USERPROFILE\.workbuddy\binaries\PortableGit\versions\1.2.0\usr\bin\ssh.exe" }
    if ($env:ProgramFiles) { $candidates += "$env:ProgramFiles\Git\usr\bin\ssh.exe" }
    $candidates += 'C:\Windows\System32\OpenSSH\ssh.exe'
    foreach ($p in $candidates) {
        if (Test-Path $p) { return $p }
    }
    throw '未找到 ssh.exe（已尝试 PATH、系统 OpenSSH、PortableGit、Git for Windows）。'
}

# ---------------------------------------------------------------- -List
if ($List) {
    foreach ($t in @('gitlab-ce', 'n8n')) {
        $cfg = $Targets[$t]
        Write-Output ''
        Write-Output "=== $t  ($($cfg.Desc))  $($cfg.User)@$($cfg.IP) ==="
        foreach ($k in $cfg.Ops.Keys) {
            Write-Output ('  {0,-16} {1}' -f $k, $cfg.Ops[$k])
        }
    }
    Write-Output ''
    Write-Output '用法: guest-exec.ps1 -Target <gitlab-ce|n8n> -Op <上表左列>'
    Write-Output '修复: guest-exec.ps1 -Target <..> -Repair -Reason "<原因>" -Raw "<命令>"'
    return
}

# ---------------------------------------------------------------- 参数校验
if (-not $Target) { throw '必须指定 -Target gitlab-ce 或 n8n（用 -List 查看可用 Op）。' }
$cfg = $Targets[$Target]

if ($Raw) {
    if (-not $Repair) {
        throw @'
-Raw 属于【修复通道】，必须与 -Repair 同时给出，并填写 -Reason。
常规运维请先 -List 选择具名 Op；若确实缺少所需 Op，应把它补充进白名单而不是临场拼命令。
'@
    }
    if (-not $Reason) { throw '修复通道必须填写 -Reason（为什么必须执行白名单外的命令）。' }
    $cmd    = $Raw
    $opName = 'RAW'
    $mode   = 'REPAIR'
} else {
    if (-not $Op) { throw "必须指定 -Op（用 -List 查看 $Target 的可用 Op）。" }
    if (-not $cfg.Ops.Contains($Op)) {
        throw "未知 Op '$Op'（目标 $Target）。可用：$(($cfg.Ops.Keys) -join ', ')"
    }
    $cmd    = $cfg.Ops[$Op]
    $opName = $Op
    $mode   = 'OP'
    # 参数化 Op：仅当模板确实含 {n} 占位符时才用 -Arg 格式化，避免与命令里
    # 自带的 { } （如 docker --format '{{.Names}}'）冲突。
    if ($Arg -and $Arg.Count -gt 0) {
        if ($cmd -notmatch '\{\d+\}') { throw "Op '$Op' 不接受 -Arg（其命令模板不含 {n} 占位符）。" }
        try { $cmd = $cmd -f $Arg }
        catch { throw "Op '$Op' 的 -Arg 与模板 {n} 占位不匹配：$($_.Exception.Message)" }
    } elseif ($cmd -match '\{\d+\}') {
        throw "Op '$Op' 需要 -Arg 传参（其命令模板含 {n} 占位符），例如 -Arg 'value'。"
    }
}

# ---------------------------------------------------------------- 执行
if (-not (Test-Path $cfg.Key)) {
    throw "SSH 私钥不存在：$($cfg.Key)"
}

Write-Output ">>> [$mode] $Target  $opName"
Write-Output "    cmd: $cmd"
if ($mode -eq 'REPAIR') { Write-Output "    reason: $Reason" }

$sshExe = Resolve-Ssh

$sshArgs = @(
    '-i', $cfg.Key,
    '-o', 'StrictHostKeyChecking=no',
    '-o', "ConnectTimeout=$ConnectTimeout",
    '-o', 'BatchMode=yes',
    '-o', 'LogLevel=ERROR',
    "$($cfg.User)@$($cfg.IP)",
    $cmd
)

$out = & $sshExe $sshArgs 2>&1
$rc  = $LASTEXITCODE

# 自诊断：受沙箱限制的会话（如 WorkBuddy 内置 PowerShell 工具）无法派生 ssh 子进程，
# 表现为 $LASTEXITCODE 为 $null 且无任何输出 —— 极易被误判成"命令执行成功但无输出"。
if (($null -eq $rc) -and (-not $out)) {
    Write-Warning 'ssh 未产生任何输出且退出码为空：当前会话很可能被沙箱限制，无法派生 ssh 子进程。'
    Write-Warning '请在普通（非沙箱）PowerShell 中运行本脚本；或在 Bash 中直接用 ssh 执行 -List 里列出的命令。'
    Write-Audit "$mode | $Target | $opName | exit=NO_EXEC(sandbox?) | cmd=$cmd"
    exit 127
}

$out | ForEach-Object { Write-Output $_ }

Write-Audit "$mode | $Target | $opName | exit=$rc | cmd=$cmd$(if ($Reason) { " | reason=$Reason" })"
Write-Output ''
Write-Output "<<< exit=$rc  (已审计: $LogPath)"

exit $rc
