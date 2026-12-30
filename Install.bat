@echo off
title Android Simulator Lite - Install
cd /d "%~dp0"
net session >nul 2>&1
if %errorlevel% neq 0 (
  echo Requesting administrator rights to enable virtualization...
  powershell -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
cmd /k powershell -ExecutionPolicy Bypass -File "%~dp0install.ps1" -Yes -EnableVirtualization
