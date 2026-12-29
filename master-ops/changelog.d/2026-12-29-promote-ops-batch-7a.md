# Subtraction waves 1 to 5 reach the template (deletions only)

Deleted: `harness-inventory`, `loop-check`, `orca-call-list`, `orca-release-check`, `worker-wait`, `pr-done`, `hook-coverage-report` and `workstream-render.sh` with their tests, and the loop, worker-wait, orca-surface-drift and orca-release-state-machine runbooks. The boot self-check no longer runs a release check. The orca surface baseline file stays because the onboarding preflight refuses an Orca below its `minimumAppVersion`.
