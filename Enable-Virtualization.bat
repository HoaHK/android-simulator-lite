@echo off
title Enable virtualization (WHPX)
net session >nul 2>&1
if %errorlevel% neq 0 (
  powershell -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
powershell -Command "Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All -NoRestart"
echo.
echo WHPX enabled. Restart the machine, then run Install.bat again.
pause
