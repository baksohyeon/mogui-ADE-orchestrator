# Preserve runtime discovery and wait for command descendants

`scripts/with-scratch-home` preserves `MOGUI_RUNTIME_ROOT` before replacing
`HOME`, using the caller's value or dispatch's runtime resolution. Signal
cleanup sends TERM to the command's process group, waits up to three seconds,
then sends KILL if needed and waits for the group to disappear before reaping
the command and removing scratch. A signal between the fork and recording
the pid also reaches the command's group.

`scripts/inbox-drain` resolves `ps` from `PATH`, then `/bin/ps` and
`/usr/bin/ps`, so descendant discovery works with a minimal `PATH`.

Tests cover runtime-root preservation, a descendant that ignores TERM, the
fork window, and a `PATH` without `ps`. The helper's existing exact symlink
refusal assertions remain in place. Existing installations can copy the two
scripts and their shell tests, and update the Ops CI runbook.

Promotes ops PR #203 at `70113af0` and PR #205 at `0b86745d`.
