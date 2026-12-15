# claude-code-statusline

![test](https://github.com/ohugonnot/claude-code-statusline/actions/workflows/test.yml/badge.svg) ![MIT](https://img.shields.io/badge/License-MIT-blue.svg)

**Know your Claude Code rate limits in real time.** No more guessing when your session or weekly quota resets — see your actual usage data live in the status bar.

<img src="docs/example-default.svg" alt="🌿 main★ │ Opus 5.5 │ 🟢 Ctx ▓▓▓░░░ 42% │ ⏳ 🟢 ▓▓▓░░░ 35% ↻ 2h30m │ $0.42 ⏱ 1h4m">

## Why?

Claude Code has rate limits but no built-in way to see them in the status bar. The `/usage` command exists, but you have to stop what you're doing to check it manually.

This script displays your usage directly in the status line — session rate limit with reset countdown, all at a glance. It reads the **`rate_limits` field Claude Code now passes on stdin** (no network call) when available, and falls back to the Anthropic usage API otherwise.

## What you get

Color-coded progress bars: 🟢 under 50% │ 🟡 50-80% │ 🔴 80% and above

| Segment | Example | Description |
|---------|---------|-------------|
| **Git** | <img src="docs/seg-git.svg" alt="🌿 main★"> | Current branch (`@abc1234` on a detached HEAD) + `★` if dirty |
| **Model** | <img src="docs/seg-model.svg" alt="Opus 5.5"> | Active model. With effort set: `Opus 5.5/mx` |
| **Context** | <img src="docs/seg-context.svg" alt="🟢 Ctx ▓▓▓░░░ 42%"> | How full the context is. The label is the window the percentage refers to (`400k`, `1M`), or `Ctx` when unknown. See [Context size](#context-size) |
| **Session** | <img src="docs/seg-session.svg" alt="⏳ 🟢 ▓▓▓░░░ 35% ↻ 2h30m"> | 5-hour session quota + countdown to reset |
| **Cost** | <img src="docs/seg-cost.svg" alt="$0.42 ⏱ 1h4m"> | Session cost + wall-clock duration |

With `SHOW_WEEKLY=1`:

<img src="docs/example-weekly.svg" alt="🌿 main★ │ Opus 5.5 │ 🟢 Ctx ▓▓▓░░░ 42% │ ⏳ 🟢 ▓▓▓░░░ 35% ↻ 2h30m │ 📅 🟢 17% / Fable 🟢 10% ↻ thu 13h │ $0.42 ⏱ 1h4m">

| Segment | Example | Description |
|---------|---------|-------------|
| **Weekly** | <img src="docs/seg-weekly.svg" alt="📅 🟢 17% / Fable 🟢 10% ↻ thu 13h"> | Weekly all-models quota, then the per-model quota your plan has (named after the model), reset day |

With `SHOW_WEEKLY=1` and `STATUSLINE_STYLE=plain`, the same segments without emoji, colored with ANSI codes, 10-block bars, and the 5-hour reset as a segment of its own (`now/reset (remaining)`):

<img src="docs/example-plain.svg" alt="main★ | Opus 5.5 | Ctx [█████░░░░░] 42% | 5h [████░░░░░░] 35% | 7d [██░░░░░░░░] 17% | Fable [█░░░░░░░░░] 10% | 14:20/16:50 (2h30m) | $0.42 1h4m">

Outside a git repository the plain style drops the branch segment instead of printing `(no git)`. It also leaves out the weekly reset day.

## How it works

```
Claude Code → JSON stdin → statusline.sh → formatted status string
                              │  rate_limits in stdin?  ── yes ─→ use it (no network)
                              └─ no / per-model quota needed ─→ curl → usage API → cache
```

**Preferred path (no network):** Claude Code ≥2.1.x passes `rate_limits.five_hour` and `.seven_day` directly on stdin for Pro/Max subscribers. The script uses these — session and weekly-all quotas with zero API calls.

**Fallback path:** when the stdin field is absent (older Claude Code, not a Pro/Max plan), or when the per-model weekly quota is requested (`SHOW_WEEKLY=1`, not in stdin), the script calls the Anthropic usage API with your OAuth token. The call takes ~200ms and runs inline (cached for `REFRESH_INTERVAL`, default 5 minutes) — no background processes, no tmux, no scraping.

The OAuth token is read from `~/.claude/.credentials.json`, which Claude Code maintains automatically during active sessions. If the token is expired or the API is unreachable, the script silently falls back to cached data or displays without usage info.

### About the Usage API

The fallback uses `https://api.anthropic.com/api/oauth/usage`, an **undocumented** Anthropic endpoint discovered by the community. It returns session (5h) and weekly (7d) quota utilization as percentages with ISO 8601 reset timestamps, plus a per-model weekly figure (in its `limits` array) not present in the stdin field.

This is not an official API — it could change without notice. There's an open feature request for official programmatic access: [anthropics/claude-code#13585](https://github.com/anthropics/claude-code/issues/13585).

If Anthropic removes this endpoint, the script still works for subscribers via the native stdin field, and otherwise degrades gracefully: you still get git, model, and context info — just no usage bars.

## Install

### Windows (PowerShell)

```powershell
irm https://raw.githubusercontent.com/ohugonnot/claude-code-statusline/main/install.ps1 | iex
```

This installs Git for Windows and `jq` via `winget` if they are missing, downloads the script, and registers it in `%USERPROFILE%\.claude\settings.json` (`install.ps1` ignores `CLAUDE_CONFIG_DIR`; with a custom directory, copy the files by hand as in the manual install) (your existing file is backed up to `settings.json.bak`). Then open a **new** terminal and restart Claude Code.

With a custom refresh interval (e.g. every 2 minutes):

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/ohugonnot/claude-code-statusline/main/install.ps1))) -Refresh 120
```

> Don't paste the Linux/macOS one-liner below into PowerShell: `curl` is an alias for `Invoke-WebRequest` there, and `bash` resolves to WSL rather than Git Bash. If you use Claude Code inside WSL, follow the Linux instructions from your WSL shell instead.

### One-liner (Linux / macOS / WSL)

```bash
curl -fsSL https://raw.githubusercontent.com/ohugonnot/claude-code-statusline/main/install.sh | bash
```

> Piping a remote script straight into `bash` runs whatever the server returns. If you'd rather inspect first, read it (`curl -fsSL …/install.sh | less`) or use the **Manual** clone-and-run path below.

The installer asks on your terminal before installing a missing `jq` or `curl`; with no terminal it lists them and exits so you can install them first. Your existing `settings.json` is backed up to `settings.json.bak` (only if that file does not exist yet, so an earlier backup is never overwritten).

With custom refresh interval (e.g. every 2 minutes):

```bash
curl -fsSL https://raw.githubusercontent.com/ohugonnot/claude-code-statusline/main/install.sh | bash -s -- --refresh 120
```

### Manual

```bash
git clone https://github.com/ohugonnot/claude-code-statusline.git
cd claude-code-statusline
bash install.sh
```

### Fully manual

```bash
mkdir -p ~/.claude/hooks
cp statusline.sh ~/.claude/hooks/statusline.sh
chmod +x ~/.claude/hooks/statusline.sh
```

Merge this key into your existing `~/.claude/settings.json` (create the file if it doesn't exist):

```json
{"statusLine": {"type": "command", "command": "bash ~/.claude/hooks/statusline.sh"}}
```

## Requirements

- Linux, WSL, macOS, or Windows (via Git for Windows - `install.ps1` sets it up)
- `bash`, `jq`, `curl` (no tmux, no python)
- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) CLI installed

> **Migrating from the tmux scraper (pre-v1.3)?** The old tmux+python scraper is no longer needed. Run `install.sh` to upgrade — it will clean up old tmux sessions and lock files automatically.

## Context size

A model with a 1M window usually does not let you fill it: Claude Code compacts the conversation earlier, at the **auto-compact window** (about 400k by default on current 1M models). Since Claude Code 2.1.336, the context percentage is relative to that window, not to the model's.

Claude Code does not send the size of that window to the status line, so the script works it out from the token count and the percentage: 100k tokens at 25% means 400k. The percentage is rounded, so a size is shown only when a single multiple of 50k fits. Otherwise the label is `Ctx`, which is common early in a session and right after a compaction.

Run `/context` to see the exact window, and `/autocompact 300k` to change it for the current model. A size saved per model wins over the top-level `autoCompactWindow` of the same settings file.

Before 2.1.336, the label is the model's window: `1M`, or `Ctx` for a smaller one.

## Configuration

Export in your shell profile or edit the top of `statusline.sh`:

| Variable | Default | Description |
|----------|---------|-------------|
| `REFRESH_INTERVAL` | `300` | Seconds between API calls, failed ones included — **do not set to 0** (causes rate limiting) |
| `SHOW_WEEKLY` | `0` | Set to `1` to show weekly + per-model quotas |
| `SHOW_MODEL_WEEKLY` | `1` | Set to `0` to drop the per-model quota. When Claude Code sends both quota windows on stdin, the script then makes no API call at all |
| `SHOW_DIR` | `0` | Set to `1` to start the line with the project directory name |
| `SHOW_CONTEXT_TOKENS` | `0` | Set to `1` to show context as `100k/400k` instead of a percentage. The second number is left out when the window is unknown |
| `STATUSLINE_STYLE` | `emoji` | Set to `plain` for an emoji-free line in ANSI colors (see above) |
| `SHOW_SESSIONS` | `0` | Set to `1` to show `×N`, the number of sessions whose transcript changed in the last `SESSION_ACTIVE_MIN` minutes (default `5`). Subagents are not counted |
| `SHOW_BURN_RATE` | `0` | Set to `1` to show `🔥 2.5k/min`, the session's tokens per minute over the last `BURN_WINDOW_MIN` minutes (default `10`). Cache reads are left out. Only the last 400 lines (2 MB at most) of the transcript are read, so a busy session can cover less than the window |
| `TIMEZONE` | *(system default)* | Override display timezone (e.g. `America/New_York`) |
| `CLAUDE_CONFIG_DIR` | `~/.claude` | Claude Code config directory; default location of the cache, credentials, settings and `projects/`; on macOS the Keychain item `Claude Code-credentials-<first 8 hex of sha256 of this path>` is tried before `Claude Code-credentials`; `install.sh` installs there too |
| `USAGE_FILE` | `~/.claude/usage-exact.json` | Cache file path |
| `CREDENTIALS_FILE` | `~/.claude/.credentials.json` | OAuth credentials path (on macOS, the Keychain is read when this default file is missing) |
| `SETTINGS_FILE` | `~/.claude/settings.json` | Effort level, used only when Claude Code does not send it on stdin |

## Testing

```bash
bash test_statusline.sh
```

## Troubleshooting

**Usage display frozen / not updating?**
You may have been rate-limited by the Anthropic API (e.g. `REFRESH_INTERVAL` was too low or set to `0`). Wait a few minutes, then test the API directly — a `rate_limit_error` response confirms it. Once the rate limit clears, the statusline resumes auto-updating.

> **Multiple Claude Code windows?** When the API fallback is in use, all windows share the same cache file (`~/.claude/usage-exact.json`). Whichever window renders first past the `REFRESH_INTERVAL` mark calls the API and refreshes the cache for all others. On Linux a `flock` prevents simultaneous calls; macOS has no `flock`, so two windows refreshing at the same moment may each make one call. When the native stdin field is available, no API calls happen at all.

**Usage bars missing?**
Check that `~/.claude/.credentials.json` exists and contains a valid `claudeAiOauth.accessToken`. This file is created automatically when you log into Claude Code. On macOS, Claude Code stores the token in the Keychain instead, and the statusline reads it from there. After fixing it, the bars can take up to `REFRESH_INTERVAL` to show (a failed API call is not retried before then; the Force a refresh step below skips the wait).

**Force a refresh:**
```bash
rm -f ~/.claude/usage-exact.json ~/.claude/usage-exact.json.fail
```

**Check cached data:**
```bash
cat ~/.claude/usage-exact.json | jq .
```

**Test the API directly:**
```bash
TOKEN=$(jq -r '.claudeAiOauth.accessToken' ~/.claude/.credentials.json)
curl -s "https://api.anthropic.com/api/oauth/usage" \
  -H "Authorization: Bearer $TOKEN" \
  -H "anthropic-beta: oauth-2025-04-20" | jq .
```

**Migrating from the tmux scraper (pre-v1.3)?**
Run `install.sh` — it cleans up old artifacts automatically. Or manually:
```bash
rm -f /tmp/claude-usage-refresh.lock /tmp/.claude-usage-scraper.sh
tmux kill-session -t claude-usage-bg 2>/dev/null
```

## Uninstall

```bash
rm -f ~/.claude/hooks/statusline.sh
rm -f ~/.claude/usage-exact.json ~/.claude/usage-exact.json.fail
# Remove the "statusLine" key from ~/.claude/settings.json
```

## Contributors

- [@joelrodriguez-creator](https://github.com/joelrodriguez-creator): macOS support, Keychain fallback and BSD-portable commands (#1)
- [@Etienne-Bernoux](https://github.com/Etienne-Bernoux): effort level from stdin (#6), the plain style, the session counter and the burn rate (#7 to #10)

## License

MIT
