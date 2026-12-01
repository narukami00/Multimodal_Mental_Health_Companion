@echo off
rem Reference emotion service for the companion server. Listens on 127.0.0.1 only.
rem Paths come from emotion_server\local.env (see local.env.example); this just calls the PowerShell launcher.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\emotion_server\start_emotion_service.ps1" %*
