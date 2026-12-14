@echo off
rem Pre-order Countdown - double-click to start it.
rem Each time, this makes (or refreshes) the Pre-order Countdown shortcut in this folder and in the Start menu,
rem then starts Pre-order Countdown from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start Pre-order Countdown without a console window.
rem The execution-policy bypass applies to Pre-order Countdown's own run only; no Windows settings are changed.
rem If Pre-order Countdown doesn't open, run   "Pre-order Countdown.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Pre-Order-Countdown.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-PreorderCountdownShortcut.ps1" -Launch
if errorlevel 1 pause
