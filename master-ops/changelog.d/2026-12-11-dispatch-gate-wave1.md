# Harden the dispatch gate under concurrency and a damaged ledger

`check` now holds the ledger lock from the fanout-cap read to the ticket write, so two concurrent checks cannot both pass a cap of one. A ledger row that is not valid JSON denies the dispatch with `LEDGER_CORRUPT` instead of raising. Registration keys pending dispatches by contract and runtime, gives an `n_agents` allow that many registration slots, removes the ticket when no contract sha is passed, and denies a repeated job id with `DUPLICATE_JOB_ID`.
