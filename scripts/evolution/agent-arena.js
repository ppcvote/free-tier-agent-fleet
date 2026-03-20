#!/usr/bin/env node
/**
 * agent-arena.js — Adversarial Evolution System
 *
 * Each agent's posts get scored by Ollama.
 * Top performers get more posting slots; weak ones get prompt mutations.
 * Runs weekly after post-stats collection.
 *
 * Scoring criteria:
 * - Engagement (upvotes + comments)
 * - Hook quality (first sentence grab)
 * - CTA effectiveness (clear action)
 * - Data specificity (numbers, not fluff)
 */

const fs = require('fs');
const { execSync } = require('child_process');

const HOME = process.env.HOME || '/home/user0';
const DATA = `${HOME}/.openclaw/data`;
const LOG = `${HOME}/.openclaw/logs/agent-arena.log`;
const ARENA_FILE = `${DATA}/arena-scores.json`;
const OLLAMA_URL = 'http://127.0.0.1:11434';
const MODEL = 'ultralab:7b';

function log(msg) {
  const ts = new Date().toISOString().replace('T', ' ').slice(0, 19);
  fs.appendFileSync(LOG, `[${ts}] ${msg}\n`);
}

function loadJSON(path) {
  try { return JSON.parse(fs.readFileSync(path, 'utf8')); } catch { return null; }
}

async function ollamaGenerate(prompt, maxTokens = 256) {
  try {
    const resp = await fetch(`${OLLAMA_URL}/api/generate`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: MODEL,
        prompt,
        stream: false,
        options: { num_predict: maxTokens, temperature: 0.2 },
      }),
      signal: AbortSignal.timeout(60000),
    });
    const data = await resp.json();
    return data.response || '';
  } catch (e) {
    log(`Ollama error: ${e.message}`);
    return '';
  }
}

async function main() {
  log('Agent Arena starting');

  // Load post performance data
  const posts = loadJSON(`${DATA}/post-performance.json`);
  if (!posts || posts.length === 0) {
    log('No posts to evaluate');
    return;
  }

  // Load previous arena scores
  const prevArena = loadJSON(ARENA_FILE) || { agents: {}, history: [], version: 0 };

  // Group posts by agent
  const byAgent = {};
  for (const p of posts) {
    const agent = p.agent || 'main';
    if (!byAgent[agent]) byAgent[agent] = [];
    byAgent[agent].push(p);
  }

  const agentScores = {};

  for (const [agent, agentPosts] of Object.entries(byAgent)) {
    // Metric-based score (objective)
    const metricScore = agentPosts.reduce((sum, p) => {
      return sum + (p.score || 0) + (p.comment_count || 0) * 2;
    }, 0) / agentPosts.length;

    // Pick best and worst post for Ollama quality review
    const sorted = [...agentPosts].sort((a, b) =>
      (b.score + b.comment_count * 2) - (a.score + a.comment_count * 2)
    );
    const best = sorted[0];
    const worst = sorted[sorted.length - 1];

    // Ollama quality evaluation (adversarial — another "agent" reviews)
    let qualityScore = 5; // default mid-score
    let feedback = '';

    if (best) {
      const evalPrompt = `你是一個嚴格的社群內容評審。評估以下貼文標題的品質（1-10分）：

標題：${best.title}
平台互動：${best.score} upvotes, ${best.comment_count} comments

評分標準：
- Hook 吸引力（標題是否讓人想點？）
- 具體性（有數據嗎？還是空泛？）
- CTA 暗示（標題暗示看完有 actionable takeaway 嗎？）

回答格式（嚴格遵守）：
SCORE: [1-10]
FEEDBACK: [一句話改進建議]`;

      const evalResp = await ollamaGenerate(evalPrompt);
      const scoreMatch = evalResp.match(/SCORE:\s*(\d+)/i);
      const fbMatch = evalResp.match(/FEEDBACK:\s*(.+)/i);
      if (scoreMatch) qualityScore = parseInt(scoreMatch[1]);
      if (fbMatch) feedback = fbMatch[1].trim();
    }

    // Combined score: 60% metrics + 40% quality review
    const combined = metricScore * 0.6 + qualityScore * 0.4;

    agentScores[agent] = {
      metricScore: Math.round(metricScore * 10) / 10,
      qualityScore,
      combined: Math.round(combined * 10) / 10,
      postCount: agentPosts.length,
      bestPost: best?.title || '',
      worstPost: worst?.title || '',
      feedback,
    };

    log(`${agent}: metric=${metricScore.toFixed(1)} quality=${qualityScore} combined=${combined.toFixed(1)} feedback="${feedback}"`);
  }

  // ─── Rank agents ───
  const ranked = Object.entries(agentScores)
    .sort((a, b) => b[1].combined - a[1].combined);

  // ─── Generate evolution directives ───
  const directives = [];

  if (ranked.length >= 2) {
    const [topAgent, topData] = ranked[0];
    const [bottomAgent, bottomData] = ranked[ranked.length - 1];

    directives.push(`🏆 Top performer: ${topAgent} (score: ${topData.combined})`);
    directives.push(`⚠️ Needs improvement: ${bottomAgent} (score: ${bottomData.combined})`);

    // Frequency adjustment suggestion
    if (topData.combined > bottomData.combined * 1.5) {
      directives.push(`SUGGEST: Increase ${topAgent} posting frequency, reduce ${bottomAgent}`);
    }

    // Prompt mutation for underperformer
    if (bottomData.feedback) {
      directives.push(`MUTATION for ${bottomAgent}: ${bottomData.feedback}`);
    }
  }

  // ─── Write arena results ───
  const arenaResult = {
    agents: agentScores,
    ranked: ranked.map(([name, data]) => ({ name, ...data })),
    directives,
    version: (prevArena.version || 0) + 1,
    timestamp: new Date().toISOString(),
    postsEvaluated: posts.length,
    history: [
      ...(prevArena.history || []).slice(-10), // Keep last 10 weeks
      {
        date: new Date().toISOString().slice(0, 10),
        scores: Object.fromEntries(
          Object.entries(agentScores).map(([a, d]) => [a, d.combined])
        ),
      },
    ],
  };

  fs.writeFileSync(ARENA_FILE, JSON.stringify(arenaResult, null, 2));

  // ─── Write human-readable report to workspace ───
  const report = `## Agent Arena (${new Date().toISOString().slice(0, 10)})

### Rankings
${ranked.map(([name, data], i) =>
  `${i + 1}. **${name}** — ${data.combined} pts (metric: ${data.metricScore}, quality: ${data.qualityScore}/10, ${data.postCount} posts)`
).join('\n')}

### Directives
${directives.map(d => `- ${d}`).join('\n')}

### Feedback
${ranked.map(([name, data]) =>
  data.feedback ? `- **${name}**: ${data.feedback}` : ''
).filter(Boolean).join('\n')}

### Evolution History
${arenaResult.history.slice(-5).map(h =>
  `- ${h.date}: ${Object.entries(h.scores).map(([a, s]) => `${a}=${s}`).join(', ')}`
).join('\n')}
`;

  // Append to DECISION-LOG.md
  const decisionLog = `${HOME}/.openclaw/workspace/DECISION-LOG.md`;
  let existing = '';
  try { existing = fs.readFileSync(decisionLog, 'utf8'); } catch {}
  fs.writeFileSync(decisionLog, existing + '\n' + report);

  log(`Arena complete: ${ranked.length} agents ranked, ${directives.length} directives`);
  console.log(`🏟️ Arena: ${ranked.map(([n, d]) => `${n}=${d.combined}`).join(' > ')}`);
  console.log(directives.join('\n'));
}

main().catch(e => {
  log(`FATAL: ${e.message}`);
  process.exit(1);
});
