@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Measure.ps1" %*
set ddresult=%errorlevel%
pause
exit /b %ddresult%
