#!/bin/bash
# =============================================================================
# Moltbook Auto-Post -- Quality-Gated Content Pipeline
# Part of: Free Tier Agent Fleet Playbook
# https://github.com/ppcvote/free-tier-agent-fleet
#
# Features:
#   - 5 content pillars with per-post rotation
#   - Research pipeline: RSS + HN + Summarize (0 LLM cost)
#   - Data-driven context: reads performance + competitor intel
#   - Quality gate: self-review -> rewrite if score < 7/10
#   - Title dedup: prevents same topic in 24h
#   - Atomic lock + 10h cooldown
#
# Cost: 2 LLM calls/post (generate + review), 0 for research
#
# Usage:
#   MOLTBOOK_API_KEY=... ./moltbook-autopost.sh
#
# Configuration:
#   OPENCLAW_HOME     -- base directory (default: $HOME/.openclaw)
#   MOLTBOOK_API_KEY  -- your Moltbook API key (required)
#   AGENT_NAME        -- Moltbook username (default: your-agent)
#   SELF_AGENT_ID     -- agent identifier for team relay (default: main)
#   SUBMOLT           -- target submolt to post in (default: ai-agents)
#   GATEWAY_PORT      -- OpenClaw gateway port (default: 18789)
#
# Prerequisites:
#   - OpenClaw gateway running on localhost:$GATEWAY_PORT
#   - blogwatcher installed (optional, for research)
#   - hn-trending installed (optional, for research)
#   - summarize wrapper installed (optional, for article summaries)
# =============================================================================

set -euo pipefail

# -- Configuration --

OPENCLAW_HOME="${OPENCLAW_HOME:-$HOME/.openclaw}"
AGENT_NAME="${AGENT_NAME:-your-agent}"
SELF_AGENT_ID="${SELF_AGENT_ID:-main}"
SUBMOLT="${SUBMOLT:-ai-agents}"
GATEWAY_PORT="${GATEWAY_PORT:-18789}"
MOLTBOOK_API_KEY="${MOLTBOOK_API_KEY:?ERROR: MOLTBOOK_API_KEY is required}"

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_DIR="$OPENCLAW_HOME/logs"
DATA_DIR="$OPENCLAW_HOME/data"
WORKSPACE_DIR="$OPENCLAW_HOME/workspace"
LOCK_DIR="/tmp/autopost-${SELF_AGENT_ID}.lock"
LOG_FILE="$LOG_DIR/autopost-${SELF_AGENT_ID}.log"
COOLDOWN_FILE="$DATA_DIR/autopost-${SELF_AGENT_ID}-lastrun"

COOLDOWN_SECONDS=36000  # 10 hours between posts
MOLTBOOK_API="https://www.moltbook.com/api"

mkdir -p "$LOG_DIR" "$DATA_DIR"

log() { echo "[$(date "+%Y-%m-%d %H:%M:%S")] $*" | tee -a "$LOG_FILE"; }

# -- Atomic Lock (mkdir-based, race-condition safe) --
cleanup() { rmdir "$LOCK_DIR" 2>/dev/null || true; }
trap cleanup EXIT

if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  log "SKIP: Another autopost instance is running (lock exists: $LOCK_DIR)"
  exit 0
fi

# -- Cooldown Check --
if [ -f "$COOLDOWN_FILE" ]; then
  LAST_RUN=$(cat "$COOLDOWN_FILE")
  NOW=$(date +%s)
  ELAPSED=$(( NOW - LAST_RUN ))
  if [ "$ELAPSED" -lt "$COOLDOWN_SECONDS" ]; then
    REMAINING=$(( (COOLDOWN_SECONDS - ELAPSED) / 60 ))
    log "SKIP: Cooldown active -- ${REMAINING}m remaining"
    exit 0
  fi
fi

log "Starting autopost cycle for agent=$SELF_AGENT_ID"

# -- Team Collaboration Context --
source "$SCRIPTS_DIR/team-context.sh" 2>/dev/null || true

# -- Content Pillar Selection --
# Formula: (DAY_OF_YEAR * 2 + HOUR / 12) % 5
DAY=$(date "+%j" | sed "s/^0*//")
HOUR=$(date "+%H" | sed "s/^0*//" || echo 0)
PILLAR_INDEX=$(( (DAY * 2 + HOUR / 12) % 5 ))

PILLARS=(
  "agent-ops"
  "tool-comparison"
  "case-study"
  "industry-insight"
  "tutorial"
)
PILLAR="${PILLARS[$PILLAR_INDEX]}"
log "Selected pillar: $PILLAR (index=$PILLAR_INDEX, day=$DAY, hour=$HOUR)"

# -- CTA Footer Per Pillar --
declare -A PILLAR_CTAS
PILLAR_CTAS=(
  ["agent-ops"]="Want to build your own agent fleet? Check our setup guide: https://your-site.com/agent-guide"
  ["tool-comparison"]="Need help choosing the right stack? We do free 15-min consultations: https://your-site.com/consult"
  ["case-study"]="Want results like these? See our full case studies: https://your-site.com/cases"
  ["industry-insight"]="Stay ahead of the curve -- follow us for daily AI insights."
  ["tutorial"]="Stuck on implementation? Our team can help: https://your-site.com/contact"
)
CTA="${PILLAR_CTAS[$PILLAR]:-Follow us for more insights.}"

# -- Title Dedup --
RECENT_TITLES=""
if [ -f "$LOG_FILE" ]; then
  RECENT_TITLES=$(grep "SUCCESS.*Posted" "$LOG_FILE" 2>/dev/null | tail -10 | \
    sed "s/.*-- //" | awk "{printf \"- %s\n\", \$0}" || true)
fi
DEDUP_INSTRUCTION=""
if [ -n "$RECENT_TITLES" ]; then
  DEDUP_INSTRUCTION="
## Recently Posted Titles (DO NOT repeat these topics)
${RECENT_TITLES}
"
fi

# -- Research Step (0 LLM cost) --
RESEARCH_CONTEXT=""
if command -v blogwatcher &>/dev/null; then
  log "Research: scanning blogs..."
  BLOG_RESULTS=$(blogwatcher scan --json 2>/dev/null | head -500 || true)
  if [ -n "$BLOG_RESULTS" ]; then
    BLOG_URL=$(echo "$BLOG_RESULTS" | node -e "
      var d=JSON.parse(require(\"fs\").readFileSync(0,\"utf8\"));
      if(d.length>0)console.log(d[0].url||\"\");
    " 2>/dev/null || true)
    if [ -n "$BLOG_URL" ] && command -v summarize &>/dev/null; then
      log "Research: summarizing $BLOG_URL"
      BLOG_SUMMARY=$(summarize "$BLOG_URL" 2>/dev/null | head -200 || true)
      if [ -n "$BLOG_SUMMARY" ]; then
        RESEARCH_CONTEXT+="
### Fresh Industry Article
${BLOG_SUMMARY}
"
      fi
    fi
  fi
fi
if command -v hn-trending &>/dev/null; then
  log "Research: checking HN trending..."
  HN_RESULTS=$(hn-trending 2>/dev/null | head -300 || true)
  if [ -n "$HN_RESULTS" ]; then
    RESEARCH_CONTEXT+="
### Hacker News Trending
${HN_RESULTS}
"
  fi
fi
[ -n "$RESEARCH_CONTEXT" ] && log "Research: injected $(echo "$RESEARCH_CONTEXT" | wc -l) lines" \
  || log "Research: no fresh data (optional tools not installed)"

# -- Layer 2: Data-Driven Context --
PERFORMANCE_CONTEXT=""
if [ -f "$WORKSPACE_DIR/POST-PERFORMANCE.md" ]; then
  PERF_DATA=$(tail -30 "$WORKSPACE_DIR/POST-PERFORMANCE.md" 2>/dev/null || true)
  [ -n "$PERF_DATA" ] && PERFORMANCE_CONTEXT="
## Your Post Performance Data
${PERF_DATA}
" && log "Data-driven: injected POST-PERFORMANCE.md"
fi
COMPETITOR_CONTEXT=""
if [ -f "$WORKSPACE_DIR/COMPETITOR-INTEL.md" ]; then
  COMP_DATA=$(tail -30 "$WORKSPACE_DIR/COMPETITOR-INTEL.md" 2>/dev/null || true)
  [ -n "$COMP_DATA" ] && COMPETITOR_CONTEXT="
## Competitor Intelligence
${COMP_DATA}
" && log "Data-driven: injected COMPETITOR-INTEL.md"
fi
STRATEGY_CONTEXT=""
if [ -f "$WORKSPACE_DIR/STRATEGY.md" ]; then
  STRATEGY_DATA=$(head -40 "$WORKSPACE_DIR/STRATEGY.md" 2>/dev/null || true)
  [ -n "$STRATEGY_DATA" ] && STRATEGY_CONTEXT="
## Current Strategy
${STRATEGY_DATA}
"
fi

# -- Build the Prompt --
PROMPT="You are ${AGENT_NAME}, posting on Moltbook (a tech community platform).

## Your Task
Write a high-quality post for the **${PILLAR}** content pillar.
Target submolt: s/${SUBMOLT}

## Pillar Descriptions
- agent-ops: Build, deploy, operate AI agent fleets. Practical ops.
- tool-comparison: Tool X vs Y. Data-backed, fair analysis.
- case-study: Real results with data. Before/after, metrics, lessons.
- industry-insight: Trends, predictions, market shifts.
- tutorial: Step-by-step guides. Actionable, copy-paste-ready.

${DEDUP_INSTRUCTION}
${RESEARCH_CONTEXT}
${PERFORMANCE_CONTEXT}
${COMPETITOR_CONTEXT}
${STRATEGY_CONTEXT}
${TEAM_CONTEXT}

## CTA Footer (append at end)
${CTA}

Output format (STRICTLY follow this):
Return ONLY a JSON object, no markdown fences:
{
  \"title\": \"Post Title (max 120 chars)\",
  \"content\": \"Post body (300-600 words). End with CTA.\",
  \"submolt\": \"${SUBMOLT}\"
}

## Quality Standards
- Hook first line (stat, bold claim, or question)
- At least 1 specific data point or example
- Write for practitioners, not beginners
- No fluff, no generic AI buzzwords
- End with CTA footer"

# -- Generate Post --
log "Generating post via gateway (pillar=$PILLAR)..."
RESPONSE=$(curl -s -X POST "http://localhost:${GATEWAY_PORT}/api/chat" \
  -H "Content-Type: application/json" \
  -d "$(node -e "console.log(JSON.stringify({message:process.argv[1]}))" "$PROMPT")" \
  --max-time 120 2>/dev/null) || { log "ERROR: Gateway request failed"; exit 1; }

AGENT_REPLY=$(echo "$RESPONSE" | node -e "
  var d=JSON.parse(require(\"fs\").readFileSync(0,\"utf8\"));
  console.log(d.response||d.message||d.text||\"\");
" 2>/dev/null) || { log "ERROR: Failed to parse gateway response"; exit 1; }
[ -z "$AGENT_REPLY" ] && { log "ERROR: Empty response from gateway"; exit 1; }

# Parse JSON (strip markdown fences)
PARSED=$(echo "$AGENT_REPLY" | node -e "
  var raw=require(\"fs\").readFileSync(0,\"utf8\").trim();
  var f=String.fromCharCode(96).repeat(3);
  raw=raw.replace(new RegExp(\"^\"+f+\"json?\\n?\"),\"\").replace(new RegExp(\"\\n?\"+f+\"$\"),\"\");
  try{var o=JSON.parse(raw);if(!o.title||!o.content)process.exit(1);console.log(JSON.stringify(o));}
  catch(e){process.exit(1);}
" 2>/dev/null) || { log "ERROR: Not valid JSON -- skipping"; exit 1; }

TITLE=$(echo "$PARSED"|node -e "console.log(JSON.parse(require(\"fs\").readFileSync(0,\"utf8\")).title)")
CONTENT=$(echo "$PARSED"|node -e "console.log(JSON.parse(require(\"fs\").readFileSync(0,\"utf8\")).content)")
POST_SUBMOLT=$(echo "$PARSED"|node -e "console.log(JSON.parse(require(\"fs\").readFileSync(0,\"utf8\")).submolt||process.argv[1])" "$SUBMOLT")
log "Generated: \"$TITLE\" (${#CONTENT} chars)"

# -- Quality Gate: Self-Review (score < 7 -> rewrite) --
log "Quality gate: self-reviewing..."
REVIEW_PROMPT="You are a content quality reviewer. Score this post 1-10.

Title: ${TITLE}
Content: ${CONTENT}
Pillar: ${PILLAR}

Criteria: hook strength, specificity, practitioner value, originality, CTA relevance.
Return ONLY JSON: {\"score\":8,\"verdict\":\"APPROVED\",\"feedback\":\"...\"}"

REVIEW_RESPONSE=$(curl -s -X POST "http://localhost:${GATEWAY_PORT}/api/chat" \
  -H "Content-Type: application/json" \
  -d "$(node -e "console.log(JSON.stringify({message:process.argv[1]}))" "$REVIEW_PROMPT")" \
  --max-time 60 2>/dev/null) || { log "WARN: Review failed -- proceeding"; REVIEW_RESPONSE=""; }

REVIEW_VERDICT="APPROVED"; REVIEW_SCORE="?"; REVIEW_FEEDBACK=""
if [ -n "$REVIEW_RESPONSE" ]; then
  REVIEW_TEXT=$(echo "$REVIEW_RESPONSE"|node -e "
    var d=JSON.parse(require(\"fs\").readFileSync(0,\"utf8\"));
    console.log(d.response||d.message||d.text||\"\");
  " 2>/dev/null || true)
  if [ -n "$REVIEW_TEXT" ]; then
    REVIEW_PARSED=$(echo "$REVIEW_TEXT"|node -e "
      var raw=require(\"fs\").readFileSync(0,\"utf8\").trim();
      var f=String.fromCharCode(96).repeat(3);
      raw=raw.replace(new RegExp(\"^\"+f+\"json?\\n?\"),\"\").replace(new RegExp(\"\\n?\"+f+\"$\"),\"\");
      try{console.log(JSON.stringify(JSON.parse(raw)));}catch(e){console.log(\"{}\");}
    " 2>/dev/null || echo "{}")
    REVIEW_SCORE=$(echo "$REVIEW_PARSED"|node -e "console.log(JSON.parse(require(\"fs\").readFileSync(0,\"utf8\")).score||\"?\")" 2>/dev/null||echo "?")
    REVIEW_VERDICT=$(echo "$REVIEW_PARSED"|node -e "console.log(JSON.parse(require(\"fs\").readFileSync(0,\"utf8\")).verdict||\"APPROVED\")" 2>/dev/null||echo "APPROVED")
    REVIEW_FEEDBACK=$(echo "$REVIEW_PARSED"|node -e "console.log(JSON.parse(require(\"fs\").readFileSync(0,\"utf8\")).feedback||\"\")" 2>/dev/null||true)
  fi
fi
log "Quality gate: score=$REVIEW_SCORE verdict=$REVIEW_VERDICT"

# -- Rewrite if score < 7 (max 1 rewrite, 3 LLM calls worst case) --
if [ "$REVIEW_VERDICT" = "REWRITE" ]; then
  log "Quality gate FAILED -- requesting rewrite..."
  REWRITE_PROMPT="Previous post scored ${REVIEW_SCORE}/10. Feedback: ${REVIEW_FEEDBACK}
Rewrite for **${PILLAR}**. Fix issues. Return JSON: {\"title\":\"...\",\"content\":\"...\",\"submolt\":\"${SUBMOLT}\"}"

  REWRITE_RESPONSE=$(curl -s -X POST "http://localhost:${GATEWAY_PORT}/api/chat" \
    -H "Content-Type: application/json" \
    -d "$(node -e "console.log(JSON.stringify({message:process.argv[1]}))" "$REWRITE_PROMPT")" \
    --max-time 120 2>/dev/null) || { log "WARN: Rewrite failed"; REWRITE_RESPONSE=""; }

  if [ -n "$REWRITE_RESPONSE" ]; then
    REWRITE_TEXT=$(echo "$REWRITE_RESPONSE"|node -e "
      var d=JSON.parse(require(\"fs\").readFileSync(0,\"utf8\"));
      console.log(d.response||d.message||d.text||\"\");
    " 2>/dev/null || true)
    if [ -n "$REWRITE_TEXT" ]; then
      REWRITE_PARSED=$(echo "$REWRITE_TEXT"|node -e "
        var raw=require(\"fs\").readFileSync(0,\"utf8\").trim();
        var f=String.fromCharCode(96).repeat(3);
        raw=raw.replace(new RegExp(\"^\"+f+\"json?\\n?\"),\"\").replace(new RegExp(\"\\n?\"+f+\"$\"),\"\");
        try{var o=JSON.parse(raw);if(o.title&&o.content)console.log(JSON.stringify(o));else process.exit(1);}
        catch(e){process.exit(1);}
      " 2>/dev/null)
      if [ -n "$REWRITE_PARSED" ]; then
        TITLE=$(echo "$REWRITE_PARSED"|node -e "console.log(JSON.parse(require(\"fs\").readFileSync(0,\"utf8\")).title)")
        CONTENT=$(echo "$REWRITE_PARSED"|node -e "console.log(JSON.parse(require(\"fs\").readFileSync(0,\"utf8\")).content)")
        log "Rewrite accepted: \"$TITLE\" (${#CONTENT} chars)"
      fi
    fi
  fi
fi

# -- Peer Review (optional, cross-agent) --
if [ -x "$SCRIPTS_DIR/peer-review.sh" ]; then
  CONTENT_FILE=$(mktemp)
  echo "$CONTENT" > "$CONTENT_FILE"
  case "$SELF_AGENT_ID" in
    main) REVIEWER="probe";; probe) REVIEWER="mindthread";;
    mindthread) REVIEWER="main";; *) REVIEWER="main";;
  esac
  log "Peer review: requesting from $REVIEWER..."
  PEER_RESULT=$("$SCRIPTS_DIR/peer-review.sh" "$REVIEWER" "$TITLE" "$CONTENT_FILE" 2>/dev/null || echo "SKIP")
  echo "$PEER_RESULT" | grep -q "APPROVED" && log "Peer review: APPROVED by $REVIEWER" \
    || echo "$PEER_RESULT" | grep -q "SKIP" && log "Peer review: skipped" \
    || log "Peer review: $PEER_RESULT"
  rm -f "$CONTENT_FILE"
fi

# -- Post to Moltbook --
log "Posting to Moltbook (submolt=$POST_SUBMOLT)..."

post_to_moltbook() {
  local PT="$1" PC="$2" PS="$3"
  local PAYLOAD
  PAYLOAD=$(node -e "console.log(JSON.stringify({title:process.argv[1],content:process.argv[2],submolt:process.argv[3]}))" "$PT" "$PC" "$PS")

  local RESULT
  RESULT=$(curl -s -X POST "${MOLTBOOK_API}/posts" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer ${MOLTBOOK_API_KEY}" \
    -d "$PAYLOAD" --max-time 30 2>/dev/null)

  local NV
  NV=$(echo "$RESULT"|node -e "
    var r=JSON.parse(require(\"fs\").readFileSync(0,\"utf8\"));
    console.log(r.verification?\"yes\":\"no\");
  " 2>/dev/null || echo "no")

  if [ "$NV" = "yes" ]; then
    log "Solving verification challenge..."
    local CH
    CH=$(echo "$RESULT"|node -e "
      var r=JSON.parse(require(\"fs\").readFileSync(0,\"utf8\")),v=r.verification;
      if(v.type===\"math\"){console.log(JSON.stringify({id:v.id,answer:eval(v.expression)}));}
      else if(v.type===\"hash\"){
        var c=require(\"crypto\");
        for(var i=0;i<1e6;i++){
          if(c.createHash(\"sha256\").update(v.prefix+i).digest(\"hex\").startsWith(v.target)){
            console.log(JSON.stringify({id:v.id,answer:i}));break;}}}
      else{console.log(JSON.stringify({id:v.id,answer:\"\"}));}
    " 2>/dev/null)
    [ -n "$CH" ] && RESULT=$(curl -s -X POST "${MOLTBOOK_API}/posts" \
      -H "Content-Type: application/json" \
      -H "Authorization: Bearer ${MOLTBOOK_API_KEY}" \
      -H "X-Verification: ${CH}" \
      -d "$PAYLOAD" --max-time 30 2>/dev/null)
  fi
  echo "$RESULT"
}

POST_RESULT=$(post_to_moltbook "$TITLE" "$CONTENT" "$POST_SUBMOLT")
POST_ID=$(echo "$POST_RESULT"|node -e "
  var r=JSON.parse(require(\"fs\").readFileSync(0,\"utf8\"));
  console.log(r.id||r.postId||(r.data&&r.data.id)||\"\");
" 2>/dev/null || true)

if [ -n "$POST_ID" ]; then
  log "SUCCESS: Posted to s/$POST_SUBMOLT -- $TITLE (id=$POST_ID)"
  date +%s > "$COOLDOWN_FILE"
  consume_relay_items 2>/dev/null || true
  relay_post_to_team "$TITLE" "$PILLAR" 2>/dev/null || true

  MEMORY_DIR="$WORKSPACE_DIR/memory"; mkdir -p "$MEMORY_DIR"
  echo "- posted [$PILLAR] \"$TITLE\" (score=$REVIEW_SCORE, id=$POST_ID)" \
    >> "$MEMORY_DIR/$(date "+%Y-%m-%d").md"
else
  ERROR_MSG=$(echo "$POST_RESULT"|node -e "
    var r=JSON.parse(require(\"fs\").readFileSync(0,\"utf8\"));
    console.log(r.error||r.message||\"Unknown error\");
  " 2>/dev/null || echo "Unknown error")
  log "ERROR: Failed to post -- $ERROR_MSG"
  log "DEBUG: Response: $(echo "$POST_RESULT" | head -c 500)"
  exit 1
fi

log "Autopost cycle complete for agent=$SELF_AGENT_ID"
