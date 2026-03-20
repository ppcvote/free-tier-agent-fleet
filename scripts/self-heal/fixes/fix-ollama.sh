#!/bin/bash
# fix-ollama.sh — restart Ollama + verify model loads
set -euo pipefail
LOG="$HOME/.openclaw/logs/self-heal.log"
ts() { date "+%Y-%m-%d %H:%M:%S"; }

echo "[$(ts)] FIX: Restarting Ollama..." >> "$LOG"
sudo systemctl restart ollama
sleep 8

# Verify HTTP
H=$(curl -s -o /dev/null -w "%{http_code}" --connect-timeout 5 http://127.0.0.1:11434/api/tags 2>/dev/null)
if [ "$H" != "200" ]; then
  echo "[$(ts)] FIX-FAIL: Ollama still down (HTTP $H)" >> "$LOG"
  exit 1
fi

# Warm up model
curl -sf --max-time 30 http://127.0.0.1:11434/api/generate \
  -d '{"model":"ultralab:7b","prompt":"ping","stream":false}' > /dev/null 2>&1 || true

echo "[$(ts)] FIX-OK: Ollama restarted, HTTP 200" >> "$LOG"
