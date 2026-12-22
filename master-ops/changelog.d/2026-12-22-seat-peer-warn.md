# Alert on a second claude at the seat root each turn (ops #286, #288)

New `scripts/hooks/seat-peer-warn.sh` (a `UserPromptSubmit` hook, logic in `scripts/hooks/seat_peer_warn.py`) prints one fact line per other `claude` process whose cwd is this seat's root and which is outside the session's own process tree, so a retired master resumed with `claude --resume` is seen on the next turn instead of only at session start. It is silent when there is no peer, prints one line when `ps` or `lsof` could not measure, and always exits 0.

The process table and the own-tree judgment live in the new `scripts/lib/process_tree.py`, standard library only. The hook is wired in the fresh-install settings fragment and the removal table of `onboarding/08-settings-and-skills.md`; `docs/runbooks/seat-peer-warn.md` records the measured cost (median 367 ms) and the latency bound (an idle master learns of a peer within the inbox monitor's 30-minute expiry). `scripts/test-seat-peer-warn.sh` runs fifteen rows against a fake `ps` and `lsof`.

Existing installations add the `UserPromptSubmit` entry shown in the runbook to their workspace `.claude/settings.json`.
