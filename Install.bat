@echo off
title Android Simulator Lite - Install
cd /d "%~dp0"
powershell -NoExit -ExecutionPolicy Bypass -File "%~dp0simulator.ps1"
