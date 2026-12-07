# PR #463 round-nine review drafts

These drafts correspond to the two unresolved cubic threads at the final round-nine review head. The master posts replies and resolves threads after the final verification pass.

## PRRT_kwDOTaJ-eM7Alq-J

File: `master-ops/onboarding/08-settings-and-skills.md:45`

The onboarding text now qualifies the operations-path allowance by mode. Legacy mode allows operations paths outside the listed product paths, while fail-closed Bash mode denies unallowlisted interpreter commands regardless of cwd.

## PRRT_kwDOTaJ-eM7Alq-X

File: `master-ops/docs/runbooks/succession-boot-card.md:17`

The succession card now says exit 1 covers a blocking WARN violation or a refused write, and exit 2 covers input that could not be measured or written. Operators record the named violation or stderr message before resolving the cause or waiting for the lock.
