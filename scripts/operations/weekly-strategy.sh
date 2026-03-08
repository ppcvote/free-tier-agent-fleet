#!/usr/bin/env bash
# ============================================================================
# weekly-strategy.sh -- Sunday Strategy Session
# ============================================================================
# Three agents propose their weekly priorities, then the CEO agent (main)
# synthesizes them into a unified strategy document.
#
# Reads context from:
#   - POST-PERFORMANCE.md (what content performed well)
#   - COMPETITOR-INTEL.md (what competitors are doing)
#   - INQUIRY-STATUS.md (pipeline status)
#
# Features:
#   - 3 agents each propose priorities based on their domain
#   - CEO agent synthesizes into unified STRATEGY-NEXT-WEEK.md
#   - Context-aware: reads performance data + competitor intel
#   - Writes output to all agent workspaces
#
# Cost: ~5 LLM calls/week (3 proposals + 1 synthesis + 1 summary)
# Schedule: Sunday recommended (e.g. Sun 12:00)
# ============================================================================

set -euo pipefail

OPENCLAW_HOME="${OPENCLAW_HOME:-$HOME/.openclaw}"
GATEWAY_PORT="${GATEWAY_PORT:-18789}"
GATEWAY_URL="http://127.0.0.1:${GATEWAY_PORT}"

# Agent workspaces
WORKSPACES=(
  "${OPENCLAW_HOME}/workspaces/main"
  "${OPENCLAW_HOME}/workspaces/mindthread"
  "${OPENCLAW_HOME}/workspaces/probe"
  "${OPENCLAW_HOME}/workspaces/advisor"
)

# --- Logging ---
log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
warn() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] WARN: $*" >&2; }

# --- Read context files (if they exist) ---
read_context_file() {
  local filepath="$1"
  if [ -f "$filepath" ]; then
    head -100 "$filepath"
  else
    echo "(not available)"
  fi
}

# --- Chat with agent via gateway ---
chat_with_agent() {
  local agent="$1"
  local message="$2"

  curl -sf --max-time 60 \
    -X POST \
    -H "Content-Type: application/json" \
    -d "$(jq -n --arg a "$agent" --arg m "$message" '{agent: $a, message: $m}')" \
    "${GATEWAY_URL}/api/chat" 2>/dev/null | jq -r '.response // empty'
}

# --- Main ---
log "Weekly strategy session starting..."
log "Reading context files..."

# Read context from main workspace (all agents share the same data)
MAIN_WS="${OPENCLAW_HOME}/workspaces/main"
POST_PERF=$(read_context_file "${MAIN_WS}/POST-PERFORMANCE.md")
COMP_INTEL=$(read_context_file "${MAIN_WS}/COMPETITOR-INTEL.md")
INQ_STATUS=$(read_context_file "${MAIN_WS}/INQUIRY-STATUS.md")

WEEK_DATE=$(date '+%Y-%m-%d')

# --- Phase 1: Each agent proposes priorities ---
log "Phase 1: Collecting proposals from 3 agents..."

CONTEXT_BLOCK="Here is the current data for your weekly strategy review:

POST PERFORMANCE (how our content did):
${POST_PERF}

COMPETITOR INTEL (what others are posting):
${COMP_INTEL}

INQUIRY STATUS (leads and pipeline):
${INQ_STATUS}"

# Mindthread proposal
log "Requesting proposal from mindthread agent..."
MT_PROPOSAL=$(chat_with_agent "mindthread" "${CONTEXT_BLOCK}

You are the Threads automation specialist. Based on the data above, propose your TOP 3 priorities for next week.

For each priority, include:
1. What to do (specific, actionable)
2. Why (based on the data)
3. Expected outcome

Focus on: content themes, engagement tactics, new submolt targets, posting schedule changes.
Keep it concise (150 words max).")

log "Mindthread proposal received (${#MT_PROPOSAL} chars)"

# Probe proposal
log "Requesting proposal from probe agent..."
PROBE_PROPOSAL=$(chat_with_agent "probe" "${CONTEXT_BLOCK}

You are the AI security specialist. Based on the data above, propose your TOP 3 priorities for next week.

For each priority, include:
1. What to do (specific, actionable)
2. Why (based on the data)
3. Expected outcome

Focus on: security content topics, lead conversion, competitive positioning, scanner improvements.
Keep it concise (150 words max).")

log "Probe proposal received (${#PROBE_PROPOSAL} chars)"

# Advisor proposal
log "Requesting proposal from advisor agent..."
ADVISOR_PROPOSAL=$(chat_with_agent "advisor" "${CONTEXT_BLOCK}

You are the financial advisory specialist. Based on the data above, propose your TOP 3 priorities for next week.

For each priority, include:
1. What to do (specific, actionable)
2. Why (based on the data)
3. Expected outcome

Focus on: cross-selling opportunities, advisory content, partnership outreach, brand trust building.
Keep it concise (150 words max).")

log "Advisor proposal received (${#ADVISOR_PROPOSAL} chars)"

# --- Phase 2: CEO agent synthesizes ---
log "Phase 2: CEO synthesis..."

SYNTHESIS_PROMPT="You are the CEO agent. Your team of 3 specialists has submitted their weekly priorities:

=== MINDTHREAD (Threads Automation) ===
${MT_PROPOSAL}

=== PROBE (AI Security) ===
${PROBE_PROPOSAL}

=== ADVISOR (Financial Advisory) ===
${ADVISOR_PROPOSAL}

=== CONTEXT DATA ===
${CONTEXT_BLOCK}

Synthesize these into a unified weekly strategy. Output format:

# Strategy: Week of ${WEEK_DATE}

## Overall Theme
(1 sentence: what is the overarching focus this week?)

## Team Priorities

### MindThread
- (refined priorities, 2-3 items)

### UltraProbe
- (refined priorities, 2-3 items)

### Advisor
- (refined priorities, 2-3 items)

### Cross-Team
- (any coordination needed between agents)

## Key Metrics to Watch
- (3-5 metrics to track this week)

## CEO Notes
- (your strategic observations, conflicts resolved, resource allocation)

Be decisive. Cut anything that does not serve our OKRs. Prioritize revenue-generating activities."

CEO_SYNTHESIS=$(chat_with_agent "main" "$SYNTHESIS_PROMPT")

log "CEO synthesis received (${#CEO_SYNTHESIS} chars)"

# --- Phase 3: Write output ---
STRATEGY_DOC="# STRATEGY-NEXT-WEEK
> Generated: $(date -Iseconds)
> Session: Weekly Strategy Review

${CEO_SYNTHESIS}

---

## Raw Proposals (for reference)

### MindThread Proposal
${MT_PROPOSAL}

### Probe Proposal
${PROBE_PROPOSAL}

### Advisor Proposal
${ADVISOR_PROPOSAL}

---
*Generated by weekly-strategy.sh -- ~5 LLM calls*"

# Write to all workspaces
written=0
for ws in "${WORKSPACES[@]}"; do
  if [ -d "$ws" ]; then
    echo "$STRATEGY_DOC" > "${ws}/STRATEGY-NEXT-WEEK.md"
    written=$((written + 1))
  fi
done
log "Wrote STRATEGY-NEXT-WEEK.md to ${written} workspace(s)"

log "=== Weekly strategy session complete ==="
