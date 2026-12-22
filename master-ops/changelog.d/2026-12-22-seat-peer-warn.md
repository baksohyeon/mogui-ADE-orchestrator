# Alert on a second claude at the seat root each turn (ops #286, #288)

New `scripts/hooks/seat-peer-warn.sh` (a `UserPromptSubmit` hook, logic in `scripts/hooks/seat_peer_warn.py`) prints one fact line per other `claude` process whose cwd is this seat's root and which is outside the session's own process tree, so a retired master resumed with `claude --resume` is seen on the next turn instead of only at session start. It is silent when there is no peer, prints one line when `ps` or `lsof` could not measure, and always exits 0.

The process table and the own-tree judgment live in the new `scripts/lib/process_tree.py`, standard library only. The hook is wired in the fresh-install settings fragment and the removal table of `onboarding/08-settings-and-skills.md`; `docs/runbooks/seat-peer-warn.md` records the measured cost (median 367 ms) and the latency bound (a turn starts on an owner prompt, an inbox message, or a harness notification such as the 30-minute Monitor expiry; with no Monitor and no messages there is no bound). `scripts/test-seat-peer-warn.sh` runs fifteen rows against a fake `ps` and `lsof`.

Existing installations copy three files from the template, `scripts/hooks/seat-peer-warn.sh`, `scripts/hooks/seat_peer_warn.py` and `scripts/lib/process_tree.py`, and add the `UserPromptSubmit` entry shown in the runbook to their workspace `.claude/settings.json`.
