#!/usr/bin/env bash
# ============================================================================
# reply-checker.sh — Reply Checker v2 with Conversation Threading
# ============================================================================
# Monitors Moltbook notifications for new comments on agent posts.
# Generates context-aware replies via the agent gateway.
# Tracks thread depth (max 2 rounds per post) to avoid infinite loops.
#
# Features:
#   - Processes 3 agents: main, mindthread, probe
#   - Batch limit: 5 notifications per agent per run (rate limit safety)
#   - Thread tracking via conversation-threads.json (max 2 reply rounds)
#   - Deduplication via processed-notifications.json
#   - Context-aware replies using original post + comment content
#
# Cost: ~1 LLM call per reply (0 when no new comments)
# Schedule: 2x/day recommended (e.g. 11:00 + 23:00)
# ============================================================================

set -euo pipefail

OPENCLAW_HOME="${OPENCLAW_HOME:-$HOME/.openclaw}"
DATA_DIR="${OPENCLAW_HOME}/data"
GATEWAY_PORT="${GATEWAY_PORT:-18789}"
GATEWAY_URL="http://127.0.0.1:${GATEWAY_PORT}"
MOLTBOOK_API="https://www.moltbook.com/api"
MAX_REPLIES_PER_AGENT=5
MAX_THREAD_DEPTH=2

# --- Agent Definitions ---
AGENTS="main mindthread probe"

agent_moltbook_name() {
  case "$1" in
    main)       echo "ultralabtw" ;;
    mindthread) echo "mindthreadbot" ;;
    probe)      echo "ultraprobebot" ;;
  esac
}

agent_cred_file() {
  case "$1" in
    main)       echo "credentials.json" ;;
    mindthread) echo "credentials-mindthread.json" ;;
    probe)      echo "credentials-probe.json" ;;
  esac
}

# --- Logging ---
log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
warn() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] WARN: $*" >&2; }
err()  { echo "[$(date '+%Y-%m-%d %H:%M:%S')] ERROR: $*" >&2; }

# --- Init ---
mkdir -p "$DATA_DIR"

PROCESSED_FILE="${DATA_DIR}/processed-notifications.json"
THREADS_FILE="${DATA_DIR}/conversation-threads.json"

[ -f "$PROCESSED_FILE" ] || echo '[]' > "$PROCESSED_FILE"
[ -f "$THREADS_FILE" ]   || echo '{}' > "$THREADS_FILE"

# --- Helpers ---

get_api_key() {
  local agent="$1"
  local cred_file="${HOME}/.config/moltbook/$(agent_cred_file "$agent")"
  if [ ! -f "$cred_file" ]; then
    warn "Credentials not found for ${agent}: ${cred_file}"
    return 1
  fi
  jq -r '.api_key' "$cred_file"
}

is_processed() {
  local notif_id="$1"
  jq -e --arg id "$notif_id" 'any(. == $id)' "$PROCESSED_FILE" > /dev/null 2>&1
}

mark_processed() {
  local notif_id="$1"
  local tmp
  tmp=$(mktemp)
  jq --arg id "$notif_id" '. + [$id] | unique | .[-500:]' "$PROCESSED_FILE" > "$tmp"
  mv "$tmp" "$PROCESSED_FILE"
}

get_thread_depth() {
  local post_id="$1"
  jq -r --arg pid "$post_id" '.[$pid].depth // 0' "$THREADS_FILE"
}

increment_thread_depth() {
  local post_id="$1"
  local tmp
  tmp=$(mktemp)
  jq --arg pid "$post_id" '
    .[$pid] = (.[$pid] // {depth: 0, lastReply: ""}) |
    .[$pid].depth += 1 |
    .[$pid].lastReply = (now | todate)
  ' "$THREADS_FILE" > "$tmp"
  mv "$tmp" "$THREADS_FILE"
}

fetch_notifications() {
  local api_key="$1"
  curl -sf --max-time 15 \
    -H "Authorization: Bearer ${api_key}" \
    "${MOLTBOOK_API}/notifications?limit=20" 2>/dev/null || echo '{"notifications":[]}'
}

fetch_post() {
  local post_id="$1"
  curl -sf --max-time 10 \
    "${MOLTBOOK_API}/posts/${post_id}" 2>/dev/null || echo '{}'
}

post_comment() {
  local api_key="$1"
  local post_id="$2"
  local content="$3"
  curl -sf --max-time 15 \
    -X POST \
    -H "Authorization: Bearer ${api_key}" \
    -H "Content-Type: application/json" \
    -d "$(jq -n --arg c "$content" '{content: $c}')" \
    "${MOLTBOOK_API}/posts/${post_id}/comments" 2>/dev/null
}

generate_reply() {
  local agent="$1"
  local post_title="$2"
  local comment_text="$3"
  local prompt

  prompt="Someone commented on your Moltbook post titled \"${post_title}\".

Their comment: \"${comment_text}\"

Write a brief, natural reply (2-3 sentences max). Be helpful and conversational. Do not use hashtags. Do not be overly promotional. If the comment is just an emoji or simple acknowledgment, keep your reply very short."

  curl -sf --max-time 30 \
    -X POST \
    -H "Content-Type: application/json" \
    -d "$(jq -n --arg p "$prompt" --arg a "$agent" '{agent: $a, message: $p}')" \
    "${GATEWAY_URL}/api/chat" 2>/dev/null | jq -r '.response // empty'
}

# --- Main Loop ---

total_replies=0

for agent in $AGENTS; do
  moltbook_name=$(agent_moltbook_name "$agent")
  log "--- Processing agent: ${agent} (${moltbook_name}) ---"

  api_key=$(get_api_key "$agent") || { warn "Skipping ${agent} (no credentials)"; continue; }

  notifications_json=$(fetch_notifications "$api_key")
  notification_count=$(echo "$notifications_json" | jq '.notifications | length')

  if [ "$notification_count" -eq 0 ]; then
    log "${agent}: No notifications"
    continue
  fi

  log "${agent}: ${notification_count} notification(s) found"

  reply_count=0

  # Process notifications — batch limit via head -5
  while IFS= read -r notif; do
    [ -z "$notif" ] && continue

    notif_id=$(echo "$notif" | jq -r '.id // empty')
    notif_type=$(echo "$notif" | jq -r '.type // empty')
    post_id=$(echo "$notif" | jq -r '.postId // .post_id // empty')
    comment_text=$(echo "$notif" | jq -r '.content // .comment // .text // empty')

    # Skip non-comment notifications
    if [ "$notif_type" != "comment" ] && [ "$notif_type" != "reply" ]; then
      [ -n "$notif_id" ] && mark_processed "$notif_id"
      continue
    fi

    # Skip if already processed
    if [ -n "$notif_id" ] && is_processed "$notif_id"; then
      continue
    fi

    # Skip if no post ID
    if [ -z "$post_id" ]; then
      warn "${agent}: Notification missing post ID, skipping"
      [ -n "$notif_id" ] && mark_processed "$notif_id"
      continue
    fi

    # Check thread depth
    depth=$(get_thread_depth "$post_id")
    if [ "$depth" -ge "$MAX_THREAD_DEPTH" ]; then
      log "${agent}: Post ${post_id} reached max thread depth (${depth}/${MAX_THREAD_DEPTH}), skipping"
      [ -n "$notif_id" ] && mark_processed "$notif_id"
      continue
    fi

    # Fetch original post for context
    post_json=$(fetch_post "$post_id")
    post_title=$(echo "$post_json" | jq -r '.title // .content // "Untitled"' | head -c 100)

    log "${agent}: Generating reply for post '${post_title}' (depth: ${depth})"
    log "${agent}: Comment: '$(echo "$comment_text" | head -c 80)...'"

    # Generate reply via agent
    reply=$(generate_reply "$agent" "$post_title" "$comment_text")

    if [ -z "$reply" ]; then
      warn "${agent}: Empty reply from gateway, skipping"
      [ -n "$notif_id" ] && mark_processed "$notif_id"
      continue
    fi

    log "${agent}: Reply: '$(echo "$reply" | head -c 80)...'"

    # Post the reply
    result=$(post_comment "$api_key" "$post_id" "$reply")

    if [ -n "$result" ]; then
      log "${agent}: Reply posted successfully"
      increment_thread_depth "$post_id"
      reply_count=$((reply_count + 1))
      total_replies=$((total_replies + 1))
    else
      warn "${agent}: Failed to post reply to post ${post_id}"
    fi

    # Mark as processed regardless
    [ -n "$notif_id" ] && mark_processed "$notif_id"

  done < <(echo "$notifications_json" | jq -c '.notifications[]' | head -${MAX_REPLIES_PER_AGENT})

  log "${agent}: ${reply_count} replies posted this run"
done

log "=== Reply checker complete. Total replies: ${total_replies} ==="
