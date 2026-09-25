# Install devops-infra skills into WorkBuddy user skills directory.
# Usage: powershell -ExecutionPolicy Bypass -File scripts/install-skills.ps1
# PowerShell 5.1 compatible. Save as UTF-8 with BOM if edited with non-ASCII comments.

$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent $PSScriptRoot
$src  = Join-Path $repo 'skills'
$dst  = Join-Path $env:USERPROFILE '.workbuddy\skills'

if (-not (Test-Path $src)) { Write-Error "skills dir not found: $src"; exit 1 }
New-Item -ItemType Directory -Force -Path $dst | Out-Null

# Active skills only. Archived skills live in skills/archive/ and are NOT installed.
# NOTE: business-layer (gitlab-cli-skills, glab) is a user-level SkillHub skill,
# installed separately at ~/.workbuddy/skills/gitlab-cli-skills (not in this repo).
$names = @('devops-ops-runbook', 'wsl2-docker-devops-platform', 'gitlab-service-ops', 'gitlab-freebsd-reset', 'vagrant-virtualbox-ops', 'tauri-appimage-builder-image', 'gitlab-release-promotion')
foreach ($n in $names) {
    $s = Join-Path $src $n
    $d = Join-Path $dst $n
    if (-not (Test-Path (Join-Path $s 'SKILL.md'))) {
        Write-Warning "SKIP: $n (SKILL.md not found in $s)"
        continue
    }
    if (Test-Path $d) { try { Remove-Item $d -Recurse -Force -ErrorAction Stop } catch { Write-Warning "REPLACE-FAILED for $n (host safe-delete guard may block recursive delete outside workspace) -- falling back to merge-copy; files deleted from repo will linger, clean manually"; } }
    Copy-Item $s $d -Recurse -Force
    Write-Output "INSTALLED: $n -> $d"
}
Write-Output 'DONE. Restart/refresh WorkBuddy session to load the skills.'
