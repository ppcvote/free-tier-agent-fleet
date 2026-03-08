#!/usr/bin/env bash
# ============================================================================
# health-monitor.sh -- External Endpoint & Gateway Health Monitor
# ============================================================================
# Checks external endpoints (websites, APIs) and local gateway health.
# Sends Telegram alert ONLY when something is down.
# Writes HEALTH-STATUS.md to all agent workspaces.
#
# Features:
#   - Configurable endpoint list (URLs + expected status codes)
#   - Local gateway health check (loopback)
#   - TG alert only on failure (no spam when everything is OK)
#   - Writes HEALTH-STATUS.md with full status table
#   - Supports custom timeout per endpoint
#
# Cost: 0 (pure HTTP health checks + TG)
# Schedule: hourly recommended (e.g. every hour at :30)
# ============================================================================

set -euo pipefail

OPENCLAW_HOME="${OPENCLAW_HOME:-$HOME/.openclaw}"
GATEWAY_PORT="${GATEWAY_PORT:-18789}"
TG_BOT_TOKEN="${TG_BOT_TOKEN:-}"
TG_CHAT_ID="${TG_CHAT_ID:-}"
CHECK_TIMEOUT=15

# --- Configurable Endpoints ---
# Format: "name|url|expected_http_code"
ENDPOINTS=(
  "UltraLab Website|https://ultralab.tw|200"
  "UltraProbe Page|https://ultralab.tw/probe|200"
  "Ultra Advisor|https://www.ultra-advisor.tw|200"
  "MindThread|https://mind-threads.vercel.app|200"
  "Moltbook API|https://www.moltbook.com/api/posts?limit=1|200"
  "Local Gateway|http://127.0.0.1:${GATEWAY_PORT}/health|200"
)

# Agent workspaces to write HEALTH-STATUS.md
WORKSPACES=(
  "${OPENCLAW_HOME}/workspaces/main"
  "${OPENCLAW_HOME}/workspaces/mindthread"
  "${OPENCLAW_HOME}/workspaces/probe"
  "${OPENCLAW_HOME}/workspaces/advisor"
)

# --- Logging ---
log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
warn() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] WARN: $*" >&2; }

# --- Telegram ---
send_tg_alert() {
  local message="$1"
  if [ -z "$TG_BOT_TOKEN" ] || [ -z "$TG_CHAT_ID" ]; then
    warn "TG_BOT_TOKEN or TG_CHAT_ID not set, skipping alert"
    return
  fi
  curl -sf --max-time 10 \
    -X POST \
    -H "Content-Type: application/json" \
    -d "$(jq -n --arg chat "$TG_CHAT_ID" --arg text "$message" '{chat_id: $chat, text: $text, parse_mode: "Markdown"}')" \
    "https://api.telegram.org/bot${TG_BOT_TOKEN}/sendMessage" > /dev/null 2>&1 || warn "Failed to send TG alert"
}

# --- Health Check ---
check_endpoint() {
  local name="$1"
  local url="$2"
  local expected="$3"

  local start_ms
  start_ms=$(date +%s%N 2>/dev/null || echo "0")

  local http_code
  http_code=$(curl -sf --max-time "$CHECK_TIMEOUT" -o /dev/null -w "%{http_code}" "$url" 2>/dev/null || echo "000")

  local end_ms
  end_ms=$(date +%s%N 2>/dev/null || echo "0")

  local latency_ms=0
  if [ "$start_ms" != "0" ] && [ "$end_ms" != "0" ]; then
    latency_ms=$(( (end_ms - start_ms) / 1000000 ))
  fi

  local status="UP"
  if [ "$http_code" != "$expected" ]; then
    status="DOWN"
  fi

  echo "${name}|${url}|${expected}|${http_code}|${status}|${latency_ms}ms"
}

# --- Main ---
log "Health monitor starting..."
log "Checking ${#ENDPOINTS[@]} endpoints..."

results=()
failures=()

for endpoint in "${ENDPOINTS[@]}"; do
  IFS='|' read -r name url expected <<< "$endpoint"
  log "Checking: ${name} (${url})"

  result=$(check_endpoint "$name" "$url" "$expected")
  results+=("$result")

  # Check if this endpoint is down
  status=$(echo "$result" | cut -d'|' -f5)
  if [ "$status" = "DOWN" ]; then
    actual_code=$(echo "$result" | cut -d'|' -f4)
    failures+=("${name}: expected ${expected}, got ${actual_code}")
    warn "${name} is DOWN (expected ${expected}, got ${actual_code})"
  else
    latency=$(echo "$result" | cut -d'|' -f6)
    log "${name}: UP (${latency})"
  fi
done

# --- Generate HEALTH-STATUS.md ---
now=$(date -Iseconds)
total=${#ENDPOINTS[@]}
down_count=${#failures[@]}
up_count=$((total - down_count))

report="# HEALTH-STATUS
> Auto-generated: ${now}

## Summary
- Total endpoints: ${total}
- Up: ${up_count}
- Down: **${down_count}**

## Endpoint Status

| Endpoint | Status | HTTP Code | Latency |
|----------|--------|-----------|---------|"

for result in "${results[@]}"; do
  IFS='|' read -r name url expected actual status latency <<< "$result"
  status_badge="UP"
  if [ "$status" = "DOWN" ]; then
    status_badge="**DOWN**"
  fi
  report="${report}
| ${name} | ${status_badge} | ${actual} (expect ${expected}) | ${latency} |"
done

if [ ${#failures[@]} -gt 0 ]; then
  report="${report}

## Failures
"
  for failure in "${failures[@]}"; do
    report="${report}
- ${failure}"
  done
fi

report="${report}

---
*Last checked: ${now}*"

# Write to all workspaces
written=0
for ws in "${WORKSPACES[@]}"; do
  if [ -d "$ws" ]; then
    echo "$report" > "${ws}/HEALTH-STATUS.md"
    written=$((written + 1))
  fi
done
log "Wrote HEALTH-STATUS.md to ${written} workspace(s)"

# --- Send TG alert if any endpoint is down ---
if [ ${#failures[@]} -gt 0 ]; then
  alert_msg="*Health Alert*: ${down_count} endpoint(s) DOWN

"
  for failure in "${failures[@]}"; do
    alert_msg="${alert_msg}- ${failure}
"
  done
  alert_msg="${alert_msg}
_Checked: ${now}_"

  send_tg_alert "$alert_msg"
  log "TG alert sent for ${down_count} failure(s)"
else
  log "All ${total} endpoints healthy, no alert needed"
fi

log "=== Health monitor complete. ${up_count}/${total} endpoints UP ==="
