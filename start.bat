@echo off
title AI Career Assistant
cd /d "%~dp0"
echo Starting AI Career Assistant on http://localhost:8080 ...
start "" "http://localhost:8080"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0server.ps1"
pause
