# Refuse worker process-name kills

Worker mode refuses `pkill`, `killall` and `killall5` by a case-insensitive raw-text word match after stripping quotes and backslashes, and refuses `kill` when the same stripped command text contains `pgrep` or `pidof`. Literal pids, recorded pid variables and negative process groups remain admitted. Regression rows cover shell constructs, wrappers, substitutions, variables, heredocs and the accepted false positives in `scripts/test-product-path-guard.sh`.
