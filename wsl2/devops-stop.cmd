@echo off
setlocal
title AIO DevOps platform - STOP
echo ============================================================
echo   AIO DevOps platform  -  STOPPING
echo ============================================================
echo.
echo [1/3] Stopping containers gracefully (docker compose stop) ...
REM FIX (E74): only try `compose stop` when the docker daemon is reachable.
REM   When the daemon is down the old script printed a docker.sock error and
REM   carried on; now it says so explicitly and still proceeds to shutdown.
wsl.exe -d Ubuntu -u root -- sh -c "if /usr/bin/docker info >/dev/null 2>&1; then cd /home/lifan/devops && /usr/bin/docker compose stop; else echo 'docker daemon not running - nothing to stop gracefully'; fi"
echo.
echo [2/3] Shutting down the WSL virtual machine ...
wsl.exe --shutdown
echo.
echo [3/3] Current WSL status:
wsl.exe -l -v
echo.
echo Done. RAM used by WSL (vmmemWSL) has been released.
echo.
echo Note: LAN port-forward rules are KEPT on purpose - they persist in the
echo       registry and are reused on next start. To remove them (as Admin):
echo         powershell -ExecutionPolicy Bypass -File wsl2\portproxy-setup.ps1 -Remove
echo.
echo Run devops-start.cmd when you need the platform again.
echo.
pause
