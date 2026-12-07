@echo off
rem One-click launcher for the Solace Server Web Control Panel (http://127.0.0.1:8787).
rem Starts the strictly local FastAPI supervisor and opens it in an app-style desktop window.
setlocal
title Solace Server Control Panel
set "ROOT=%~dp0"
set "URL=http://127.0.0.1:8787"

echo.
echo  Starting Solace Server Control Panel on %URL% ...
echo  (Close this console window to stop the control panel and any services it started.)
echo.

rem Open the desktop-app window once the local server answers (Edge/Chrome --app mode, fallback to default browser)
start "" /b powershell -NoProfile -Command ^
  "for ($i=0; $i -lt 30; $i++) { try { $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 1 '%URL%/api/config'; if ($r.StatusCode -eq 200) { break } } catch {} ; Start-Sleep -Milliseconds 350 } ; " ^
  "$edge = @(Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'), (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe') | Where-Object { Test-Path $_ } | Select-Object -First 1 ; " ^
  "$chrome = @(Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'), (Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe') | Where-Object { Test-Path $_ } | Select-Object -First 1 ; " ^
  "if ($edge) { Start-Process $edge -ArgumentList '--app=%URL%' } elseif ($chrome) { Start-Process $chrome -ArgumentList '--app=%URL%' } else { Start-Process '%URL%' }"

cd /d "%ROOT%"
python -m solace_control.app
echo.
echo Solace Server Control Panel stopped.
pause
