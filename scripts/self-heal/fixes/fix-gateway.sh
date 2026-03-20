#!/bin/bash
# fix-gateway.sh — restart OpenClaw gateway + verify
set -euo pipefail
LOG="$HOME/.openclaw/logs/self-heal.log"
ts() { date "+%Y-%m-%d %H:%M:%S"; }

echo "[$(ts)] FIX: Restarting OpenClaw gateway..." >> "$LOG"

# Kill stale gateway processes first (prevents duplicate binding)
pkill -9 -f "openclaw-gateway" 2>/dev/null || true
sleep 2

sudo systemctl restart openclaw-gateway
sleep 15

# Verify canvas endpoint
GW=$(curl -s -o /dev/null -w "%{http_code}" --connect-timeout 5 http://127.0.0.1:18789/__openclaw__/canvas/ 2>/dev/null)
if [ "$GW" != "200" ]; then
  echo "[$(ts)] FIX-FAIL: Gateway still down (HTTP $GW)" >> "$LOG"
  exit 1
fi

echo "[$(ts)] FIX-OK: Gateway restarted, HTTP 200" >> "$LOG"
