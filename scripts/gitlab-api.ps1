<#
.SYNOPSIS
    gitlab-api.ps1 —— 本地 GitLab REST API 的**唯一受控入口**（L0 通道）。

.DESCRIPTION
    操作分层（规范见 OPS-GUIDE §4.28）：对 GitLab 做读写，**优先走 API，不进 SSH**。
    绝大多数运维需求（查流水线/作业/日志/项目/MR/Runner）用 API 即可完成，
    既没有 SSH 误操作风险，也不需要 VM 内的 shell 权限。

    本脚本负责：自动注入 .secrets 里的 PAT、固定走宿主可达的 host-only 地址、
    统一错误提示。调用方只给 API 路径，不必手写 curl 与凭据。

    关于已安装的 GitLab MCP 插件（市场 codebuddy-plugins-official/gitlab）：
      其 .mcp.json 默认指向 SaaS `https://gitlab.com/api/v4/mcp`，**不是本地实例**；
      本地实例同样在 `/api/v4/mcp` 暴露该端点，但 GitLab 的 MCP 走 OAuth 而非 PAT，
      实测 PAT 访问返回 403（无鉴权 401 = 端点存在）。故本地场景暂以本脚本的
      REST API 为 L0 通道；日后若完成 OAuth 应用注册，可把插件指向本地实例升格为 L0。

.EXAMPLES
    .\gitlab-api.ps1 -Path "projects/9/pipelines?per_page=3"
    .\gitlab-api.ps1 -Pipelines -ProjectId 9
    .\gitlab-api.ps1 -Jobs -ProjectId 9 -PipelineId 7
    .\gitlab-api.ps1 -Trace -ProjectId 9 -JobId 132
    .\gitlab-api.ps1 -Path "projects/9/pipelines" -Method POST -Body '{"ref":"main"}'
#>
[CmdletBinding()]
param(
    # 通用：API 相对路径（不含 /api/v4/ 前缀）
    [Parameter(ParameterSetName = 'Raw')]
    [string]$Path,

    [Parameter(ParameterSetName = 'Raw')]
    [ValidateSet('GET', 'POST', 'PUT', 'DELETE')]
    [string]$Method = 'GET',

    [Parameter(ParameterSetName = 'Raw')]
    [string]$Body,

    # 快捷方式：流水线列表
    [Parameter(ParameterSetName = 'Pipelines')]
    [switch]$Pipelines,

    # 快捷方式：某条流水线的作业列表
    [Parameter(ParameterSetName = 'Jobs')]
    [switch]$Jobs,

    # 快捷方式：某作业的日志
    [Parameter(ParameterSetName = 'Trace')]
    [switch]$Trace,

    [int]$ProjectId = 9,      # 默认 AstrologAsStar
    [int]$PipelineId,
    [int]$JobId,
    [int]$PerPage = 20,

    [string]$OutFile,

    [string]$BaseUrl = 'http://192.168.56.10/api/v4'   # 宿主→guest 必须走 host-only（OPS-GUIDE §4.27）
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
$patFile  = Join-Path $RepoRoot '.secrets\gitlab_pat.txt'

if (-not (Test-Path $patFile)) { throw "PAT 文件不存在：$patFile" }
$PAT = (Get-Content -Path $patFile -Raw).Trim()
if (-not $PAT) { throw 'PAT 为空。' }

# 组装请求
if ($Pipelines) {
    $Path = "projects/$ProjectId/pipelines?per_page=$PerPage"
} elseif ($Jobs) {
    if (-not $PipelineId) { throw '-Jobs 需要 -PipelineId' }
    $Path = "projects/$ProjectId/pipelines/$PipelineId/jobs?per_page=$PerPage"
} elseif ($Trace) {
    if (-not $JobId) { throw '-Trace 需要 -JobId' }
    $Path = "projects/$ProjectId/jobs/$JobId/trace"
} elseif (-not $Path) {
    throw '请指定 -Path，或使用 -Pipelines / -Jobs / -Trace 快捷方式。'
}

$uri = "$BaseUrl/$Path"
Write-Verbose "GET $uri"

$headers = @{ 'PRIVATE-TOKEN' = $PAT }
if ($Body) { $headers['Content-Type'] = 'application/json' }

try {
    if ($Trace) {
        # trace 是纯文本，直接落文件或输出文本
        if ($OutFile) {
            Invoke-WebRequest -Uri $uri -Headers $headers -OutFile $OutFile -UseBasicParsing | Out-Null
            Write-Output "trace -> $OutFile"
        } else {
            (Invoke-WebRequest -Uri $uri -Headers $headers -UseBasicParsing).Content
        }
        return
    }

    if ($Method -eq 'GET') {
        $resp = Invoke-RestMethod -Uri $uri -Headers $headers -Method Get
    } else {
        $resp = Invoke-RestMethod -Uri $uri -Headers $headers -Method $Method -Body $Body
    }

    if ($OutFile) {
        ($resp | ConvertTo-Json -Depth 12) | Set-Content -Path $OutFile -Encoding UTF8
        Write-Output "json -> $OutFile"
    } else {
        $resp | ConvertTo-Json -Depth 12
    }
} catch {
    $msg = $_.Exception.Message
    Write-Error "GitLab API 调用失败：$msg`n  URI: $uri"
    if ($_.ErrorDetails.Message) { Write-Output $_.ErrorDetails.Message }
    exit 1
}
