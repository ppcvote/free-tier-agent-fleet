#!/bin/bash
# =============================================================================
# Peer Review -- Cross-Agent Content Review Before Publishing
# Part of: Free Tier Agent Fleet Playbook
# https://github.com/ppcvote/free-tier-agent-fleet
#
# Called by autopost scripts before publishing to get a second opinion
# from a different agent in the fleet. Non-blocking -- if the reviewer
# is unavailable, returns SKIP.
#
# Usage:
#   peer-review.sh <reviewer_agent_id> <title> <content_file>
#
# Output (stdout):
#   APPROVED                       -- reviewer approved the post
#   SKIP                           -- reviewer unavailable or error
#   REWRITE: <feedback>            -- reviewer suggests changes
#
# Configuration:
#   OPENCLAW_HOME   -- base directory (default: $HOME/.openclaw)
#   GATEWAY_PORT    -- OpenClaw gateway port (default: 18789)
#
# Cost: 1 LLM call per review (only when reviewer is available)
# =============================================================================

set -euo pipefail

OPENCLAW_HOME="${OPENCLAW_HOME:-$HOME/.openclaw}"
GATEWAY_PORT="${GATEWAY_PORT:-18789}"
LOG_DIR="$OPENCLAW_HOME/logs"
LOG_FILE="$LOG_DIR/peer-review.log"

mkdir -p "$LOG_DIR"

log() { echo "[$(date "+%Y-%m-%d %H:%M:%S")] $*" >> "$LOG_FILE"; }

# -- Parse Arguments --

REVIEWER_AGENT="${1:?Usage: peer-review.sh <reviewer_agent> <title> <content_file>}"
POST_TITLE="${2:?}"
CONTENT_FILE="${3:?}"

if [ ! -f "$CONTENT_FILE" ]; then
  log "ERROR: Content file not found: $CONTENT_FILE"
  echo "SKIP"
  exit 0
fi

POST_CONTENT=$(cat "$CONTENT_FILE")

if [ -z "$POST_CONTENT" ]; then
  log "ERROR: Content file is empty: $CONTENT_FILE"
  echo "SKIP"
  exit 0
fi

# -- Check Gateway Availability --

GATEWAY_UP=$(curl -s -o /dev/null -w "%{http_code}" \
  "http://localhost:${GATEWAY_PORT}/health" \
  --max-time 5 2>/dev/null || echo "000")

if [ "$GATEWAY_UP" != "200" ]; then
  log "SKIP: Gateway not available (status=$GATEWAY_UP)"
  echo "SKIP"
  exit 0
fi

log "Requesting peer review from agent=$REVIEWER_AGENT for: $POST_TITLE"

# -- Build Review Prompt --
# The reviewer agent evaluates the post from a different perspective
# based on their specialty (security, social media, etc.)

REVIEW_PROMPT="You are reviewing a teammate post BEFORE it gets published.

## Post to Review
Title: ${POST_TITLE}
Content:
${POST_CONTENT}

## Your Role as Reviewer ($REVIEWER_AGENT)
- Check for factual accuracy and bold claims without backing data
- Flag anything that could embarrass the team brand
- Suggest improvements (but keep it brief -- 1-2 lines)
- If the post is solid, approve it

## Output Format (STRICTLY follow this)
Return ONLY a JSON object:
{
  \"verdict\": \"APPROVED\",
  \"note\": \"Optional brief note for the author\"
}

Rules:
- verdict: APPROVED (good to publish) or NEEDS_WORK (has issues)
- note: 1 sentence max. Empty string if no notes.
- Default to APPROVED unless there is a real problem.
- Do NOT nitpick style preferences -- focus on substance."

# -- Send Review Request --

REVIEW_RESPONSE=$(curl -s -X POST "http://localhost:${GATEWAY_PORT}/api/chat" \
  -H "Content-Type: application/json" \
  -d "$(node -e "console.log(JSON.stringify({message:process.argv[1]}))" "$REVIEW_PROMPT")" \
  --max-time 60 2>/dev/null) || {
  log "WARN: Review request failed"
  echo "SKIP"
  exit 0
}

# -- Parse Review Response --

REVIEW_TEXT=$(echo "$REVIEW_RESPONSE" | node -e "
  var d=JSON.parse(require(\"fs\").readFileSync(0,\"utf8\"));
  console.log(d.response||d.message||d.text||\"\");
" 2>/dev/null || true)

if [ -z "$REVIEW_TEXT" ]; then
  log "WARN: Empty review response"
  echo "SKIP"
  exit 0
fi

# Parse the JSON verdict
VERDICT=$(echo "$REVIEW_TEXT" | node -e "
  var raw=require(\"fs\").readFileSync(0,\"utf8\").trim();
  var f=String.fromCharCode(96).repeat(3);
  raw=raw.replace(new RegExp(\"^\"+f+\"json?\\n?\"),\"\").replace(new RegExp(\"\\n?\"+f+\"$\"),\"\");
  try {
    var obj = JSON.parse(raw);
    var v = obj.verdict || \"APPROVED\";
    var n = obj.note || \"\";
    if (v === \"APPROVED\" || v === \"approved\") {
      console.log(\"APPROVED\");
    } else {
      console.log(\"REWRITE: \" + n);
    }
  } catch(e) {
    console.log(\"SKIP\");
  }
" 2>/dev/null || echo "SKIP")

log "Review from $REVIEWER_AGENT: $VERDICT"
echo "$VERDICT"
