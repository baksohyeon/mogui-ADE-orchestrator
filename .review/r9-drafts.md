# PR #463 round-nine review drafts

These drafts correspond to the five unresolved cubic threads at the final round-nine review head. The master posts replies and resolves threads after the final verification pass.

## PRRT_kwDOTaJ-eM7Alq-D

File: `master-ops/scripts/memory-curate:1379`

The curator still returns exit 0 for INFO-only findings, and `harness-selfcheck` now inspects INFO lines in that branch. It reports the count as informational curator findings in the self-check summary while retaining clean output when no INFO line is present.

## PRRT_kwDOTaJ-eM7Alq-J

File: `master-ops/onboarding/08-settings-and-skills.md:45`

The onboarding text now qualifies the operations-path allowance by mode. Legacy mode allows operations paths outside the listed product paths, while fail-closed Bash mode denies unallowlisted interpreter commands regardless of cwd.

## PRRT_kwDOTaJ-eM7Alq-X

File: `master-ops/docs/runbooks/succession-boot-card.md:17`

The succession card now says exit 1 covers a blocking WARN violation or a refused write, and exit 2 covers input that could not be measured or written. Operators record the named violation or stderr message before resolving the cause or waiting for the lock.

## PRRT_kwDOTaJ-eM7Alq-l

File: `master-ops/scripts/memory-curate:1446`

The summary now separates blocking `violation(s)` from informational `finding(s)`. An INFO-only run reports `Summary: 1 informational finding(s)` while returning exit 0, so the summary agrees with the exit-code contract.

## PRRT_kwDOTaJ-eM7Alq-s

File: `.review/r9-drafts.md:15`

The workflow check draft now names only the assertions present in the test: exit 0, the host-cut and compact `.beads/PRIME.md` messages, and no WARN I4 line. The separate apply row asserts the `INFO I4` prefix and informational summary.
