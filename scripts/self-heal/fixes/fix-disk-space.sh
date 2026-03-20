#!/bin/bash
# fix-disk-space.sh — clean up logs and temp files when disk is full
set -euo pipefail
LOG="$HOME/.openclaw/logs/self-heal.log"
ts() { date "+%Y-%m-%d %H:%M:%S"; }

echo "[$(ts)] FIX: Cleaning disk space..." >> "$LOG"

# Trim all log files to last 200 lines
for f in "$HOME"/.openclaw/logs/*.log; do
  [ -f "$f" ] || continue
  tail -200 "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done

# Clean old Ollama temp files
rm -rf /tmp/ollama* 2>/dev/null || true

# Clean old OpenClaw logs
find /tmp/openclaw/ -name "*.log" -mtime +7 -delete 2>/dev/null || true

# Clean journal
sudo journalctl --vacuum-time=3d 2>/dev/null || true

AVAIL=$(df -h /home | awk 'NR==2{print $4}')
echo "[$(ts)] FIX-OK: Disk cleanup done, available: $AVAIL" >> "$LOG"
