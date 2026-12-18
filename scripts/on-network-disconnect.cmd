@echo off
setlocal
set LOG=%USERPROFILE%\.nordvpn\scripts\disconnect.log
if not exist "%USERPROFILE%\.nordvpn\scripts\" mkdir "%USERPROFILE%\.nordvpn\scripts\" >nul 2>&1
if exist "%LOG%" for %%I in ("%LOG%") do if %%~zI GTR 1048576 move /y "%LOG%" "%LOG%.1" >nul 2>&1
echo [%DATE% %TIME%] Triggered >> "%LOG%" 2>&1

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.nordvpn\scripts\target-network.ps1" -Mode disconnect-ethernet >> "%LOG%" 2>&1
