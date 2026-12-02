# Promotion PR 2: dispatch, hooks, and template machinery

This template update carries portable Python selection for hooks, configured
workspace roots in `spawn-test`, execution-rule injection, and the current
product-path guard. Installation paths remain template placeholders. The
public-origin refusal is intentionally not shipped because the template has no
separate development-repository layout. Dispatch now reuses the measured
worktree and aligns its egress with the configured public origin. Dispatch
card and sender-terminal fixtures answer the lock-path probe inside their
temporary state, so the shell-test loop leaves no JSON-named files at the
repository root. The product-path guard now consumes `env -u` variable names
before classifying the command that follows.
