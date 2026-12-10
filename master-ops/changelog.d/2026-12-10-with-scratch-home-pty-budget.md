# Derive PTY signal budgets from scratch-home timing

`master-ops/scripts/test-with-scratch-home.sh` derives the PTY signal-exit
budget from `STOP_GRACE_TENTHS` and `INT_WINDOW_TENTHS` in
`master-ops/scripts/with-scratch-home` instead of a fixed 1.0 s: TERM gets a
slack of half the TERM grace (1.5 s), INT gets the INT window plus that slack
(2.0 s), and each row also checks that its budget stays below the grace. The
rows still fail when the wrapper waits out the TERM grace, shown by raising the
INT window to 3.5 s and by letting the INT window run for the whole grace. On
GitHub's macOS runners INT took 1.178 s and 1.268 s against the old 1.0 s
limit (template #526).
