@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Move-Dsh.ps1" -Mode Restore -Interactive %*
set "result=%errorlevel%"
pause
exit /b %result%
