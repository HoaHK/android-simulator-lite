@echo off
title Android Simulator Lite
cd /d "%~dp0"
powershell -NoExit -ExecutionPolicy Bypass -File "%~dp0simulator.ps1" start
