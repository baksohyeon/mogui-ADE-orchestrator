# dispatch warns again on a model the runtime does not offer

The refusal added by #550 is reverted by owner decision (2026-12-21), reaffirming issue #275. A model id the runtime does not offer gets one `WARNING: unknown model` line, the ledger mark `model=needs measurement`, and the dispatch proceeds.
