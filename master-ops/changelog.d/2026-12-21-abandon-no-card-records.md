# Dispatch runbook names where a --no-card dispatch keeps its records

A dispatch made with `--no-card <reason>` has no tracker card, so the abandon steps and the size and sha256 of an accepted output outside git now go into the `--result` text of the Orca task, which `scripts/dispatch` creates for every live, non-check-only dispatch. The repeated `task-update` keeps `--status completed` and the `Cancelled:` prefix, and the sha256 record starts with `Finished:` when the work finished. Wording only; no script change.
