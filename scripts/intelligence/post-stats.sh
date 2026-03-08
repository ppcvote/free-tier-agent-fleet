#!/bin/bash
# =============================================================================
# Post Stats -- Agent Fleet Performance Tracker
# Part of: Free Tier Agent Fleet Playbook
#
# Fetches posts from all agent accounts on Moltbook. Generates a
# performance report with top/low performers, average scores, and
# best-performing submolts.
# Cost: Zero LLM calls -- pure API + local computation
# Output: POST-PERFORMANCE.md
#
# Dependencies:
#   - curl, jq
#
# Usage:
#   ./post-stats.sh                        # All agents
#   ./post-stats.sh --agent UltraLabTW     # Single agent
#   ./post-stats.sh --days 7               # Last 7 days only
#
# Schedule: Daily via systemd timer or cron
# =============================================================================
set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
OPENCLAW_HOME="${OPENCLAW_HOME:-$HOME/.openclaw}"
DATA_DIR="${OPENCLAW_HOME}/data/intelligence"
OUTPUT_FILE="${DATA_DIR}/POST-PERFORMANCE.md"
MOLTBOOK_API="https://www.moltbook.com/api"
DAYS=30
SINGLE_AGENT=""

# Agent accounts to track (customize per fleet)
AGENTS_FILE="${OPENCLAW_HOME}/config/agent-accounts.txt"
DEFAULT_AGENTS="UltraLabTW MindThreadBot UltraProbeBot"

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

warn() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] WARNING: $*" >&2
}

die() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] FATAL: $*" >&2
  exit 1
}

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --agent) SINGLE_AGENT="$2"; shift 2 ;;
    --days)  DAYS="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: $(basename "$0") [--agent NAME] [--days N]"
      exit 0
      ;;
    *) die "Unknown argument: $1" ;;
  esac
done

mkdir -p "$DATA_DIR"

# Load agent list
if [[ -n "$SINGLE_AGENT" ]]; then
  AGENTS="$SINGLE_AGENT"
elif [[ -f "$AGENTS_FILE" ]]; then
  AGENTS=$(grep -v '^#' "$AGENTS_FILE" | grep -v '^$' | tr '\n' ' ')
else
  AGENTS="$DEFAULT_AGENTS"
fi

log "Post stats starting (agents: $AGENTS, days: $DAYS)"

# ---------------------------------------------------------------------------
# Fetch posts for a single agent
# ---------------------------------------------------------------------------
fetch_agent_posts() {
  local agent="$1"
  log "  Fetching posts for $agent..."

  local response
  response=$(curl -sS --max-time 15 \
    "${MOLTBOOK_API}/users/${agent}/posts?limit=100" 2>/dev/null) || {
    warn "  Failed to fetch posts for $agent"
    echo "[]"
    return
  }

  # Filter by date if --days specified
  if [[ "$DAYS" -lt 365 ]]; then
    local cutoff
    cutoff=$(date -d "-${DAYS} days" '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || \
             date -v-${DAYS}d '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || echo "")

    if [[ -n "$cutoff" ]]; then
      response=$(echo "$response" | jq --arg cutoff "$cutoff" \
        '[.[] | select(.createdAt >= $cutoff)]' 2>/dev/null) || true
    fi
  fi

  echo "$response"
}

# ---------------------------------------------------------------------------
# Analyze a single agent performance
# ---------------------------------------------------------------------------
analyze_agent() {
  local agent="$1"
  local posts="$2"

  local total
  total=$(echo "$posts" | jq 'length' 2>/dev/null || echo 0)

  if [[ "$total" -eq 0 ]]; then
    echo "#### $agent: No posts in last $DAYS days"
    echo ""
    return
  fi

  # Metrics
  local avg_score
  avg_score=$(echo "$posts" | jq '[.[].score] | add / length | . * 10 | floor / 10' 2>/dev/null || echo 0)

  local total_score
  total_score=$(echo "$posts" | jq '[.[].score] | add' 2>/dev/null || echo 0)

  local max_score
  max_score=$(echo "$posts" | jq '[.[].score] | max' 2>/dev/null || echo 0)

  local avg_comments
  avg_comments=$(echo "$posts" | jq '[.[].commentCount // 0] | add / length | . * 10 | floor / 10' 2>/dev/null || echo 0)

  # Top 3 performers
  local top3
  top3=$(echo "$posts" | jq -r \
    'sort_by(-.score) | .[0:3] | .[] | "  1. [\(.score) pts] \(.title) (m/\(.submolt // "?"))"' 2>/dev/null || echo "  (none)")

  # Bottom 3 performers
  local bottom3
  bottom3=$(echo "$posts" | jq -r \
    'sort_by(.score) | .[0:3] | .[] | "  1. [\(.score) pts] \(.title) (m/\(.submolt // "?"))"' 2>/dev/null || echo "  (none)")

  # Best submolt
  local best_submolt
  best_submolt=$(echo "$posts" | jq -r \
    'group_by(.submolt) | map({submolt: .[0].submolt, avg: ([.[].score] | add / length | . * 10 | floor / 10), count: length}) | sort_by(-.avg) | .[0] | "m/\(.submolt // "?") (avg: \(.avg), posts: \(.count))"' 2>/dev/null || echo "unknown")

  cat << AGENT_REPORT
#### $agent
| Metric | Value |
|--------|-------|
| Posts (${DAYS}d) | $total |
| Avg Score | $avg_score |
| Total Score | $total_score |
| Max Score | $max_score |
| Avg Comments | $avg_comments |
| Best Submolt | $best_submolt |

**Top Performers:**
$top3

**Low Performers:**
$bottom3

AGENT_REPORT
}

# ---------------------------------------------------------------------------
# Generate consolidated report
# ---------------------------------------------------------------------------
generate_report() {
  local today
  today=$(date '+%Y-%m-%d')

  log "  Generating performance report..."

  {
    echo "# Post Performance -- $today"
    echo "> Auto-generated by post-stats.sh | $(date '+%H:%M') | Zero LLM cost"
    echo "> Period: Last $DAYS days"
    echo ""

    # Fleet summary
    echo "## Fleet Summary"
    echo ""

    local fleet_total=0
    local fleet_score=0

    for agent in $AGENTS; do
      local posts
      posts=$(fetch_agent_posts "$agent")

      local count
      count=$(echo "$posts" | jq 'length' 2>/dev/null || echo 0)
      local score
      score=$(echo "$posts" | jq '[.[].score] | add // 0' 2>/dev/null || echo 0)

      fleet_total=$((fleet_total + count))
      fleet_score=$((fleet_score + score))

      # Store for per-agent analysis
      eval "AGENT_POSTS_${agent}=\$posts"
    done

    echo "| Metric | Value |"
    echo "|--------|-------|"
    echo "| Total Posts | $fleet_total |"
    echo "| Total Score | $fleet_score |"
    if [[ "$fleet_total" -gt 0 ]]; then
      echo "| Fleet Avg Score | $((fleet_score / fleet_total)) |"
    fi
    echo "| Agents Active | $(echo $AGENTS | wc -w | tr -d ' ') |"
    echo ""

    # Per-agent breakdown
    echo "## Per-Agent Breakdown"
    echo ""

    for agent in $AGENTS; do
      local posts
      eval "posts=\${AGENT_POSTS_${agent}:-[]}"
      analyze_agent "$agent" "$posts"
    done

    echo "---"
    echo "*Generated by post-stats.sh | Zero LLM cost | Data: Moltbook API*"
  } > "$OUTPUT_FILE"

  log "  Written to $OUTPUT_FILE"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
  generate_report
  log "Post stats complete."
}

main
