#!/usr/bin/env node
/**
 * apply-strategy.js — Closes the learning loop
 *
 * Reads post-performance.json + STRATEGY.md → analyzes what works →
 * generates concrete directives → updates autopost cron prompts
 *
 * Runs after weekly-strategy-review.sh (Sunday 18:30)
 */

const fs = require('fs');
const { execSync } = require('child_process');

const HOME = process.env.HOME || '/home/user0';
const DATA = `${HOME}/.openclaw/data`;
const WORKSPACE = `${HOME}/.openclaw/workspace`;
const LOG = `${HOME}/.openclaw/logs/apply-strategy.log`;
const WEIGHTS_FILE = `${DATA}/strategy-weights.json`;

function log(msg) {
  const ts = new Date().toISOString().replace('T', ' ').slice(0, 19);
  fs.appendFileSync(LOG, `[${ts}] ${msg}\n`);
}

function loadJSON(path) {
  try { return JSON.parse(fs.readFileSync(path, 'utf8')); } catch { return null; }
}

function saveJSON(path, data) {
  fs.writeFileSync(path, JSON.stringify(data, null, 2));
}

// ─── Step 1: Analyze post performance ───

const posts = loadJSON(`${DATA}/post-performance.json`) || [];
if (posts.length === 0) {
  log('No performance data — skipping');
  process.exit(0);
}

// Calculate what works
const byAgent = {};
const byTopic = {};
const byLang = {};

for (const p of posts) {
  const agent = p.agent || 'main';
  const score = (p.score || 0) + (p.comment_count || 0) * 2; // comments worth 2x
  const isChinese = /[\u4e00-\u9fff]/.test(p.title);
  const lang = isChinese ? 'zh' : 'en';

  // Detect topic type from title
  let topic = 'general';
  if (/build log|feat:|fix:/i.test(p.title)) topic = 'build-log';
  else if (/seo|aeo|掃描|scan/i.test(p.title)) topic = 'seo-scan';
  else if (/security|漏洞|attack|inject/i.test(p.title)) topic = 'security';
  else if (/automat|agent|fleet|ai/i.test(p.title)) topic = 'ai-automation';
  else if (/solo|一人|freelance/i.test(p.title)) topic = 'solo-dev';

  if (!byAgent[agent]) byAgent[agent] = { total: 0, count: 0 };
  byAgent[agent].total += score;
  byAgent[agent].count += 1;

  if (!byTopic[topic]) byTopic[topic] = { total: 0, count: 0 };
  byTopic[topic].total += score;
  byTopic[topic].count += 1;

  if (!byLang[lang]) byLang[lang] = { total: 0, count: 0 };
  byLang[lang].total += score;
  byLang[lang].count += 1;
}

// ─── Step 2: Calculate weights ───

const prevWeights = loadJSON(WEIGHTS_FILE) || {
  topics: {},
  languages: {},
  version: 0,
  lastApplied: null,
};

// Topic weights: avg score normalized to 0-1
const topicScores = {};
let maxTopicAvg = 0.001;
for (const [topic, data] of Object.entries(byTopic)) {
  const avg = data.total / data.count;
  topicScores[topic] = avg;
  if (avg > maxTopicAvg) maxTopicAvg = avg;
}

const newTopicWeights = {};
for (const [topic, avg] of Object.entries(topicScores)) {
  newTopicWeights[topic] = Math.round((avg / maxTopicAvg) * 100) / 100;
}

// Language weights
const langScores = {};
let maxLangAvg = 0.001;
for (const [lang, data] of Object.entries(byLang)) {
  const avg = data.total / data.count;
  langScores[lang] = avg;
  if (avg > maxLangAvg) maxLangAvg = avg;
}

const newLangWeights = {};
for (const [lang, avg] of Object.entries(langScores)) {
  newLangWeights[lang] = Math.round((avg / maxLangAvg) * 100) / 100;
}

// ─── Step 3: Generate directives ───

// Sort topics by weight
const rankedTopics = Object.entries(newTopicWeights)
  .sort((a, b) => b[1] - a[1]);

const bestTopic = rankedTopics[0]?.[0] || 'general';
const worstTopic = rankedTopics[rankedTopics.length - 1]?.[0] || 'general';
const bestLang = Object.entries(newLangWeights).sort((a, b) => b[1] - a[1])[0]?.[0] || 'zh';

const directives = [];
directives.push(`DOUBLE DOWN on "${bestTopic}" posts — highest engagement (weight: ${newTopicWeights[bestTopic]})`);
if (worstTopic !== bestTopic) {
  directives.push(`REDUCE "${worstTopic}" posts — lowest engagement (weight: ${newTopicWeights[worstTopic]})`);
}
directives.push(`Preferred language: ${bestLang === 'zh' ? '繁體中文' : 'English'} (weight: ${newLangWeights[bestLang]})`);

// Compare with previous weights to detect shifts
if (prevWeights.topics[bestTopic] !== undefined) {
  const delta = newTopicWeights[bestTopic] - (prevWeights.topics[bestTopic] || 0);
  if (Math.abs(delta) > 0.2) {
    directives.push(`⚡ Big shift: "${bestTopic}" weight changed ${delta > 0 ? '+' : ''}${delta.toFixed(2)} since last week`);
  }
}

// ─── Step 4: Write back to workspace ───

const directivesText = directives.map((d, i) => `${i + 1}. ${d}`).join('\n');

const strategyPatch = `
## 🤖 Auto-Applied Directives (${new Date().toISOString().slice(0, 10)})

${directivesText}

### Topic Weights
${rankedTopics.map(([t, w]) => `- ${t}: ${w}`).join('\n')}

### Language Weights
${Object.entries(newLangWeights).map(([l, w]) => `- ${l}: ${w}`).join('\n')}

### Agent Performance
${Object.entries(byAgent).map(([a, d]) => `- ${a}: avg ${(d.total / d.count).toFixed(1)} (${d.count} posts)`).join('\n')}

---
`;

// Append to STRATEGY.md (not overwrite — preserve human notes)
const strategyPath = `${WORKSPACE}/STRATEGY.md`;
let existing = '';
try { existing = fs.readFileSync(strategyPath, 'utf8'); } catch {}

// Remove old auto-applied section if present
const cleaned = existing.replace(/\n## 🤖 Auto-Applied Directives[\s\S]*?---\n/g, '');
fs.writeFileSync(strategyPath, cleaned + strategyPatch);

// ─── Step 5: Update cron job prompts with directives ───

// Build context injection for autopost crons
const contextPatch = `\n\n[AUTO-STRATEGY] ${directives.slice(0, 2).join('. ')}. Top topics: ${rankedTopics.slice(0, 3).map(([t]) => t).join(', ')}.`;

// Write to a file that autopost scripts can source
fs.writeFileSync(`${DATA}/autopost-directives.txt`, contextPatch.trim());

// ─── Step 6: Save weights for next comparison ───

saveJSON(WEIGHTS_FILE, {
  topics: newTopicWeights,
  languages: newLangWeights,
  agents: Object.fromEntries(
    Object.entries(byAgent).map(([a, d]) => [a, { avg: Math.round(d.total / d.count * 10) / 10, count: d.count }])
  ),
  directives,
  version: (prevWeights.version || 0) + 1,
  lastApplied: new Date().toISOString(),
  postsAnalyzed: posts.length,
});

log(`Applied strategy v${(prevWeights.version || 0) + 1}: ${directives.length} directives, ${posts.length} posts analyzed`);
log(`Best topic: ${bestTopic} (${newTopicWeights[bestTopic]}), Worst: ${worstTopic} (${newTopicWeights[worstTopic]})`);
log(`Weights saved to ${WEIGHTS_FILE}`);

console.log(`✅ Strategy applied: ${directives.length} directives from ${posts.length} posts`);
console.log(directivesText);
