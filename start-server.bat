@echo off
REM Скрипт запуска Resonanse сервера для Windows
REM Использование: start-server.bat или двойной клик

cd /d "%~dp0server"
echo Starting Resonanse server...
node index.js
pause
