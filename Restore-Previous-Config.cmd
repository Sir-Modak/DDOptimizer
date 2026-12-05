@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Restore-UserPreset.ps1" %*
if errorlevel 1 (echo Operation failed. Existing backup was preserved. & pause & exit /b 1)
pause
exit /b 0
