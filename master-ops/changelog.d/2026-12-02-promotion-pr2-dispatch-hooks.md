# Promotion PR 2: dispatch, hooks, and template machinery

Promoted the dispatch and hook machinery from operations revision `aeb03d3`,
including portable Python selection for hooks, workspace-root discovery in
`spawn-test`, execution-rule injection, and the current product-path guard.
Installation paths remain template placeholders. Dispatch now refuses a worker
worktree whose origin matches the configured public template slug, including a
reused terminal worktree, and parses that slug through the shipped generic
GitHub remote helper. When `mogui.publicSlug` is unset, the refusal names the
repair command `git config mogui.publicSlug <owner/repo>`. Dispatch-card and
sender-terminal fixtures now answer the lock-path probe inside their temporary
state, so the shell-test loop leaves no JSON-named files at the repository root.
