@echo off
setlocal
title AIO DevOps platform - START
echo ============================================================
echo   AIO DevOps platform  (WSL2 + docker-ce)
echo   gitlab.local:8080 / n8n.local:5678 / gitlab.local:5050
echo ------------------------------------------------------------
echo   Starting WSL, docker and the container stack.
echo   GitLab cold start can take 3-5 minutes - please wait.
echo ============================================================
echo.

wsl.exe -d Ubuntu -u root --exec /usr/bin/bash -lc "DEVOPS_BOOT_FG=1 /usr/bin/bash /home/lifan/devops/wsl-entry.sh"

echo.
echo ---- containers -------------------------------------------------
wsl.exe -d Ubuntu -u root --exec /usr/bin/docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
echo.
echo ---- endpoints --------------------------------------------------
echo   GitLab    http://gitlab.local:8080
echo   n8n       http://n8n.local:5678
echo   Registry  gitlab.local:5050
echo   SSH       ssh -p 8929 git@gitlab.local
echo.
echo   Full self-check report: C:\Users\pc\devops-boot-report.txt
echo.
echo ---- LAN reachability (for other developer machines) -----------
%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0portproxy-setup.ps1" -Check
echo   (on WARN: run once as Administrator - see docs\CLIENT-SETUP.md)
echo.
pause
