@echo off
rem Baroni's optimization - inicia o app (pede permissao de administrador)
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0BaronisOptimization.ps1"
