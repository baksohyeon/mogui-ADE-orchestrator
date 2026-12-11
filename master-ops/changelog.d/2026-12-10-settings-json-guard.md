# Master mode guards profile settings writes

Master mode now denies writes to the Claude profile `settings.json` at
`$CLAUDE_CONFIG_DIR/settings.json` and `~/.claude/settings.json` after
`realpath`, while reads, project settings files, and worker-mode behavior stay
unchanged. The product-path guard's Python-floor lint exempts its own
`python3?\s+` command-text regex literal and continues to report real
interpreter invocations.
