# TLA+ model of the dispatch gate

`formal/dispatch-gate/` holds a TLA+ model of the fanout cap, tracker-card claim and ledger registration, with a switch for each audited fix. `check.sh` passes only when TLC finds the cap and split-brain violations on the unpatched model and none on the patched one.
