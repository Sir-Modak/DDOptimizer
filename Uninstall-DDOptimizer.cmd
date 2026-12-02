@echo off
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0scripts\Uninstall.ps1" %*
exit /b %errorlevel%
