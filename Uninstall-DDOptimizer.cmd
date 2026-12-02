@echo off
powershell.exe -NoProfile -File "%~dp0scripts\Uninstall.ps1" %*
exit /b %errorlevel%
