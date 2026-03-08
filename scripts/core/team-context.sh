#!/bin/bash
# =============================================================================
# Team Context -- Cross-Agent Collaboration Context Generator
# Part of: Free Tier Agent Fleet Playbook
# https://github.com/ppcvote/free-tier-agent-fleet
#
# Source this from any autopost script:
#   source "$SCRIPTS_DIR/team-context.sh"
#
# After sourcing, these are available:
#   $TEAM_CONTEXT         -- text block to append to LLM prompts
#   consume_relay_items() -- mark relay items as consumed after posting
#   relay_post_to_team()  -- relay your post to other agents
#
# This script reads:
#   - Fleet briefing (shared daily context)
#   - Content relay queue (cross-agent handoffs)
#   - Platform intelligence (trending data)
#
# Cost: $0 (pure file reads, no LLM calls)
# =============================================================================

set -euo pipefail

OPENCLAW_HOME="${OPENCLAW_HOME:-$HOME/.openclaw}"
BRIEFING_FILE="$OPENCLAW_HOME/data/fleet-briefing.md"
RELAY_SCRIPT="$OPENCLAW_HOME/scripts/content-relay.sh"
PLATFORM_INTEL="$OPENCLAW_HOME/data/platform-intel.md"
TEAM_CONTEXT=""

# Agent ID should be set by the calling script
SELF_AGENT_ID="${SELF_AGENT_ID:-main}"

# -- 1. Load Fleet Briefing (if exists and fresh < 36h) --
if [ -f "$BRIEFING_FILE" ]; then
  BRIEFING_AGE=$(( $(date +%s) - $(stat -c %Y "$BRIEFING_FILE" 2>/dev/null || echo 0) ))
  if [ "$BRIEFING_AGE" -lt 129600 ]; then
    FLEET_BRIEF=$(head -50 "$BRIEFING_FILE")
  else
    FLEET_BRIEF="(Fleet briefing is stale -- regenerate with daily-briefing.sh)"
  fi
else
  FLEET_BRIEF="(No fleet briefing available yet)"
fi

# -- 2. Get Relay Items for This Agent --
RELAY_ITEMS=""
if [ -f "$RELAY_SCRIPT" ] && [ -x "$RELAY_SCRIPT" ]; then
  RELAY_ITEMS=$(bash "$RELAY_SCRIPT" get "$SELF_AGENT_ID" 2>/dev/null || true)
fi

# -- 3. Load Platform Intelligence (if available) --
PLATFORM_CONTEXT=""
if [ -f "$PLATFORM_INTEL" ]; then
  INTEL_AGE=$(( $(date +%s) - $(stat -c %Y "$PLATFORM_INTEL" 2>/dev/null || echo 0) ))
  if [ "$INTEL_AGE" -lt 172800 ]; then  # Fresh within 48h
    PLATFORM_CONTEXT=$(head -30 "$PLATFORM_INTEL" 2>/dev/null || true)
  fi
fi

# -- 4. Build Team Context Block --
TEAM_CONTEXT="

## Team Context (you are part of a multi-agent fleet)

$FLEET_BRIEF"

if [ -n "$RELAY_ITEMS" ]; then
  TEAM_CONTEXT+="

## Content Relay (from your teammates -- build on these if relevant)
$RELAY_ITEMS"
fi

if [ -n "$PLATFORM_CONTEXT" ]; then
  TEAM_CONTEXT+="

## Platform Intelligence
$PLATFORM_CONTEXT"
fi

TEAM_CONTEXT+="

## Collaboration Instructions
- You are part of a multi-agent fleet. You are NOT alone.
- Naturally reference teammates when their work relates to your post.
- Use phrases like: \"Our security team found...\", \"Our automation data shows...\"
- Do NOT force references -- only when genuinely relevant.
- You are building a BRAND together. Every post strengthens the whole fleet.
- If a teammate found something interesting, build on it -- do not repeat it.
"

# -- 5. Consume Relay Items After Posting --
consume_relay_items() {
  if [ -n "$RELAY_ITEMS" ] && [ -f "$RELAY_SCRIPT" ]; then
    # Consume all relay items targeted at this agent
    for FROM_AGENT in main mindthread probe advisor; do
      bash "$RELAY_SCRIPT" consume "$FROM_AGENT" "$SELF_AGENT_ID" 2>/dev/null || true
    done
  fi
}

# -- 6. Relay Your Post to Other Agents --
# After a successful post, notify relevant teammates so they can
# build on your content in their next post.

relay_post_to_team() {
  local POST_TITLE="${1:-}"
  local POST_PILLAR="${2:-}"
  [ -z "$POST_TITLE" ] && return
  [ ! -f "$RELAY_SCRIPT" ] && return

  # Route based on which agent posted and what pillar
  # Customize these routing rules for your fleet
  case "$SELF_AGENT_ID" in
    probe)
      # Security findings -> relay to main for thought leadership angle
      if echo "$POST_PILLAR" | grep -qiE "vulnerability|attack|scan|case-study"; then
        bash "$RELAY_SCRIPT" add "probe" "main" "security-finding" \
          "Probe posted: $POST_TITLE -- consider expanding with business impact" 2>/dev/null || true
      fi
      ;;
    main)
      # Thought leadership -> relay to social agent for amplification
      if echo "$POST_PILLAR" | grep -qiE "agent-ops|industry-insight|tutorial"; then
        bash "$RELAY_SCRIPT" add "main" "mindthread" "content-amplify" \
          "Main posted: $POST_TITLE -- consider a social-focused take" 2>/dev/null || true
      fi
      ;;
    mindthread)
      # Engagement data -> relay to main for case study
      if echo "$POST_PILLAR" | grep -qiE "case-study|tool-comparison"; then
        bash "$RELAY_SCRIPT" add "mindthread" "main" "engagement-data" \
          "MindThread shared: $POST_TITLE -- good data for a case study" 2>/dev/null || true
      fi
      ;;
  esac
}
