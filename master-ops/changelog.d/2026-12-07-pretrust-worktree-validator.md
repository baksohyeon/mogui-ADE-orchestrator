# Share one worktree path check across the pretrust scripts

The four `*-worker-pretrust` scripts now share one worktree path check, `scripts/pretrust-validate-path.sh`. It refuses an empty or relative path, `/` (also through a symlink), the home directory and its ancestors, glob characters, `.` or `..` segments, and line breaks with exit 2. `codex-worker-pretrust --accounts-dir <dir>` now edits only that directory's account configs; the new `--include-host-config` flag adds the host config. Runs without `--accounts-dir` behave as before.
