@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Measure.ps1" -ExternalImport
exit /b %errorlevel%
