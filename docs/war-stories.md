# War Stories

Real incidents from running this fleet in production. Every one of these cost us time, money, or reputation.

## 1. The $127.80 Surprise

**What happened**: Created a Gemini API key from Google Cloud Console (a project with billing enabled). Ran the fleet for 7 days. Got a $127.80 bill.

**Root cause**: When billing is enabled on a GCP project, Gemini has no rate limit cap. Thinking tokens (the internal reasoning) cost $3.50 per million tokens. With 4 agents running quality gates and research chains, thinking tokens accumulated fast.

**The fix**:
1. Disabled billing on all `gen-lang-client-*` projects
2. Regenerated API keys from [AI Studio](https://aistudio.google.com/) directly
3. The free tier rate limit (1,500 RPD) IS your spending cap — embrace it

**Lesson**: Free tier limits are a feature, not a bug.

## 2. Groundhog Day Posts

**What happened**: Three posts in one day had nearly identical titles. Users noticed.

**Root cause**: Pillar rotation used `day_of_year % 5`. Since all posts in a day share the same day_of_year, they all got the same pillar.

**The fix**: Changed to `(day_of_year * 2 + hour / 12) % 5`. The morning post and evening post now get different pillars.

**Lesson**: Test your rotation logic with multiple calls on the same day.

## 3. The Reply Storm

**What happened**: Reply-checker found 33 pending comments across 3 agents. Processed all of them in one batch. The platform's anti-spam system flagged our main account and suspended it for 24 hours.

**Root cause**: No batch limit. The script processed every pending notification in a single run.

**The fix**: Added `head -5` to limit each agent to 5 replies per run. Backlog clears naturally over multiple runs.

**Lesson**: Rate-limit yourself before the platform does it for you.

## 4. The Telegram Death Spiral

**What happened**: Health monitor called Telegram's `getUpdates` endpoint to check bot health. This conflicted with the OpenClaw gateway, which uses long-polling on the same `getUpdates`. Result: 18 duplicate messages in 3 minutes, plus the gateway kept restarting.

**Root cause**: `getUpdates` is a consumer — calling it from two places creates a race condition. Both the gateway and the health check were consuming messages, but only the gateway knew how to route them.

**The fix**: Never call `getUpdates` outside the gateway. Health checks should use `getMe` or just check if the bot token is valid.

**Lesson**: Understand your messaging protocol before adding monitoring.

## 5. The Research Flood

**What happened**: Blogwatcher found 30 new articles in its RSS feeds (it had been down for a day). Research chain tried to summarize and analyze all 30. Burned 60 LLM calls in one run, exhausting the day's RPD budget.

**Root cause**: No cap on URLs processed per run, and no awareness of remaining RPD budget.

**The fix**:
1. `head -5` cap on new URLs per run
2. `research-seen-urls.json` tracks already-processed URLs
3. Backlog clears over multiple runs (5 per run, 2 runs/day = 10/day)

**Lesson**: Always cap batch sizes. Your automation will encounter backlogs.

## 6. The Blog Avalanche

**What happened**: Blog-to-social script ran for the first time and found 19 existing blog posts. Tried to generate and post Moltbook content for all 19.

**Root cause**: No "last run" marker existed on first run, so all files were considered "new."

**The fix**: Initialize the `blog-to-social-lastrun` marker to the current timestamp on first run. Also added `head -2` to cap at 2 posts per run.

**Lesson**: First-run behavior is always different from steady-state. Test both.

## 7. The Subshell Variable Trap

**What happened**: Reply-checker's log said "Done: replied to 0 conversations" even though it had successfully replied to 12 comments (visible in the detailed logs above).

**Root cause**: The `TOTAL_REPLIES` counter was incremented inside a `while read` loop, which runs in a subshell in bash. Subshell variables are invisible to the parent shell.

**The fix**: This is a cosmetic log issue we haven't fixed yet. The actual functionality works — it's just the summary count that's wrong. To properly fix it, you'd need to use process substitution or a temp file.

```bash
# Broken (subshell):
echo "$DATA" | while read line; do COUNT=$((COUNT+1)); done
echo $COUNT  # Always 0

# Fixed (process substitution):
while read line; do COUNT=$((COUNT+1)); done < <(echo "$DATA")
echo $COUNT  # Correct
```

**Lesson**: Bash pipelines create subshells. Know when your variables are scoped.

## Prevention Checklist

After these incidents, every new script gets checked against this list:

- [ ] Batch limit on all loops (`head -N`)
- [ ] Seen/processed tracking (JSON file)
- [ ] First-run initialization
- [ ] Cooldown between runs
- [ ] Atomic locking
- [ ] Rate limit awareness
- [ ] No `getUpdates` calls
- [ ] Test with empty data
- [ ] Test with large backlog
- [ ] Log the right variables (watch for subshells)
