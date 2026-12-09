# Isolate release metadata and measure caller context

Self-check and release-check tests own their scratch home, state, and report
paths. The self-check stores its version record in the same configurable state
root as its release files. Both template shell-test jobs inspect only their own
scratch homes for `orca-release-state.json` and `orca-version.txt` writes and
name the responsible test.
Selector errors without a terminal handle leave the smoke unmeasured. Missing-Run
errors require a confirmed absent Run binding; bound or unreadable bindings keep
the smoke broken. A broken command takes R3 precedence over an unmeasured
changed command when docs are readable.
The product-path guard regression also uses a scratch home for default hook event-log writes.
Release smoke classification matches the emitted Run error code; composite
internal-error messages remain broken when their detail mentions that code.

Existing installs must manually apply the state-root block to their instance-owned
`scripts/harness-selfcheck.sh`, including version writes and release-file defaults,
using `MOGUI_STATE_DIR`, then `STATE_DIR`, then `~/.mogui` precedence;
`test-selfcheck-state-isolation.sh` fails until that adopter step is complete.
Relocated installs set `MOGUI_STATE_DIR` so boot and dispatch share the root;
`STATE_DIR` alone relocates only the self-check.

The absent-Run probe requires a successful response with an explicit null
`result.runId`; bound IDs, missing keys, invalid results, and failed calls keep
the smoke broken.

The memory and release self-check tests require a resolved, nonempty `python3`
before prepending its directory to `PATH`.
