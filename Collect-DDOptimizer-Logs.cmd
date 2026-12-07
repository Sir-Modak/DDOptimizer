@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Collect-Logs.ps1" %*
if errorlevel 1 (echo Collection failed. Original logs unchanged. & pause & exit /b 1)
pause
exit /b 0
