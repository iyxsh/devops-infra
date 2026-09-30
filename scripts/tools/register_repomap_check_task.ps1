# Register a daily scheduled task that runs n8n_align_project_ids.py --check-repo-map
# and appends output to logs/repomap_check.log (E85 follow-up: REPO_MAP drift patrol).
# ASCII-only by repo convention. Run from an elevated prompt.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File scripts\tools\register_repomap_check_task.ps1 [-Remove]

param(
    [switch]$Remove
)

$ErrorActionPreference = 'Stop'

$Repo     = 'E:\data\gitCode\AIO\devops-infra'
$PyExe    = 'C:\Users\pc\.workbuddy\binaries\python\versions\3.13.12\python.exe'
$CheckPy  = Join-Path $Repo 'scripts\tools\n8n_align_project_ids.py'
$LogFile  = Join-Path $Repo 'logs\repomap_check.log'
$TaskName = 'AIO-DevOps-RepoMapCheck'

if ($Remove) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Output "[$TaskName] removed"
    exit 0
}

if (-not (Test-Path $PyExe))   { throw "python not found: $PyExe" }
if (-not (Test-Path $CheckPy)) { throw "check script not found: $CheckPy" }

# cmd wrapper gives us date stamp + append redirect in one action
$cmd = "echo ===== %date% %time% =====>> `"$LogFile`" && `"$PyExe`" `"$CheckPy`" --check-repo-map>> `"$LogFile`" 2>&1"
$action  = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c $cmd" -WorkingDirectory $Repo
$trigger = New-ScheduledTaskTrigger -Daily -At '09:00'
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable `
    -DontStopIfGoingOnBatteries -AllowStartIfOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 15)

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
    -Settings $settings -Description 'Daily REPO_MAP/PROJECTS reconciliation (n8n workflows vs GitLab truth; see E80/E85). Non-zero exit = drift.' `
    -Force | Out-Null

Write-Output "[$TaskName] registered: daily 09:00, log=$LogFile"

# smoke run so the log exists immediately
Start-ScheduledTask -TaskName $TaskName
Start-Sleep -Seconds 12
$st = (Get-ScheduledTask -TaskName $TaskName).State
Write-Output "[$TaskName] smoke-run state=$st"
if (Test-Path $LogFile) { Get-Content $LogFile -Tail 15 }
