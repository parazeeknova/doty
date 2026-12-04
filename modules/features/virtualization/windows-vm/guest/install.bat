@echo off
cd /d "%~dp0"
powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%~dp0apply.ps1"
exit /b %ERRORLEVEL%
