# Make scratch-home process groups race-free and terminal-safe

`master-ops/scripts/with-scratch-home` creates a non-terminal command's process
group with `perl` before exec, resets `INT` and `QUIT` so terminal Ctrl-C
reaches the command, and preserves the command's own status when it handles
the signal. Its test suite reads `/dev/null` for non-PTY rows, repeats instant
commands to detect the Bash `setpgid` race, and covers terminal Ctrl-C and
post-exit signal handling.
