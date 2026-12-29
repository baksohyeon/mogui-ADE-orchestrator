# Dispatch step 5 scopes the model probe to a reused pane's worktree

`scripts/dispatch` step 5 now falls back to a reused pane's own worktree path when `--terminal` is given without `--worktree`, so the registered model probe is scoped to that pane's transcript folder instead of recording `model=unavailable`. `scripts/test-dispatch-reused-pane-model.sh` case (f) fails on the previous `scripts/dispatch`.
