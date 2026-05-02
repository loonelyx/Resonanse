#!/bin/bash
# Скрипт запуска Resonanse сервера для Unix/Linux/macOS
# Использование: ./start-server.sh

cd "$(dirname "$0")/server"
echo "Starting Resonanse server..."
node index.js
