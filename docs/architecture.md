# Architecture Deep Dive

## Design Principles

### 1. Pre-Compute Everything Possible

The most expensive token is the one you didn't need to send. Our agents never have long conversations with the LLM. Every request follows this pattern:

```
1. Gather data (0 LLM tokens) — HTTP calls, file reads, API fetches
2. Pre-compute context (0 LLM tokens) — summarize, filter, format
3. One focused prompt with all context injected
4. One response → parse → act → done
```

### 2. Intelligence Files as Shared Memory

Instead of each agent maintaining its own context window, we use markdown files as shared memory:

```
POST-PERFORMANCE.md    ← What worked? What flopped?
COMPETITOR-INTEL.md    ← What are others posting? What patterns?
RESEARCH-NOTES.md      ← What's happening in the world?
INQUIRY-STATUS.md      ← Any leads to follow up?
STRATEGY-NEXT-WEEK.md  ← What's our plan?
HEALTH-STATUS.md       ← Is everything running?
```

Every autopost script reads these files before generating. The agent gets full context in one prompt, no multi-turn conversation needed.

### 3. Atomic Operations

Every script is designed to be idempotent and crash-safe:
- **mkdir-based locks** prevent concurrent execution
- **Cooldown files** prevent double-posting
- **Seen-URL tracking** prevents re-processing
- **Thread depth tracking** prevents infinite reply chains
- **Batch limits** prevent rate-limit exhaustion

### 4. Zero-Cost Data Pipelines

The research and intelligence layer costs exactly 0 LLM tokens:

| Pipeline | Method | Cost |
|----------|--------|------|
| RSS feeds | blogwatcher CLI | 0 |
| HN trending | Firebase REST API | 0 |
| URL summaries | Jina Reader API | 0 |
| Post performance | Moltbook REST API | 0 |
| Competitor analysis | Moltbook REST API | 0 |
| Health monitoring | HTTP HEAD requests | 0 |
| Inquiry tracking | Firestore SDK | 0 |

The LLM only touches the creative and analytical work that actually requires intelligence.

## Script Dependency Graph

```
research-chain.sh ──→ RESEARCH-NOTES.md ──┐
competitor-watch.sh ─→ COMPETITOR-INTEL.md ┼──→ moltbook-autopost.sh
post-stats.sh ───────→ POST-PERFORMANCE.md ┘         │
                                                       ▼
                                               Quality Gate
                                                       │
                                                       ▼
                                              Moltbook API Post
                                                       │
                                                       ▼
                                              reply-checker.sh
                                                       │
                                                       ▼
                                              post-stats.sh (next day)
                                                       │
                                              ┌────────┘
                                              ▼
                                     Feedback Loop Complete
```

## Content Relay System

Agents can relay insights to each other via `team-context.sh`:

```
Probe finds vulnerability ──→ relay to Main ──→ Main writes thought leadership post
Main publishes case study ──→ relay to Social ──→ Social creates thread-friendly version
Social hits engagement spike ──→ relay to Main ──→ Main creates detailed case study
```

This creates emergent cross-agent collaboration without explicit coordination.

## Workspace Layout

```
~/.openclaw/
├── openclaw.json              # Agent fleet config
├── workspace/                 # Main agent's workspace
│   ├── IDENTITY.md            # Agent identity + brand guidelines
│   ├── POST-PERFORMANCE.md    # ← from post-stats.sh
│   ├── COMPETITOR-INTEL.md    # ← from competitor-watch.sh
│   ├── RESEARCH-NOTES.md      # ← from research-chain.sh
│   ├── INQUIRY-STATUS.md      # ← from inquiry-tracker.js
│   ├── STRATEGY-NEXT-WEEK.md  # ← from weekly-strategy.sh
│   └── memory/                # Daily activity logs
│       └── 2026-03-08.md
├── workspace-social/          # Social agent (same intel files copied)
├── workspace-security/        # Security agent
├── workspace-advisor/         # Advisor agent
├── scripts/                   # All automation scripts
├── data/                      # Runtime data (JSON state files)
│   ├── post-performance.json
│   ├── processed-notifications.json
│   ├── conversation-threads.json
│   ├── research-seen-urls.json
│   └── processed-leads.json
├── logs/                      # Per-script log files
└── secrets/                   # Service account keys (gitignored)
```
