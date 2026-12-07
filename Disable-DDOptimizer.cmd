@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Uninstall.ps1" %*
if errorlevel 1 (echo Disable failed. Existing files preserved on conflict. & pause & exit /b 1)
pause
exit /b 0
