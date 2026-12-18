@echo off
rem dsh-dotfiles one-click installer entry point (double-click friendly).
rem It runs install.ps1 with -ExecutionPolicy Bypass so a policy or
rem "downloaded file" mark never blocks it. Extra args are passed through,
rem e.g. install.cmd -WhatIf   or   install.cmd -Rollback
setlocal
set "SCRIPT=%~dp0install.ps1"
if not exist "%SCRIPT%" (
    echo [fail] install.ps1 not found next to this file.
    pause
    exit /b 1
)
set "PS=powershell"
where pwsh >nul 2>nul && set "PS=pwsh"
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
set "RC=%ERRORLEVEL%"
echo.
if not "%DSH_NO_PAUSE%"=="1" pause
exit /b %RC%
