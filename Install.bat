@echo off
title Android Simulator Lite - Install
cd /d "%~dp0"
powershell -ExecutionPolicy Bypass -File "%~dp0install.ps1" -Yes
echo.
if errorlevel 1 (
  echo INSTALL FAILED - see the error above.
) else (
  echo Done. Use Start.bat to open the VM again.
)
pause
