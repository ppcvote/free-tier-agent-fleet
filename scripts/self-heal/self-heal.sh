#!/bin/bash
# self-heal.sh — 3-tier autonomous healing system
# Layer 1: Detect + auto-fix with pre-written scripts
# Layer 2: Gemini diagnosis for unknown issues
# Layer 3: TG alert to human (last resort)
#
# Runs every 10 min via ollama-health.timer (replaces ollama-health-check.sh)
set -uo pipefail

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FIXES_DIR="$SCRIPTS_DIR/fixes"
LOG="$HOME/.openclaw/logs/self-heal.log"
STATE_FILE="$HOME/.openclaw/data/self-heal-state.json"
mkdir -p "$(dirname "$LOG")" "$HOME/.openclaw/data"

ts() { date "+%Y-%m-%d %H:%M:%S"; }
log() { echo "[$(ts)] $*" >> "$LOG"; }

# TG credentials
TG_TOKEN=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$HOME/.openclaw/openclaw.json','utf8')).channels.telegram.accounts.default.botToken)" 2>/dev/null) || true
BOSS_CHAT_ID=$(cat "$HOME/.openclaw/boss_chat_id" 2>/dev/null | tr -d '[:space:]') || true

send_tg() {
  local msg="$1"
  [ -z "$TG_TOKEN" ] || [ -z "$BOSS_CHAT_ID" ] && return 1
  curl -sf --max-time 10 -X POST "https://api.telegram.org/bot$TG_TOKEN/sendMessage" \
    -H "Content-Type: application/json" \
    -d "$(node -e "console.log(JSON.stringify({chat_id:'$BOSS_CHAT_ID',text:process.argv[1],parse_mode:'Markdown'}))" "$msg")" \
    > /dev/null 2>&1
}

# Track issues to avoid alert spam (max 1 TG per issue per hour)
should_alert() {
  local key="$1"
  local now=$(date +%s)
  local last=0
  if [ -f "$STATE_FILE" ]; then
    last=$(node -e "try{const s=JSON.parse(require('fs').readFileSync('$STATE_FILE','utf8'));console.log(s['$key']||0)}catch{console.log(0)}" 2>/dev/null)
  fi
  local diff=$((now - last))
  if [ "$diff" -gt 3600 ]; then
    # Update state
    node -e "
      const fs=require('fs');
      let s={};try{s=JSON.parse(fs.readFileSync('$STATE_FILE','utf8'))}catch{}
      s['$key']=$now;
      fs.writeFileSync('$STATE_FILE',JSON.stringify(s));
    " 2>/dev/null
    return 0
  fi
  return 1
}

# ─── LAYER 1: DETECT + AUTO-FIX ───

PROBLEMS=()
FIXES_ATTEMPTED=()
FIXES_OK=()
FIXES_FAIL=()

# Check 1: Ollama alive
OLLAMA_HTTP=$(curl -s -o /dev/null -w "%{http_code}" --connect-timeout 5 http://127.0.0.1:11434/api/tags 2>/dev/null)
if [ "$OLLAMA_HTTP" != "200" ]; then
  PROBLEMS+=("ollama-down")
  log "DETECT: Ollama down (HTTP $OLLAMA_HTTP)"
  FIXES_ATTEMPTED+=("fix-ollama")
  if bash "$FIXES_DIR/fix-ollama.sh" 2>>"$LOG"; then
    FIXES_OK+=("fix-ollama")
  else
    FIXES_FAIL+=("fix-ollama")
  fi
fi

# Check 2: Gateway alive
GW_HTTP=$(curl -s -o /dev/null -w "%{http_code}" --connect-timeout 5 http://127.0.0.1:18789/__openclaw__/canvas/ 2>/dev/null)
if [ "$GW_HTTP" != "200" ]; then
  PROBLEMS+=("gateway-down")
  log "DETECT: Gateway down (HTTP $GW_HTTP)"
  FIXES_ATTEMPTED+=("fix-gateway")
  if bash "$FIXES_DIR/fix-gateway.sh" 2>>"$LOG"; then
    FIXES_OK+=("fix-gateway")
  else
    FIXES_FAIL+=("fix-gateway")
  fi
fi

# Check 3: TG polling stall (check if last TG activity > 5 min ago)
if [ "$GW_HTTP" = "200" ]; then
  LAST_TG=$(journalctl -u openclaw-gateway -n 200 --no-pager 2>/dev/null | grep -i "telegram\|getUpdates" | tail -1 | grep -oP '\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}' || echo "")
  if [ -n "$LAST_TG" ]; then
    LAST_TG_EPOCH=$(date -d "$LAST_TG" +%s 2>/dev/null || echo 0)
    NOW_EPOCH=$(date +%s)
    TG_AGE=$(( NOW_EPOCH - LAST_TG_EPOCH ))
    if [ "$TG_AGE" -gt 600 ]; then
      PROBLEMS+=("tg-stall")
      log "DETECT: TG polling stall (last activity ${TG_AGE}s ago)"
      FIXES_ATTEMPTED+=("fix-tg-polling")
      if bash "$FIXES_DIR/fix-tg-polling.sh" 2>>"$LOG"; then
        FIXES_OK+=("fix-tg-polling")
      else
        FIXES_FAIL+=("fix-tg-polling")
      fi
    fi
  fi
fi

# Check 4: Failed systemd timers
FAILED_COUNT=$(systemctl --user list-units --state=failed 2>/dev/null | grep -c 'openclaw-' || echo "0")
if [ "$FAILED_COUNT" -gt 0 ]; then
  PROBLEMS+=("failed-timers-$FAILED_COUNT")
  log "DETECT: $FAILED_COUNT failed timer services"
  FIXES_ATTEMPTED+=("fix-failed-timers")
  bash "$FIXES_DIR/fix-failed-timers.sh" 2>>"$LOG"
  FIXES_OK+=("fix-failed-timers")
fi

# Check 5: Disk space (< 1GB free)
AVAIL_KB=$(df /home 2>/dev/null | awk 'NR==2{print $4}')
if [ -n "$AVAIL_KB" ] && [ "$AVAIL_KB" -lt 1048576 ]; then
  PROBLEMS+=("disk-low")
  log "DETECT: Disk space low (${AVAIL_KB}KB free)"
  FIXES_ATTEMPTED+=("fix-disk-space")
  if bash "$FIXES_DIR/fix-disk-space.sh" 2>>"$LOG"; then
    FIXES_OK+=("fix-disk-space")
  else
    FIXES_FAIL+=("fix-disk-space")
  fi
fi

# Check 6: Gemini rate limit (check recent logs)
GEMINI_429=$(grep -c "429\|rate.limit\|RESOURCE_EXHAUSTED" "$HOME/.openclaw/logs/"*.log 2>/dev/null | awk -F: '{s+=$2}END{print s}')
if [ "${GEMINI_429:-0}" -gt 5 ]; then
  COOLDOWN_FILE="$HOME/.openclaw/data/gemini-cooldown.lock"
  if [ ! -f "$COOLDOWN_FILE" ] || [ "$(cat "$COOLDOWN_FILE")" \< "$(date '+%Y-%m-%d %H:%M:%S')" ]; then
    PROBLEMS+=("gemini-ratelimit")
    log "DETECT: Gemini rate limiting ($GEMINI_429 recent 429s)"
    FIXES_ATTEMPTED+=("fix-gemini-ratelimit")
    bash "$FIXES_DIR/fix-gemini-ratelimit.sh" 2>>"$LOG"
    FIXES_OK+=("fix-gemini-ratelimit")
  fi
fi

# ─── RESULTS ───

PROB_COUNT=${#PROBLEMS[@]}
FIX_OK_COUNT=${#FIXES_OK[@]}
FIX_FAIL_COUNT=${#FIXES_FAIL[@]}

if [ "$PROB_COUNT" -eq 0 ]; then
  log "SENTINEL: All clear ✓"
  # Trim log to last 500 lines
  tail -500 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG" 2>/dev/null
  exit 0
fi

log "SENTINEL: $PROB_COUNT issues, $FIX_OK_COUNT auto-fixed, $FIX_FAIL_COUNT failed"

# ─── LAYER 2: GEMINI DIAGNOSIS (if auto-fix failed) ───

if [ "$FIX_FAIL_COUNT" -gt 0 ]; then
  log "ESCALATE: Layer 2 — asking Gemini for diagnosis"

  # Collect diagnostic context
  DIAG_CONTEXT=$(cat <<DIAGEOF
## Failed Auto-Fixes
$(printf '%s\n' "${FIXES_FAIL[@]}")

## Recent Errors (last 50 lines)
$(tail -50 "$LOG" 2>/dev/null)

## System Status
$(systemctl --user status openclaw-gateway --no-pager 2>/dev/null | head -15)
$(curl -s http://127.0.0.1:11434/api/tags 2>/dev/null | head -5)
Disk: $(df -h /home 2>/dev/null | tail -1)
Memory: $(free -h 2>/dev/null | grep Mem)

## What fixes were attempted
$(printf '%s\n' "${FIXES_ATTEMPTED[@]}")
DIAGEOF
)

  # Ask Gemini (free tier, 2.5 Flash)
  GEMINI_KEY=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$HOME/.openclaw/openclaw.json','utf8')).providers.google.apiKey)" 2>/dev/null) || true

  if [ -n "$GEMINI_KEY" ]; then
    GEMINI_RESPONSE=$(curl -sf --max-time 30 \
      "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=$GEMINI_KEY" \
      -H "Content-Type: application/json" \
      -d "$(node -e "
        const ctx = require('fs').readFileSync('/dev/stdin','utf8');
        console.log(JSON.stringify({
          contents:[{parts:[{text:'You are a DevOps diagnostic AI. Analyze this system health report and suggest ONE specific fix command (bash one-liner). Be concise.\n\n'+ctx}]}],
          generationConfig:{maxOutputTokens:200,temperature:0.1}
        }));
      " <<< "$DIAG_CONTEXT")" 2>/dev/null | node -e "
        try{const r=JSON.parse(require('fs').readFileSync('/dev/stdin','utf8'));
        console.log(r.candidates[0].content.parts[0].text)}catch{console.log('(no response)')}" 2>/dev/null)

    log "GEMINI: $GEMINI_RESPONSE"
  else
    GEMINI_RESPONSE="(no API key)"
    log "GEMINI: No API key available"
  fi

  # ─── LAYER 3: TG ALERT TO HUMAN ───

  ALERT_MSG="🚨 *Fleet Self-Heal Alert*

*Issues:* $(printf '%s, ' "${PROBLEMS[@]}")
*Auto-fix tried:* $(printf '%s, ' "${FIXES_ATTEMPTED[@]}")
*Failed:* $(printf '%s, ' "${FIXES_FAIL[@]}")

*Gemini says:*
$GEMINI_RESPONSE

_Auto-heal could not fully resolve. Manual check needed._"

  if should_alert "heal-$(printf '%s' "${PROBLEMS[@]}" | md5sum | cut -c1-8)"; then
    send_tg "$ALERT_MSG"
    log "TG: Alert sent to Boss"
  else
    log "TG: Alert suppressed (already sent within 1 hour)"
  fi

elif [ "$FIX_OK_COUNT" -gt 0 ]; then
  # All fixes succeeded — send brief FYI (max once per hour per issue)
  FYI_MSG="🔧 *Fleet Self-Healed*

*Fixed:* $(printf '%s, ' "${FIXES_OK[@]}")
_No action needed._"

  if should_alert "healed-$(printf '%s' "${PROBLEMS[@]}" | md5sum | cut -c1-8)"; then
    send_tg "$FYI_MSG"
    log "TG: Self-heal FYI sent"
  fi
fi


# --- PREDICTIVE OPS: Collect metrics + detect anomaly trends ---
bash "$SCRIPTS_DIR/predictive-ops.sh" 2>>"$LOG" || true

# Trim log
tail -500 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG" 2>/dev/null
