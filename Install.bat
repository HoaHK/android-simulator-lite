@echo off
title Android Simulator Lite - Install
cd /d "%~dp0"
powershell -ExecutionPolicy Bypass -File "%~dp0install.ps1" -Yes
echo.
pause
