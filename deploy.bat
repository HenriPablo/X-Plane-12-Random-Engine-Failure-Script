@echo off
setlocal

REM Wrapper to run the PowerShell deploy script with sane defaults
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0deploy.ps1" %*

endlocal
