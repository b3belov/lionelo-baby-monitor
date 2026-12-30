@echo off
cd /d "%~dp0"
start "" cmd /c "timeout /t 2 /nobreak >nul && start http://127.0.0.1:3840"
node server.mjs
