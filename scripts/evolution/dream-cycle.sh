#!/bin/bash
# dream-cycle.sh — Utilize idle GPU for background intelligence work
#
# Only runs when Ollama is NOT busy with a cron job.
# Pre-generates content drafts, deep-researches competitors, builds FAQ banks.
#
# Triggered by systemd timer during off-peak hours.
set -uo pipefail

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA="$HOME/.openclaw/data"
DRAFTS_DIR="$DATA/drafts"
LOG="$HOME/.openclaw/logs/dream-cycle.log"
OLLAMA_URL="http://127.0.0.1:11434"
MODEL="ultralab:7b"

mkdir -p "$DRAFTS_DIR" "$(dirname "$LOG")"

ts() { date "+%Y-%m-%d %H:%M:%S"; }
log() { echo "[$(ts)] $*" >> "$LOG"; }

# ─── Guard: Don't run if Ollama is busy ───
RUNNING=$(curl -sf "$OLLAMA_URL/api/ps" 2>/dev/null | node -e "
  try{const d=JSON.parse(require('fs').readFileSync('/dev/stdin','utf8'));
  console.log((d.models||[]).length)}catch{console.log(0)}" 2>/dev/null)

if [ "${RUNNING:-0}" != "0" ]; then
  log "SKIP: Ollama busy ($RUNNING models loaded with active inference)"
  exit 0
fi

# ─── Guard: Respect Gemini cooldown ───
COOLDOWN_FILE="$DATA/gemini-cooldown.lock"
GEMINI_OK=true
if [ -f "$COOLDOWN_FILE" ]; then
  COOLDOWN_UNTIL=$(cat "$COOLDOWN_FILE")
  NOW=$(date '+%Y-%m-%d %H:%M:%S')
  if [[ "$NOW" < "$COOLDOWN_UNTIL" ]]; then
    GEMINI_OK=false
  fi
fi

log "Dream cycle starting (Ollama free, Gemini: $GEMINI_OK)"

# ─── Task Selection: Round-robin through dream tasks ───
TASK_STATE="$DATA/dream-task-index.txt"
TASK_INDEX=$(cat "$TASK_STATE" 2>/dev/null || echo "0")
TASK_INDEX=$((TASK_INDEX % 4))

case $TASK_INDEX in
  0)
    # ─── DREAM 1: Pre-generate social post drafts ───
    log "DREAM: Generating post drafts"

    # Load directives if available
    DIRECTIVES=""
    [ -f "$DATA/autopost-directives.txt" ] && DIRECTIVES=$(cat "$DATA/autopost-directives.txt")

    # Load top-performing post titles for style reference
    TOP_POSTS=$(cat "$DATA/post-performance.json" 2>/dev/null | \
      node -e "try{const p=JSON.parse(require('fs').readFileSync('/dev/stdin','utf8'));
      p.sort((a,b)=>(b.score+b.comment_count*2)-(a.score+a.comment_count*2));
      console.log(p.slice(0,3).map(x=>x.title).join('\n'))}catch{}" 2>/dev/null)

    PROMPT="你是 Ultra Lab 的社群經理。根據以下成功貼文風格，預先生成 3 篇 Moltbook 貼文草稿。

成功貼文標題：
${TOP_POSTS}

${DIRECTIVES}

要求：
- 每篇 150-250 字
- 包含 hook + 數據 + CTA
- 主題分別：AI 安全、一人公司自動化、技術 build log
- 輸出格式：每篇用 --- 分隔，第一行是標題

直接輸出，不要解釋。"

    RESPONSE=$(curl -sf --max-time 120 "$OLLAMA_URL/api/generate" \
      -d "$(node -e "console.log(JSON.stringify({model:'$MODEL',prompt:process.argv[1],stream:false,options:{num_predict:1024,temperature:0.8}}))" "$PROMPT")" 2>/dev/null | \
      node -e "try{console.log(JSON.parse(require('fs').readFileSync('/dev/stdin','utf8')).response)}catch{}" 2>/dev/null)

    if [ -n "$RESPONSE" ]; then
      DRAFT_FILE="$DRAFTS_DIR/drafts-$(date +%Y%m%d-%H%M).md"
      echo "$RESPONSE" > "$DRAFT_FILE"
      # Keep only last 10 draft files
      ls -t "$DRAFTS_DIR"/drafts-*.md 2>/dev/null | tail -n +11 | xargs rm -f 2>/dev/null
      log "DREAM: Saved 3 drafts to $DRAFT_FILE"
    else
      log "DREAM: Draft generation failed (empty response)"
    fi
    ;;

  1)
    # ─── DREAM 2: Competitor deep-scan ───
    log "DREAM: Competitor analysis"

    COMP_FILE="$WORKSPACE/COMPETITOR-INTEL.md"

    # Pick a competitor to research (rotate through known competitors)
    COMPETITORS=("mindos.ai" "chatbase.co" "botpress.com" "voiceflow.com" "relevanceai.com")
    COMP_INDEX=$(($(date +%j) % ${#COMPETITORS[@]}))
    TARGET="${COMPETITORS[$COMP_INDEX]}"

    PROMPT="分析 $TARGET 這家公司的產品定位。根據你的知識回答：
1. 他們的主要產品和定價
2. 他們的目標客群
3. 跟 Ultra Lab 產品線（MindThread, UltraProbe, AI Agent Fleet）的差異
4. Ultra Lab 可以學習什麼

簡潔回答，每點 2-3 句。"

    RESPONSE=$(curl -sf --max-time 90 "$OLLAMA_URL/api/generate" \
      -d "$(node -e "console.log(JSON.stringify({model:'$MODEL',prompt:process.argv[1],stream:false,options:{num_predict:512,temperature:0.3}}))" "$PROMPT")" 2>/dev/null | \
      node -e "try{console.log(JSON.parse(require('fs').readFileSync('/dev/stdin','utf8')).response)}catch{}" 2>/dev/null)

    if [ -n "$RESPONSE" ]; then
      echo -e "\n## $TARGET ($(date +%Y-%m-%d) dream-scan)\n$RESPONSE\n" >> "$COMP_FILE"
      # Trim to last 5KB
      tail -c 5000 "$COMP_FILE" > "$COMP_FILE.tmp" && mv "$COMP_FILE.tmp" "$COMP_FILE"
      log "DREAM: Competitor analysis for $TARGET saved"
    fi
    ;;

  2)
    # ─── DREAM 3: FAQ bank for customer conversations ───
    log "DREAM: Building FAQ bank"

    FAQ_FILE="$DATA/faq-bank.json"

    PROMPT="你是 Ultra Lab 的客服 AI。生成 5 個客戶最常問的問題和完美回答。

產品：
- MindThread (Threads 自動化, NT\$1,990-14,990/月)
- UltraProbe (AI 安全掃描, 免費)
- AI Agent Fleet (自動化部署, NT\$25,000 起)

每個 Q&A 用 JSON 格式：{\"q\":\"問題\",\"a\":\"回答\",\"product\":\"產品名\"}
輸出 JSON array，不要其他文字。"

    RESPONSE=$(curl -sf --max-time 90 "$OLLAMA_URL/api/generate" \
      -d "$(node -e "console.log(JSON.stringify({model:'$MODEL',prompt:process.argv[1],stream:false,options:{num_predict:800,temperature:0.5}}))" "$PROMPT")" 2>/dev/null | \
      node -e "try{console.log(JSON.parse(require('fs').readFileSync('/dev/stdin','utf8')).response)}catch{}" 2>/dev/null)

    # Try to parse as JSON, merge with existing
    if [ -n "$RESPONSE" ]; then
      node -e "
        const fs=require('fs');
        let existing=[];
        try{existing=JSON.parse(fs.readFileSync('$FAQ_FILE','utf8'))}catch{}
        try{
          // Extract JSON array from response
          const match='$RESPONSE'.match(/\[[\s\S]*\]/);
          if(match){
            const newFaqs=JSON.parse(match[0]);
            // Dedup by question similarity (simple)
            const existingQs=new Set(existing.map(x=>x.q.slice(0,20)));
            for(const faq of newFaqs){
              if(!existingQs.has(faq.q.slice(0,20))){
                existing.push(faq);
              }
            }
            // Keep max 50
            if(existing.length>50) existing=existing.slice(-50);
            fs.writeFileSync('$FAQ_FILE',JSON.stringify(existing,null,2));
            console.log('Merged '+newFaqs.length+' FAQs (total: '+existing.length+')');
          }
        }catch(e){console.log('Parse error: '+e.message)}
      " 2>/dev/null
      log "DREAM: FAQ bank updated"
    fi
    ;;

  3)
    # ─── DREAM 4: Self-improvement reflection ───
    log "DREAM: Self-improvement analysis"

    # Read recent logs to identify patterns
    RECENT_ERRORS=$(grep -h "ERROR\|FAIL\|429\|timeout" "$HOME/.openclaw/logs/"*.log 2>/dev/null | tail -20)
    RECENT_HEALS=$(grep -h "FIX-OK\|FIX-FAIL\|DETECT" "$HOME/.openclaw/logs/self-heal.log" 2>/dev/null | tail -10)

    PROMPT="你是一個 DevOps AI。分析以下系統日誌，找出重複出現的問題模式，並建議預防措施。

最近錯誤：
$RECENT_ERRORS

最近自我修復：
$RECENT_HEALS

回答：
1. 最常出現的問題是什麼？
2. 有什麼 pattern（時間、觸發條件）？
3. 可以預防的具體措施（一句話一個）

簡潔回答。"

    RESPONSE=$(curl -sf --max-time 90 "$OLLAMA_URL/api/generate" \
      -d "$(node -e "console.log(JSON.stringify({model:'$MODEL',prompt:process.argv[1],stream:false,options:{num_predict:512,temperature:0.2}}))" "$PROMPT")" 2>/dev/null | \
      node -e "try{console.log(JSON.parse(require('fs').readFileSync('/dev/stdin','utf8')).response)}catch{}" 2>/dev/null)

    if [ -n "$RESPONSE" ]; then
      echo -e "\n## Dream Reflection ($(date '+%Y-%m-%d %H:%M'))\n$RESPONSE\n" >> "$DATA/dream-reflections.md"
      # Trim to last 3KB
      tail -c 3000 "$DATA/dream-reflections.md" > "$DATA/dream-reflections.md.tmp" && \
        mv "$DATA/dream-reflections.md.tmp" "$DATA/dream-reflections.md"
      log "DREAM: Self-improvement reflection saved"
    fi
    ;;
esac

# Advance task index
echo $(( (TASK_INDEX + 1) % 4 )) > "$TASK_STATE"

log "Dream cycle complete (task $TASK_INDEX)"
