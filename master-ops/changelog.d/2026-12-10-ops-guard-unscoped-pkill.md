# Refuse worker process-name kills

Worker mode refuses `pkill`, `killall` and `killall5` outright, and refuses
`kill` when the same command also uses `pgrep` or `pidof`. Literal pids and
negative process groups remain admitted. The guard covers wrappers, shell
launchers, substitutions, variables and xargs forms, with regression rows in
`scripts/test-product-path-guard.sh`.
