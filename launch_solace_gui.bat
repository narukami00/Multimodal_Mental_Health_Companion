@echo off
setlocal
cd /d "%~dp0"
python scripts\start_personal.py %*
if errorlevel 1 pause
