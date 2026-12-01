# Promotion PR 2: dispatch, hooks, and template machinery

Promoted the dispatch and hook machinery from operations revision `aeb03d3`,
including portable Python selection for hooks, workspace-root discovery in
`spawn-test`, execution-rule injection, and the current product-path guard.
Installation paths remain template placeholders. The guard's optional
operations-only wrapper dependency remains out of the template because that
script is not shipped here.
