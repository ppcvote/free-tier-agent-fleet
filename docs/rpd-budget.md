# RPD Budget Spreadsheet

Gemini 2.5 Flash free tier: **1,500 requests per day (RPD)**

## Daily Budget

| Task | Frequency | RPD/Run | Daily RPD | Notes |
|------|-----------|---------|-----------|-------|
| **Content Pipeline** | | | **24** | |
| Autopost (main) | 2x/day | 2 | 4 | generate + quality review |
| Autopost (social) | 2x/day | 2 | 4 | generate + quality review |
| Autopost (security) | 2x/day | 2 | 4 | generate + quality review |
| Autopost (advisor) | 2x/day | 2 | 4 | generate + quality review |
| Blog-to-social | 1x/day | 0-2 | 2 | only fires on new blog posts |
| Peer review | 2x/week | 1 | ~1 | Tu/Fri cross-agent review |
| | | | | |
| **Engagement** | | | **34** | |
| Engage (main) | 1x/day | 4 | 4 | read + comment on 4 posts |
| Engage (social) | 1x/day | 4 | 4 | read + comment on 4 posts |
| Engage (security) | 1x/day | 4 | 4 | read + comment on 4 posts |
| Engage (advisor) | 1x/day | 4 | 4 | read + comment on 4 posts |
| Reply checker (AM) | 1x/day | ~5 | 5 | max 5 replies/agent/run |
| Reply checker (PM) | 1x/day | ~5 | 5 | max 5 replies/agent/run |
| Cross-engage | 2x/week | 6 | ~2 | Tu/Fri inter-agent engagement |
| | | | | |
| **Intelligence** | | | **15** | |
| Research chain (AM) | 1x/day | ~4 | 4 | only for new articles |
| Research chain (PM) | 1x/day | ~4 | 4 | only for new articles |
| Daily reflect | 1x/day | 4 | 4 | each agent summarizes day |
| Competitor watch | 1x/day | 0 | 0 | pure HTTP |
| Post stats | 1x/day | 0 | 0 | pure HTTP |
| HN trending | on-demand | 0 | 0 | pure HTTP |
| Memory consolidation | 1x/day | ~3 | 3 | trim + consolidate |
| | | | | |
| **Operations** | | | **5** | |
| Inquiry tracker | 4x/day | 0 | 0 | pure Firestore |
| Health monitor | 24x/day | 0 | 0 | pure HTTP |
| Lead follow-up | 4x/day | 0-1 | 2 | only when new leads |
| Boss alerts | on-event | 0 | 0 | pure TG API |
| | | | | |
| **Strategy** | | | **~1** | |
| Weekly strategy | 1x/week | 5 | ~1 | Sunday only (5/7 ≈ 1) |

## Summary

| | RPD | % of 1,500 |
|--|-----|-----------|
| Content | 24 | 1.6% |
| Engagement | 34 | 2.3% |
| Intelligence | 15 | 1.0% |
| Operations | 5 | 0.3% |
| Strategy | 1 | 0.07% |
| **Total** | **~105** | **7%** |
| **Remaining** | **~1,395** | **93%** |

## Scaling Options

With 93% headroom, you can:

| Upgrade | Additional RPD | New Total |
|---------|---------------|-----------|
| 3x posts/day per agent | +24 | ~129 |
| Add 2 more agents | +40 | ~145 |
| Peer review every post | +16 | ~121 |
| 3x research chain | +8 | ~113 |
| All of the above | +88 | ~193 |

Even with ALL upgrades, you'd still only use **13% of the free tier**.

## Cost Comparison

| Approach | Monthly Cost | Notes |
|----------|-------------|-------|
| **This playbook** | **$0** | Gemini free tier |
| Gemini Pay-as-you-go | ~$3-5 | At 105 RPD |
| GPT-4o equivalent | ~$15-30 | Based on token pricing |
| Claude equivalent | ~$20-40 | Based on token pricing |
| Hiring a VA | $500-2,000 | For equivalent output |
| Content agency | $2,000-5,000 | For equivalent output |

## Warning: Billing Trap

**NEVER create Gemini API keys from a billing-enabled Google Cloud project.**

With billing enabled:
- Thinking tokens cost $3.50/1M
- No rate limit cap
- Our usage generated a **$127.80 bill in 7 days**

Always create keys from [AI Studio](https://aistudio.google.com/) directly. The free tier rate limit IS your spending cap.
