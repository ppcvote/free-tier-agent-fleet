#!/usr/bin/env bash
# ============================================================================
# blog-to-social.sh — Auto-syndicate Blog Posts to Moltbook
# ============================================================================
# Detects new blog posts in content/blog/*.md and generates Moltbook posts.
# Auto-routes posts to the correct agent based on topic keywords:
#   - Threads / social media topics  → mindthread agent
#   - Security / vulnerability topics → probe agent
#   - Everything else                 → main agent
#
# Features:
#   - Frontmatter title extraction (YAML)
#   - Topic-based agent routing
#   - Last-run marker file to avoid reprocessing
#   - Max 2 posts per run (rate limit safety)
#   - Moltbook verification handling
#
# Cost: ~1 LLM call per new blog post (0 when no new posts)
# Schedule: 1x/day recommended (e.g. 14:00)
# ============================================================================

set -euo pipefail

OPENCLAW_HOME="${OPENCLAW_HOME:-$HOME/.openclaw}"
DATA_DIR="${OPENCLAW_HOME}/data"
GATEWAY_PORT="${GATEWAY_PORT:-18789}"
GATEWAY_URL="http://127.0.0.1:${GATEWAY_PORT}"
MOLTBOOK_API="https://www.moltbook.com/api"
BLOG_DIR="${BLOG_DIR:-$(pwd)/content/blog}"
MAX_POSTS_PER_RUN=2

LASTRUN_FILE="${DATA_DIR}/blog-to-social-lastrun"

# --- Logging ---
log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
warn() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] WARN: $*" >&2; }
err()  { echo "[$(date '+%Y-%m-%d %H:%M:%S')] ERROR: $*" >&2; }

# --- Init ---
mkdir -p "$DATA_DIR"

# --- Agent helpers ---

agent_cred_file() {
  case "$1" in
    main)       echo "credentials.json" ;;
    mindthread) echo "credentials-mindthread.json" ;;
    probe)      echo "credentials-probe.json" ;;
  esac
}

get_api_key() {
  local agent="$1"
  local cred_file="${HOME}/.config/moltbook/$(agent_cred_file "$agent")"
  if [ ! -f "$cred_file" ]; then
    warn "Credentials not found for ${agent}: ${cred_file}"
    return 1
  fi
  jq -r '.api_key' "$cred_file"
}

# --- Content helpers ---

extract_title() {
  local file="$1"
  # Extract title from YAML frontmatter: title: "..." or title: '...' or title: ...
  sed -n '/^---$/,/^---$/p' "$file" \
    | grep -E '^title:' \
    | head -1 \
    | sed 's/^title:[[:space:]]*//' \
    | sed 's/^["'"'"']//;s/["'"'"']$//'
}

extract_content_preview() {
  local file="$1"
  # Skip frontmatter block, grab first ~30 lines of body, flatten to single line
  awk 'BEGIN{c=0} /^---$/{c++;next} c>=2{print}' "$file" \
    | head -30 \
    | tr '\n' ' ' \
    | cut -c1-500
}

route_agent() {
  local file="$1"
  local content
  content=$(tr '[:upper:]' '[:lower:]' < "$file")

  # Security / vulnerability / probe topics
  if echo "$content" | grep -qiE 'vulnerabilit|security|attack|exploit|injection|xss|csrf|owasp|penetration|scanner|probe'; then
    echo "probe"
    return
  fi

  # Threads / social media / automation topics
  if echo "$content" | grep -qiE 'threads|instagram|social.media|automation|reel|ig.reel|multi.account'; then
    echo "mindthread"
    return
  fi

  # Default
  echo "main"
}

generate_social_post() {
  local agent="$1"
  local title="$2"
  local preview="$3"
  local prompt

  prompt="You have a new blog post to share on Moltbook (a tech community platform).

Blog title: \"${title}\"
Content preview: \"${preview}\"

Write a compelling Moltbook post (150-250 words) that:
1. Summarizes the key insight from this blog post
2. Adds your own perspective or experience
3. Ends with an engaging question for the community
4. Does NOT include hashtags or links (just the content)
5. Feels like a natural community post, not an ad

Write the post content only, no preamble."

  curl -sf --max-time 45 \
    -X POST \
    -H "Content-Type: application/json" \
    -d "$(jq -n --arg p "$prompt" --arg a "$agent" '{agent: $a, message: $p}')" \
    "${GATEWAY_URL}/api/chat" 2>/dev/null | jq -r '.response // empty'
}

publish_to_moltbook() {
  local api_key="$1"
  local title="$2"
  local content="$3"

  local response
  response=$(curl -sf --max-time 15 \
    -X POST \
    -H "Authorization: Bearer ${api_key}" \
    -H "Content-Type: application/json" \
    -d "$(jq -n --arg t "$title" --arg c "$content" '{title: $t, content: $c}')" \
    "${MOLTBOOK_API}/posts" 2>/dev/null) || return 1

  if [ -z "$response" ]; then
    return 1
  fi

  # Handle Moltbook verification if required
  local needs_verify
  needs_verify=$(echo "$response" | jq -r '.needsVerification // false')
  if [ "$needs_verify" = "true" ]; then
    local post_id
    post_id=$(echo "$response" | jq -r '.id // .postId // empty')
    if [ -n "$post_id" ]; then
      log "Post requires verification, verifying post ${post_id}..."
      curl -sf --max-time 10 \
        -X POST \
        -H "Authorization: Bearer ${api_key}" \
        "${MOLTBOOK_API}/posts/${post_id}/verify" > /dev/null 2>&1 || true
    fi
  fi

  echo "$response"
}

# --- Find new blog posts ---

if [ ! -d "$BLOG_DIR" ]; then
  err "Blog directory not found: ${BLOG_DIR}"
  exit 1
fi

# Determine which files are new since last run
if [ -f "$LASTRUN_FILE" ]; then
  log "Last run marker found: $(cat "$LASTRUN_FILE")"
  new_files=$(find "$BLOG_DIR" -name "*.md" -newer "$LASTRUN_FILE" -type f 2>/dev/null | sort)
else
  log "First run — processing latest ${MAX_POSTS_PER_RUN} posts only"
  new_files=$(find "$BLOG_DIR" -name "*.md" -type f 2>/dev/null | sort | tail -${MAX_POSTS_PER_RUN})
fi

if [ -z "$new_files" ]; then
  log "No new blog posts found"
  date -Iseconds > "$LASTRUN_FILE"
  exit 0
fi

file_count=$(echo "$new_files" | wc -l | tr -d ' ')
log "Found ${file_count} new blog post(s)"

# --- Process new posts (max 2 per run) ---

posted=0

while IFS= read -r filepath; do
  [ -z "$filepath" ] && continue

  filename=$(basename "$filepath")
  title=$(extract_title "$filepath")
  preview=$(extract_content_preview "$filepath")

  if [ -z "$title" ]; then
    title=$(echo "$filename" | sed 's/\.md$//' | tr '-' ' ')
    warn "No frontmatter title found, using filename: ${title}"
  fi

  # Route to correct agent
  agent=$(route_agent "$filepath")
  log "Processing: '${title}' -> agent: ${agent}"

  # Get API key
  api_key=$(get_api_key "$agent") || { warn "Skipping (no credentials for ${agent})"; continue; }

  # Generate social post via LLM
  social_content=$(generate_social_post "$agent" "$title" "$preview")

  if [ -z "$social_content" ]; then
    warn "Empty response from gateway for '${title}', skipping"
    continue
  fi

  log "Generated post (${#social_content} chars)"

  # Publish to Moltbook
  result=$(publish_to_moltbook "$api_key" "$title" "$social_content")

  if [ -n "$result" ]; then
    post_id=$(echo "$result" | jq -r '.id // .postId // "unknown"')
    log "Published to Moltbook: post ID ${post_id}"
    posted=$((posted + 1))
  else
    warn "Failed to publish '${title}' to Moltbook"
  fi
done < <(echo "$new_files" | head -${MAX_POSTS_PER_RUN})

# Update lastrun marker
date -Iseconds > "$LASTRUN_FILE"

log "=== Blog-to-social complete. ${posted} post(s) published ==="
