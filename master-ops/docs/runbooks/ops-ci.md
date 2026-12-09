---
status: active
summary: runs tests under a scratch home while preserving installed mise tools
---

# Ops CI

Run commands in this runbook from the operations repository.

## Run a command under a scratch home

Use `scripts/with-scratch-home <command>` (for example
`scripts/with-scratch-home bash scripts/test-<name>.sh`). It creates `HOME` under
the worktree's `.review/scratch/`, places `TMPDIR` below it, preserves
`MISE_DATA_DIR`, removes the scratch directory after success or failure, and
exits with the command's status. It refuses a symlinked `.review` or
`.review/scratch` with exit 2 before creating directories behind the link.
The command runs in its own process group; INT and TERM stop and reap the
whole group before scratch cleanup, then the helper exits 130 or 143.
The helper handles cleanup.

## Preserve installed interpreters

`mise` keeps installed tools under `$HOME/.local/share/mise`. Redirecting `HOME`
can hide those tools from mise shims such as `python3`, `gitleaks` and `node`.
The shim can then attempt a download, which can fail when GitHub's API rate
limit is reached.

The helper preserves an existing `MISE_DATA_DIR`. When it is empty or unset,
the helper uses the caller's `$HOME/.local/share/mise` if `HOME` is set and
that directory exists. An unset `HOME` skips this fallback. A test that
redirects `HOME` itself must pin the installed tool directory before the
redirect:

```bash
if [ -z "${MISE_DATA_DIR:-}" ] && [ -n "${HOME:-}" ] && [ -d "${HOME:-}/.local/share/mise" ]; then
  export MISE_DATA_DIR="$HOME/.local/share/mise"
fi
```

A command run through `env -i` needs `MISE_DATA_DIR="$MISE_DATA_DIR"` passed
explicitly because `env -i` clears inherited variables.

## Verify a test

Force mise offline and inspect the output as well as the exit code:

```bash
MISE_OFFLINE=1 scripts/with-scratch-home bash scripts/test-<name>.sh
```

The output must contain the test's passing rows and no interpreter-install or
`offline mode is enabled` errors. Run this check from the operations repository
so mise resolves the same configuration as the normal test run. A test using
`env -i` must also pass `MISE_OFFLINE=1` to that command for this check.
