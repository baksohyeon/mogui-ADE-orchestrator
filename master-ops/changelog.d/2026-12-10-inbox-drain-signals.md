# Reap children across spawning and signal delivery

`scripts/inbox-drain` defers SIGINT, SIGTERM and SIGHUP during child spawning
until the reaping context owns the child. After cleanup it restores the
signal's default action and re-raises it, preserving signal death for callers.
It resolves `ps` once through `shutil.which`. A failed dispatch settlement
reports the gate's original exit status alongside the mapped status `4`.

Promotes operations PR #202, commit `0c4f84e3`.
