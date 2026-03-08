@echo off
setlocal

set "ROOT=%~dp0"
set "PORT=8080"

start "Capitol Trades Signal Desk" powershell -NoExit -ExecutionPolicy Bypass -File "%ROOT%server.ps1" -Port %PORT%

timeout /t 2 /nobreak >nul
start "" "http://localhost:%PORT%"
