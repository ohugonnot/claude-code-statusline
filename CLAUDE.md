# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Real-time status line for Claude Code that displays rate limit usage, session cost, model, git branch, and context window in the IDE status bar. Prefers the native `rate_limits` field Claude Code passes on stdin (≥2.1.x, Pro/Max); falls back to the undocumented Anthropic OAuth usage API (cached to JSON) when that field is absent or the per-model weekly quota is needed. Renders color-coded progress bars.

**Stack**: Bash, jq, curl. No build step, no external test framework.

## Commands

```bash
# Run tests
bash test_statusline.sh

# Manual test (pipe JSON to statusline)
echo '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":42}}' | bash statusline.sh

# Install locally
bash install.sh
bash install.sh --refresh 120  # custom interval
```

## Architecture

Three files, single-purpose each:

- **statusline.sh** (core) — Claude Code status line hook. Reads JSON from stdin (version, model, context_window, workspace, rate_limits, effort), outputs a formatted status string. Uses native stdin `rate_limits` when present, else refreshes via API when cache is stale.
- **install.sh** — Copies `statusline.sh` to `~/.claude/hooks/`, updates `~/.claude/settings.json` (both under `$CLAUDE_CONFIG_DIR` when set; `install.ps1` ignores it), checks/installs dependencies, cleans up old tmux scraper artifacts.
- **test_statusline.sh** — Unit + integration tests with simple assert helpers (`assert_eq`, `assert_contains`, `assert_not_contains`).

### Data Flow

```
Claude Code → JSON stdin → statusline.sh → formatted status string
                              │  rate_limits in stdin?  ── yes ─→ use it (no network)
                              └─ else / per-model quota ─→ curl → usage API → ~/.claude/usage-exact.json
```

### Key Design Decisions

- **Native stdin first**: `rate_limits.five_hour` / `.seven_day` (epoch `resets_at`) feed the session + weekly-all blocks with no network call. The API is hit only when the field is absent (older CC / non-subscriber) or for the per-model weekly quota (API-only). `NEED_API` gates the refresh; most renders make zero calls.
- **Field parsing via US (0x1f) separator**: stdin/cache fields are joined with US (`\u001f`), not `|` — a `|` in a branch path or model name would shift every field. `IFS=$'\t'` is wrong here (tab is IFS-whitespace → empty fields collapse); US is non-whitespace so empties (absent rate_limits) survive.
- **Arithmetic-injection guard (`num()`)**: every value reaching `$(( ))` or `[ -lt ]` is coerced to a bare integer first — a cache/stdin value like `x[$(cmd)]` would otherwise execute `cmd` via arithmetic array-subscript evaluation.
- **Inline API call**: single `curl` (~200ms), atomic `mktemp + mv` write, `flock` so concurrent windows don't double-call (macOS has no `flock`: it refreshes unlocked). Token passed to curl on stdin (`-H @-`), never in argv. No background processes, no tmux, no python.
- **Cross-platform**: GNU vs BSD `stat` in `file_mtime()`, GNU `date -d` with a BSD `date -j` fallback in `iso_to_epoch()`. Avoids `grep -P`. `jq -j` (not `-r`) before `read`: Windows `jq.exe` ends lines with `\r\n`.
- **Graceful degradation**: token/network/endpoint failure → silently fall back to cached data, or render without usage bars.
- **One segment list, two styles**: `SEGMENTS` fixes the order; each `seg_<name>` renders itself for `STATUSLINE_STYLE` (`emoji` or `plain`) and appends to `PARTS`, or appends nothing. A new segment is one function plus one entry in the list. The emoji output must stay byte-for-byte unchanged.
- **No legacy tmux cache parsing**: the v1 `resets`-text format is no longer parsed (it was GNU-only / broken on macOS). A v1 cache just shows no usage until the next API refresh repopulates it; `install.sh` still cleans up v1 artifacts.

### Usage API

The script uses `https://api.anthropic.com/api/oauth/usage`, an undocumented Anthropic endpoint. Authentication is via Bearer token from `~/.claude/.credentials.json` (maintained by Claude Code). The endpoint returns:

```json
{
  "five_hour": { "utilization": 18.0, "resets_at": "2026-03-27T10:00:00+00:00" },
  "seven_day": { "utilization": 17.0, "resets_at": "2026-04-02T13:00:00+00:00" },
  "seven_day_sonnet": null,
  "limits": [
    { "kind": "weekly_scoped", "percent": 10, "resets_at": "2026-04-02T13:00:00+00:00",
      "scope": { "model": { "display_name": "Fable" } } }
  ]
}
```

The per-model quota is the first `weekly_scoped` entry of `limits`, cached as `metrics.week_model` with its `name`. `seven_day_sonnet` (always `null` now) is still read as a fallback for older accounts, and a cache with the former `week_sonnet` key still renders.

Tracked upstream: [anthropics/claude-code#13585](https://github.com/anthropics/claude-code/issues/13585)

### Configuration (env vars)

| Variable | Default | Notes |
|----------|---------|-------|
| `TIMEZONE` | system | Override for display (e.g. `America/New_York`) |
| `REFRESH_INTERVAL` | `300` | Seconds between API calls, failed ones included — do not set to 0 (rate limiting) |
| `SHOW_WEEKLY` | `0` | Set to `1` to show weekly + per-model quotas |
| `SHOW_MODEL_WEEKLY` | `1` | `0` hides the per-model quota; with both windows on stdin, `NEED_API` drops to 0 |
| `SHOW_DIR` | `0` | Leading project directory name (handles `\` paths) |
| `SHOW_CONTEXT_TOKENS` | `0` | Context as `100k/400k` (`total_input_tokens` = current context, not a session total). The second number is the auto-compact window, derived by `compaction_window()` since Claude Code 2.1.336 |
| `STATUSLINE_STYLE` | `emoji` | `plain`: ANSI colors, 10-block `█` bars, `|` separator, 5h reset as its own segment, no `(no git)` placeholder |
| `SHOW_SESSIONS` | `0` | `×N` session transcripts (`PROJECTS_DIR/<project>/<session>.jsonl`, depth 2 only, so subagents are left out) written in the last `SESSION_ACTIVE_MIN` minutes |
| `SHOW_BURN_RATE` | `0` | Tokens/min from the last 400 lines of `transcript_path`: deduplicated on `message.id`, input + cache_creation + output (no cache_read), divided by `BURN_WINDOW_MIN` |
| `CLAUDE_CONFIG_DIR` | `~/.claude` | Claude Code config directory; default location of the cache, credentials, settings and `projects/`; on macOS the Keychain item `Claude Code-credentials-<first 8 hex of sha256 of this path>` is tried before `Claude Code-credentials`; `install.sh` installs there too |
| `USAGE_FILE` | `~/.claude/usage-exact.json` | Cache location |
| `CREDENTIALS_FILE` | `~/.claude/.credentials.json` | OAuth token source; macOS Keychain fallback only when left at the default (tests pass `/dev/null`) |
| `SETTINGS_FILE` | `~/.claude/settings.json` | Effort-level fallback when stdin has no `effort` (also used by tests) |

## Testing Patterns

Unit tests source the helper section of `statusline.sh` (everything above the stdin read, via `sed`) so pure functions like `make_bar`, `num`, `format_remaining` can be called directly. Integration tests pipe JSON through `statusline.sh` with overridden env vars (`USAGE_FILE`, `REFRESH_INTERVAL`, `SETTINGS_FILE`, `CREDENTIALS_FILE=/dev/null`) to control behavior without triggering the real API. To exercise the native path, include a `rate_limits` object in the stdin JSON. Temp files are tracked in `TMPFILES` array and cleaned via trap. Tests that fake `HOME` need a real `jq` binary on PATH: a version-manager shim (mise, asdf) stops resolving and the Keychain tests fail.

To add a test: create a temp JSON cache file, use `run_statusline` helper with appropriate env overrides, assert on stdout.

README images (`docs/*.svg`) come from `docs/ansi2svg.jq` fed with real renders (Test 42/43); regenerate with `UPDATE_DOCS=1 bash test_statusline.sh`.
