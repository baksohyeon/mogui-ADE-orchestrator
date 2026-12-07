# PR #463 round-nine review drafts

This draft corresponds to the one unresolved cubic thread at the final round-nine review head. The master posts the reply and resolves the thread after the final verification pass.

## PRRT_kwDOTaJ-eM7Alq-X

File: `master-ops/docs/runbooks/succession-boot-card.md:17`

The succession card now says exit 1 covers a blocking WARN violation or a refused write, and exit 2 covers input that could not be measured or written. Operators record the named violation or stderr message before resolving the cause or waiting for the lock.
