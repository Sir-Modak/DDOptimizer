@echo off
powershell.exe -NoProfile -File "%~dp0Benchmark.ps1" %*
exit /b %errorlevel%
