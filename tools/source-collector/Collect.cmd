@echo off
powershell.exe -NoProfile -File "%~dp0Collect.ps1" %*
exit /b %errorlevel%
