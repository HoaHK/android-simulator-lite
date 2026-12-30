@echo off
title Android Simulator Lite
cd /d "%~dp0"
powershell -ExecutionPolicy Bypass -File "%~dp0sim.ps1" start
pause
