# Preserve the installed runtime root and wait for the command process group

`scripts/with-scratch-home` preserves `MOGUI_RUNTIME_ROOT` before replacing
`HOME`, using the caller's value or the installed runtime root filled during
template rendering. The selected directory must exist to be exported. Signal
cleanup sends TERM to the command's process group, waits up to three seconds,
then sends KILL if needed and waits for the group to disappear before reaping
the command and removing scratch. A signal between the fork and recording
the pid also reaches the command's group.
Processes that leave the group through `setsid` or their own job control
can survive cleanup.

`scripts/inbox-drain` resolves `ps` from `PATH`, then `/bin/ps` and
`/usr/bin/ps`, so descendant discovery works with a minimal `PATH`.

Tests cover the caller's runtime-root override, the rendered installed default,
a descendant that ignores TERM, the fork window, and a `PATH` without `ps`.
The helper's existing exact symlink-refusal assertions remain in place.
Signal handling also tolerates TERM during setup before a background pid
exists. The fork-window test waits for the command to record its pid and
requires that file before checking that the command has stopped.
Existing installations should re-run `template-apply` with their configured
runtime root to receive the scripts, tests, and Ops CI runbook.

Promotes ops PR #203 at `70113af0` and PR #205 at `0b86745d`.
