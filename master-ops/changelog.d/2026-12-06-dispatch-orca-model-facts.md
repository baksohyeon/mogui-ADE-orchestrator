# Read model facts from Orca

Dispatch now reads runtime model listings from Orca, caches the measured facts,
classifies model families with explicit overrides, chooses an available
efficient default, and records the classification basis and facts source in
the dispatch ledger. Neutral Orca fixtures and helper, dispatch, and shape
tests cover live facts, cache fallback, and unknown models.
