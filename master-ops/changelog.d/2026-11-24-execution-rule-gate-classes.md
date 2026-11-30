- The template now classifies actions as G0 through G3 before execution and
  reserves Proposal -> Approval -> Execution for G2 actions outside a contract
  or standing delegation, G3, and unknown classes.
- An existing installation with its own `Execution rule:` line keeps that
  local rule, while an installation that relied on the built-in default now
  receives the classify-first text. An installation that needs the previous
  default can set `Execution rule: Proposal -> Approval -> Execution.` in its
  instance role-state file.
- The per-turn hook carries role state, a pointer to charter §3, and the
  product-repo dispatch reminder; the execution rule is read at session start
  from the workspace card and §3.
  This also removes the one-line rule (`Execution rule: Proposal -> Approval ->
  Execution.`, or an installation's own `Execution rule:` line) that `main`
  injects today.
- The short form now states that hard stops override every class and that a
  worker's G2 action proceeds inside its dispatched contract while the master's
  G2 action requires a written standing delegation it can point to or an
  approval for that action.
