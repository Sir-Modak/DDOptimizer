@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Measure.ps1" -ReferenceSmoke
exit /b %errorlevel%
