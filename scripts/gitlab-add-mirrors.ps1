# gitlab-add-mirrors.ps1 — 批量给 GitLab 全部项目配置 Atomgit push mirror
# 流程: 遍历 GitLab 项目 -> 在 Atomgit 侧确保同名仓库存在 -> 添加 push mirror
# 依赖: .secrets/atomgit.env 中的凭据；GitLab 管理员 PAT 由参数传入（不入库）
# 用法: .\gitlab-add-mirrors.ps1 -GitLabPAT "glpat-xxxx"
param(
    [string]$GitLabURL = 'http://gitlab.local',
    [string]$GitLabPAT = '',
    [string]$TokenFile = "$PSScriptRoot\..\.secrets\atomgit.env"
)

$ErrorActionPreference = 'Stop'
if (-not $GitLabPAT) { Write-Error "请传入 GitLab 管理员 PAT: -GitLabPAT xxx"; exit 1 }

# ---- 读取 Atomgit 凭据 ----
$envs = @{}
Get-Content $TokenFile | ForEach-Object {
    if ($_ -match '^\s*([^#=]+?)\s*=\s*(.+?)\s*$') { $envs[$matches[1].Trim()] = $matches[2].Trim() }
}
$atomUser = $envs['ATOMGIT_USER']
$atomPat  = $envs['ATOMGIT_PAT']
$atomHost = $envs['ATOMGIT_HOST']
if (-not $atomUser -or -not $atomPat) { Write-Error "atomgit.env 缺少 ATOMGIT_USER / ATOMGIT_PAT"; exit 1 }
Write-Host "Atomgit 目标: https://$atomHost/$atomUser"
# Atomgit API 是 v5（api.atomgit.com，access_token query 认证），不是 Gitea v1！
# 参考: https://docs.atomgit.com/docs/apis/ （认证支持 access_token / Bearer / PRIVATE-TOKEN）
$atomApi = 'https://api.atomgit.com/api/v5'
$atomAuth = "access_token=$atomPat"

$glHeaders = @{ 'PRIVATE-TOKEN' = $GitLabPAT }

# ---- 1. 拉取全部项目 ----
$projects = Invoke-RestMethod -Headers $glHeaders -Uri "$GitLabURL/api/v4/projects?per_page=100&simple=true"
Write-Host "GitLab 项目数: $($projects.Count)"

foreach ($p in $projects) {
    $name = $p.path
    $mirrorUrl = "https://${atomUser}:${atomPat}@${atomHost}/${atomUser}/${name}.git"
    Write-Host ""
    Write-Host "==> 项目: $name"

    # ---- 2. 确保 Atomgit 侧仓库存在（不存在则通过 API 创建，失败则提示手动创建）----
    $repoExists = $false
    try {
        Invoke-RestMethod -Uri "${atomApi}/repos/${atomUser}/${name}?${atomAuth}" -ErrorAction Stop | Out-Null
        $repoExists = $true
    } catch { $repoExists = $false }

    if (-not $repoExists) {
        try {
            $body = @{ name = $name; description = "Mirror of GitLab $name"; auto_init = $false; private = $true } | ConvertTo-Json
            Invoke-RestMethod -Method Post -Uri "${atomApi}/user/repos?${atomAuth}" -ContentType 'application/json' -Body $body | Out-Null
            Write-Host "    Atomgit 仓库已创建: $name"
        } catch {
            Write-Host "    [警告] 自动创建失败，请手动在 Atomgit 创建 $name 后重跑: $($_.Exception.Message)"
            continue
        }
    }

    # ---- 3. 添加 push mirror ----
    $mirrors = Invoke-RestMethod -Headers $glHeaders -Uri "$GitLabURL/api/v4/projects/$($p.id)/remote_mirrors"
    if ($mirrors | Where-Object { $_.url -like "*${atomHost}*" }) {
        Write-Host "    mirror 已存在，跳过"
        continue
    }
    $body = @{ url = $mirrorUrl; enabled = $true } | ConvertTo-Json
    Invoke-RestMethod -Method Post -Headers $glHeaders -Uri "$GitLabURL/api/v4/projects/$($p.id)/remote_mirrors" -ContentType 'application/json' -Body $body | Out-Null
    Write-Host "    push mirror 已配置"
}

Write-Host ""
Write-Host "全部完成。可在 GitLab 项目 -> Settings -> Repository -> Mirroring repositories 查看状态"
