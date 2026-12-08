#!/bin/bash
# Tests for install.sh
# shellcheck disable=SC2016  # single-quoted assertions are intentional

# The tests isolate by faking HOME: an exported CLAUDE_CONFIG_DIR would send them to the real config.
unset CLAUDE_CONFIG_DIR
INSTALL_SH="$(dirname "$(realpath "$0")")/install.sh"
PASS=0; FAIL=0

TMPDIRS=()
cleanup_tests() {
    for d in "${TMPDIRS[@]}"; do rm -rf "$d"; done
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

assert_zero() {
    local desc="$1" code="$2"
    if [ "$code" -eq 0 ]; then
        echo "  ✓ $desc"; ((PASS++))
    else
        echo "  ✗ $desc (exit code: $code)"; ((FAIL++))
    fi
}

assert_nonzero() {
    local desc="$1" code="$2"
    if [ "$code" -ne 0 ]; then
        echo "  ✓ $desc"; ((PASS++))
    else
        echo "  ✗ $desc (expected non-zero, got 0)"; ((FAIL++))
    fi
}

# Run install.sh with a fake HOME. The script uses BASH_SOURCE[0] to locate the
# local statusline.sh, so running it via 'bash <path>' keeps SCRIPT_DIR correct.
run_install() {
    local fake_home="$1"; shift
    HOME="$fake_home" bash "$INSTALL_SH" "$@" 2>&1
}

# ── Test 1: fresh install — no settings.json ─────────────────────────────────
echo ""
echo "=== Test 1: fresh install ==="
FAKE_HOME=$(mktemp -d); TMPDIRS+=("$FAKE_HOME")
run_install "$FAKE_HOME" > /dev/null
EXIT_CODE=$?

assert_zero "install exits 0" "$EXIT_CODE"

SETTINGS="$FAKE_HOME/.claude/settings.json"
[ -f "$SETTINGS" ] && VALID=0 || VALID=1
assert_eq "settings.json created" "0" "$VALID"

if [ -f "$SETTINGS" ]; then
    jq empty "$SETTINGS" 2>/dev/null
    assert_zero "settings.json is valid JSON" "$?"

    SL_TYPE=$(jq -r '.statusLine.type // ""' "$SETTINGS" 2>/dev/null)
    assert_eq "statusLine.type is command" "command" "$SL_TYPE"

    SL_CMD=$(jq -r '.statusLine.command // ""' "$SETTINGS" 2>/dev/null)
    assert_contains "statusLine.command references statusline.sh" "statusline.sh" "$SL_CMD"
fi

SCRIPT="$FAKE_HOME/.claude/hooks/statusline.sh"
[ -f "$SCRIPT" ] && PRESENT=0 || PRESENT=1
assert_eq "statusline.sh installed" "0" "$PRESENT"

# ── Test 2: existing settings.json — other keys preserved ────────────────────
echo ""
echo "=== Test 2: existing settings with other keys ==="
FAKE_HOME2=$(mktemp -d); TMPDIRS+=("$FAKE_HOME2")
mkdir -p "$FAKE_HOME2/.claude"
printf '{"theme":"dark","model":"claude-opus-4-6"}' > "$FAKE_HOME2/.claude/settings.json"

run_install "$FAKE_HOME2" > /dev/null
EXIT_CODE=$?

assert_zero "install exits 0 with existing settings" "$EXIT_CODE"

SETTINGS2="$FAKE_HOME2/.claude/settings.json"
jq empty "$SETTINGS2" 2>/dev/null
assert_zero "merged settings.json still valid JSON" "$?"

THEME=$(jq -r '.theme // ""' "$SETTINGS2" 2>/dev/null)
assert_eq "existing theme key preserved" "dark" "$THEME"

MODEL_KEY=$(jq -r '.model // ""' "$SETTINGS2" 2>/dev/null)
assert_eq "existing model key preserved" "claude-opus-4-6" "$MODEL_KEY"

SL_TYPE2=$(jq -r '.statusLine.type // ""' "$SETTINGS2" 2>/dev/null)
assert_eq "statusLine added to existing file" "command" "$SL_TYPE2"

# ── Test 3: invalid JSON — exit non-zero, file intact ────────────────────────
echo ""
echo "=== Test 3: invalid JSON — reject cleanly ==="
FAKE_HOME3=$(mktemp -d); TMPDIRS+=("$FAKE_HOME3")
mkdir -p "$FAKE_HOME3/.claude"
printf '{broken' > "$FAKE_HOME3/.claude/settings.json"
ORIGINAL_CONTENT=$(cat "$FAKE_HOME3/.claude/settings.json")

ERR_OUT=$(run_install "$FAKE_HOME3" 2>&1)
EXIT_CODE=$?

assert_nonzero "install exits non-zero on invalid JSON" "$EXIT_CODE"
assert_contains "error message mentions settings.json" "settings.json" "$ERR_OUT"

AFTER_CONTENT=$(cat "$FAKE_HOME3/.claude/settings.json")
assert_eq "file unchanged after rejected install" "$ORIGINAL_CONTENT" "$AFTER_CONTENT"

# ── Test 6: CLAUDE_CONFIG_DIR relocates the install ──────────────────────────
echo ""
echo "=== Test 6: CLAUDE_CONFIG_DIR ==="
FAKE_HOME6=$(mktemp -d); TMPDIRS+=("$FAKE_HOME6")
CUSTOM_DIR="$FAKE_HOME6/my profile"
OUT=$(HOME="$FAKE_HOME6" CLAUDE_CONFIG_DIR="$CUSTOM_DIR" bash "$INSTALL_SH" 2>&1)
[ -f "$CUSTOM_DIR/hooks/statusline.sh" ] && INSTALLED=yes || INSTALLED=no
assert_eq "script installed under CLAUDE_CONFIG_DIR" "yes" "$INSTALLED"
assert_eq "settings.json written under CLAUDE_CONFIG_DIR" "command" "$(jq -r '.statusLine.type // ""' "$CUSTOM_DIR/settings.json" 2>/dev/null)"
assert_eq "statusLine command points at the custom dir" "bash \"$CUSTOM_DIR/hooks/statusline.sh\"" "$(jq -r '.statusLine.command // ""' "$CUSTOM_DIR/settings.json" 2>/dev/null)"
[ -e "$FAKE_HOME6/.claude" ] && LEFT=yes || LEFT=no
assert_eq "nothing written under ~/.claude" "no" "$LEFT"
assert_contains "test command quotes the script path" "| bash \"$CUSTOM_DIR/hooks/statusline.sh\"" "$OUT"

# A relative CLAUDE_CONFIG_DIR must not reach settings.json as-is: Claude Code runs the command from any cwd.
FAKE_HOME7=$(mktemp -d); TMPDIRS+=("$FAKE_HOME7")
(cd "$FAKE_HOME7" && HOME="$FAKE_HOME7" CLAUDE_CONFIG_DIR="rel profile" bash "$INSTALL_SH" > /dev/null 2>&1)
assert_eq "relative CLAUDE_CONFIG_DIR: command is absolute" "bash \"$FAKE_HOME7/rel profile/hooks/statusline.sh\"" "$(jq -r '.statusLine.command // ""' "$FAKE_HOME7/rel profile/settings.json" 2>/dev/null)"

# ── Test 4: missing packages, piped stdin (curl | bash) ──────────────────────
# An empty PATH hides jq and curl. INSTALL_TTY stands in for /dev/tty.
echo ""
echo "=== Test 4: missing packages — prompt on the terminal, never on the pipe ==="
FAKE_HOME4=$(mktemp -d); TMPDIRS+=("$FAKE_HOME4")
mkdir "$FAKE_HOME4/empty-path"
ln -s "$(command -v dirname)" "$FAKE_HOME4/empty-path/dirname"  # for a script run from a file
BASH_BIN=$(command -v bash)
run_without_deps() {  # <tty file> — the script itself arrives on stdin, like curl | bash
    env PATH="$FAKE_HOME4/empty-path" HOME="$FAKE_HOME4" INSTALL_TTY="$1" "$BASH_BIN" 2>&1 < "$INSTALL_SH"
}

OUT=$(run_without_deps /nonexistent); EXIT_CODE=$?
assert_nonzero "no terminal: exits non-zero" "$EXIT_CODE"
assert_contains "no terminal: names the missing packages" "jq curl" "$OUT"
[ -e "$FAKE_HOME4/.claude/hooks/statusline.sh" ] && INSTALLED=yes || INSTALLED=no
assert_eq "no terminal: nothing installed" "no" "$INSTALLED"

echo n > "$FAKE_HOME4/tty-answer"
OUT=$(run_without_deps "$FAKE_HOME4/tty-answer")
assert_contains "answer is read from the terminal, not stdin" "Skipped" "$OUT"

# Run from a file (bash install.sh), the answer comes from stdin as before:
# `yes | bash install.sh` in a Dockerfile or CI must keep working.
echo n | env PATH="$FAKE_HOME4/empty-path" HOME="$FAKE_HOME4" INSTALL_TTY=/nonexistent "$BASH_BIN" "$INSTALL_SH" > "$FAKE_HOME4/direct-out" 2>&1
assert_contains "script run from a file: answer is read from stdin" "Skipped" "$(cat "$FAKE_HOME4/direct-out")"

# stdin at EOF (`bash install.sh </dev/null`): same message as no terminal, not a silent exit.
OUT=$(env PATH="$FAKE_HOME4/empty-path" HOME="$FAKE_HOME4" INSTALL_TTY=/nonexistent "$BASH_BIN" "$INSTALL_SH" 2>&1 < /dev/null); EXIT_CODE=$?
assert_nonzero "stdin at EOF: exits non-zero" "$EXIT_CODE"
assert_contains "stdin at EOF: says to install and run again" "run this installer again" "$OUT"

# ── Test 5: settings.json backup and symlink ─────────────────────────────────
echo ""
echo "=== Test 5: settings.json backed up, symlink kept ==="
FAKE_HOME5=$(mktemp -d); TMPDIRS+=("$FAKE_HOME5")
mkdir -p "$FAKE_HOME5/.claude" "$FAKE_HOME5/dotfiles"
printf '{"theme":"dark"}' > "$FAKE_HOME5/dotfiles/settings.json"
ln -s "$FAKE_HOME5/dotfiles/settings.json" "$FAKE_HOME5/.claude/settings.json"
[ -L "$FAKE_HOME5/.claude/settings.json" ] && CAN_SYMLINK=yes || CAN_SYMLINK=no

run_install "$FAKE_HOME5" > /dev/null
if [ "$CAN_SYMLINK" = yes ]; then
    [ -L "$FAKE_HOME5/.claude/settings.json" ] && LINKED=yes || LINKED=no
    assert_eq "symlinked settings.json is still a symlink" "yes" "$LINKED"
    assert_eq "statusLine written through the symlink" "command" "$(jq -r '.statusLine.type // ""' "$FAKE_HOME5/dotfiles/settings.json")"
else
    # Git Bash copies on `ln -s` unless symlinks are enabled
    echo "  - skipped: symlink checks (ln -s made a copy)"
fi
assert_eq "original settings saved to settings.json.bak" '{"theme":"dark"}' "$(cat "$FAKE_HOME5/.claude/settings.json.bak" 2>/dev/null)"


run_install "$FAKE_HOME5" > /dev/null
assert_eq "second run keeps the original in settings.json.bak" '{"theme":"dark"}' "$(cat "$FAKE_HOME5/.claude/settings.json.bak" 2>/dev/null)"

# ── Summary ───────────────────────────────────────────────────────────────────
echo ""
echo "Results: $PASS passed, $FAIL failed"
[ $FAIL -eq 0 ] && exit 0 || exit 1
