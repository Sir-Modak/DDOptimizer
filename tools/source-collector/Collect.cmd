@echo off
setlocal
cd /d "%~dp0"
powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Collect.ps1"
if errorlevel 1 echo Collection failed. See the error above.
pause
