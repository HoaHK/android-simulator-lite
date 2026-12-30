@echo off
title Android Simulator Lite
cd /d "%~dp0"
start "Android Simulator Lite" powershell -NoExit -ExecutionPolicy Bypass -File "%~dp0sim.ps1" start
