#!/bin/bash
# fix-gemini-ratelimit.sh — pause Gemini-dependent cron jobs for 1 hour
# When Gemini 429s detected, temporarily disable heavy cron jobs
set -euo pipefail
LOG="$HOME/.openclaw/logs/self-heal.log"
ts() { date "+%Y-%m-%d %H:%M:%S"; }

LOCKFILE="$HOME/.openclaw/data/gemini-cooldown.lock"

# Create cooldown lock (1 hour)
echo "$(date -d '+1 hour' '+%Y-%m-%d %H:%M:%S')" > "$LOCKFILE"
echo "[$(ts)] FIX: Gemini rate limit — cooldown lock set for 1 hour" >> "$LOG"
echo "[$(ts)] FIX: Heavy cron jobs will check this lock before calling Gemini" >> "$LOG"
echo "[$(ts)] FIX-OK: Cooldown active until $(cat "$LOCKFILE")" >> "$LOG"
