# Refuse worker process-name kills

Worker mode removes each backslash-newline pair before stripping quotes and backslashes for both raw-text guards, so `pk\` plus a newline plus `ill` is matched as `pkill` and `pgr\` plus a newline plus `ep` is matched as `pgrep`. The pgrep/pidof denial says that both words and `kill` were matched in one command and instructs the worker to run `kill` separately on a recorded pid. Literal pids, recorded pid variables and negative process groups remain admitted, and master-mode verdicts do not move.
