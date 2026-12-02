@echo off
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0scripts\Setup.ps1" %*
exit /b %errorlevel%
