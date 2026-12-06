# Claude Code Enhanced Status Line

A drop-in status line script for [Claude Code](https://docs.anthropic.com/en/docs/claude-code) that shows essential session info at a glance.

```
⏰14:30 my-project | 🌿main 📝5 | 💰$1.05 | 🤖Opus 4.6 [high]
◐ ctx ▰▰▰▰▱▱▱▱▱▱  45%  90k tokens
⏱ 5h  ▰▰▱▱▱▱▱▱▱▱  22%  Resets 03-06 17:00 (Asia/Tokyo)
⏱ 7d  ▱▱▱▱▱▱▱▱▱▱   2%  Resets 03-13 12:00 (Asia/Tokyo)
```

## What it shows

### Line 1: Session info

| Section | Description |
|---------|------------|
| `⏰14:30` | Current time |
| `my-project` | Working directory name |
| `🌿main` | Current git branch |
| `📝5` | Number of changed files (hidden when 0) |
| `💰$1.05` | Session cost in USD |
| `🔴200k+` | Token overflow warning (hidden when under limit) |
| `🤖Opus 4.6 [high]` | Current model and effort level |

### Line 2: Context usage

| Section | Description |
|---------|------------|
| `◐ ctx` | Context window usage (`.context_window.used_percentage` from stdin JSON) |
| `▰▰▰▰▱▱▱▱▱▱` | Progress bar — blue below 80%, red at 80% and above (auto-compaction is near) |
| `45%` | Usage percentage. Since Claude Code v2.1.336 this is measured against the auto-compact window |
| `90k tokens` | Tokens currently in context (`.context_window.total_input_tokens`, hidden when 0) |

The row is hidden while the percentage is `null` (early in a session). It reads stdin only, so it is shown even when usage bars are disabled or the usage API fails.

### Lines 3-4: Usage limit bars

| Section | Description |
|---------|------------|
| `⏱ 5h` | 5-hour rate limit utilization |
| `⏱ 7d` | 7-day rate limit utilization |
| `▰▰▱▱▱▱▱▱▱▱` | Progress bar (10 segments, ANSI colored) |
| `22%` | Utilization percentage |
| `Resets 03-06 17:00` | Reset time in MM-DD HH:MM format |
| `(Asia/Tokyo)` | Local timezone (IANA name) |

**Color thresholds:**
- Green (`#97C9C3`): 0–49%
- Yellow (`#E5C07B`): 50–79%
- Red (`#E06C75`): 80–100%

## Setup

```bash
mkdir -p ~/.claude/scripts
curl -o ~/.claude/scripts/status_line_generator.sh \
  https://raw.githubusercontent.com/eris-ths/claude-code-statusline/main/status_line_generator.sh
chmod +x ~/.claude/scripts/status_line_generator.sh
```

Then add to `~/.claude/settings.json`:

```json
{
  "statusLine": {
    "script": "~/.claude/scripts/status_line_generator.sh"
  }
}
```

The status line will appear once Claude Code refreshes (typically within seconds).

## Requirements

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) v2.1+
- `jq` (JSON parsing)
- `curl` (usage API calls)
- `git` (optional — for branch/status info)
- OAuth login (usage bars require `claude login` — API key auth is not supported)

## How it works

Claude Code pipes a JSON object to the status line script via stdin on each refresh. The script extracts:

| Data | Source | Path | Used by |
|------|--------|------|---------|
| Model name | stdin JSON | `.model.display_name` | base, extended |
| Session cost | stdin JSON | `.cost.total_cost_usd` | base, extended |
| Session ID | stdin JSON | `.session_id` | extended only |
| Token overflow | stdin JSON | `.exceeds_200k_tokens` | base, extended |
| Context usage | stdin JSON | `.context_window.used_percentage` / `.context_window.total_input_tokens` | base |
| Effort level | `~/.claude/settings.json` | `.effortLevel` | base, extended |
| Git branch/status | local `git` commands | — | base, extended |
| 5h/7d utilization | Anthropic OAuth usage API | `.five_hour.utilization` / `.seven_day.utilization` | base, extended |
| Reset times | Anthropic OAuth usage API | `.five_hour.resets_at` / `.seven_day.resets_at` | base, extended |

### Status line input JSON

```json
{
  "session_id": "...",
  "model": { "id": "claude-opus-4-6", "display_name": "Opus 4.6" },
  "cost": { "total_cost_usd": 1.05, "total_duration_ms": 316404 },
  "context_window": { "used_percentage": 31, "remaining_percentage": 69 },
  "exceeds_200k_tokens": false,
  "cwd": "/path/to/project",
  "version": "2.1.45"
}
```

### Usage API

The script calls `https://api.anthropic.com/api/oauth/usage` with the OAuth token from:
- **macOS**: Keychain (`Claude Code-credentials`)
- **Linux / WSL**: `~/.claude/.credentials.json`

An `anthropic-beta: oauth-2025-04-20` header is required for authentication.

> **Note**: This is a beta header and may change in future Claude Code releases. If usage bars stop working after an update, check for a newer header value in the [Claude Code changelog](https://docs.anthropic.com/en/docs/claude-code).

Results are cached to `/tmp/claude-usage-cache-<UID>.json` (default: 60 seconds TTL) to avoid excessive API calls, since the status line script runs on every refresh. The UID suffix prevents conflicts in multi-user environments.

### Why effort level comes from settings.json

`effortLevel` is **not** included in the status line input JSON (as of Claude Code v2.1). The script reads it from `~/.claude/settings.json` as a workaround. When effort is set to "high" (the default), Claude Code removes the key entirely — so the script falls back to `"high"`.

## Configuration

| Env var | Default | Description |
|---------|---------|-------------|
| `CLAUDE_USAGE_ENABLED` | `1` | Set to `0` to disable usage bars |
| `CLAUDE_USAGE_CACHE_TTL` | `60` | Usage API cache TTL in seconds |

## Extended: cost tracking across sessions

The base script shows only the current session's cost. For daily/weekly cumulative tracking:

> **Note**: The extended cost tracking variant does not yet include usage limit bars. Use the base script if you need usage bars.

```bash
curl -o ~/.claude/scripts/status_line_generator.sh \
  https://raw.githubusercontent.com/eris-ths/claude-code-statusline/main/examples/with_cost_tracking.sh
chmod +x ~/.claude/scripts/status_line_generator.sh
```

```
⏰14:30 my-project | 🌿main 📝5 | 💰$1.05 (D:$3/W:$15) | 🤖Opus 4.6 [high]
```

### Currency conversion

```bash
# Add to your shell profile (.zshrc, .bashrc, etc.)
export CLAUDE_CURRENCY_RATE=146.87   # USD → JPY
export CLAUDE_CURRENCY_SYMBOL=¥
```

```
⏰14:30 my-project | 🌿main 📝5 | 💰¥154 (D:¥470/W:¥2261) | 🤖Opus 4.6 [high]
```

### Cost tracking configuration

| Env var | Default | Description |
|---------|---------|-------------|
| `CLAUDE_COST_FILE` | `~/.claude/cost_tracking.json` | Cost tracking file path |
| `CLAUDE_CURRENCY_RATE` | `1` | Conversion rate from USD |
| `CLAUDE_CURRENCY_SYMBOL` | `$` | Currency symbol |
| `CLAUDE_COST_PURGE_DAYS` | `30` | Auto-purge sessions older than N days |

## Customization ideas

Fork this script and make it yours. Some ideas:

- **Context bar** — show `context_window.used_percentage` as `[████░░░░░░] 40%`
- **Elapsed time** — replace clock with session duration using `.cost.total_duration_ms`
- **Compact mode** — show only cost + model when terminal is narrow
- **Color** — use ANSI escape codes for cost thresholds (green < $1, yellow < $5, red). Note: ANSI support depends on your terminal and Claude Code version

## Design principles

- **Never fail** — A status line that crashes is worse than one with partial info. All side effects (cost tracking, API calls, file I/O) are guarded with `|| true`. Display always proceeds.
- **No `set -e`** — Intentionally omitted. Each operation is independently resilient rather than failing fast. This is the correct trade-off for a script that runs on every status line refresh.
- **Graceful degradation** — If OAuth token is unavailable or the API fails, line 1 still displays. Usage bars only appear when data is available.
- **Auto-purge** — The cost tracking variant removes sessions older than 30 days to prevent unbounded growth.
- **Session-ID keyed** — Cost is tracked per session ID, not per invocation. The script runs on every refresh (multiple times per second), so naive append-based tracking would inflate costs by orders of magnitude.
- **Cached API calls** — Usage data is cached for 60 seconds to prevent excessive API calls while keeping the display reasonably up-to-date.
- **Cross-platform** — macOS (Keychain) and Linux/WSL (credentials file) are both supported for OAuth token retrieval. ISO 8601 date parsing handles both macOS `date -j` and GNU `date -d`.

## Testing

```bash
bash test.sh
```

20 tests across 10 categories:

| Category | Tests | What it verifies |
|----------|-------|-----------------|
| Basic display | 5 | Model, effort, cost, git, time |
| Effort default | 1 | Falls back to "high" when key absent |
| Token warning | 2 | Shown/hidden correctly |
| Session dedup | 2 | Same session ID overwrites, not appends |
| Multi-session | 2 | Different sessions sum correctly |
| Auto-purge | 2 | Old sessions removed, fresh survive |
| Corrupt file | 2 | Output despite broken cost file |
| Missing file | 2 | Output despite absent cost file |
| Bad JSON input | 1 | Output despite malformed stdin |
| Empty input | 1 | Output despite empty stdin |

Tests use isolated temp files (PID-suffixed) and clean up after themselves.

> **Note**: The test wrapper mirrors the production script's logic with overridden file paths. If you modify the main scripts, update the wrapper in `test.sh` accordingly.

## License

MIT

---

*Made with 😈 by [Eris](https://github.com/eris-ths)*

---

> ステータスラインって、地味だけど毎秒目に入るものでしょう？
> だからこそ「本当に必要な情報だけ」を、一目で。
> モデル、Effort、コスト、Gitの状態、そして使用量 — これだけあれば十分よ。
>
> フォークして、あなたの好みに仕上げて頂戴。
>
> — Eris 😈
