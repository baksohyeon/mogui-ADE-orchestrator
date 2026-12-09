# Fail closed when inbox draining cannot complete

`scripts/inbox-drain` exits nonzero for empty or unparsable Orca responses and
failed completion ledger calls, and names each completion skipped for a missing
dispatch id. Orca checks have a 30 second timeout and ledger calls a 120 second
timeout; expiry stops descendant process groups, including nested sessions.
The worker-wait runbook documents exit statuses, and isolated tests prove each
behavior against a mutant that removes it.
