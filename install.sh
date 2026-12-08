#!/bin/bash
# install.sh — Claude Code Status Line installer
# Usage: bash install.sh [--refresh SECONDS]
#    or: curl -fsSL https://raw.githubusercontent.com/ohugonnot/claude-code-statusline/main/install.sh | bash -s -- --refresh 120
set -euo pipefail

# Parse arguments
CUSTOM_REFRESH=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --refresh)
            CUSTOM_REFRESH="${2:?--refresh requires a value (seconds)}"
            [[ "$CUSTOM_REFRESH" =~ ^[0-9]+$ ]] || { echo "  --refresh must be a number of seconds" >&2; exit 1; }
            shift 2 ;;
        *) shift ;;
    esac
done

REPO_RAW="https://raw.githubusercontent.com/ohugonnot/claude-code-statusline/main"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
# Claude Code runs the statusLine command from any cwd, so settings need an absolute path.
if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    mkdir -p "$CLAUDE_DIR"
    CLAUDE_DIR="$(cd "$CLAUDE_DIR" && pwd)"
fi
HOOKS_DIR="$CLAUDE_DIR/hooks"
SETTINGS_FILE="$CLAUDE_DIR/settings.json"
INSTALL_TTY="${INSTALL_TTY:-/dev/tty}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-/dev/null}")" 2>/dev/null && pwd || echo "")"

echo "=== Claude Code Status Line Installer ==="

# 1. Check dependencies
echo ""
echo "Checking dependencies..."

MISSING=()
for dep in jq curl; do
    if command -v "$dep" >/dev/null 2>&1; then
        echo "  [ok] $dep"
    else
        echo "  [missing] $dep"
        MISSING+=("$dep")
    fi
done

if [ ${#MISSING[@]} -gt 0 ]; then
    echo ""
    no_answer() {
        echo "  Missing packages: ${MISSING[*]}" >&2
        echo "  No terminal to ask on. Install them, then run this installer again." >&2
        exit 1
    }
    # Fd 3 is where the answer comes from: stdin, as when run from a file
    # (`yes | bash install.sh`), unless stdin is the script itself (`curl | bash`).
    if [ -z "${BASH_SOURCE[0]:-}" ]; then
        { : < "$INSTALL_TTY"; } 2>/dev/null || no_answer
        # Not after `exec 3<&0`: bash 3.2 (macOS) crashes when fd 3 is reopened
        # while stdin is the script.
        exec 3< "$INSTALL_TTY"
    else
        exec 3<&0
    fi
    read -rp "Install missing packages (${MISSING[*]})? [Y/n] " answer <&3 || [ -n "$answer" ] || no_answer
    if [[ -z "$answer" || "$answer" =~ ^[Yy] ]]; then
        if command -v apt >/dev/null 2>&1; then
            sudo apt install -y "${MISSING[@]}"
        elif command -v brew >/dev/null 2>&1; then
            brew install "${MISSING[@]}"
        else
            echo "  Could not detect package manager (apt/brew). Please install manually: ${MISSING[*]}"
            exit 1
        fi
        echo "  Packages installed."
    else
        echo "  Skipped. Some features may not work without: ${MISSING[*]}"
    fi
fi

# 2. Install statusline.sh
echo ""
echo "Installing statusline.sh..."

mkdir -p "$HOOKS_DIR"

if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/statusline.sh" ]; then
    cp "$SCRIPT_DIR/statusline.sh" "$HOOKS_DIR/statusline.sh"
else
    echo "  Downloading from GitHub..."
    curl -fsSL "$REPO_RAW/statusline.sh" -o "$HOOKS_DIR/statusline.sh"
fi
chmod +x "$HOOKS_DIR/statusline.sh"

# Apply custom refresh interval if provided
if [ -n "$CUSTOM_REFRESH" ]; then
    tmp="$(mktemp)"
    sed "s/REFRESH_INTERVAL=\"\${REFRESH_INTERVAL:-[0-9]*}\"/REFRESH_INTERVAL=\"\${REFRESH_INTERVAL:-$CUSTOM_REFRESH}\"/" "$HOOKS_DIR/statusline.sh" > "$tmp"
    mv "$tmp" "$HOOKS_DIR/statusline.sh"
    echo "  Refresh interval set to ${CUSTOM_REFRESH}s"
fi

echo "  Installed: $HOOKS_DIR/statusline.sh"

# 3. Clean up old tmux scraper artifacts (from v1)
echo ""
echo "Cleaning up old tmux scraper artifacts..."
rm -f /tmp/claude-usage-refresh.lock /tmp/.claude-usage-scraper.sh /tmp/.claude-usage-raw.txt
if tmux kill-session -t claude-usage-bg 2>/dev/null; then echo "  Killed old tmux scraper session"; fi
echo "  Done"

# 4. Update settings.json
echo ""
echo "Configuring Claude Code..."

STATUS_LINE_COMMAND='bash ~/.claude/hooks/statusline.sh'
[ -z "${CLAUDE_CONFIG_DIR:-}" ] || STATUS_LINE_COMMAND="bash \"$HOOKS_DIR/statusline.sh\""
STATUS_LINE_CONFIG=$(jq -nc --arg command "$STATUS_LINE_COMMAND" '{type: "command", command: $command}')

if [ -f "$SETTINGS_FILE" ]; then
    if ! jq empty "$SETTINGS_FILE" 2>/dev/null; then
        echo "  settings.json is not valid JSON — fix it manually, statusLine not configured" >&2
        exit 1
    fi
    [ -e "$SETTINGS_FILE.bak" ] || cp -p "$SETTINGS_FILE" "$SETTINGS_FILE.bak"
    tmp="$(mktemp)"
    jq --argjson sl "$STATUS_LINE_CONFIG" '
      .statusLine = $sl |
      # Remove old SessionStart hook for statusline if present
      if (.hooks.SessionStart | type) == "array" then
        .hooks.SessionStart = [.hooks.SessionStart[] | select(.hooks[0].command != "bash ~/.claude/hooks/statusline.sh < /dev/null")]
      else . end |
      # Clean up empty SessionStart array
      if .hooks.SessionStart == [] then del(.hooks.SessionStart) else . end |
      if .hooks == {} then del(.hooks) else . end
    ' "$SETTINGS_FILE" > "$tmp" && cat "$tmp" > "$SETTINGS_FILE"  # cat, not mv: keeps a symlinked settings.json
    rm -f "$tmp"
    echo "  Updated statusLine in existing settings.json"
else
    mkdir -p "$(dirname "$SETTINGS_FILE")"
    jq -n --argjson sl "$STATUS_LINE_CONFIG" '{statusLine: $sl}' > "$SETTINGS_FILE"
    echo "  Created settings.json with statusLine"
fi

# 5. Done
echo ""
echo "Done! Restart Claude Code to see the status line."
echo ""
echo "Test command:"
echo "  echo '{\"model\":\"claude-sonnet-4-6\",\"context_window\":{\"used_percentage\":42}}' | bash \"$HOOKS_DIR/statusline.sh\""
