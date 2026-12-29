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
`MISE_DATA_DIR`, selects `MOGUI_RUNTIME_ROOT`, removes the scratch directory after
success or failure, and exits with the command's status. It refuses a symlinked
`.review` or `.review/scratch` with exit 2 before creating directories behind the link.
With non-TTY stdin, the command runs in its own process group, created by
`perl` before exec to avoid Bash's child `setpgid` race; without `perl`, the
helper falls back to Bash job control. INT, TERM, HUP, USR1, USR2, PIPE, QUIT
and ALRM send TERM to the whole
group, wait up to three seconds, then send KILL if needed and wait up to three
more seconds for the group to disappear before reaping the command and
removing scratch. The helper then exits 128+N (130 or 143 for INT or TERM). A
background process the command leaves in its group when it exits is stopped
the same way, and the command's own status is kept. A signal between the fork
and recording the command's pid also stops that group. With terminal stdin,
job control is disabled, signals target only the command, and a terminal
Ctrl-C reaches the command, which keeps its own status. Scratch stays in place
after a signal because descendants may remain, with one warning on stderr. A
signal after the command has finished neither signals its pid nor keeps
scratch. If a group member remains after the post-KILL wait, the helper prints
one warning naming the group and leaves scratch in place.
Processes that leave the command's group through `setsid` or their own job
control are outside this cleanup and can survive after scratch is removed.
The helper handles cleanup.

The helper selects `MOGUI_RUNTIME_ROOT` before replacing `HOME`: the caller's
value, or the installed runtime root when the value is empty or unset.
The installed default is filled from `{{RUNTIME_ROOT}}` during template
rendering. If the selected directory does not exist, the variable is unset.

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

`env -i` clears inherited `MISE_DATA_DIR` and `MOGUI_RUNTIME_ROOT`.
When these values are configured and needed by the command, pass them
explicitly as `MISE_DATA_DIR="$MISE_DATA_DIR"` and
`MOGUI_RUNTIME_ROOT="$MOGUI_RUNTIME_ROOT"`.

## Verify a test

Force mise offline and inspect the output as well as the exit code:

```bash
MISE_OFFLINE=1 scripts/with-scratch-home bash scripts/test-<name>.sh
```

The output must contain the test's passing rows and no interpreter-install or
`offline mode is enabled` errors. Run this check from the operations repository
so mise resolves the same configuration as the normal test run. A test using
`env -i` must also pass `MISE_OFFLINE=1` to that command for this check.
