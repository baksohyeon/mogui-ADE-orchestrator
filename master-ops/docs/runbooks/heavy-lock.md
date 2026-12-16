---
status: active
summary: serialises heavy pre-push, test-sweep, and similar runs across every workspace on one machine
---

# Heavy run lock

`scripts/heavy-lock <command...>` serialises one heavy command (a pre-push
hook, a test sweep) against every other heavy command on the same machine,
across every workspace and worktree. Measured 2026-12-11: three pre-push
runs (redaction scan, wiki lint, tests) plus a firmware build and the ops CI
runner pushed this 16-core Mac's load average to about 200 at once.

## Usage

```bash
scripts/heavy-lock <command...>
```

It takes an exclusive lock on one directory,
`${MOGUI_STATE_DIR:-$HOME/.mogui}/locks/heavy.lock`, runs `<command...>`, and
exits with that command's exit code. `mkdir` is the lock primitive: macOS
ships no `flock(1)` binary, and `mkdir` on one path is atomic without one. A
second run that finds the directory already there prints one line to
stderr naming the pid it is waiting for, then polls until that pid is gone.
A lock directory whose recorded pid is no longer alive is stale and is taken
over at once, rather than waited on.

The lock releases on exit for any reason, including `INT` or `SIGTERM`, each
of which also makes `heavy-lock` itself exit with the conventional
128+signal code. A command that keeps running after one of those signals is
left running; only the lock is released, not the command.

## Where it is used

Wrap any heavy step that more than one workspace can start at once: a
pre-push hook, a full test sweep, a firmware build. A step that already runs
alone on a CI runner needs no lock, and locking each test file individually
would only add overhead.

## Using it from another workspace's pre-push hook

A pre-push hook in another repository on the same machine can wrap its own
heavy step the same way:

```bash
scripts/heavy-lock <path-to-heavy-step>
```

Nothing else is required: the lock path is derived from `MOGUI_STATE_DIR`
(or `$HOME/.mogui`) alone, not from the repository, so every workspace that
calls `heavy-lock` shares the same lock regardless of which repository it
runs from.
