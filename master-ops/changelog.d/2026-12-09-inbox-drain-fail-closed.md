# Fail closed when inbox draining cannot complete

`scripts/inbox-drain` exits nonzero for empty or unparsable Orca responses and
failed completion ledger calls, and names each completion skipped for a missing
dispatch id. Orca checks default to 30 seconds (`INBOX_DRAIN_ORCA_TIMEOUT`) and
ledger calls default to 120 seconds (`INBOX_DRAIN_DISPATCH_TIMEOUT`); expiry stops
descendant process groups, including nested sessions when `ps` can enumerate them.
The worker-wait runbook documents exit statuses, and isolated tests prove each
behavior against a mutant that removes it.
