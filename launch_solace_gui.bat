@echo off
rem One-click launcher for the Solace Server Control Panel (http://127.0.0.1:8787).
rem Automatically installs Python web dependencies on a fresh clone if missing, then opens your default browser.
setlocal
title Solace Server Control Panel
set "ROOT=%~dp0"
set "URL=http://127.0.0.1:8787"

where python >nul 2>&1
if errorlevel 1 (
  echo.
  echo  Python 3 was not found in PATH.
  echo  Install Python 3.10+ from https://www.python.org/downloads/ and check "Add Python to PATH".
  echo.
  pause
  exit /b 1
)

python -c "import fastapi, uvicorn, httpx" >nul 2>&1
if errorlevel 1 (
  echo.
  echo  First-time setup: installing Solace Server Python dependencies ...
  python -m pip install -r "%ROOT%companion_server\requirements.txt"
  if errorlevel 1 (
    echo.
    echo  Dependency installation failed. Check the error above and try again.
    pause
    exit /b 1
  )
)

echo.
echo  Starting Solace Server Control Panel on %URL% ...
echo  Opening in your default browser once ready.
echo  (Close this console window to stop the control panel and any services it started.)
echo.

start "" /b powershell -NoProfile -Command ^
  "for ($i=0; $i -lt 35; $i++) { try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 1 '%URL%/api/config'; if ($r.StatusCode -eq 200) { break } } catch {} ; Start-Sleep -Milliseconds 300 } ; " ^
  "Start-Process '%URL%'"

cd /d "%ROOT%"
python -m solace_control.app
echo.
echo Solace Server Control Panel stopped.
pause
