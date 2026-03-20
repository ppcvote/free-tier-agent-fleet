#!/bin/bash
# predictive-ops.sh — Predict failures before they happen
#
# Analyzes trends in system metrics to detect anomalies BEFORE outages.
# Called from self-heal.sh as an additional check layer.
#
# Signals:
# - Response time creep (TG, Ollama, Gateway)
# - Disk usage trend (will fill in N days?)
# - Error rate acceleration
# - Memory pressure
# - Gemini quota burn rate
set -uo pipefail

DATA="$HOME/.openclaw/data"
LOG="$HOME/.openclaw/logs/self-heal.log"
METRICS_FILE="$DATA/predictive-metrics.json"
PREDICTIONS=()

ts() { date "+%Y-%m-%d %H:%M:%S"; }
log() { echo "[$(ts)] PREDICT: $*" >> "$LOG"; }

# ─── Collect current metrics ───

OLLAMA_URL="http://127.0.0.1:11434"

# Ollama response time (ping test)
OLLAMA_MS=$(curl -sf -o /dev/null -w "%{time_total}" --max-time 10 \
  "$OLLAMA_URL/api/tags" 2>/dev/null | awk '{printf "%.0f", $1*1000}')
OLLAMA_MS=${OLLAMA_MS:-9999}


# Gateway response time
GW_MS=$(curl -sf -o /dev/null -w "%{time_total}" --max-time 10 \
  "http://127.0.0.1:18789/__openclaw__/canvas/" 2>/dev/null | awk '{printf "%.0f", $1*1000}')
GW_MS=${GW_MS:-9999}

# Disk usage %
DISK_PCT=$(df /home 2>/dev/null | awk 'NR==2{gsub(/%/,""); print $5}')
DISK_PCT=${DISK_PCT:-0}

# Memory usage %
MEM_PCT=$(free 2>/dev/null | awk '/Mem:/{printf "%.0f", $3/$2*100}')
MEM_PCT=${MEM_PCT:-0}

# Error count in last hour
HOUR_AGO=$(date -d '1 hour ago' '+%Y-%m-%d %H:%M' 2>/dev/null || date '+%Y-%m-%d %H:%M')
ERROR_1H=$(grep -c "ERROR\|FAIL\|429" "$HOME/.openclaw/logs/"*.log 2>/dev/null | \
  awk -F: '{s+=$2}END{print s+0}')

# Gemini 429 count today
TODAY=$(date +%Y-%m-%d)
GEMINI_429_TODAY=$(grep -c "429\|RESOURCE_EXHAUSTED" "$HOME/.openclaw/logs/"*.log 2>/dev/null | \
  awk -F: '{s+=$2}END{print s+0}')

NOW_EPOCH=$(date +%s)

# ─── Load historical metrics ───

HISTORY=$(cat "$METRICS_FILE" 2>/dev/null || echo '{"samples":[]}')
SAMPLES=$(echo "$HISTORY" | node -e "
  try{const h=JSON.parse(require('fs').readFileSync('/dev/stdin','utf8'));
  console.log(JSON.stringify(h.samples||[]))}catch{console.log('[]')}" 2>/dev/null)

# ─── Append current sample ───

NEW_SAMPLE="{\"ts\":$NOW_EPOCH,\"ollama_ms\":$OLLAMA_MS,\"gw_ms\":$GW_MS,\"disk_pct\":$DISK_PCT,\"mem_pct\":$MEM_PCT,\"errors_1h\":$ERROR_1H,\"gemini_429\":$GEMINI_429_TODAY}"

# Keep last 144 samples (24h at 10min intervals)
node -e "
  const fs=require('fs');
  let samples=JSON.parse('$SAMPLES');
  samples.push($NEW_SAMPLE);
  if(samples.length>144) samples=samples.slice(-144);
  fs.writeFileSync('$METRICS_FILE',JSON.stringify({samples,lastUpdate:$NOW_EPOCH},null,2));
" 2>/dev/null

# ─── Analyze trends ───

ANALYSIS=$(node -e "
  const samples=JSON.parse('$SAMPLES');
  samples.push($NEW_SAMPLE);
  if(samples.length<6){console.log('{}');process.exit(0)}

  const recent=samples.slice(-6); // last hour
  const older=samples.slice(-12,-6); // hour before that

  function avg(arr,key){return arr.reduce((s,x)=>s+(x[key]||0),0)/arr.length}
  function trend(recent,older,key){
    const r=avg(recent,key);
    const o=avg(older,key);
    if(o===0) return {val:r,delta:0,pct:0};
    return {val:r,delta:r-o,pct:((r-o)/o*100)};
  }

  const t={
    ollama_ms:trend(recent,older,'ollama_ms'),
    gw_ms:trend(recent,older,'gw_ms'),
    disk_pct:trend(recent,older,'disk_pct'),
    mem_pct:trend(recent,older,'mem_pct'),
    errors_1h:trend(recent,older,'errors_1h'),
    gemini_429:trend(recent,older,'gemini_429'),
  };

  const predictions=[];

  // Ollama slowing down (>50% slower than previous hour)
  if(t.ollama_ms.pct>50 && t.ollama_ms.val>500)
    predictions.push('ollama-degrading: response time +'+t.ollama_ms.pct.toFixed(0)+'% ('+t.ollama_ms.val.toFixed(0)+'ms)');

  // Gateway slowing
  if(t.gw_ms.pct>50 && t.gw_ms.val>1000)
    predictions.push('gateway-degrading: response time +'+t.gw_ms.pct.toFixed(0)+'% ('+t.gw_ms.val.toFixed(0)+'ms)');

  // Disk filling up (project when it'll hit 95%)
  if(t.disk_pct.delta>0 && t.disk_pct.val>80){
    const hoursToFull=(95-t.disk_pct.val)/(t.disk_pct.delta)*1;
    if(hoursToFull<24) predictions.push('disk-filling: will hit 95% in ~'+hoursToFull.toFixed(0)+'h');
  }

  // Memory pressure
  if(t.mem_pct.val>85)
    predictions.push('memory-pressure: '+t.mem_pct.val.toFixed(0)+'% used');

  // Error rate accelerating
  if(t.errors_1h.delta>5)
    predictions.push('error-spike: +'+t.errors_1h.delta.toFixed(0)+' errors vs previous hour');

  // Gemini quota burn
  if(t.gemini_429.val>20)
    predictions.push('gemini-quota-risk: '+t.gemini_429.val.toFixed(0)+' 429s today');

  console.log(JSON.stringify(predictions));
" 2>/dev/null)

# ─── Act on predictions ───

PRED_COUNT=$(echo "$ANALYSIS" | node -e "
  try{console.log(JSON.parse(require('fs').readFileSync('/dev/stdin','utf8')).length)}catch{console.log(0)}" 2>/dev/null)

if echo "${PRED_COUNT:-0}" | grep -qP "^[1-9]\d*$"; then
  echo "$ANALYSIS" | node -e "
    const preds=JSON.parse(require('fs').readFileSync('/dev/stdin','utf8'));
    preds.forEach(p=>console.log('PREDICTION: '+p));
  " 2>/dev/null >> "$LOG"

  # Output predictions for self-heal.sh to pick up
  echo "$ANALYSIS" > "$DATA/active-predictions.json"
else
  log "All metrics nominal"
  echo "[]" > "$DATA/active-predictions.json"
fi
