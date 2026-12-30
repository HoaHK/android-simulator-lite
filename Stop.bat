@echo off
title Android Simulator Lite - Stop
cd /d "%~dp0"
powershell -ExecutionPolicy Bypass -File "%~dp0sim.ps1" stop
pause
