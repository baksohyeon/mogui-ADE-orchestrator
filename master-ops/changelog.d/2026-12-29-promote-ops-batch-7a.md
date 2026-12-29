# Subtraction waves 1 to 5 reach the template (deletions only)

Deleted: `harness-inventory`, `loop-check`, `orca-call-list`, `orca-release-check`, `worker-wait` and their tests, the loop, worker-wait, orca-surface-drift and orca-release-state-machine runbooks. The boot self-check no longer runs a release check. `scripts/orca-surface-baseline.json` stays because `scripts/onboarding-preflight.sh` refuses an Orca below its `minimumAppVersion`.
