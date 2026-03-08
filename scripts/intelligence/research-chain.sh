#!/bin/bash
# =============================================================================
# Research Chain -- Zero-Cost Intelligence Pipeline
# Part of: Free Tier Agent Fleet Playbook
#
# Pipeline: blogwatcher (RSS) -> hn-trending (HN API) -> summarize (Jina) -> agent analysis
# Cost: 0 for data gathering, ~3-5 LLM calls for analysis (only new articles)
# Output: RESEARCH-NOTES.md (distributed to all agent workspaces)
#
# Dependencies:
#   - curl, jq
#   - hn-trending (sibling script, included in this repo)
#   - Jina Reader (free, no API key: https://r.jina.ai/<url>)
#   - Agent LLM (via gateway or direct API -- only for analysis step)
#
# Usage:
#   ./research-chain.sh                    # Full pipeline
#   ./research-chain.sh --dry-run          # Gather URLs only, no LLM calls
#   ./research-chain.sh --sources hn       # HN only (skip RSS)
#   ./research-chain.sh --sources rss      # RSS only (skip HN)
#   ./research-chain.sh --max 3            # Limit to 3 new URLs
#
# Schedule: Once daily via systemd timer or cron
# =============================================================================
set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
OPENCLAW_HOME="${OPENCLAW_HOME:-$HOME/.openclaw}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_DIR="${OPENCLAW_HOME}/data/intelligence"
SEEN_FILE="${DATA_DIR}/seen-urls.txt"
OUTPUT_FILE="${DATA_DIR}/RESEARCH-NOTES.md"
RSS_FEEDS_FILE="${OPENCLAW_HOME}/config/rss-feeds.txt"
GATEWAY_URL="${GATEWAY_URL:-http://localhost:18789}"
JINA_PREFIX="https://r.jina.ai/"
MAX_URLS=5
DRY_RUN=false
SOURCES="all"  # all | hn | rss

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
    --dry-run)   DRY_RUN=true; shift ;;
    --sources)   SOURCES="$2"; shift 2 ;;
    --max)       MAX_URLS="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: $(basename "$0") [--dry-run] [--sources hn|rss|all] [--max N]"
      exit 0
      ;;
    *) die "Unknown argument: $1" ;;
  esac
done

# ---------------------------------------------------------------------------
# Setup
# ---------------------------------------------------------------------------
mkdir -p "$DATA_DIR"
touch "$SEEN_FILE"

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

URLS_FILE="${WORK_DIR}/urls.tsv"
touch "$URLS_FILE"

log "Research chain starting (sources=$SOURCES, max=$MAX_URLS, dry_run=$DRY_RUN)"

# ---------------------------------------------------------------------------
# Phase 1a: Gather URLs from HN trending
# ---------------------------------------------------------------------------
gather_hn() {
  log "Phase 1a: Fetching HN trending stories..."

  local hn_script="${SCRIPT_DIR}/hn-trending"
  if [[ ! -x "$hn_script" ]]; then
    warn "hn-trending not found at $hn_script -- skipping HN"
    return
  fi

  local hn_json
  hn_json=$("$hn_script" --json --filter tech 2>/dev/null) || {
    warn "hn-trending failed -- skipping HN source"
    return
  }

  echo "$hn_json" | jq -r \
    '.[] | select(.url != null and .url != "") | [.url, .title, "hn"] | @tsv' \
    >> "$URLS_FILE" 2>/dev/null || true

  local count
  count=$(echo "$hn_json" | jq -r \
    '[.[] | select(.url != null and .url != "")] | length' 2>/dev/null || echo 0)
  log "  HN: found $count stories with URLs"
}

# ---------------------------------------------------------------------------
# Phase 1b: Gather URLs from RSS feeds (blogwatcher)
# ---------------------------------------------------------------------------
gather_rss() {
  log "Phase 1b: Fetching RSS feeds..."

  if [[ ! -f "$RSS_FEEDS_FILE" ]]; then
    warn "No RSS feeds config at $RSS_FEEDS_FILE -- skipping RSS"
    log "  Hint: Create $RSS_FEEDS_FILE with one feed URL per line"
    return
  fi

  local feed_count=0
  local item_count=0

  while IFS= read -r feed_url || [[ -n "$feed_url" ]]; do
    [[ -z "$feed_url" || "$feed_url" == \#* ]] && continue
    feed_count=$((feed_count + 1))

    local feed_content
    feed_content=$(curl -sS --max-time 15 \
      -H "Accept: application/json" \
      "${JINA_PREFIX}${feed_url}" 2>/dev/null) || {
      warn "  Failed to fetch RSS feed: $feed_url"
      continue
    }

    # Extract markdown links [title](url) from Jina JSON response
    local links
    links=$(echo "$feed_content" | jq -r '.data.content // empty' 2>/dev/null \
      | grep -oP '\[([^\]]+)\]\((https?://[^\)]+)\)' \
      | sed -E 's/\[([^\]]+)\]\((https?:\/\/[^\)]+)\)/\2\t\1\trss/' \
      | head -10) || true

    if [[ -n "$links" ]]; then
      echo "$links" >> "$URLS_FILE"
      local link_count
      link_count=$(echo "$links" | wc -l)
      item_count=$((item_count + link_count))
    fi
  done < "$RSS_FEEDS_FILE"

  log "  RSS: scanned $feed_count feeds, found $item_count items"
}

# ---------------------------------------------------------------------------
# Phase 2: Deduplicate against seen URLs
# ---------------------------------------------------------------------------
deduplicate() {
  log "Phase 2: Deduplicating against $(wc -l < "$SEEN_FILE" | tr -d ' ') seen URLs..."

  local new_file="${WORK_DIR}/new-urls.tsv"
  touch "$new_file"

  while IFS=$'\t' read -r url title source; do
    [[ -z "$url" ]] && continue
    local normalized
    normalized=$(echo "$url" | sed 's/#.*$//' | sed 's/\/$//')

    if ! grep -qF "$normalized" "$SEEN_FILE" 2>/dev/null; then
      printf '%s\t%s\t%s\n' "$url" "$title" "$source" >> "$new_file"
    fi
  done < "$URLS_FILE"

  local total_new
  total_new=$(wc -l < "$new_file" | tr -d ' ')
  if [[ "$total_new" -gt "$MAX_URLS" ]]; then
    head -n "$MAX_URLS" "$new_file" > "${WORK_DIR}/limited.tsv"
    mv "${WORK_DIR}/limited.tsv" "$new_file"
    log "  Trimmed from $total_new to $MAX_URLS new URLs"
  fi

  URLS_FILE="$new_file"
  local count
  count=$(wc -l < "$URLS_FILE" | tr -d ' ')
  log "  New URLs to process: $count"

  if [[ "$count" -eq 0 ]]; then
    log "No new URLs found. Research chain complete (no updates)."
    exit 0
  fi
}

# ---------------------------------------------------------------------------
# Phase 3: Summarize via Jina Reader (free, no API key)
# ---------------------------------------------------------------------------
summarize_articles() {
  log "Phase 3: Summarizing articles via Jina Reader..."

  local summaries_file="${WORK_DIR}/summaries.md"
  local idx=0

  while IFS=$'\t' read -r url title source; do
    [[ -z "$url" ]] && continue
    idx=$((idx + 1))
    log "  [$idx] Fetching: $title"

    local content
    content=$(curl -sS --max-time 30 \
      -H "Accept: text/markdown" \
      "${JINA_PREFIX}${url}" 2>/dev/null) || {
      warn "  Failed to fetch $url -- skipping"
      continue
    }

    # Trim to ~2000 chars to keep LLM context small
    local trimmed
    trimmed=$(echo "$content" | head -c 2000)

    {
      echo "---"
      echo "### [$title]($url)"
      echo "**Source:** $source | **Fetched:** $(date '+%Y-%m-%d %H:%M')"
      echo ""
      echo "$trimmed"
      echo ""
    } >> "$summaries_file"

  done < "$URLS_FILE"

  if [[ ! -s "$summaries_file" ]]; then
    warn "No articles could be fetched. Aborting."
    exit 1
  fi

  log "  Summarized $idx articles"
}

# ---------------------------------------------------------------------------
# Phase 4: Agent analysis (~3-5 LLM calls, the only cost)
# ---------------------------------------------------------------------------
analyze_with_llm() {
  if [[ "$DRY_RUN" == "true" ]]; then
    log "Phase 4: SKIPPED (dry run mode)"
    log "Collected articles saved to: ${WORK_DIR}/summaries.md"
    cat "${WORK_DIR}/summaries.md"
    return
  fi

  log "Phase 4: Agent analyzing relevance..."

  local summaries
  summaries=$(cat "${WORK_DIR}/summaries.md")

  local prompt="You are an intelligence analyst for an AI automation agency. Analyze these articles and produce a structured brief.

For each article:
1. **One-line summary** (what it is about)
2. **Relevance score** (1-5, where 5 = directly actionable for our business)
3. **Key takeaway** (one sentence: what we should do or know)
4. **Tags** (e.g., #ai-agents, #automation, #market-trend, #competitor, #technical)

Then provide:
- **Top Signal**: The single most important thing from this research
- **Action Items**: 0-3 concrete things we could do based on this intelligence

Focus areas: AI agents, automation, SaaS, social media automation, AI security, developer tools.
Be concise. Skip anything below relevance 2.

Articles to analyze:"

  local full_prompt
  full_prompt=$(printf '%s\n\n%s' "$prompt" "$summaries")

  local analysis=""

  # Attempt via agent gateway (if running)
  if curl -sS --max-time 5 "${GATEWAY_URL}/health" >/dev/null 2>&1; then
    log "  Using agent gateway at $GATEWAY_URL"
    analysis=$(curl -sS --max-time 120 \
      -X POST "${GATEWAY_URL}/v1/chat/completions" \
      -H "Content-Type: application/json" \
      -d "$(jq -n --arg prompt "$full_prompt" '{
        model: "gemini-2.5-flash",
        messages: [{role: "user", content: $prompt}],
        max_tokens: 2000
      }')" 2>/dev/null \
      | jq -r '.choices[0].message.content // empty' 2>/dev/null) || true
  fi

  # Fallback: output raw summaries if no LLM available
  if [[ -z "$analysis" ]]; then
    warn "  LLM analysis unavailable -- outputting raw summaries only"
    analysis="*LLM analysis unavailable. Raw article summaries below.*

${summaries}"
  fi

  echo "$analysis" > "${WORK_DIR}/analysis.md"
  log "  Analysis complete"
}

# ---------------------------------------------------------------------------
# Phase 5: Write RESEARCH-NOTES.md
# ---------------------------------------------------------------------------
write_output() {
  log "Phase 5: Writing RESEARCH-NOTES.md..."

  local today
  today=$(date '+%Y-%m-%d')
  local analysis_content=""

  if [[ -f "${WORK_DIR}/analysis.md" ]]; then
    analysis_content=$(cat "${WORK_DIR}/analysis.md")
  fi

  # Build URL list
  local url_list=""
  while IFS=$'\t' read -r url title source; do
    url_list="${url_list}
- [${title}](${url}) [${source}]"
  done < "$URLS_FILE"

  # If file exists with today date, append; otherwise create fresh
  if [[ -f "$OUTPUT_FILE" ]] && head -5 "$OUTPUT_FILE" | grep -q "$today"; then
    log "  Appending to existing notes for $today"
    {
      echo ""
      echo "---"
      echo ""
      echo "## Update $(date '+%H:%M')"
      echo ""
      echo "$analysis_content"
    } >> "$OUTPUT_FILE"
  else
    {
      echo "# Research Notes -- $today"
      echo "> Auto-generated by research-chain.sh | $(date '+%H:%M')"
      echo ""
      echo "$analysis_content"
      echo ""
      echo "---"
      echo ""
      echo "### URLs Processed"
      echo "$url_list"
      echo ""
      echo "---"
      echo "*Pipeline: RSS + HN -> Jina Reader -> Agent Analysis | Cost: ~3-5 LLM calls*"
    } > "$OUTPUT_FILE"
  fi

  log "  Written to $OUTPUT_FILE"
}

# ---------------------------------------------------------------------------
# Phase 6: Mark URLs as seen + distribute to agent workspaces
# ---------------------------------------------------------------------------
mark_seen_and_distribute() {
  log "Phase 6: Recording seen URLs and distributing..."

  while IFS=$'\t' read -r url title source; do
    [[ -z "$url" ]] && continue
    local normalized
    normalized=$(echo "$url" | sed 's/#.*$//' | sed 's/\/$//')
    echo "$normalized" >> "$SEEN_FILE"
  done < "$URLS_FILE"

  sort -u "$SEEN_FILE" -o "$SEEN_FILE"
  log "  Seen URLs database: $(wc -l < "$SEEN_FILE" | tr -d ' ') entries"

  local distributed=0
  if [[ -d "${OPENCLAW_HOME}/workspaces" ]]; then
    for workspace in "${OPENCLAW_HOME}"/workspaces/*/; do
      [[ -d "$workspace" ]] || continue
      cp "$OUTPUT_FILE" "${workspace}/RESEARCH-NOTES.md" 2>/dev/null && {
        distributed=$((distributed + 1))
      }
    done
  fi

  log "  Distributed to $distributed agent workspaces"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
  case "$SOURCES" in
    all) gather_hn; gather_rss ;;
    hn)  gather_hn ;;
    rss) gather_rss ;;
    *)   die "Unknown source: $SOURCES (use: all, hn, rss)" ;;
  esac

  deduplicate
  summarize_articles
  analyze_with_llm

  if [[ "$DRY_RUN" == "false" ]]; then
    write_output
    mark_seen_and_distribute
  fi

  log "Research chain complete."
}

main
