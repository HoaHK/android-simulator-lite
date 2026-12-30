@echo off
title Android Simulator Lite - Install
cd /d "%~dp0"
start "Android Simulator Lite - Install" powershell -NoExit -ExecutionPolicy Bypass -File "%~dp0install.ps1" -Yes
