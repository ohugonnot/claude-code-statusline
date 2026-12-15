#!/bin/bash
# Tests for statusline.sh
# shellcheck disable=SC1090  # source <(sed ...) — dynamic, can't be followed
# shellcheck disable=SC2016  # single-quoted '$1.50' etc. are intentional literal assertions

# The tests isolate by faking HOME: an exported CLAUDE_CONFIG_DIR would send them to the real config.
unset CLAUDE_CONFIG_DIR
STATUSLINE_SH="$(dirname "$(realpath "$0")")/statusline.sh"
PASS=0; FAIL=0

# Track temp files for cleanup
TMPFILES=()
cleanup_tests() {
    for f in "${TMPFILES[@]}"; do rm -f "$f" "$f.fail"; done
}
trap cleanup_tests EXIT INT TERM

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "  ✓ $desc"; ((PASS++))
    else
        echo "  ✗ $desc"
        echo "    expected: $expected"
        echo "    actual:   $actual"
        ((FAIL++))
    fi
}

assert_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if echo "$haystack" | grep -qF "$needle"; then
        echo "  ✓ $desc"; ((PASS++))
    else
        echo "  ✗ $desc"
        echo "    expected to contain: $needle"
        echo "    actual: $haystack"
        ((FAIL++))
    fi
}

assert_not_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if ! echo "$haystack" | grep -qF "$needle"; then
        echo "  ✓ $desc"; ((PASS++))
    else
        echo "  ✗ $desc"
        echo "    expected NOT to contain: $needle"
        echo "    actual: $haystack"
        ((FAIL++))
    fi
}

assert_absent() {  # fail if <path> exists — for injection canaries
    local desc="$1" path="$2"
    if [ -e "$path" ]; then
        echo "  ✗ $desc (canary $path was created)"; ((FAIL++))
    else
        echo "  ✓ $desc"; ((PASS++))
    fi
}

# ── Unit tests: make_bar ──────────────────────────────────────────────────────
echo ""
echo "=== Unit tests: make_bar ==="

# Source every helper (config + functions) up to the stdin read — robust against
# refactors, unlike extracting a single function by name with awk. Extract to a
# real file then source it: `source <(...)` process substitution is flaky on the
# bash 3.2 shipped with macOS (broken pipe, helpers left undefined).
HELPERS_TMP=$(mktemp /tmp/sl-helpers-XXXXXX); TMPFILES+=("$HELPERS_TMP")
sed '/^JSON=/,$d' "$STATUSLINE_SH" > "$HELPERS_TMP"
# shellcheck source=/dev/null
source "$HELPERS_TMP"

run_make_bar() {
    BAR_STR=""; BAR_COLOR=""
    make_bar "$1"
}

count_char() {
    local char="$1" str="$2" n
    n=$(echo -n "$str" | grep -o "$char" | wc -l)
    echo "$((n))"   # $(()) strips the leading whitespace BSD wc -l pads with
}

# pct=0 → 6 empty blocks
run_make_bar 0
assert_eq "pct=0: all empty" "░░░░░░" "$BAR_STR"

# pct=100 → 6 full blocks
run_make_bar 100
assert_eq "pct=100: all full" "▓▓▓▓▓▓" "$BAR_STR"

# pct=50 → 3 full blocks
run_make_bar 50
FULL_COUNT=$(count_char "▓" "$BAR_STR")
assert_eq "pct=50: 3 full blocks" "3" "$FULL_COUNT"

# pct=25 → 2 full blocks
run_make_bar 25
FULL_COUNT=$(count_char "▓" "$BAR_STR")
assert_eq "pct=25: 2 full blocks" "2" "$FULL_COUNT"

# Total bar length is always 6
for pct in 0 1 17 34 50 68 85 99 100; do
    run_make_bar $pct
    TOTAL=$(count_char "▓" "$BAR_STR")
    TOTAL=$((TOTAL + $(count_char "░" "$BAR_STR")))
    assert_eq "pct=$pct: total bar length 6" "6" "$TOTAL"
done

# Color thresholds
run_make_bar 0;   assert_eq "pct=0: green"    "🟢" "$BAR_COLOR"
run_make_bar 49;  assert_eq "pct=49: green"   "🟢" "$BAR_COLOR"
run_make_bar 50;  assert_eq "pct=50: yellow"  "🟡" "$BAR_COLOR"
run_make_bar 79;  assert_eq "pct=79: yellow"  "🟡" "$BAR_COLOR"
run_make_bar 80;  assert_eq "pct=80: red"     "🔴" "$BAR_COLOR"
run_make_bar 100; assert_eq "pct=100: red"    "🔴" "$BAR_COLOR"

echo ""
echo "-- Edge cases --"
run_make_bar 1
assert_contains "pct=1: has filled block" "▓" "$BAR_STR"

# ── Unit tests: num (security — arithmetic injection guard) ──────────────────
echo ""
echo "=== Unit tests: num ==="
assert_eq "num strips decimal"        "46" "$(num 46.0)"
assert_eq "num plain integer"         "42" "$(num 42)"
assert_eq "num leading zero (octal)"  "8"  "$(num 08)"
assert_eq "num empty → 0"             "0"  "$(num '')"
assert_eq "num non-numeric → 0"       "0"  "$(num 'abc')"
# An arithmetic-injection payload must be rendered inert (no $() survives)
assert_eq "num neutralizes injection" "0"  "$(num 'x[$(touch /tmp/should-not-exist-$$)]')"
assert_absent "num did not execute payload" "/tmp/should-not-exist-$$"

# ── Unit tests: format_remaining ──────────────────────────────────────────────
echo ""
echo "=== Unit tests: format_remaining ==="
assert_eq "format_remaining 0 → empty" ""      "$(format_remaining 0)"
assert_eq "format_remaining 59s → <1m" "<1m"   "$(format_remaining 59)"
assert_eq "format_remaining 90s → 1m"  "1m"    "$(format_remaining 90)"
assert_eq "format_remaining 1h2m"      "1h2m"  "$(format_remaining 3720)"

# ── Integration tests ─────────────────────────────────────────────────────────
echo ""
echo "=== Integration tests ==="

run_statusline() {
    local json="$1"; shift
    echo "$json" | env "$@" CREDENTIALS_FILE=/dev/null bash "$STATUSLINE_SH" 2>/dev/null
}

# Portable helpers (GNU coreutils on Linux / BSD on macOS) so the suite is green
# on both CI runners.
touch_ago() {  # <minutes> <file> — set mtime N minutes in the past
    local ts
    ts=$(date -d "$1 minutes ago" '+%Y%m%d%H%M.%S' 2>/dev/null || date -v-"$1"M '+%Y%m%d%H%M.%S')
    touch -t "$ts" "$2"
}
iso_in() {  # <±N hours> → UTC ISO 8601 with +00:00 offset, N hours from now
    date -u -d "$1 hours" '+%Y-%m-%dT%H:%M:%S+00:00' 2>/dev/null \
        || date -u -v"${1}"H '+%Y-%m-%dT%H:%M:%S+00:00'
}
epoch_in() {  # <±N hours> → Unix epoch seconds, N hours from now
    date -d "$1 hours" +%s 2>/dev/null || date -v"${1}"H +%s
}

# Test 1 — model + context window
echo ""
echo "-- Test 1: model + context window --"
OUT=$(run_statusline '{"model": "claude-sonnet-4-6", "context_window": {"used_percentage": 34.5}}' \
    USAGE_FILE=/dev/null)
assert_contains "model name" "Snt 4.6" "$OUT"
assert_contains "34%" "34%" "$OUT"

# Test 2 — Opus model + git branch
echo ""
echo "-- Test 2: Opus model + git branch --"
REPO_DIR="$(dirname "$(realpath "$0")")"
GIT_BRANCH=$(git -C "$REPO_DIR" symbolic-ref --short HEAD 2>/dev/null)
OUT=$(run_statusline "{\"model\": \"claude-opus-4-6\", \"context_window\": {\"used_percentage\": 0}, \"workspace\": {\"current_dir\": \"$REPO_DIR\"}}" \
    USAGE_FILE=/dev/null)
assert_contains "Opus 4.6" "Opus 4.6" "$OUT"
if [ -n "$GIT_BRANCH" ]; then
    assert_contains "git branch '$GIT_BRANCH'" "$GIT_BRANCH" "$OUT"
fi

# Test 3 — Legacy cache with session + week_all
echo ""
echo "-- Test 3: legacy cache --"
USAGE_TMP=$(mktemp /tmp/test-usage-XXXX.json); TMPFILES+=("$USAGE_TMP")
cat > "$USAGE_TMP" <<'JSON'
{"timestamp":"2026-02-21T10:00:00+00:00","source":"/usage","metrics":{"session":{"percent_used":46.0,"percent_remaining":54.0,"resets":null},"week_all":{"percent_used":59.0,"percent_remaining":41.0,"resets":null}}}
JSON
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE="$USAGE_TMP" REFRESH_INTERVAL=999999 SHOW_WEEKLY=1)
assert_contains "session 46%" "46%" "$OUT"
assert_contains "week_all 59%" "59%" "$OUT"
assert_not_contains "session pct has no decimal" "46.0" "$OUT"

# Test 4 — API cache with ISO 8601 resets_at
echo ""
echo "-- Test 4: API cache with ISO 8601 --"
USAGE_API=$(mktemp /tmp/test-usage-api-XXXX.json); TMPFILES+=("$USAGE_API")
FUTURE=$(iso_in +3)
cat > "$USAGE_API" <<JSON
{"timestamp":"2026-02-21T10:00:00Z","source":"api","metrics":{"session":{"percent_used":35.0,"percent_remaining":65.0,"resets_at":"$FUTURE"},"week_all":{"percent_used":22.0,"percent_remaining":78.0,"resets_at":"2026-04-02T13:00:00+00:00"},"week_sonnet":{"percent_used":15.0,"percent_remaining":85.0,"resets_at":"2026-04-02T13:00:00+00:00"}}}
JSON
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE="$USAGE_API" REFRESH_INTERVAL=999999 SHOW_WEEKLY=1)
assert_contains "API session 35%" "35%" "$OUT"
assert_contains "API week_all 22%" "22%" "$OUT"
assert_contains "API sonnet 15%" "15%" "$OUT"
# Anchor the countdown to the session block — a bare "h" also matches the week label
assert_contains "session countdown present" "35% ↻" "$OUT"

# Test 5 — Stale cache shows ⚠
echo ""
echo "-- Test 5: stale cache --"
USAGE_STALE=$(mktemp /tmp/test-usage-stale-XXXX.json); TMPFILES+=("$USAGE_STALE")
echo '{"timestamp":"2026-02-21T09:00:00+00:00","source":"api","metrics":{"session":{"percent_used":30.0,"percent_remaining":70.0,"resets_at":null}}}' > "$USAGE_STALE"
touch_ago 30 "$USAGE_STALE"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE="$USAGE_STALE" REFRESH_INTERVAL=300)
assert_contains "stale cache shows ⚠" "⚠" "$OUT"

# Test 6 — Fresh cache does NOT show ⚠
echo ""
echo "-- Test 6: fresh cache no ⚠ --"
USAGE_FRESH=$(mktemp /tmp/test-usage-fresh-XXXX.json); TMPFILES+=("$USAGE_FRESH")
echo '{"timestamp":"2026-02-21T10:00:00+00:00","source":"api","metrics":{"session":{"percent_used":20.0,"percent_remaining":80.0,"resets_at":null}}}' > "$USAGE_FRESH"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE="$USAGE_FRESH" REFRESH_INTERVAL=300)
assert_not_contains "fresh cache no ⚠" "⚠" "$OUT"

# Test 7 — REFRESH_INTERVAL=0 never shows ⚠
echo ""
echo "-- Test 7: REFRESH_INTERVAL=0 no stale indicator --"
touch_ago 30 "$USAGE_STALE"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE="$USAGE_STALE" REFRESH_INTERVAL=0)
assert_not_contains "interval=0 no ⚠" "⚠" "$OUT"

# Test 8 — week_sonnet shown with SHOW_WEEKLY=1
echo ""
echo "-- Test 8: week_sonnet --"
USAGE_SNT=$(mktemp /tmp/test-usage-snt-XXXX.json); TMPFILES+=("$USAGE_SNT")
echo '{"timestamp":"2026-02-21T10:00:00+00:00","source":"api","metrics":{"week_sonnet":{"percent_used":72.0,"percent_remaining":28.0,"resets_at":null}}}' > "$USAGE_SNT"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE="$USAGE_SNT" REFRESH_INTERVAL=999999 SHOW_WEEKLY=1)
assert_contains "sonnet 72%" "72%" "$OUT"
assert_contains "legacy week_sonnet cache keeps its Sonnet label" "Sonnet 🟡 72%" "$OUT"

# Test 9 — Haiku model
echo ""
echo "-- Test 9: Haiku model --"
OUT=$(run_statusline '{"model":"claude-haiku-4-5-20251001","context_window":{"used_percentage":10}}' \
    USAGE_FILE=/dev/null)
assert_contains "Haiku 4" "Haiku 4" "$OUT"

# Test 10 — Default() unwrap
echo ""
echo "-- Test 10: Default() unwrap --"
OUT=$(run_statusline '{"model":{"display_name":"Default (Claude Sonnet 4.5)"},"context_window":{"used_percentage":0}}' \
    USAGE_FILE=/dev/null)
assert_contains "unwraps to Snt 4.5" "Snt 4.5" "$OUT"

# Test 11 — Context bar 0% / 100%
echo ""
echo "-- Test 11: context bars --"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' USAGE_FILE=/dev/null)
assert_contains "0% all empty" "░░░░░░" "$OUT"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":100}}' USAGE_FILE=/dev/null)
assert_contains "100% all full" "▓▓▓▓▓▓" "$OUT"

# Test 12 — Missing usage file
echo ""
echo "-- Test 12: no cache --"
TMPFILES+=(/tmp/nonexistent-xxxxx.json)
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":20}}' \
    USAGE_FILE=/tmp/nonexistent-xxxxx.json)
assert_not_contains "no ⏳" "⏳" "$OUT"
assert_not_contains "no 📅" "📅" "$OUT"

# Test 13 — Branch emoji present
echo ""
echo "-- Test 13: branch emoji --"
OUT=$(run_statusline "{\"model\":\"claude-sonnet-4-6\",\"context_window\":{\"used_percentage\":0},\"workspace\":{\"current_dir\":\"$REPO_DIR\"}}" \
    USAGE_FILE=/dev/null)
assert_contains "🌿 present" "🌿" "$OUT"

# Test 14 — All metrics together
echo ""
echo "-- Test 14: all metrics --"
USAGE_ALL=$(mktemp /tmp/test-usage-all-XXXX.json); TMPFILES+=("$USAGE_ALL")
echo '{"timestamp":"2026-02-21T10:00:00+00:00","source":"api","metrics":{"session":{"percent_used":30.0,"percent_remaining":70.0,"resets_at":null},"week_all":{"percent_used":60.0,"percent_remaining":40.0,"resets_at":null},"week_sonnet":{"percent_used":45.0,"percent_remaining":55.0,"resets_at":null}}}' > "$USAGE_ALL"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":10}}' \
    USAGE_FILE="$USAGE_ALL" REFRESH_INTERVAL=999999 SHOW_WEEKLY=1)
assert_contains "session 30%" "30%" "$OUT"
assert_contains "week 60%" "60%" "$OUT"
assert_contains "sonnet 45%" "45%" "$OUT"
assert_contains "separator" "│" "$OUT"

# Test 15 — Parenthetical stripped
echo ""
echo "-- Test 15: strip parenthetical --"
OUT=$(run_statusline '{"model":{"display_name":"Claude Opus 4.6 (some info)"},"context_window":{"used_percentage":0}}' \
    USAGE_FILE=/dev/null)
assert_contains "Opus 4.6" "Opus 4.6" "$OUT"
assert_not_contains "no parens" "(some info)" "$OUT"

# Test 16 — Cost + duration
echo ""
echo "-- Test 16: cost + duration --"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":20},"cost":{"total_cost_usd":1.234,"total_duration_ms":3720000}}' \
    USAGE_FILE=/dev/null)
assert_contains "cost shown" '$1.23' "$OUT"
assert_contains "duration shown" "⏱" "$OUT"
assert_contains "duration value" "1h2m" "$OUT"

# Test 17 — No cost when zero
echo ""
echo "-- Test 17: no cost when zero --"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":20},"cost":{"total_cost_usd":0,"total_duration_ms":0}}' \
    USAGE_FILE=/dev/null)
assert_not_contains "no dollar" '$' "$OUT"
assert_not_contains "no timer" "⏱" "$OUT"

# Test 18 — 1M context label
echo ""
echo "-- Test 18: 1M context label --"
OUT=$(run_statusline '{"model":"claude-opus-4-6","context_window":{"used_percentage":30,"context_window_size":1000000}}' \
    USAGE_FILE=/dev/null)
assert_contains "1M label" "1M" "$OUT"
assert_not_contains "no Ctx label" "Ctx" "$OUT"

# Test 19 — Regular context stays "Ctx"
echo ""
echo "-- Test 19: Ctx label for 200k --"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":30,"context_window_size":200000}}' \
    USAGE_FILE=/dev/null)
assert_contains "Ctx label" "Ctx" "$OUT"

# Test 19b — since 2.1.336 the percentage is relative to the auto-compact window
echo ""
echo "-- Test 19b: auto-compact window --"
# ctx_out <version> <tokens> <pct> [env...]: one render for a 1M model
ctx_out() {
    local version="$1" tokens="$2" pct="$3"; shift 3
    run_statusline "{\"version\":\"$version\",\"model\":\"claude-opus-5-5\",\"context_window\":{\"total_input_tokens\":$tokens,\"used_percentage\":$pct,\"context_window_size\":1000000}}" \
        USAGE_FILE=/dev/null "$@"
}
assert_contains "400k window" "400k ▓░░░░░ 11%" "$(ctx_out 2.1.347 45050 11)"
assert_contains "300k window" "300k ▓▓░░░░ 20%" "$(ctx_out 2.1.347 60000 20)"
assert_contains "auto-compact off or set to 1M" "1M ▓▓░░░░ 30%" "$(ctx_out 2.1.347 300000 30)"
assert_contains "900k is not rounded up to 1M" "900k ▓▓▓░░░ 50%" "$(ctx_out 2.1.347 450000 50)"
assert_contains "950k is not rounded up to 1M" "950k ▓▓▓░░░ 50%" "$(ctx_out 2.1.347 475000 50)"
OUT=$(run_statusline '{"version":"2.1.347","model":"claude-opus-5-5","context_window":{"total_input_tokens":525000,"used_percentage":50,"context_window_size":2000000}}' USAGE_FILE=/dev/null)
assert_contains "over 1M is not rounded down to 1M" "1050k ▓▓▓░░░ 50%" "$OUT"
assert_contains "percentage rounded up" "400k" "$(ctx_out 2.1.347 110000 28)"
assert_contains "no size above the model's window" "1M" "$(ctx_out 2.1.347 142500 14)"
# No dot in the path: the version is split on dots, which would break the payload.
VERSION_CANARY="/tmp/statusline-version-pwned-$$"; rm -f "$VERSION_CANARY"
ctx_out "2.x[\$(touch $VERSION_CANARY)].3" 100000 25 >/dev/null
assert_absent "version goes through num()" "$VERSION_CANARY"
rm -f "$VERSION_CANARY"
assert_contains "first version with the new percentage" "400k" "$(ctx_out 2.1.336 100000 25)"
assert_contains "later minor version" "400k" "$(ctx_out 2.2.0 100000 25)"
assert_contains "older version keeps the model size" "1M ▓▓░░░░ 25%" "$(ctx_out 2.1.335 100000 25)"
assert_contains "several sizes fit a low percentage: no guess" "Ctx ▓░░░░░ 4%" "$(ctx_out 2.1.347 19900 4)"
assert_contains "no response yet" "Ctx ░░░░░░ 0%" "$(ctx_out 2.1.347 0 null)"
assert_contains "capped at 100%: no guess" "Ctx ▓▓▓▓▓▓ 100%" "$(ctx_out 2.1.347 450000 100)"
assert_contains "tokens over the auto-compact window" "100k/400k" "$(ctx_out 2.1.347 100000 25 SHOW_CONTEXT_TOKENS=1)"
OUT=$(ctx_out 2.1.347 19900 4 SHOW_CONTEXT_TOKENS=1)
assert_contains "unknown window: tokens alone" "🟢 19k ▓" "$OUT"
assert_not_contains "unknown window: no model size" "/1000k" "$OUT"

# Test 20 — Native stdin rate_limits are preferred over the cache, and never stale
echo ""
echo "-- Test 20: native stdin rate_limits preferred --"
USAGE_OLD=$(mktemp /tmp/test-usage-old-XXXX.json); TMPFILES+=("$USAGE_OLD")
echo '{"source":"api","metrics":{"session":{"percent_used":88.0,"percent_remaining":12.0,"resets_at":null}}}' > "$USAGE_OLD"
touch_ago 60 "$USAGE_OLD"   # stale cache that must be ignored
FUTURE_EPOCH=$(epoch_in +2)
OUT=$(run_statusline "{\"model\":\"claude-sonnet-4-6\",\"context_window\":{\"used_percentage\":0},\"rate_limits\":{\"five_hour\":{\"used_percentage\":12,\"resets_at\":$FUTURE_EPOCH}}}" \
    USAGE_FILE="$USAGE_OLD" REFRESH_INTERVAL=300)
assert_contains "uses stdin 12%" "12%" "$OUT"
assert_not_contains "ignores cache 88%" "88%" "$OUT"
assert_not_contains "stdin source never stale" "⚠" "$OUT"

# Test 20b — stdin session WITHOUT resets_at keeps the live %, must not zero it
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0},"rate_limits":{"five_hour":{"used_percentage":42}}}' \
    USAGE_FILE=/dev/null REFRESH_INTERVAL=999999)
assert_contains "stdin pct kept without resets_at" "⏳ 🟢 ▓▓▓░░░ 42%" "$OUT"
assert_not_contains "session not zeroed without resets_at" "⏳ 🟢 ░░░░░░ 0%" "$OUT"

# Test 21 — Session resets to 0% once resets_at is in the past
echo ""
echo "-- Test 21: session reset to 0% after window rolls over --"
PAST_EPOCH=$(epoch_in -1)
OUT=$(run_statusline "{\"model\":\"claude-sonnet-4-6\",\"context_window\":{\"used_percentage\":0},\"rate_limits\":{\"five_hour\":{\"used_percentage\":75,\"resets_at\":$PAST_EPOCH}}}" \
    USAGE_FILE=/dev/null REFRESH_INTERVAL=999999)
assert_not_contains "stale 75% suppressed" "75%" "$OUT"
assert_contains "session shows 0% after reset" "⏳ 🟢 ░░░░░░ 0%" "$OUT"

# Test 22 — SHOW_WEEKLY=0 (default) hides weekly data even when present in cache
echo ""
echo "-- Test 22: SHOW_WEEKLY=0 hides weekly --"
USAGE_HIDE=$(mktemp /tmp/test-usage-hide-XXXX.json); TMPFILES+=("$USAGE_HIDE")
echo '{"source":"api","metrics":{"session":{"percent_used":30.0,"resets_at":null},"week_all":{"percent_used":99.0,"resets_at":null}}}' > "$USAGE_HIDE"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE="$USAGE_HIDE" REFRESH_INTERVAL=999999 SHOW_WEEKLY=0)
assert_not_contains "weekly emoji hidden" "📅" "$OUT"
assert_not_contains "week 99% hidden" "99%" "$OUT"

# Test 23 — EFFORT_LABEL from settings.json
echo ""
echo "-- Test 23: effort label --"
SETTINGS_TMP=$(mktemp /tmp/test-settings-XXXX.json); TMPFILES+=("$SETTINGS_TMP")
echo '{"effortLevel":"max"}' > "$SETTINGS_TMP"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE=/dev/null SETTINGS_FILE="$SETTINGS_TMP")
assert_contains "effort max → /mx" "/mx" "$OUT"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE=/dev/null SETTINGS_FILE=/dev/null)
assert_not_contains "no effort suffix when absent" "Snt 4.6/" "$OUT"

# Test 24 — Injection regression: malicious cache value must not execute
echo ""
echo "-- Test 24: arithmetic injection neutralized --"
CANARY="/tmp/statusline-pwned-$$"; rm -f "$CANARY"
USAGE_EVIL=$(mktemp /tmp/test-usage-evil-XXXX.json); TMPFILES+=("$USAGE_EVIL")
printf '{"source":"api","metrics":{"session":{"percent_used":"x[$(touch %s)]","resets_at":null}}}' "$CANARY" > "$USAGE_EVIL"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":42}}' \
    USAGE_FILE="$USAGE_EVIL" REFRESH_INTERVAL=999999)
assert_absent "payload did not execute" "$CANARY"
rm -f "$CANARY"

# Test 25 — Pipe in a field does not corrupt parsing (US-separator regression)
echo ""
echo "-- Test 25: pipe in model name stays intact --"
OUT=$(run_statusline '{"model":{"display_name":"Foo|Bar"},"context_window":{"used_percentage":42},"cost":{"total_cost_usd":1.5}}' \
    USAGE_FILE=/dev/null)
assert_contains "ctx still 42%" "42%" "$OUT"
assert_contains "cost still parsed" '$1.50' "$OUT"

# Test 26 — Effort levels: low, medium, high
echo ""
echo "-- Test 26: effort levels low/medium/high --"
SETTINGS_EFFORT=$(mktemp /tmp/test-settings-effort-XXXX.json); TMPFILES+=("$SETTINGS_EFFORT")
echo '{"effortLevel":"low"}' > "$SETTINGS_EFFORT"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE=/dev/null SETTINGS_FILE="$SETTINGS_EFFORT")
assert_contains "effort low → /lo" "/lo" "$OUT"

echo '{"effortLevel":"medium"}' > "$SETTINGS_EFFORT"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE=/dev/null SETTINGS_FILE="$SETTINGS_EFFORT")
assert_contains "effort medium → /md" "/md" "$OUT"

echo '{"effortLevel":"high"}' > "$SETTINGS_EFFORT"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE=/dev/null SETTINGS_FILE="$SETTINGS_EFFORT")
assert_contains "effort high → /hi" "/hi" "$OUT"

# Test 27 — OSC injection: ESC bytes stripped from model name
echo ""
echo "-- Test 27: OSC injection stripped --"
# Write the JSON to a file so the shell never handles the raw ESC byte.
# \u001b is the valid JSON encoding of ESC; jq -r decodes it to a real byte.
OSC_TMP=$(mktemp /tmp/test-osc-XXXX.json); TMPFILES+=("$OSC_TMP")
printf '%s' '{"model":{"display_name":"\u001b]0;PWNED\u0007"},"context_window":{"used_percentage":42}}' > "$OSC_TMP"
OUT=$(CREDENTIALS_FILE=/dev/null USAGE_FILE=/dev/null bash "$STATUSLINE_SH" < "$OSC_TMP" 2>/dev/null)
ESC_BYTE=$(printf '\x1b')
assert_not_contains "no ESC byte in output" "$ESC_BYTE" "$OUT"
assert_contains "context pct still rendered" "42%" "$OUT"
# Test 28 — stdin rate_limits.seven_day with SHOW_WEEKLY=1
echo ""
echo "-- Test 28: stdin seven_day with SHOW_WEEKLY=1 --"
FUTURE_EPOCH_W=$(epoch_in +5)
OUT=$(run_statusline "{\"model\":\"claude-sonnet-4-6\",\"context_window\":{\"used_percentage\":0},\"rate_limits\":{\"five_hour\":{\"used_percentage\":10},\"seven_day\":{\"used_percentage\":37,\"resets_at\":$FUTURE_EPOCH_W}}}" \
    USAGE_FILE=/dev/null SHOW_WEEKLY=1)
assert_contains "weekly 📅 present" "📅" "$OUT"
assert_contains "seven_day 37% shown" "37%" "$OUT"

# Test 29 — Staleness boundary: 3× REFRESH_INTERVAL
echo ""
echo "-- Test 29: staleness boundary (3× REFRESH_INTERVAL) --"
USAGE_BOUNDARY=$(mktemp /tmp/test-usage-boundary-XXXX.json); TMPFILES+=("$USAGE_BOUNDARY")
echo '{"source":"api","metrics":{"session":{"percent_used":55.0,"resets_at":null}}}' > "$USAGE_BOUNDARY"

# 960s ago with REFRESH_INTERVAL=300 → 960 > 300*3=900 → stale
touch_ago 16 "$USAGE_BOUNDARY"   # 16 minutes = 960 seconds
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE="$USAGE_BOUNDARY" REFRESH_INTERVAL=300)
assert_contains "960s cache is stale (⚠)" "⚠" "$OUT"

# 840s ago with REFRESH_INTERVAL=300 → 840 < 900 → not stale
touch_ago 14 "$USAGE_BOUNDARY"   # 14 minutes = 840 seconds
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE="$USAGE_BOUNDARY" REFRESH_INTERVAL=300)
assert_not_contains "840s cache is not stale" "⚠" "$OUT"

# Test 30 — Effort level from stdin
echo ""
echo "-- Test 30: effort level from stdin --"
SETTINGS_STALE=$(mktemp /tmp/test-settings-stale-XXXX.json); TMPFILES+=("$SETTINGS_STALE")
echo '{"effortLevel":"low"}' > "$SETTINGS_STALE"

# stdin carries the live level and must win over the configured default
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0},"effort":{"level":"high"}}' \
    USAGE_FILE=/dev/null SETTINGS_FILE="$SETTINGS_STALE")
assert_contains "stdin high wins over settings.json low" "/hi" "$OUT"
assert_not_contains "stale settings level not shown" "/lo" "$OUT"

# xhigh is a level of its own (default for some models)
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0},"effort":{"level":"xhigh"}}' \
    USAGE_FILE=/dev/null SETTINGS_FILE=/dev/null)
assert_contains "effort xhigh → /xh" "/xh" "$OUT"

# No effort on stdin: settings.json is still the fallback
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE=/dev/null SETTINGS_FILE="$SETTINGS_STALE")
assert_contains "settings.json still the fallback" "/lo" "$OUT"

# Unknown level: no label rather than a bogus one
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0},"effort":{"level":"turbo"}}' \
    USAGE_FILE=/dev/null SETTINGS_FILE=/dev/null)
assert_not_contains "unknown level appends nothing to the model" "4.6/" "$OUT"

# A malformed effort field must not take the other fields down with it: jq used
# to fail on the whole array, which dropped the model and zeroed the context.
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":40},"effort":"high"}' \
    USAGE_FILE=/dev/null SETTINGS_FILE=/dev/null)
assert_contains "effort as a string keeps the model" "Snt 4.6 │" "$OUT"
assert_contains "effort as a string keeps the context" "40%" "$OUT"

# Test 31 — OAuth token: Keychain fallback (macOS) and how it reaches curl.
# Fake uname/security/curl in front of PATH; none of this touches the real API.
echo ""
echo "-- Test 31: Keychain fallback and token handling --"
FAKE_HOME=$(mktemp -d /tmp/test-home-XXXX); mkdir -p "$FAKE_HOME/.claude" "$FAKE_HOME/bin"
CALLS="$FAKE_HOME/calls"
cat > "$FAKE_HOME/bin/security" <<EOF
#!/bin/sh
echo security >> "$CALLS"
echo '{"claudeAiOauth":{"accessToken":"tok-from-keychain"}}'
EOF
cat > "$FAKE_HOME/bin/curl" <<EOF
#!/bin/sh
echo "curl argv: \$*" >> "$CALLS"
echo "curl stdin: \$(cat)" >> "$CALLS"
echo '{"five_hour":{"utilization":42,"resets_at":"2099-01-01T00:00:00+00:00"},"seven_day":{"utilization":5,"resets_at":"2099-01-01T00:00:00+00:00"}}'
EOF
chmod +x "$FAKE_HOME/bin/security" "$FAKE_HOME/bin/curl"
fake_os() {  # <Darwin|Linux> — what the fake uname reports
    printf '#!/bin/sh\necho %s\n' "$1" > "$FAKE_HOME/bin/uname"; chmod +x "$FAKE_HOME/bin/uname"
}
run_fake_home() {  # <json> [VAR=value...] — default credentials path, no cache yet
    local json="$1"; shift
    : > "$CALLS"; rm -f "$FAKE_HOME/usage.json"
    echo "$json" | env -u CREDENTIALS_FILE PATH="$FAKE_HOME/bin:$PATH" HOME="$FAKE_HOME" \
        XDG_RUNTIME_DIR="$FAKE_HOME" USAGE_FILE="$FAKE_HOME/usage.json" SETTINGS_FILE=/dev/null \
        "$@" bash "$STATUSLINE_SH" 2>/dev/null
}
NO_RL='{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}'

fake_os Darwin
OUT=$(run_fake_home "$NO_RL")
assert_contains "macOS without credentials file reads the Keychain" "security" "$(cat "$CALLS")"
assert_contains "Keychain token reaches the API" "Bearer tok-from-keychain" "$(cat "$CALLS")"
assert_contains "usage from the API is shown" "42%" "$OUT"
assert_not_contains "token never in curl argv (visible in ps)" "tok-from-keychain" "$(grep 'curl argv' "$CALLS")"

run_fake_home "$NO_RL" CREDENTIALS_FILE=/dev/null >/dev/null
assert_eq "explicit CREDENTIALS_FILE never falls back to the Keychain" "" "$(cat "$CALLS")"

# Claude Code names the Keychain item after the profile: sha256 of the config dir, first 8 hex.
cat > "$FAKE_HOME/bin/security" <<EOF
#!/bin/sh
while [ \$# -gt 0 ]; do [ "\$1" = -s ] && service="\$2"; shift; done
echo "\$service" >> "$CALLS"
[ -n "\$KEYCHAIN_ONLY" ] && [ "\$service" != "\$KEYCHAIN_ONLY" ] && exit 44
echo '{"claudeAiOauth":{"accessToken":"tok-from-keychain"}}'
EOF
CFG_DIR="/tmp/my config"
CFG_SUFFIX=$(printf %s "$CFG_DIR" | sha256sum | cut -c1-8)
run_fake_home "$NO_RL" CLAUDE_CONFIG_DIR="$CFG_DIR" >/dev/null
assert_eq "CLAUDE_CONFIG_DIR: suffixed Keychain service queried first" "Claude Code-credentials-$CFG_SUFFIX" "$(head -1 "$CALLS")"
run_fake_home "$NO_RL" CLAUDE_CONFIG_DIR="$CFG_DIR" KEYCHAIN_ONLY="Claude Code-credentials" >/dev/null
assert_contains "CLAUDE_CONFIG_DIR: falls back to the unsuffixed service" "Bearer tok-from-keychain" "$(cat "$CALLS")"
assert_eq "CLAUDE_CONFIG_DIR: suffixed then unsuffixed lookup" "Claude Code-credentials-$CFG_SUFFIX
Claude Code-credentials" "$(grep -v curl "$CALLS")"
run_fake_home "$NO_RL" >/dev/null
assert_eq "no CLAUDE_CONFIG_DIR: only the unsuffixed service" "Claude Code-credentials" "$(grep -v curl "$CALLS")"

fake_os Linux
run_fake_home "$NO_RL" >/dev/null
assert_eq "no Keychain lookup outside macOS" "" "$(cat "$CALLS")"
rm -rf "$FAKE_HOME"

# Test 32 — opt-in segments: SHOW_DIR, SHOW_CONTEXT_TOKENS, SHOW_MODEL_WEEKLY
echo ""
echo "-- Test 32: SHOW_DIR / SHOW_CONTEXT_TOKENS / SHOW_MODEL_WEEKLY --"
CTX_JSON='{"model":"claude-sonnet-4-6","workspace":{"current_dir":"/home/me/my-project"},"context_window":{"used_percentage":19,"total_input_tokens":194250,"context_window_size":1000000}}'
OUT=$(run_statusline "$CTX_JSON" USAGE_FILE=/dev/null)
assert_not_contains "directory off by default" "my-project" "$OUT"
assert_contains "context as a percentage by default" "1M ▓▓░░░░ 19%" "$OUT"

OUT=$(run_statusline "$CTX_JSON" USAGE_FILE=/dev/null SHOW_DIR=1)
assert_contains "directory leads the line" "my-project │" "$OUT"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","workspace":{"current_dir":"C:\\Users\\me\\win-proj\\"}}' \
    USAGE_FILE=/dev/null SHOW_DIR=1)
assert_contains "Windows path with trailing separator" "win-proj │" "$OUT"

OUT=$(run_statusline "$CTX_JSON" USAGE_FILE=/dev/null SHOW_CONTEXT_TOKENS=1)
assert_contains "context as tokens" "194k/1000k" "$OUT"
assert_not_contains "tokens replace the percentage" "19%" "$OUT"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"total_input_tokens":45000}}' \
    USAGE_FILE=/dev/null SHOW_CONTEXT_TOKENS=1)
assert_contains "no window size: tokens alone" "🟢 45k ░" "$OUT"
assert_not_contains "no window size: no /0k" "/0k" "$OUT"

OUT=$(run_statusline '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    USAGE_FILE="$USAGE_SNT" REFRESH_INTERVAL=999999 SHOW_WEEKLY=1 SHOW_MODEL_WEEKLY=0)
assert_not_contains "SHOW_MODEL_WEEKLY=0 hides a cached model quota" "72%" "$OUT"

# Test 33 — per-model weekly quota from the API (fake curl, empty cache, both windows on stdin)
echo ""
echo "-- Test 33: per-model weekly quota (limits[], issue #4) --"
MQ_DIR=$(mktemp -d /tmp/test-mq-XXXX)
cat > "$MQ_DIR/curl" <<EOF
#!/bin/sh
echo called >> "$MQ_DIR/calls"
cat "$MQ_DIR/resp.json"
EOF
chmod +x "$MQ_DIR/curl"
echo '{"claudeAiOauth":{"accessToken":"tok"}}' > "$MQ_DIR/creds.json"
BOTH_RL='{"model":"claude-sonnet-4-6","rate_limits":{"five_hour":{"used_percentage":10,"resets_at":4102444800},"seven_day":{"used_percentage":20,"resets_at":4102444800}}}'
RESP_WINDOWS='"five_hour":{"utilization":10,"resets_at":"2099-01-01T00:00:00+00:00"},"seven_day":{"utilization":20,"resets_at":"2099-01-01T00:00:00+00:00"}'
render_with_api() {  # <api response> [VAR=value...] — one render with an empty cache
    echo "$1" > "$MQ_DIR/resp.json"; shift
    rm -f "$MQ_DIR/calls" "$MQ_DIR/usage.json"
    echo "$BOTH_RL" | env PATH="$MQ_DIR:$PATH" XDG_RUNTIME_DIR="$MQ_DIR" CREDENTIALS_FILE="$MQ_DIR/creds.json" \
        USAGE_FILE="$MQ_DIR/usage.json" SETTINGS_FILE=/dev/null SHOW_WEEKLY=1 "$@" \
        bash "$STATUSLINE_SH" 2>/dev/null
}
api_calls() { [ -f "$MQ_DIR/calls" ] && wc -l < "$MQ_DIR/calls" | tr -d ' ' || echo 0; }

OUT=$(render_with_api "{$RESP_WINDOWS,\"seven_day_sonnet\":null,\"limits\":[{\"kind\":\"weekly_all\",\"percent\":20},{\"kind\":\"weekly_scoped\",\"percent\":12,\"resets_at\":null,\"scope\":{\"model\":{\"display_name\":\"Fa\\u001bble\"}}}]}")
assert_contains "quota read from limits[], named after the model" "/ Fable 🟢 12%" "$OUT"
assert_eq "one API call for the model quota" "1" "$(api_calls)"

OUT=$(render_with_api "{$RESP_WINDOWS,\"seven_day_sonnet\":{\"utilization\":30,\"resets_at\":null}}")
assert_contains "older accounts: seven_day_sonnet still read" "/ Sonnet 🟢 30%" "$OUT"

OUT=$(render_with_api "{$RESP_WINDOWS,\"seven_day_sonnet\":null,\"limits\":[{\"kind\":\"weekly_scoped\",\"percent\":null}]}")
assert_contains "no usable model quota: weekly still shown" "📅 🟢 20%" "$OUT"
assert_not_contains "no usable model quota: no ' / ' segment" "% / " "$OUT"

render_with_api "{$RESP_WINDOWS}" SHOW_MODEL_WEEKLY=0 >/dev/null
assert_eq "SHOW_MODEL_WEEKLY=0 makes no API call" "0" "$(api_calls)"
rm -rf "$MQ_DIR"

# Test 36 — STATUSLINE_STYLE=plain: same segments, no emoji, ANSI colors
echo ""
echo "-- Test 36: STATUSLINE_STYLE=plain --"
strip_ansi() { sed $'s/\033\\[[0-9;]*m//g'; }

STATUSLINE_STYLE=plain make_bar 100
assert_eq "plain bar is full at 100%" "██████████" "$BAR_STR"
STATUSLINE_STYLE=plain make_bar 1
assert_eq "plain bar: any usage lights the first block" "█░░░░░░░░░" "$BAR_STR"
make_bar 100
assert_eq "emoji bar unchanged" "▓▓▓▓▓▓" "$BAR_STR"

PLAIN_NOW=$(date +%s)
PLAIN_JSON="{\"model\":\"claude-sonnet-4-6\",\"workspace\":{\"current_dir\":\"/nonexistent/my-project\"},\
\"context_window\":{\"used_percentage\":19},\"cost\":{\"total_cost_usd\":1.23,\"total_duration_ms\":600000},\
\"rate_limits\":{\"five_hour\":{\"used_percentage\":30,\"resets_at\":$(( PLAIN_NOW + 5430 ))},\
\"seven_day\":{\"used_percentage\":42,\"resets_at\":$(( PLAIN_NOW + 86400 ))}}}"
RAW=$(run_statusline "$PLAIN_JSON" USAGE_FILE=/dev/null SETTINGS_FILE=/dev/null SHOW_WEEKLY=1 \
    SHOW_MODEL_WEEKLY=0 SHOW_DIR=1 STATUSLINE_STYLE=plain)
OUT=$(echo "$RAW" | strip_ansi)
assert_contains "plain line, segment by segment" \
    "my-project | Snt 4.6 | Ctx [██░░░░░░░░] 19% | 5h [███░░░░░░░] 30% | 7d [█████░░░░░] 42% | " "$OUT"
assert_contains "5h reset as its own segment, then cost and duration" "(1h30m) | \$1.23 10m" "$OUT"
assert_contains "colored with ANSI codes" $'\033[' "$RAW"
for glyph in "🌿" "🟢" "⏳" "📅" "⏱" "│" "(no git)"; do
    assert_not_contains "plain: no $glyph" "$glyph" "$OUT"
done

USAGE_PLAIN_STALE=$(mktemp /tmp/test-usage-plain-stale-XXXX.json); TMPFILES+=("$USAGE_PLAIN_STALE")
echo '{"source":"api","metrics":{"session":{"percent_used":55.0,"resets_at":null}}}' > "$USAGE_PLAIN_STALE"
touch_ago 16 "$USAGE_PLAIN_STALE"
OUT=$(run_statusline '{"model":"claude-sonnet-4-6"}' USAGE_FILE="$USAGE_PLAIN_STALE" REFRESH_INTERVAL=300 \
    STATUSLINE_STYLE=plain | strip_ansi)
assert_contains "plain keeps the stale-cache ⚠" "⚠ 5h [██████░░░░] 55%" "$OUT"

# Test 34 — SHOW_SESSIONS: one per session transcript, subagents and idle sessions left out
echo ""
echo "-- Test 34: SHOW_SESSIONS --"
SESS_DIR=$(mktemp -d)
mkdir -p "$SESS_DIR/proj-a/s1/subagents" "$SESS_DIR/proj-b"
touch "$SESS_DIR/proj-a/s1.jsonl" "$SESS_DIR/proj-a/s2.jsonl" "$SESS_DIR/proj-b/s3.jsonl" \
    "$SESS_DIR/proj-a/s1/subagents/agent-1.jsonl" "$SESS_DIR/proj-a/s1/subagents/agent-2.jsonl"
touch "$SESS_DIR/proj-b/idle.jsonl"; touch_ago 30 "$SESS_DIR/proj-b/idle.jsonl"
SESS_JSON='{"model":"claude-sonnet-4-6"}'

OUT=$(run_statusline "$SESS_JSON" USAGE_FILE=/dev/null PROJECTS_DIR="$SESS_DIR")
assert_not_contains "off by default" "×" "$OUT"

OUT=$(run_statusline "$SESS_JSON" USAGE_FILE=/dev/null PROJECTS_DIR="$SESS_DIR" SHOW_SESSIONS=1)
assert_contains "two sessions of one project count twice, subagents and idle not at all" "│ ×3" "$OUT"

OUT=$(run_statusline "$SESS_JSON" USAGE_FILE=/dev/null PROJECTS_DIR="$SESS_DIR" SHOW_SESSIONS=1 \
    SESSION_ACTIVE_MIN=60)
assert_contains "a wider window takes the idle session in" "│ ×4" "$OUT"

OUT=$(run_statusline "$SESS_JSON" USAGE_FILE=/dev/null PROJECTS_DIR="$SESS_DIR/missing" SHOW_SESSIONS=1)
assert_not_contains "no projects directory: no segment" "×" "$OUT"

OUT=$(run_statusline "$SESS_JSON" USAGE_FILE=/dev/null PROJECTS_DIR="$SESS_DIR" SHOW_SESSIONS=1 \
    SESSION_ACTIVE_MIN=abc)
assert_not_contains "unusable window: no segment" "×" "$OUT"

SESS_CANARY="$SESS_DIR/canary"
run_statusline "$SESS_JSON" USAGE_FILE=/dev/null PROJECTS_DIR="$SESS_DIR" SHOW_SESSIONS=1 \
    SESSION_ACTIVE_MIN="x[\$(touch $SESS_CANARY)]" >/dev/null
assert_absent "SESSION_ACTIVE_MIN goes through num()" "$SESS_CANARY"
rm -rf "$SESS_DIR"

# Test 35 — SHOW_BURN_RATE from the session transcript
echo ""
echo "-- Test 35: SHOW_BURN_RATE --"
iso_min_ago() {  # <N> → UTC ISO 8601 with milliseconds, N minutes ago (the transcript format)
    date -u -d "$1 minutes ago" '+%Y-%m-%dT%H:%M:%S.000Z' 2>/dev/null \
        || date -u -v-"$1"M '+%Y-%m-%dT%H:%M:%S.000Z'
}
assistant_line() {  # <id> <minutes ago> <input> <cache_creation> <output> <cache_read>
    printf '{"type":"assistant","timestamp":"%s","message":{"id":"%s","usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"output_tokens":%s,"cache_read_input_tokens":%s}}}\n' \
        "$(iso_min_ago "$2")" "$1" "$3" "$4" "$5" "$6"
}
BURN_TRANSCRIPT=$(mktemp); TMPFILES+=("$BURN_TRANSCRIPT")
{
    assistant_line m-old 60 100000 0 0 0
    printf '{"type":"user","timestamp":"%s","message":{"content":"hi"}}\n' "$(iso_min_ago 3)"
    assistant_line m1 2 1000 500 500 190000
    assistant_line m1 2 1000 500 500 190000
    assistant_line m2 1 23000 0 0 190000
    printf '{"type":"assistant","message":{"id":"m3","usage":{"input_tok'
} > "$BURN_TRANSCRIPT"
BURN_JSON="{\"model\":\"claude-sonnet-4-6\",\"transcript_path\":\"$BURN_TRANSCRIPT\"}"

OUT=$(run_statusline "$BURN_JSON" USAGE_FILE=/dev/null)
assert_not_contains "off by default" "/min" "$OUT"

# (2000 for m1 once + 23000 for m2) / 10 min; the old message is outside the window,
# cache_read is not counted, and the half-written last line does not void the read.
OUT=$(run_statusline "$BURN_JSON" USAGE_FILE=/dev/null SHOW_BURN_RATE=1)
assert_contains "deduplicated, no cache_read, divided by the window" "│ 🔥 2.5k/min" "$OUT"

OUT=$(run_statusline "$BURN_JSON" USAGE_FILE=/dev/null SHOW_BURN_RATE=1 BURN_WINDOW_MIN=200)
assert_contains "wider window takes the old message in; under 1k, bare tokens" "🔥 625/min" "$OUT"

OUT=$(run_statusline '{"model":"claude-sonnet-4-6"}' USAGE_FILE=/dev/null SHOW_BURN_RATE=1)
assert_not_contains "no transcript path: no segment" "/min" "$OUT"

BURN_CANARY=$(mktemp -u); TMPFILES+=("$BURN_CANARY")
run_statusline "$BURN_JSON" USAGE_FILE=/dev/null SHOW_BURN_RATE=1 \
    BURN_WINDOW_MIN="x[\$(touch $BURN_CANARY)]" >/dev/null
assert_absent "BURN_WINDOW_MIN goes through num()" "$BURN_CANARY"

# Test 38 — CLAUDE_CONFIG_DIR relocates credentials, cache and lock
echo ""
echo "-- Test 38: CLAUDE_CONFIG_DIR --"
CD_DIR=$(mktemp -d /tmp/test-cd-XXXX)
mkdir -p "$CD_DIR/home" "$CD_DIR/bin" "$CD_DIR/cfg"
cat > "$CD_DIR/bin/curl" <<EOF2
#!/bin/sh
echo "curl stdin: \$(cat)" >> "$CD_DIR/calls"
echo '{"five_hour":{"utilization":42,"resets_at":"2099-01-01T00:00:00+00:00"},"seven_day":{"utilization":5,"resets_at":"2099-01-01T00:00:00+00:00"}}'
EOF2
chmod +x "$CD_DIR/bin/curl"
echo '{"claudeAiOauth":{"accessToken":"tok-from-config-dir"}}' > "$CD_DIR/cfg/.credentials.json"
OUT=$(echo '{"model":"claude-sonnet-4-6","context_window":{"used_percentage":0}}' \
    | env -u CREDENTIALS_FILE -u USAGE_FILE -u XDG_RUNTIME_DIR PATH="$CD_DIR/bin:$PATH" HOME="$CD_DIR/home" \
        CLAUDE_CONFIG_DIR="$CD_DIR/cfg" SETTINGS_FILE=/dev/null bash "$STATUSLINE_SH" 2>/dev/null)
assert_contains "credentials read from CLAUDE_CONFIG_DIR" "Bearer tok-from-config-dir" "$(cat "$CD_DIR/calls" 2>/dev/null)"
assert_contains "usage from the API is shown" "42%" "$OUT"
[ -f "$CD_DIR/cfg/usage-exact.json" ] && CACHED=yes || CACHED=no
assert_eq "cache written under CLAUDE_CONFIG_DIR" "yes" "$CACHED"
[ -e "$CD_DIR/home/.claude" ] && STRAY=yes || STRAY=no
assert_eq "nothing created under \$HOME/.claude" "no" "$STRAY"
rm -rf "$CD_DIR"

# Test 37 — a failed API refresh waits REFRESH_INTERVAL before the next curl
echo ""
echo "-- Test 37: API failure backoff --"
BO_DIR=$(mktemp -d /tmp/test-bo-XXXX)
printf '#!/bin/sh\necho called >> "%s/calls"\nexit 22\n' "$BO_DIR" > "$BO_DIR/curl"
chmod +x "$BO_DIR/curl"
echo '{"claudeAiOauth":{"accessToken":"tok"}}' > "$BO_DIR/creds.json"
render_failing_api() {
    echo '{"model":"claude-sonnet-4-6"}' | env PATH="$BO_DIR:$PATH" XDG_RUNTIME_DIR="$BO_DIR" \
        CREDENTIALS_FILE="$BO_DIR/creds.json" USAGE_FILE="$BO_DIR/usage.json" SETTINGS_FILE=/dev/null \
        SHOW_WEEKLY=1 bash "$STATUSLINE_SH" 2>/dev/null
}
bo_calls() { wc -l < "$BO_DIR/calls" | tr -d ' '; }
: > "$BO_DIR/calls"
render_failing_api >/dev/null; render_failing_api >/dev/null
assert_eq "failed refresh: second render does not call curl again" "1" "$(bo_calls)"
touch_ago 6 "$BO_DIR/usage.json.fail"
render_failing_api >/dev/null
assert_eq "failed refresh: retried once REFRESH_INTERVAL has passed" "2" "$(bo_calls)"
assert_absent "failure leaves no cache to serve" "$BO_DIR/usage.json"

echo '{}' > "$BO_DIR/creds.json"
rm -f "$BO_DIR/usage.json.fail"
render_failing_api >/dev/null
assert_absent "missing token is not stamped as an API failure" "$BO_DIR/usage.json.fail"

# A refresh that works clears the stamp, so a later failure backs off from its own time.
printf '#!/bin/sh\necho '"'"'{"five_hour":{"utilization":10,"resets_at":"2099-01-01T00:00:00+00:00"},"seven_day":{"utilization":20,"resets_at":"2099-01-01T00:00:00+00:00"}}'"'"'\n' > "$BO_DIR/curl"
echo '{"claudeAiOauth":{"accessToken":"tok"}}' > "$BO_DIR/creds.json"
touch_ago 6 "$BO_DIR/usage.json.fail"
render_failing_api >/dev/null
assert_eq "successful refresh wrote the cache" "yes" "$([ -s "$BO_DIR/usage.json" ] && echo yes || echo no)"
assert_absent "successful refresh clears the failure stamp" "$BO_DIR/usage.json.fail"
rm -rf "$BO_DIR"

# Test 40 — model ids of versions without a hardcoded case follow the same short forms
echo ""
echo "-- Test 40: generic model id shortening --"
while IFS='|' read -r model_id shown; do
    OUT=$(run_statusline "{\"model\":\"$model_id\"}" USAGE_FILE=/dev/null SETTINGS_FILE=/dev/null)
    assert_contains "$model_id -> $shown" "│ $shown │" "$OUT"
done <<'CASES'
claude-opus-4-7|Opus 4.7
claude-sonnet-4-7|Snt 4.7
claude-haiku-4-7|Haiku 4
claude-opus-4-10|Opus 4.10
claude-opus-4-7-20260101|Opus 4.7
claude-sonnet-4-20250514|claude-sonnet-4-20250514
claude-3-5-sonnet-20241022|claude-3-5-sonnet-20241022
CASES

# Claude Code sends the model as an object: display_name when present, else id
echo ""
echo "-- Test 41: object-shaped model --"
while IFS='|' read -r model_json shown; do
    OUT=$(run_statusline "{\"model\":$model_json}" USAGE_FILE=/dev/null SETTINGS_FILE=/dev/null)
    assert_contains "$model_json -> $shown" "│ $shown │" "$OUT"
done <<'CASES'
{"id":"claude-sonnet-4-7","display_name":"Sonnet 4.7"}|Snt 4.7
{"id":"claude-opus-4-7","display_name":"Opus 4.7 (1M context)"}|Opus 4.7
{"id":"claude-haiku-4-7","display_name":"Haiku 4.7"}|Haiku 4
{"id":"claude-opus-4-10","display_name":"Opus 4.10"}|Opus 4.10
{"id":"claude-opus-4-7"}|Opus 4.7
{"id":"claude-sonnet-4-6","display_name":"Sonnet 4.6"}|Snt 4.6
{"id":"claude-sonnet-4-20250514"}|claude-sonnet-4-20250514
{"id":"x","display_name":"Mystery 9"}|Mystery 9
CASES

# Test 39 — detached HEAD shows the short sha, "(no git)" is for non-repos only
echo ""
echo "-- Test 39: detached HEAD --"
DH_DIR=$(mktemp -d /tmp/test-dh-XXXX)
git -C "$DH_DIR" init -q
git -C "$DH_DIR" -c user.name=t -c user.email=t@t commit -q --allow-empty -m first
DH_SHA=$(git -C "$DH_DIR" rev-parse --short HEAD)
DH_JSON="{\"model\":\"claude-sonnet-4-6\",\"workspace\":{\"current_dir\":\"$DH_DIR\"}}"
OUT=$(run_statusline "$DH_JSON" USAGE_FILE=/dev/null)
assert_not_contains "on a branch: no sha" "@$DH_SHA" "$OUT"
git -C "$DH_DIR" checkout -q --detach
OUT=$(run_statusline "$DH_JSON" USAGE_FILE=/dev/null)
assert_contains "detached HEAD: @short-sha" "🌿 @$DH_SHA" "$OUT"
assert_not_contains "detached HEAD: not '(no git)'" "(no git)" "$OUT"
echo x > "$DH_DIR/untracked"
OUT=$(run_statusline "$DH_JSON" USAGE_FILE=/dev/null)
assert_contains "detached HEAD: dirty marker" "@${DH_SHA}★" "$OUT"
NOGIT_DIR=$(mktemp -d /tmp/test-nogit-XXXX)
OUT=$(run_statusline "{\"model\":\"claude-sonnet-4-6\",\"workspace\":{\"current_dir\":\"$NOGIT_DIR\"}}" USAGE_FILE=/dev/null)
assert_contains "outside a work tree: still '(no git)'" "(no git)" "$OUT"
rm -rf "$DH_DIR" "$NOGIT_DIR"

# Test 42 — the README and header examples are real renders of one fixture
echo ""
echo "-- Test 42: README examples --"
DOC_DIR=$(mktemp -d /tmp/test-doc-XXXX)
git -C "$DOC_DIR" init -q
git -C "$DOC_DIR" symbolic-ref HEAD refs/heads/main
git -C "$DOC_DIR" -c user.name=t -c user.email=t@t commit -q --allow-empty -m first
echo x > "$DOC_DIR/untracked"
DOC_CACHE=$(mktemp /tmp/test-usage-doc-XXXX.json); TMPFILES+=("$DOC_CACHE")
echo '{"source":"api","metrics":{"week_model":{"name":"Fable","percent_used":10}}}' > "$DOC_CACHE"
DOC_NOW=$(date +%s)
# seven_day reset is Thu 2099-12-31 13:00 UTC, so the weekday never depends on today
DOC_JSON="{\"model\":{\"display_name\":\"Opus 5.5\"},\"workspace\":{\"current_dir\":\"$DOC_DIR\"},\
\"context_window\":{\"used_percentage\":42},\"cost\":{\"total_cost_usd\":0.42,\"total_duration_ms\":3840000},\
\"rate_limits\":{\"five_hour\":{\"used_percentage\":35,\"resets_at\":$(( DOC_NOW + 9059 ))},\
\"seven_day\":{\"used_percentage\":17,\"resets_at\":4102405200}}}"
# Raw ANSI render. The clock sed runs before strip_ansi: in plain style a color code sits after the "now" clock.
doc_raw() {
    run_statusline "$DOC_JSON" USAGE_FILE="$DOC_CACHE" REFRESH_INTERVAL=999999 SETTINGS_FILE=/dev/null \
        TIMEZONE=UTC LC_ALL=C "$@" | sed -E $'s#[0-9]{2}:[0-9]{2}(\033\\[2m)?/[0-9]{2}:[0-9]{2}#14:20\\1/16:50#'
}
doc_line() { doc_raw "$@" | strip_ansi; }
# CRLF-proof: Windows CI checks README.md out with CRLF
readme_line() { tr -d '\r' < "$REPO_DIR/README.md" | grep -xF -- "$1"; }
DOC_DEFAULT=$(doc_line)
DOC_WEEKLY=$(doc_line SHOW_WEEKLY=1)
DOC_PLAIN=$(doc_line SHOW_WEEKLY=1 STATUSLINE_STYLE=plain)
# An empty render would match README's blank lines: make sure each one rendered.
for doc_render in "$DOC_DEFAULT" "$DOC_WEEKLY" "$DOC_PLAIN"; do assert_contains "README fixture renders" "Opus 5.5" "$doc_render"; done
# Each example is an <img> whose alt text is the exact render, so the text and the file name stay paired.
assert_not_contains "README examples need no HTML escaping" '"' "$DOC_DEFAULT$DOC_WEEKLY$DOC_PLAIN"
assert_eq "README default example" "<img src=\"docs/example-default.svg\" alt=\"$DOC_DEFAULT\">" "$(readme_line "<img src=\"docs/example-default.svg\" alt=\"$DOC_DEFAULT\">")"
assert_eq "README SHOW_WEEKLY example" "<img src=\"docs/example-weekly.svg\" alt=\"$DOC_WEEKLY\">" "$(readme_line "<img src=\"docs/example-weekly.svg\" alt=\"$DOC_WEEKLY\">")"
assert_eq "README plain example" "<img src=\"docs/example-plain.svg\" alt=\"$DOC_PLAIN\">" "$(readme_line "<img src=\"docs/example-plain.svg\" alt=\"$DOC_PLAIN\">")"
assert_eq "statusline.sh header example" "# Default: $DOC_DEFAULT" "$(grep -F -- "$DOC_DEFAULT" "$STATUSLINE_SH")"
README_TEXT=$(tr -d '\r' < "$REPO_DIR/README.md")
DOC_SEG_NAMES=(git model context session weekly cost)
DOC_SEG_INDEX=0
while IFS= read -r DOC_SEGMENT; do
    assert_contains "README table lists segment: $DOC_SEGMENT" "| <img src=\"docs/seg-${DOC_SEG_NAMES[DOC_SEG_INDEX]}.svg\" alt=\"$DOC_SEGMENT\"> |" "$README_TEXT"
    DOC_SEG_INDEX=$(( DOC_SEG_INDEX + 1 ))
done < <(awk -F ' │ ' '{ for (i = 1; i <= NF; i++) print $i }' <<< "$DOC_WEEKLY")
assert_eq "README table: all 6 segments checked" "${#DOC_SEG_NAMES[@]}" "$DOC_SEG_INDEX"

# Test 43 — the committed SVGs are what docs/ansi2svg.jq renders from the same lines
echo ""
echo "-- Test 43: README SVGs --"
# tr: Windows jq.exe ends lines with CRLF
doc_svg() { jq -Rj -f "$REPO_DIR/docs/ansi2svg.jq" | tr -d '\r'; }
# UPDATE_DOCS=1 rewrites the SVGs instead of comparing them
check_svg() {
    local svg
    svg=$(printf '%s\n' "$2" | doc_svg)
    assert_contains "docs/$1.svg renders" "<svg " "$svg"
    if [ -n "${UPDATE_DOCS:-}" ]; then
        # A failed render must not overwrite a good file
        case $svg in *"<svg "*) printf '%s\n' "$svg" > "$REPO_DIR/docs/$1.svg" ;; esac
    else
        assert_eq "docs/$1.svg is up to date (UPDATE_DOCS=1 to regenerate)" "$svg" "$(tr -d '\r' < "$REPO_DIR/docs/$1.svg" 2>/dev/null)"
    fi
}
DOC_WEEKLY_RAW=$(doc_raw SHOW_WEEKLY=1)
check_svg example-default "$(doc_raw)"
check_svg example-weekly "$DOC_WEEKLY_RAW"
check_svg example-plain "$(doc_raw SHOW_WEEKLY=1 STATUSLINE_STYLE=plain)"
DOC_SEG_INDEX=0
while IFS= read -r DOC_SEGMENT_RAW; do
    check_svg "seg-${DOC_SEG_NAMES[DOC_SEG_INDEX]}" "$DOC_SEGMENT_RAW"
    DOC_SEG_INDEX=$(( DOC_SEG_INDEX + 1 ))
done < <(awk -F ' │ ' '{ for (i = 1; i <= NF; i++) print $i }' <<< "$DOC_WEEKLY_RAW")
assert_eq "all 6 table segments rendered" "${#DOC_SEG_NAMES[@]}" "$DOC_SEG_INDEX"
# Every bar cell of every image is one cell wide: the bars must not depend on the viewer's font.
# Checked on the files, not on a fresh render, so a generator bug written by UPDATE_DOCS=1 still fails here.
DOC_BAR_WIDTHS=$(cat "$REPO_DIR"/docs/*.svg 2>/dev/null | tr -d '\r' | grep -o 'class="b"[^>]*' | grep -o 'width="[0-9]*"' | sort -u)
assert_eq "every SVG bar cell is 8 px wide" 'width="8"' "$DOC_BAR_WIDTHS"
rm -rf "$DOC_DIR"

# ── Summary ───────────────────────────────────────────────────────────────────
echo ""
echo "Results: $PASS passed, $FAIL failed"
[ $FAIL -eq 0 ] && exit 0 || exit 1
