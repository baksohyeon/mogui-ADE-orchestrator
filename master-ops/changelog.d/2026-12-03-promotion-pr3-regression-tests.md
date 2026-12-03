# Promotion PR 3: regression tests

This template update carries the compatible regression-test machinery for #382,
the third PR in the four-part promotion. The dispatch runtime fixture now answers
the `lock-path` probe inside its temporary ledger state, and the required-infra
self-check and compaction-hook tests cover the current template-owned contracts.
Operations-only hunks that require unshipped release-cache, terminal-show, or
rollout-search machinery remain documented in the promotion commit's hunk table.
The final commit records each source hunk range and its disposition.
