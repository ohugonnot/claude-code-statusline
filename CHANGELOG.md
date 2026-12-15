# Changelog

For 1.6.0, see its [release notes](https://github.com/ohugonnot/claude-code-statusline/releases/tag/v1.6.0). Older versions are listed under [tags](https://github.com/ohugonnot/claude-code-statusline/tags).

## Unreleased

### Security

- The token is passed to `curl` on stdin. It used to be an argument, which other users of the machine could read in the process list.
- ESC and the other ASCII control characters are stripped from the model name.

### Fixed

- The context label showed `1M` on sessions that compact much earlier. With Claude Code 2.1.336 or later it now shows the auto-compact window the percentage refers to, such as `400k`, or `Ctx` when the size cannot be determined. `SHOW_CONTEXT_TOKENS=1` follows the same rule: `100k/400k` instead of `100k/1000k`.
- The per-model weekly quota is read from `limits[]` (#4).
- The effort level comes from stdin, so it follows a change made during the session.
- After a failed usage refresh, the script waits `REFRESH_INTERVAL` before calling the API again.
- Model names are shortened for any Opus, Sonnet or Haiku version.
- Windows: the line endings of `jq.exe` no longer drop the effort suffix read from stdin.
- `install.sh` backs up `settings.json`, stops on an invalid one, and asks its question on the terminal when run through `curl | bash`.
- macOS: the token is read from the Keychain when there is no credentials file.

### Added

- `STATUSLINE_STYLE=plain`, a line without emoji (#8).
- `SHOW_DIR`, `SHOW_CONTEXT_TOKENS`, `SHOW_MODEL_WEEKLY`, `SHOW_SESSIONS` and `SHOW_BURN_RATE` (#7, #9, #10).
- `CLAUDE_CONFIG_DIR` support in the script and in `install.sh`.
- Windows installer, `install.ps1`.
- The short commit sha on a detached HEAD.
