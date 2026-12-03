@echo off
rem Internet Radio Player - double-click to start it.
rem Each time, this makes (or refreshes) the Internet Radio Player shortcut in this folder and in the Start menu,
rem then starts Internet Radio Player from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start Internet Radio Player without a console window.
rem The execution-policy bypass applies to Internet Radio Player's own run only; no Windows settings are changed.
rem If Internet Radio Player doesn't open, run   "Internet Radio Player.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Internet-Radio-Player.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-InternetRadioPlayerShortcut.ps1" -Launch
if errorlevel 1 pause
