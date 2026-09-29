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

REM FIX (E74): invoke via `-u root -- sh -c` instead of `--exec /usr/bin/bash -lc`.
REM   `wsl.exe --exec bash` is unreliable here (the relay can swap in the Windows
REM   bash); `-u root -- sh -c` is the proven form on this platform.
REM   DEVOPS_BOOT_FG=1 keeps devops-boot.sh in the foreground so this script
REM   actually waits for the stack (otherwise it self-backgrounds and returns).
wsl.exe -d Ubuntu -u root -- sh -c "DEVOPS_BOOT_FG=1 /usr/bin/bash /home/lifan/devops/wsl-entry.sh"
set BOOT_RC=%ERRORLEVEL%

echo.
echo ---- containers -------------------------------------------------
wsl.exe -d Ubuntu -u root -- sh -c "/usr/bin/docker ps"
echo.
echo ---- endpoints --------------------------------------------------
echo   GitLab    http://gitlab.local:8080
echo   n8n       http://n8n.local:5678
echo   Registry  gitlab.local:5050
echo   SSH       ssh -p 8929 git@gitlab.local
echo.
echo   Full self-check report: C:\Users\pc\devops-boot-report.txt
echo.
echo ---- boot result ------------------------------------------------
if exist C:\Users\pc\devops-boot-report.txt (
  findstr /B "BOOT-RESULT" C:\Users\pc\devops-boot-report.txt
  findstr /B "GitLab /users/sign_in" C:\Users\pc\devops-boot-report.txt
) else (
  echo   (report not found)
)
if "%BOOT_RC%"=="0" (echo   devops-boot.sh exit: OK) else (echo   devops-boot.sh exit: %BOOT_RC%)
echo.
echo ---- LAN reachability (for other developer machines) -----------
%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0portproxy-setup.ps1" -Check
echo   (on WARN: run once as Administrator - see docs\CLIENT-SETUP.md)
echo.
pause
