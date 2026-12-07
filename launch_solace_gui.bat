@echo off
rem One-click launcher for the Solace Server Web Control Panel (http://127.0.0.1:8787).
rem Starts the strictly local FastAPI supervisor and automatically opens it in your default browser (e.g., Chrome).
setlocal
title Solace Server Control Panel
set "ROOT=%~dp0"
set "URL=http://127.0.0.1:8787"

echo.
echo  Starting Solace Server Control Panel on %URL% ...
echo  (Close this console window to stop the control panel and any services it started.)
echo.

rem Wait until the local control panel responds, then open in the system default browser
start "" /b powershell -NoProfile -Command ^
  "for ($i=0; $i -lt 30; $i++) { try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 1 '%URL%/api/config'; if ($r.StatusCode -eq 200) { break } } catch {} ; Start-Sleep -Milliseconds 350 } ; " ^
  "Start-Process '%URL%'"

cd /d "%ROOT%"
python -m solace_control.app
echo.
echo Solace Server Control Panel stopped.
pause
