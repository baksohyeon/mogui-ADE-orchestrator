# Orca release check identifier-bound commands

Changed watched show commands that require an identifier now record an
unmeasurable release state, so dispatch retries the check instead of accepting
a cached passing state. Baseline refresh continues to require measured evidence
for every changed watched command.
