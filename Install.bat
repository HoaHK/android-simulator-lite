@echo off
title Android Simulator Lite - Install
cd /d "%~dp0"
net session >nul 2>&1
if %errorlevel% neq 0 (
  echo Requesting administrator rights to enable virtualization...
  powershell -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
powershell -ExecutionPolicy Bypass -File "%~dp0install.ps1" -Yes -EnableVirtualization
echo.
if errorlevel 1 (
  echo INSTALL FAILED - see the error above.
) else (
  echo Done. Use Start.bat to open the VM again.
)
pause
