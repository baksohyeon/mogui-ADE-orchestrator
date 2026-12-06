# Read model facts from Orca

Dispatch now reads runtime model listings from Orca, caches the measured facts,
classifies model families with validated exact overrides, uses the tier policy
for unnamed worker defaults, and records the classification basis and facts
source in the dispatch ledger. Missing overrides files mean no overrides,
unknown override classes fail as configuration errors, and non-UTF-8 caches
fall back like other corrupt caches. Neutral Orca fixtures and helper,
dispatch, and shape tests cover the live facts, cache version, fallback, and
unknown-model paths.
