#!/usr/bin/env node
/**
 * devto-crosspost.js — Auto cross-post English blog articles to Dev.to
 *
 * Reads from content/blog-en/, posts to Dev.to API with canonical_url
 * pointing back to ultralab.tw. Tracks posted slugs to avoid duplicates.
 *
 * Usage:
 *   node scripts/devto-crosspost.js              # post next unposted article
 *   node scripts/devto-crosspost.js --list       # list unposted articles
 *   node scripts/devto-crosspost.js --all        # post all unposted (1 per run, use cron)
 *   node scripts/devto-crosspost.js --slug=xxx   # post specific article
 *
 * Env: DEVTO_API_KEY (required)
 */

const fs = require('fs');
const path = require('path');
const https = require('https');

// ── Config ──
const BLOG_EN_DIR = path.join(__dirname, '..', 'content', 'blog-en');
const STATE_FILE = path.join(__dirname, '..', '.devto-posted.json');
const SITE_URL = 'https://ultralab.tw';
const DEVTO_API = 'https://dev.to/api/articles';

// Dev.to tag mapping (max 4 tags, lowercase, no spaces)
const TAG_MAP = {
  'AI Agent': 'ai',
  'Token Optimization': 'optimization',
  'OpenClaw': 'opensource',
  'LLM Cost': 'llm',
  'Automation': 'automation',
  'Claude Code': 'claude',
  'AI Development': 'ai',
  'Vibe Coding': 'programming',
  'Product Development': 'productivity',
  'Firebase': 'firebase',
  'Supabase': 'supabase',
  'SaaS': 'saas',
  'SEO': 'seo',
  'Security': 'security',
  'Threads': 'socialmedia',
  'GPU': 'gpu',
  'NVIDIA': 'nvidia',
  'Docker': 'docker',
  'Gemini': 'ai',
  'React': 'react',
  'TypeScript': 'typescript',
  'Tailwind CSS': 'tailwindcss',
  'Vercel': 'webdev',
  'Node.js': 'node',
  'Zero Experience': 'beginners',
  'Beginner': 'beginners',
};

// ── Helpers ──

function getApiKey() {
  const key = process.env.DEVTO_API_KEY;
  if (!key) {
    console.error('ERROR: DEVTO_API_KEY environment variable required');
    console.error('Get yours at: https://dev.to/settings/extensions → Generate API Key');
    process.exit(1);
  }
  return key;
}

function loadState() {
  try {
    return JSON.parse(fs.readFileSync(STATE_FILE, 'utf8'));
  } catch {
    return { posted: [], lastRun: null };
  }
}

function saveState(state) {
  state.lastRun = new Date().toISOString();
  fs.writeFileSync(STATE_FILE, JSON.stringify(state, null, 2));
}

function parseFrontmatter(content) {
  // Normalize line endings (Windows \r\n → \n)
  content = content.replace(/\r\n/g, '\n');
  const match = content.match(/^---\n([\s\S]*?)\n---\n([\s\S]*)$/);
  if (!match) return null;

  const meta = {};
  const lines = match[1].split('\n');
  let currentKey = null;
  let inArray = false;

  for (const line of lines) {
    // Array item (continuation)
    if (inArray && line.match(/^\s+-\s+/)) {
      const val = line.replace(/^\s+-\s+/, '').replace(/^["']|["']$/g, '');
      meta[currentKey].push(val);
      continue;
    }
    inArray = false;

    const kvMatch = line.match(/^(\w+):\s*(.*)$/);
    if (!kvMatch) continue;

    const [, key, rawVal] = kvMatch;
    currentKey = key;

    // Inline array: [a, b, c]
    const arrMatch = rawVal.match(/^\[(.*)\]$/);
    if (arrMatch) {
      meta[key] = arrMatch[1].split(',').map(s => s.trim().replace(/^["']|["']$/g, ''));
      continue;
    }

    // Start of multiline array
    if (rawVal === '') {
      meta[key] = [];
      inArray = true;
      continue;
    }

    meta[key] = rawVal.replace(/^["']|["']$/g, '');
  }

  return { meta, body: match[2].trim() };
}

function mapTags(tags) {
  if (!tags || !Array.isArray(tags)) return ['ai'];
  const mapped = new Set();
  for (const tag of tags) {
    const t = TAG_MAP[tag] || tag.toLowerCase().replace(/[^a-z0-9]/g, '');
    if (t) mapped.add(t);
  }
  return [...mapped].slice(0, 4); // Dev.to max 4 tags
}

function getCanonicalUrl(slug) {
  return `${SITE_URL}/en/blog/${slug}`;
}

function addCtaFooter(body, slug) {
  return body + `

---

*Originally published on [Ultra Lab](${getCanonicalUrl(slug)}) — we build AI products that run autonomously.*

**Try UltraProbe free** — our AI security scanner checks your website for vulnerabilities in 30 seconds: [ultralab.tw/probe](${SITE_URL}/probe)
`;
}

function postToDevto(apiKey, article) {
  return new Promise((resolve, reject) => {
    const { execSync } = require('child_process');
    const tmpFile = path.join(require('os').tmpdir(), 'devto-payload.json');
    fs.writeFileSync(tmpFile, JSON.stringify({ article }));

    try {
      const result = execSync(
        `curl -s -X POST "${DEVTO_API}" -H "Content-Type: application/json" -H "api-key: ${apiKey}" -d @${tmpFile.replace(/\\/g, '/')}`,
        { encoding: 'utf8', timeout: 30000 }
      );
      fs.unlinkSync(tmpFile);
      try {
        const parsed = JSON.parse(result);
        if (parsed.error) reject(new Error(`Dev.to API: ${parsed.error}`));
        else resolve(parsed);
      } catch {
        reject(new Error(`Dev.to API unexpected: ${result.slice(0, 200)}`));
      }
    } catch (err) {
      fs.unlinkSync(tmpFile);
      reject(new Error(`curl failed: ${err.message}`));
    }
  });
}

// ── Main ──

async function main() {
  const args = process.argv.slice(2);
  const listOnly = args.includes('--list');
  const postAll = args.includes('--all');
  const slugArg = args.find(a => a.startsWith('--slug='));
  const targetSlug = slugArg ? slugArg.split('=')[1] : null;
  const dryRun = args.includes('--dry-run');

  const state = loadState();
  const files = fs.readdirSync(BLOG_EN_DIR).filter(f => f.endsWith('.md')).sort();

  // Parse all posts
  const posts = [];
  for (const file of files) {
    const content = fs.readFileSync(path.join(BLOG_EN_DIR, file), 'utf8');
    const parsed = parseFrontmatter(content);
    if (!parsed) continue;

    const slug = parsed.meta.slug || file.replace('.md', '');
    posts.push({ file, slug, ...parsed });
  }

  // Filter unposted
  const unposted = posts.filter(p => !state.posted.includes(p.slug));

  if (listOnly) {
    console.log(`\n📝 ${unposted.length} unposted articles (of ${posts.length} total):\n`);
    for (const p of unposted) {
      console.log(`  - ${p.slug}: ${p.meta.title}`);
    }
    console.log(`\nAlready posted: ${state.posted.length}`);
    return;
  }

  // Select post(s)
  let toPost = [];
  if (targetSlug) {
    const found = posts.find(p => p.slug === targetSlug);
    if (!found) { console.error(`Slug "${targetSlug}" not found`); process.exit(1); }
    toPost = [found];
  } else {
    // Pick 1 unposted (oldest first for chronological drip)
    toPost = unposted.slice(0, 1);
  }

  if (toPost.length === 0) {
    console.log('✅ All articles already posted to Dev.to!');
    return;
  }

  const apiKey = dryRun ? 'dry-run' : getApiKey();

  for (const post of toPost) {
    const tags = mapTags(post.meta.tags);
    const bodyWithCta = addCtaFooter(post.body, post.slug);

    const article = {
      title: post.meta.title,
      body_markdown: bodyWithCta,
      published: true,
      tags,
      canonical_url: getCanonicalUrl(post.slug),
      description: post.meta.description || '',
      organization_id: undefined, // set if you have a Dev.to org
    };

    if (dryRun) {
      console.log(`\n[DRY RUN] Would post:`);
      console.log(`  Title: ${article.title}`);
      console.log(`  Tags: ${tags.join(', ')}`);
      console.log(`  Canonical: ${article.canonical_url}`);
      console.log(`  Body length: ${article.body_markdown.length} chars`);
      continue;
    }

    try {
      console.log(`📤 Posting: ${post.meta.title}`);
      const result = await postToDevto(apiKey, article);
      console.log(`✅ Published: ${result.url}`);

      state.posted.push(post.slug);
      saveState(state);
    } catch (err) {
      console.error(`❌ Failed: ${err.message}`);
      process.exit(1);
    }
  }
}

main().catch(err => { console.error(err); process.exit(1); });
