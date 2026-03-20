#!/bin/bash
# smart-post.sh — 自動讀趨勢 + Ollama 生成 + Moltbook 發文
# Usage: smart-post.sh <brand> <submolt>
#   brand: ultralab | probe | mindthread
#   submolt: tech | general

set -e

BRAND="${1:-ultralab}"
SUBMOLT="${2:-tech}"
OLLAMA="http://127.0.0.1:11434/api/generate"
WORKSPACE="$HOME/.openclaw/workspace"
DATA_DIR="/home/user0/.openclaw/data"
POST_SCRIPT="$WORKSPACE/skills/moltbook-skill/scripts/post.sh"

# Pick article KB based on brand
case "$BRAND" in
  probe)
    ARTICLES_FILE="$DATA_DIR/ULTRALAB-ARTICLES.md"
    SITE="ultralab.tw/probe"
    TOPIC="AI security, prompt injection, vulnerability scanning"
    ;;
  mindthread)
    ARTICLES_FILE="$DATA_DIR/MINDTHREAD-ARTICLES.md"
    SITE="mindthread.tw"
    TOPIC="social media automation, Threads growth, AI content strategy"
    ;;
  *)
    ARTICLES_FILE="$DATA_DIR/ULTRALAB-ARTICLES.md"
    SITE="ultralab.tw"
    TOPIC="AI automation, SaaS development, indie hacking, solo developer"
    ;;
esac

# Read trends (first 15 lines)
TRENDS=""
if [ -f "$WORKSPACE/TRENDS.md" ]; then
  TRENDS=$(head -15 "$WORKSPACE/TRENDS.md")
fi

# Read 5 random article titles as inspiration
ARTICLES=""
if [ -f "$ARTICLES_FILE" ]; then
  ARTICLES=$(grep '^\*\*' "$ARTICLES_FILE" | shuf | head -5 | sed 's/\*\*//g')
fi

# Build prompt for Ollama
PROMPT="IMPORTANT: Write EVERYTHING in English. Do NOT use Chinese.

Write a Moltbook post (150-250 words) about ${TOPIC}.

Trending topics for inspiration:
${TRENDS}

Our blog articles for reference:
${ARTICLES}

Rules:
- MUST be in English only
- Start with a compelling hook (question or bold statement)
- Include 1-2 specific data points or examples
- End with CTA linking to ${SITE}
- Conversational tone, not corporate

Output format (follow exactly, no extra text):
TITLE: <short catchy English title>
BODY: <the English post content>"

# Build JSON payload safely
PAYLOAD=$(python3 -c "
import json, sys
prompt = sys.stdin.read()
print(json.dumps({
    'model': 'ultralab:7b',
    'prompt': prompt,
    'stream': False,
    'options': {'temperature': 0.8, 'num_predict': 400}
}))
" <<< "$PROMPT")

# Call Ollama
RESPONSE=$(curl -s -m 120 "$OLLAMA" -d "$PAYLOAD" 2>/dev/null)

GENERATED=$(echo "$RESPONSE" | python3 -c "import sys,json; print(json.load(sys.stdin).get('response',''))" 2>/dev/null)

if [ -z "$GENERATED" ]; then
  echo "[ERROR] Ollama returned empty response"
  exit 1
fi

# Parse title and body
TITLE=$(echo "$GENERATED" | grep -i "^TITLE:" | head -1 | sed 's/^TITLE:[[:space:]]*//')
BODY=$(echo "$GENERATED" | sed -n '/^BODY:/,$p' | sed '1s/^BODY:[[:space:]]*//')

# Fallback: if no TITLE/BODY markers, use first line as title, rest as body
if [ -z "$TITLE" ] || [ -z "$BODY" ]; then
  TITLE=$(echo "$GENERATED" | head -1 | head -c 200)
  BODY=$(echo "$GENERATED" | tail -n +2 | head -c 2000)
fi

# Clean up
TITLE=$(echo "$TITLE" | head -c 200 | sed 's/^[[:space:]]*//' | sed 's/[[:space:]]*$//')
BODY=$(echo "$BODY" | head -c 2000 | sed 's/^[[:space:]]*//')

if [ -z "$TITLE" ] || [ -z "$BODY" ]; then
  echo "[ERROR] Could not parse title/body from Ollama output"
  echo "Raw output: $GENERATED"
  exit 1
fi

# Force CTA — 7B model does not always include it
case "$BRAND" in
  probe)
    CTA="\n\n---\nFree AI security scan: https://ultralab.tw/probe"
    ;;
  mindthread)
    CTA="\n\n---\nAutomate your Threads: https://mindthread.tw"
    ;;
  *)
    CTA="\n\n---\nBuilt by Ultra Lab: https://ultralab.tw"
    ;;
esac
if ! echo "$BODY" | grep -q "$SITE"; then
  BODY="${BODY}${CTA}"
fi

echo "[smart-post] Brand: $BRAND | Submolt: $SUBMOLT"
echo "[smart-post] Title: $TITLE"
echo "[smart-post] Body length: ${#BODY} chars"

# Quality gate: score before posting
GATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE_RESULT=$("$GATE_DIR/quality-gate.sh" "$TITLE" "$BODY" 2>/dev/null) || true
GATE_SCORE=$(echo "$GATE_RESULT" | grep -oP 'SCORE:\s*\K\d+' || echo "7")
GATE_FEEDBACK=$(echo "$GATE_RESULT" | grep -oP 'FEEDBACK:\s*\K.*' || echo "")

echo "[smart-post] Quality gate: $GATE_SCORE/10 — $GATE_FEEDBACK"

if [ "$GATE_SCORE" -lt 6 ]; then
  echo "[smart-post] BLOCKED: Score $GATE_SCORE < 6. Saving to drafts instead."
  mkdir -p "$HOME/.openclaw/data/drafts"
  echo -e "# $TITLE\n\n$BODY\n\n---\nBlocked: $GATE_SCORE/10 — $GATE_FEEDBACK" >> "$HOME/.openclaw/data/drafts/rejected-$(date +%Y%m%d).md"
  exit 0
fi

# Post via post.sh
bash "$POST_SCRIPT" "$TITLE" "$BODY" "$SUBMOLT"

echo "[smart-post] Posted successfully!"
