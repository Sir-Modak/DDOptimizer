@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Update-UserPreset.ps1" %*
if errorlevel 1 (echo Update failed. Read the status above; recovery backup retained if created. & pause & exit /b 1)
pause
exit /b 0
