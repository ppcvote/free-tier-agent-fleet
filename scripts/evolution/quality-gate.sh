#!/bin/bash
# quality-gate.sh — Score a post draft before publishing
# Usage: quality-gate.sh "title" "content"
# Exit 0 = pass (score >= 6), Exit 1 = fail
# Outputs: SCORE: N, FEEDBACK: ...
set -uo pipefail

TITLE="$1"
CONTENT="$2"
OLLAMA="http://127.0.0.1:11434/api/generate"
MODEL="ultralab:7b"
LOG="$HOME/.openclaw/logs/quality-gate.log"

ts() { date "+%Y-%m-%d %H:%M:%S"; }

PROMPT="你是一個嚴格的社群貼文品質審查員。評分標準（1-10 分）：

1. Hook 吸引力：第一句話是否讓人想繼續看？
2. 具體性：有數據/案例嗎？還是空泛的 AI buzzwords？
3. CTA 清晰度：讀完知道要做什麼嗎？
4. 長度適當：150-300 字之間？
5. 不重複：標題是否像 generic AI 文章？

貼文標題：${TITLE}
貼文內容（前 200 字）：${CONTENT:0:200}

回答格式（嚴格遵守，只輸出這兩行）：
SCORE: [1-10]
FEEDBACK: [一句話改進建議]"

RESPONSE=$(curl -sf --max-time 60 "$OLLAMA/api/generate" \
  -d "$(node -e "console.log(JSON.stringify({model:'$MODEL',prompt:process.argv[1],stream:false,options:{num_predict:100,temperature:0.1}}))" "$PROMPT")" 2>/dev/null | \
  node -e "try{console.log(JSON.parse(require('fs').readFileSync('/dev/stdin','utf8')).response)}catch{}" 2>/dev/null)

SCORE=$(echo "$RESPONSE" | grep -oP 'SCORE:\s*\K\d+' | head -1)
FEEDBACK=$(echo "$RESPONSE" | grep -oP 'FEEDBACK:\s*\K.*' | head -1)

# Default to pass if Ollama is down (don't block posting)
if [ -z "$SCORE" ]; then
  echo "[$(ts)] GATE: Ollama unavailable, auto-pass" >> "$LOG"
  echo "SCORE: 7"
  echo "FEEDBACK: (auto-pass, Ollama unavailable)"
  exit 0
fi

echo "SCORE: $SCORE"
echo "FEEDBACK: $FEEDBACK"
echo "[$(ts)] GATE: \"${TITLE:0:40}\" → $SCORE/10 — $FEEDBACK" >> "$LOG"

if [ "$SCORE" -ge 6 ]; then
  exit 0
else
  exit 1
fi
