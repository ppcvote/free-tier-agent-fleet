#!/usr/bin/env node
/**
 * tg-commander.js — TG Command Interface for Boss
 *
 * Processes structured commands from TG messages.
 * Called by gateway's tool system or by a webhook.
 *
 * Commands:
 *   /status  — Fleet status summary
 *   /restart — Restart gateway
 *   /leads   — Today's lead summary
 *   /post    — Force a smart-post now
 *   /dream   — Trigger dream cycle manually
 *   /heal    — Run self-heal check
 *   /arena   — Show latest arena scores
 *   /weights — Show current strategy weights
 */

const fs = require('fs');
const { execSync } = require('child_process');

const HOME = process.env.HOME || '/home/user0';
const DATA = `${HOME}/.openclaw/data`;

function loadJSON(path) {
  try { return JSON.parse(fs.readFileSync(path, 'utf8')); } catch { return null; }
}

function loadFile(path) {
  try { return fs.readFileSync(path, 'utf8').trim(); } catch { return '(unavailable)'; }
}

function exec(cmd) {
  try { return execSync(cmd, { encoding: 'utf8', timeout: 30000 }).trim(); } catch (e) { return `Error: ${e.message.slice(0, 100)}`; }
}

const command = (process.argv[2] || '').toLowerCase().replace(/^\//, '');

let response = '';

switch (command) {
  case 'status': {
    const ollamaOk = exec('curl -sf -o /dev/null -w "%{http_code}" --max-time 5 http://127.0.0.1:11434/api/tags') === '200';
    const gwOk = exec('curl -sf -o /dev/null -w "%{http_code}" --max-time 5 http://127.0.0.1:18789/__openclaw__/canvas/') === '200';
    const timers = exec('systemctl --user list-timers --all 2>/dev/null | grep -c openclaw-');
    const failedTimers = exec('systemctl --user list-units --state=failed 2>/dev/null | grep -c openclaw- || echo 0');
    const disk = exec("df -h /home | awk 'NR==2{print $4}'");
    const mem = exec("free -h | awk '/Mem:/{print $3\"/\"$2}'");
    const lastHeal = exec(`tail -3 ${HOME}/.openclaw/logs/self-heal.log 2>/dev/null`);
    const predictions = loadJSON(`${DATA}/active-predictions.json`) || [];

    response = `🦞 *Fleet Status*

🤖 Ollama: ${ollamaOk ? '✅' : '❌'}
🌐 Gateway: ${gwOk ? '✅' : '❌'}
⏱ Timers: ${timers} active, ${failedTimers} failed
💾 Disk: ${disk} free | RAM: ${mem}

📡 Last heal:
\`${lastHeal}\`

${predictions.length > 0 ? `⚠️ Predictions: ${predictions.join(', ')}` : '✅ No predictions'}`;
    break;
  }

  case 'restart': {
    exec('sudo systemctl restart openclaw-gateway');
    const gwOk = exec('sleep 5 && curl -sf -o /dev/null -w "%{http_code}" --max-time 5 http://127.0.0.1:18789/__openclaw__/canvas/');
    response = `🔄 Gateway restarted → HTTP ${gwOk}`;
    break;
  }

  case 'leads': {
    const metrics = loadJSON(`${DATA}/prospecting-metrics.json`);
    const todayStr = new Date().toISOString().slice(0, 10);
    if (metrics) {
      response = `📊 *Lead Pipeline*

🎯 Targets: ${metrics.totalTargets || 0}
🔍 Scanned: ${metrics.totalScanned || 0}
📧 Emailed: ${metrics.totalSent || 0}
📬 Today: ${metrics.todaySent || 0}

Per agent:
${Object.entries(metrics.agents || {}).map(([a, d]) => `• ${a}: ${d.sent || 0} sent`).join('\n')}`;
    } else {
      response = '📊 No prospecting metrics available';
    }
    break;
  }

  case 'post': {
    const brand = process.argv[3] || 'ultralab';
    const submolt = process.argv[4] || 'tech';
    exec(`bash ${HOME}/.openclaw/scripts/smart-post.sh ${brand} ${submolt} >> ${HOME}/.openclaw/logs/smart-post.log 2>&1 &`);
    response = `📝 Smart post triggered (${brand}/${submolt}). Check logs.`;
    break;
  }

  case 'dream': {
    exec(`bash ${HOME}/.openclaw/scripts/dream-cycle.sh >> ${HOME}/.openclaw/logs/dream-cycle.log 2>&1 &`);
    response = '💤 Dream cycle triggered manually.';
    break;
  }

  case 'heal': {
    const result = exec(`bash ${HOME}/.openclaw/scripts/self-heal.sh 2>&1 | tail -5`);
    response = `🔧 Self-heal result:\n\`${result}\``;
    break;
  }

  case 'arena': {
    const arena = loadJSON(`${DATA}/arena-scores.json`);
    if (arena && arena.ranked) {
      response = `🏟️ *Agent Arena* (v${arena.version})

${arena.ranked.map((a, i) => `${i === 0 ? '🏆' : i === arena.ranked.length - 1 ? '⚠️' : '  '} ${a.name}: ${a.combined} pts (metric: ${a.metricScore}, quality: ${a.qualityScore}/10)`).join('\n')}

${(arena.directives || []).map(d => `• ${d}`).join('\n')}`;
    } else {
      response = '🏟️ No arena data yet (runs Sunday 19:00)';
    }
    break;
  }

  case 'weights': {
    const weights = loadJSON(`${DATA}/strategy-weights.json`);
    if (weights) {
      const topics = Object.entries(weights.topics || {}).sort((a, b) => b[1] - a[1]);
      response = `📈 *Strategy Weights* (v${weights.version})

Topics:
${topics.map(([t, w]) => `• ${t}: ${(w * 100).toFixed(0)}%`).join('\n')}

Languages:
${Object.entries(weights.languages || {}).map(([l, w]) => `• ${l}: ${(w * 100).toFixed(0)}%`).join('\n')}

${(weights.directives || []).map(d => `• ${d}`).join('\n')}

_Updated: ${weights.lastApplied?.slice(0, 10) || 'never'}_`;
    } else {
      response = '📈 No weights yet (runs Sunday 18:30)';
    }
    break;
  }

  default:
    response = `🦞 *Available Commands*

/status — Fleet health
/restart — Restart gateway
/leads — Lead pipeline stats
/post [brand] [submolt] — Force post
/dream — Trigger dream cycle
/heal — Run self-heal
/arena — Agent rankings
/weights — Strategy weights`;
}

// Output for caller to send
console.log(response);

// Also send via TG if TG_SEND env is set
if (process.env.TG_SEND === '1') {
  const config = loadJSON(`${HOME}/.openclaw/openclaw.json`);
  const token = config?.channels?.telegram?.accounts?.default?.botToken;
  const chatId = loadFile(`${HOME}/.openclaw/boss_chat_id`);
  if (token && chatId) {
    fetch(`https://api.telegram.org/bot${token}/sendMessage`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ chat_id: chatId, text: response, parse_mode: 'Markdown' }),
    }).catch(() => {});
  }
}
