# Promotion PR 2: dispatch, hooks, and template machinery

Promoted the dispatch and hook machinery from operations revision `aeb03d3`,
including portable Python selection for hooks, workspace-root discovery in
`spawn-test`, execution-rule injection, and the current product-path guard.
Installation paths remain template placeholders. The template has no separate
dev-repository layout, so the public-origin refusal is not shipped. Dispatch-
card and sender-terminal fixtures answer the lock-path probe inside their
temporary state, so the shell-test loop leaves no JSON-named files at the
repository root.
