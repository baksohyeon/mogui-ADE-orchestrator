# Master mode guards profile settings writes

Master mode now denies writes to the Claude profile `settings.json` at
`$CLAUDE_CONFIG_DIR/settings.json` and `~/.claude/settings.json` after
`realpath`, while reads, project settings files, and worker-mode behavior stay
unchanged. A profile directory with a space in its path (the Orca
`Application Support` directory) no longer makes a read of a transcript under
it look like a settings write. The product-path guard's Python-floor lint exempts its own
`python3?\s+` command-text regex literal and continues to report real
interpreter invocations.
