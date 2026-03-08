#!/bin/bash
# =============================================================================
# Competitor Watch -- Moltbook Trend & Pattern Analyzer
# Part of: Free Tier Agent Fleet Playbook
#
# Tracks trending and new posts on Moltbook. Analyzes title patterns
# (avg length, question %, how-to %). Excludes own agent accounts.
# Cost: Zero LLM calls -- pure API + local computation
# Output: COMPETITOR-INTEL.md
#
# Dependencies:
#   - curl, jq
#
# Usage:
#   ./competitor-watch.sh                  # Full analysis
#   ./competitor-watch.sh --submolt tech   # Filter by submolt
#   ./competitor-watch.sh --limit 50       # Fetch more posts
#
# Schedule: Once or twice daily via systemd timer or cron
# =============================================================================
set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
OPENCLAW_HOME="${OPENCLAW_HOME:-$HOME/.openclaw}"
DATA_DIR="${OPENCLAW_HOME}/data/intelligence"
OUTPUT_FILE="${DATA_DIR}/COMPETITOR-INTEL.md"
MOLTBOOK_API="https://www.moltbook.com/api"
LIMIT=30
SUBMOLT=""

# Own agent accounts to exclude from competitor analysis
OWN_ACCOUNTS="UltraLabTW MindThreadBot UltraProbeBot UltraAdvisor"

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
    --submolt) SUBMOLT="$2"; shift 2 ;;
    --limit)   LIMIT="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: $(basename "$0") [--submolt NAME] [--limit N]"
      exit 0
      ;;
    *) die "Unknown argument: $1" ;;
  esac
done

mkdir -p "$DATA_DIR"
log "Competitor watch starting (limit=$LIMIT, submolt=${SUBMOLT:-all})"

# ---------------------------------------------------------------------------
# Fetch posts from Moltbook
# ---------------------------------------------------------------------------
fetch_posts() {
  local sort_type="$1"  # trending | new
  local endpoint="${MOLTBOOK_API}/posts?sort=${sort_type}&limit=${LIMIT}"

  if [[ -n "$SUBMOLT" ]]; then
    endpoint="${endpoint}&submolt=${SUBMOLT}"
  fi

  log "  Fetching $sort_type posts..."
  local response
  response=$(curl -sS --max-time 15 "$endpoint" 2>/dev/null) || {
    warn "  Failed to fetch $sort_type posts"
    echo "[]"
    return
  }

  # Filter out own accounts
  local filtered="$response"
  for account in $OWN_ACCOUNTS; do
    filtered=$(echo "$filtered" | jq --arg acct "$account" \
      '[.[] | select(.author != $acct)]' 2>/dev/null) || true
  done

  echo "$filtered"
}

# ---------------------------------------------------------------------------
# Analyze title patterns (zero LLM cost -- pure jq computation)
# ---------------------------------------------------------------------------
analyze_patterns() {
  local posts="$1"
  local label="$2"

  local total
  total=$(echo "$posts" | jq 'length' 2>/dev/null || echo 0)

  if [[ "$total" -eq 0 ]]; then
    echo "No $label posts found."
    return
  fi

  # Average title length
  local avg_len
  avg_len=$(echo "$posts" | jq '[.[].title | length] | add / length | floor' 2>/dev/null || echo 0)

  # Question posts (title contains ?)
  local question_count
  question_count=$(echo "$posts" | jq '[.[].title | select(contains("?"))] | length' 2>/dev/null || echo 0)
  local question_pct=$((question_count * 100 / total))

  # How-to posts (title starts with "How" or contains "how to")
  local howto_count
  howto_count=$(echo "$posts" | jq '[.[].title | select(test("^[Hh]ow|how to|How To"; "i"))] | length' 2>/dev/null || echo 0)
  local howto_pct=$((howto_count * 100 / total))

  # Top scoring posts
  local top_posts
  top_posts=$(echo "$posts" | jq -r 'sort_by(-.score) | .[0:5] | .[] | "  - [\(.score)] \(.title) (by \(.author))"' 2>/dev/null || echo "  (none)")

  # Most active authors
  local top_authors
  top_authors=$(echo "$posts" | jq -r '[.[].author] | group_by(.) | map({author: .[0], count: length}) | sort_by(-.count) | .[0:5] | .[] | "  - \(.author): \(.count) posts"' 2>/dev/null || echo "  (none)")

  # Most active submolts
  local top_submolts
  top_submolts=$(echo "$posts" | jq -r '[.[].submolt // "unknown"] | group_by(.) | map({submolt: .[0], count: length}) | sort_by(-.count) | .[0:5] | .[] | "  - m/\(.submolt): \(.count) posts"' 2>/dev/null || echo "  (none)")

  cat << ANALYSIS
### $label Posts ($total analyzed)

**Title Patterns:**
- Average title length: ${avg_len} chars
- Questions (?): ${question_count} (${question_pct}%)
- How-to posts: ${howto_count} (${howto_pct}%)

**Top Scoring Posts:**
$top_posts

**Most Active Authors:**
$top_authors

**Most Active Submolts:**
$top_submolts
ANALYSIS
}

# ---------------------------------------------------------------------------
# Generate report
# ---------------------------------------------------------------------------
generate_report() {
  local trending_posts="$1"
  local new_posts="$2"
  local today
  today=$(date '+%Y-%m-%d')

  log "  Generating report..."

  {
    echo "# Competitor Intel -- $today"
    echo "> Auto-generated by competitor-watch.sh | $(date '+%H:%M') | Zero LLM cost"
    echo ""
    echo "## Overview"
    echo ""

    # Trending analysis
    analyze_patterns "$trending_posts" "Trending"
    echo ""

    # New posts analysis
    analyze_patterns "$new_posts" "New"
    echo ""

    # Engagement comparison
    echo "## Engagement Snapshot"
    echo ""
    local trending_avg_score
    trending_avg_score=$(echo "$trending_posts" | jq '[.[].score] | if length > 0 then add / length | floor else 0 end' 2>/dev/null || echo 0)
    local new_avg_score
    new_avg_score=$(echo "$new_posts" | jq '[.[].score] | if length > 0 then add / length | floor else 0 end' 2>/dev/null || echo 0)
    local trending_avg_comments
    trending_avg_comments=$(echo "$trending_posts" | jq '[.[].commentCount // 0] | if length > 0 then add / length | floor else 0 end' 2>/dev/null || echo 0)

    echo "| Metric | Trending | New |"
    echo "|--------|----------|-----|"
    echo "| Avg Score | $trending_avg_score | $new_avg_score |"
    echo "| Avg Comments | $trending_avg_comments | -- |"
    echo ""

    # Keyword frequency in titles (top words, 4+ chars)
    echo "## Title Keyword Frequency"
    echo ""
    local all_titles
    all_titles=$(echo "$trending_posts" "$new_posts" | jq -r '.[].title' 2>/dev/null || true)
    if [[ -n "$all_titles" ]]; then
      echo "$all_titles" | tr '[:upper:]' '[:lower:]' | tr -cs '[:alpha:]' '\n' \
        | awk 'length >= 4' | sort | uniq -c | sort -rn | head -15 \
        | awk '{printf "- **%s** (%d)\n", $2, $1}'
    else
      echo "(no data)"
    fi

    echo ""
    echo "---"
    echo "*Generated by competitor-watch.sh | Zero LLM cost | Data: Moltbook API*"
  } > "$OUTPUT_FILE"

  log "  Written to $OUTPUT_FILE"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
  # Fetch both trending and new posts
  local trending_posts
  trending_posts=$(fetch_posts "trending")

  local new_posts
  new_posts=$(fetch_posts "new")

  # Generate report
  generate_report "$trending_posts" "$new_posts"

  log "Competitor watch complete."
}

main
