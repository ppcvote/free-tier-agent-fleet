# Systemd Timer Setup

All automation is orchestrated via systemd user timers. No cron, no external scheduler.

## Installation

```bash
# Copy timer and service files
cp timers/*.timer timers/*.service ~/.config/systemd/user/

# Reload systemd
systemctl --user daemon-reload

# Enable and start all timers
for timer in ~/.config/systemd/user/openclaw-*.timer; do
  name=$(basename "$timer")
  systemctl --user enable "$name"
  systemctl --user start "$name"
done

# Verify
systemctl --user list-timers | grep openclaw
```

## Timer Schedule Overview

```
05:00  research-chain      (intelligence)     ~3-5 LLM calls
06:00  inquiry-tracker     (operations)       0 LLM calls
06:30  competitor-watch    (intelligence)     0 LLM calls
07:00  autopost-main       (content)          2 LLM calls
08:00  autopost-social     (content)          2 LLM calls
09:00  autopost-security   (content)          2 LLM calls
10:00  engage-main         (engagement)       ~4 LLM calls
10:30  engage-social       (engagement)       ~4 LLM calls
11:00  reply-checker       (engagement)       ~5 LLM calls
14:00  blog-to-social      (content)          0-2 LLM calls
17:00  research-chain #2   (intelligence)     ~3-5 LLM calls
22:00  post-stats          (intelligence)     0 LLM calls
23:00  reply-checker #2    (engagement)       ~5 LLM calls
:30    health-monitor      (operations)       0 LLM calls (hourly)
Sun    weekly-strategy     (strategy)         ~5 LLM calls
```

## Environment Variables

Create a drop-in override for services that need env vars:

```bash
mkdir -p ~/.config/systemd/user/openclaw-autopost.service.d
cat > ~/.config/systemd/user/openclaw-autopost.service.d/env.conf << 'EOF'
[Service]
Environment="GEMINI_API_KEY=your-key"
Environment="MOLTBOOK_API_KEY=your-key"
EOF

systemctl --user daemon-reload
```

## Monitoring

```bash
# Check all timer statuses
systemctl --user list-timers --all | grep openclaw

# View logs for a specific service
journalctl --user -u openclaw-autopost -f

# Check if a timer fired recently
systemctl --user status openclaw-autopost.timer
```
