# warn hooks record fire-log keys and a shadow guard ladder, no block

Six of the warn-only hooks this template ships now write `rule`, `target` and `session_id` in their fire-log rows, and `scripts/lib/guard_ladder.py` replays those rows through a warn, violation and relaxed ladder per session, rule and target, writing `would-escalate` and `would-relax` rows only; no hook output or exit code changes. `scripts/test-guard-ladder.sh` has the fixed-clock transitions, a mutant per rule, and a byte-identity check of hook output with and without the shadow (card mgm-6ou5).
