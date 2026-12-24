# Add a property test for duplicate job ids in the dispatch gate

The template now ships a stdlib property test for `DispatchGate.register_job`: 200 seeded random sequences of one to eight operations over three job ids, plus every sequence up to length four over two job ids. It checks that the ledger holds at most one registration per job id and that a repeated id is denied with `DUPLICATE_JOB_ID` without changing the ledger. A failure reports its seed and a shrunk minimal sequence.
