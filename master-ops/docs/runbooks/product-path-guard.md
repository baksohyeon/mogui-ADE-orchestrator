---
status: active
summary: refuses a worker's file-tool write outside its worktree and a master's file-tool write into a product repository
---

# Product Path Guard

`scripts/hooks/product-path-guard.sh` is a `PreToolUse(Edit|Write|NotebookEdit|Bash)` hook: a
thin launcher that picks the interpreter (`MOGUI_PYTHON` first, else `python3`) and runs the one
file beside it, `scripts/hooks/product_path_guard.py` (about 160 lines). This page says what it
refuses, what it admits, and what it misses.

## What it refuses

A **worker** call (the hook sees `MOGUI_WORKER_WRITE_ROOT`, which `dispatch` sets for a Claude
worker) is refused when:

- a file tool (`Edit`, `Write`, `NotebookEdit`, a codex `apply_patch` header) writes a path outside
  that root and outside a temp root;
- a shell command writes into a protected checkout: the checkout the hook is installed in, or a
  configured product repository;
- a shell command runs `pkill` or `killall`, or a `kill`/`xargs kill` together with `pgrep`/`pidof`
  (a worker's `pkill -f` once killed the master).

A **master** call (no root) is refused only when a file tool writes a product repository or a
Claude profile settings file. Its shell commands are **not checked**: the owner left them
unchecked on 2026-12-28, which is what the old guard did in effect, with a warning line that is
now gone too.

## What passes

- Any path under a temp root: `/tmp`, `/var/folders`, `$TMPDIR`, `/dev`.
- Reads, and every shell command whose write targets are inside the tree the caller may write.
- **What it cannot read.** A command the lexer cannot split, or a write it cannot see inside an
  opaque interpreter body, is admitted. The runtime sandbox is the boundary, not this file. This
  rule is kept and pinned by a fixture named for it.

## Crash behaviour

Chosen on purpose: a worker call the guard cannot decide exits 2 with one line on stderr, and so
does a missing interpreter or a missing guard file. Measured on Claude Code 2.1.358: a `PreToolUse`
hook that exits **2** blocks the call and shows its stderr, and one that exits **1** is ignored and
the tool runs. Exit 1 is therefore never used for a refusal.

## Known misses

- A `python3 -c` body or a heredoc fed to an interpreter that opens an absolute path: admitted.
  A replay found no such write into a primary checkout in 400 opaque-body denials.
- `"$VAR/f"` where the variable is set inside the same command: admitted.
- Not checked at all: `git push`, `branch -D`, `tag`, `update-ref`, `worktree remove`; remote writes
  over ssh, scp or rsync (deleted on 2026-12-28); signals other than the process-name kill above.

## What was removed

The owner replaced the guard wholesale on 2026-12-28: the second parser pass, the read-only
allowlist, the master Bash warn switch, the settings.json shell check, the ssh/scp/rsync grammar and
the failed-`cd` rule are gone. The entry path, `MOGUI_WORKER_WRITE_ROOT`, `MOGUI_RUNTIME_HINT` and
the fire-log line are unchanged, so no settings file moves.

## Measuring it

`scripts/measure-product-path-guard.sh` reads the hook fire log
(`$MOGUI_HOOK_FIRE_LOG`, default `~/.mogui/hook-fire-log.jsonl`) and prints calls and refusals per
session kind. `scripts/hook-coverage-report` shows when it last fired.
