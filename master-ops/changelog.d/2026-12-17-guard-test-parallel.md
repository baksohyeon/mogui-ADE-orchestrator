# Product-path guard test runs its rows in parallel groups

`scripts/test-product-path-guard.sh` now runs its rows in 16 groups, each in its own subshell with its own temporary directory, fixtures, fire log and event log, at most `GUARD_TEST_JOBS` at a time (default: the core count, at most 8). Rows keep their order inside a group, the timing group runs alone first, and a group stops at its first failing row while the others still run and report. The hook, the command, its exit codes and the FAIL output are unchanged.
