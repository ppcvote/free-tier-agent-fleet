#!/bin/bash
# fix-tg-polling.sh — fix TG polling stalls by restarting gateway
# Root cause: WSL2 NAT drops long-lived TCP connections
# The tcp-keepalive-patch.js should prevent this, but if stall detected, restart
set -euo pipefail
LOG="$HOME/.openclaw/logs/self-heal.log"
ts() { date "+%Y-%m-%d %H:%M:%S"; }

echo "[$(ts)] FIX: TG polling stall detected, restarting gateway..." >> "$LOG"

# Check if keepalive patch is loaded
if ! grep -q "tcp-keepalive-patch" /proc/$(pgrep -f "openclaw" | head -1)/cmdline 2>/dev/null; then
  echo "[$(ts)] WARN: tcp-keepalive-patch not loaded in gateway" >> "$LOG"
fi

sudo systemctl restart openclaw-gateway
sleep 12

# Verify TG connections have keepalive
TG_CONNS=$(ss -tnop 2>/dev/null | grep "149.154\|api.telegram" | grep -c "keepalive" || echo "0")
echo "[$(ts)] FIX-OK: Gateway restarted, TG keepalive connections: $TG_CONNS" >> "$LOG"
