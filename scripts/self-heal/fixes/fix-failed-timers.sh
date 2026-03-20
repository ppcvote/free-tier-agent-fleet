#!/bin/bash
# fix-failed-timers.sh — reset failed systemd timer services
set -euo pipefail
LOG="$HOME/.openclaw/logs/self-heal.log"
ts() { date "+%Y-%m-%d %H:%M:%S"; }

FIXED=0
for timer in $(systemctl --user list-timers --all 2>/dev/null | grep 'openclaw-' | awk '{print $NF}' | sed 's/\.timer//'); do
  SVC="${timer}.service"
  RESULT=$(systemctl --user show "$SVC" --property=Result 2>/dev/null | cut -d= -f2)
  if [ "$RESULT" = "exit-code" ] || [ "$RESULT" = "failed" ]; then
    systemctl --user reset-failed "$SVC" 2>/dev/null
    echo "[$(ts)] FIX: Reset failed service $SVC" >> "$LOG"
    FIXED=$((FIXED + 1))
  fi
done

if [ "$FIXED" -gt 0 ]; then
  echo "[$(ts)] FIX-OK: Reset $FIXED failed timer services" >> "$LOG"
else
  echo "[$(ts)] FIX: No failed timers found" >> "$LOG"
fi
