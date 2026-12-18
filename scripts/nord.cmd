@echo off
setlocal
if /i not "%1"=="monitor" goto :run
if /i "%2"=="" goto :monitor_status
if /i "%2"=="enable" goto :monitor_enable
if /i "%2"=="disable" goto :monitor_disable
exit /b 2

:monitor_status
echo Auto-Connect Monitor:
schtasks /query /tn "NordVPN-Ethernet-Connect" 2>nul | findstr /R /C:"Ready" /C:"Running" >nul 2>&1
if errorlevel 1 (echo   Ethernet: DISABLED) else (echo   Ethernet: ACTIVE)
schtasks /query /tn "NordVPN-WiFi-Connect" 2>nul | findstr /R /C:"Ready" /C:"Running" >nul 2>&1
if errorlevel 1 (echo   Target-WiFi: DISABLED) else (echo   Target-WiFi: ACTIVE)
schtasks /query /tn "NordVPN-Ethernet-Disconnect" 2>nul | findstr /R /C:"Ready" /C:"Running" >nul 2>&1
if errorlevel 1 (echo   Ethernet-Disconnect: DISABLED) else (echo   Ethernet-Disconnect: ACTIVE)
schtasks /query /tn "NordVPN-WiFi-Disconnect" 2>nul | findstr /R /C:"Ready" /C:"Running" >nul 2>&1
if errorlevel 1 (echo   WiFi-Disconnect: DISABLED) else (echo   WiFi-Disconnect: ACTIVE)
schtasks /query /tn "NordVPN-Watchdog" 2>nul | findstr /R /C:"Ready" /C:"Running" >nul 2>&1
if errorlevel 1 (echo   Watchdog: DISABLED) else (echo   Watchdog: ACTIVE)
exit /b 0

:monitor_enable
set monfail=0
schtasks /change /tn "NordVPN-Ethernet-Connect" /enable >nul 2>&1 || set monfail=1
schtasks /change /tn "NordVPN-Ethernet-Disconnect" /enable >nul 2>&1 || set monfail=1
schtasks /change /tn "NordVPN-WiFi-Connect" /enable >nul 2>&1 || set monfail=1
schtasks /change /tn "NordVPN-WiFi-Disconnect" /enable >nul 2>&1 || set monfail=1
schtasks /change /tn "NordVPN-Watchdog" /enable >nul 2>&1 || set monfail=1
if "%monfail%"=="1" (
  echo Monitor enable failed for one or more tasks
  exit /b 1
)
echo Monitor: enabled ^(Ethernet + target WiFi + watchdog^)
exit /b 0

:monitor_disable
set monfail=0
schtasks /change /tn "NordVPN-Ethernet-Connect" /disable >nul 2>&1 || set monfail=1
schtasks /change /tn "NordVPN-Ethernet-Disconnect" /disable >nul 2>&1 || set monfail=1
schtasks /change /tn "NordVPN-WiFi-Connect" /disable >nul 2>&1 || set monfail=1
schtasks /change /tn "NordVPN-WiFi-Disconnect" /disable >nul 2>&1 || set monfail=1
schtasks /change /tn "NordVPN-Watchdog" /disable >nul 2>&1 || set monfail=1
if "%monfail%"=="1" (
  echo Monitor disable failed for one or more tasks
  exit /b 1
)
echo Monitor: disabled
exit /b 0

:run
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.nordvpn\nord.ps1" %*
exit /b %ERRORLEVEL%
