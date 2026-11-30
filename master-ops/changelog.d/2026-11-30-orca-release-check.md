# Orca release response

The template now measures Orca changes before dispatch. `scripts/orca-call-list`
derives the harness call surface, `scripts/orca-release-check` records the
emitted R0, R2, R3, and R5 states, smokes changed commands, scans the changelog and orchestration
docs, and refreshes the baseline only after R2 evidence. The boot self-check
and dispatch wrapper run the check at their two trigger points, with a report
path for measured breaks and unmeasurable inputs.

Changed watched commands are included in the smoke set even when the current
harness no longer calls them, and baseline refresh refuses any changed command
that remains unmeasured.

The state-machine procedure is in `docs/runbooks/orca-release-state-machine.md`.
Existing generated operations repositories need the template changes copied
through their normal template adoption process.
