@echo off
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0scripts\Measure.ps1" %*
set ddresult=%errorlevel%
pause
exit /b %ddresult%
