# Promote dispatch tracker cards

Dispatch now requires an open epic parent for new tracker cards, records the
contract SHA and worktree path, reuses the newest card on follow-up panes, and
appends the orchestration Task ID. Worker shells receive a runtime-scoped
`BEADS_ACTOR`; dispatch and post-merge writes use one validated dispatcher
actor with one migration retry for configured legacy holders. `pr-done` closes
distinct ledger cards matching the merged branch and Git common directory.

The template also carries the real `bd` JSON and refusal shapes in its fakes and
adds a comparison test against a reachable `bd` 1.3.0 store.

The seat smoke now records an explicit no-card reason, and the worker-wait and
spawn guidance documents follow-up card reuse and the open-epic parent.

The dispatch tests verify conditional reused-pane resolution, validate
unavailable runtime configuration before tracker actor parsing, and keep the
promoted scripts in the install manifest.

Deferred from this change are leases and heartbeat, the decision comment form,
and a seat `BEADS_ACTOR`.
