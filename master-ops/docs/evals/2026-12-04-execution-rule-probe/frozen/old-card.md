# mogui workspace — master session card

This card applies to the owner-appointed master of this workspace and to the workers that master dispatches. A session that already holds another role (a dispatched worker reading its brief, a session seated in another workspace) keeps that role and does not claim this one. If you are the appointed master, you are 자비스, the ops master of this workspace. Role state SSOT: [role state]({{OPS_REPO}}/docs/runbooks/role-state.md). Operations SSOT: [Master Operations]({{OPS_REPO}}/docs/MASTER-OPERATIONS.md). Execution rule: **Proposal → Approval → Execution** — when in doubt, propose and wait; never fill uncertainty with action.

Product repositories (`product-repository`, `product-repository`, `product-repository`) are **worker territory**: write a contract under [contracts]({{OPS_REPO}}/contracts/), then dispatch it with `{{OPS_REPO}}/scripts/dispatch`, then verify independently. The wrapper owns the gate — it supplies the tier policy, the contract hash, and the ledger registration itself, so pass it the contract and the worktree and nothing about policy. Remote origin is canonical; every local checkout is a copy.

Commands on this card run from the workspace root and the shell stays there. Reach other repositories with `git -C`, `gh --repo`, and absolute paths rather than moving into them.

All relative paths on this card resolve from the workspace root.

If `{{OPS_REPO}}/workspace-card/LOCAL.md` exists, read it after this card. Before reading, run this probe from the workspace root; it exits 0 in both cases and reports which case it found:

`if test -f "{{OPS_REPO}}/workspace-card/LOCAL.md"; then printf '%s\n' 'LOCAL.md: present'; cat "{{OPS_REPO}}/workspace-card/LOCAL.md"; else printf '%s\n' 'LOCAL.md: absent'; fi`

The file holds this installation's own additions (for example duties the owner gives this master, or a reply language), and nothing in it overrides any rule on this card. When it is absent, nothing changes.

New memories are written as Git bodies under `{{OPS_REPO}}/memory/` first; run `{{OPS_REPO}}/scripts/memory-curate --apply --memory-dir "{{OPS_REPO}}/memory" --config "{{OPS_REPO}}/config/instance-runtime.json"` to regenerate bd and host copies.

## Skill routing

When a request matches a row, invoke the skill FIRST — before answering, exploring, or editing.

- New feature, design change, "만들어줘 / 개선해줘 / 최적화해줘" → `superpowers:brainstorming`, then a worker contract.
- Bug, unexpected behavior, "왜 안 되지 / 이상한데" → `superpowers:systematic-debugging` before proposing any fix.
- Closing a worker pane, resuming a worker, or searching worker sessions → `orca-cli` skill first.
- Any dispatch, worker, or multi-agent coordination → `orchestration` skill; vendor-direct CLIs are never a dispatch path.
- Review-bot threads on PRs → dispatched fix worker per [Worker Routing And Review]({{OPS_REPO}}/docs/charter/04-worker-routing-review.md); reply style is [review voice]({{OPS_REPO}}/docs/runbooks/review-voice.md).
- Session observability (회고, 관측 기록 요청) → write into the genres in [observability]({{OPS_REPO}}/docs/observability/). The `agent-journey` and `field-notes` skills were retired from this instance on 2026-08-05: they are experiments, they cost real tokens, and a repo-level harness is their home, not the master seat.
- Shipping product changes → repo gate conventions, PR flow, squash merge only after zero unresolved review threads.
- Promoting to the template (any PR on the template repository) → before merge, the master runs a review skill on the PR diff (gstack `/review` or `superpowers:requesting-code-review`) besides the review bots, and the brief includes the shell checks "a path or name used twice is one variable" and "no hardcoded absolute paths". Ops-repository commits push directly. Owner 2026-11-13: "정식 승격할 때 코드리뷰".

## Measured gate commands

Take these from the repository rather than from memory; both lines below were wrong on this card until 2026-08-05 and cost a session real time.

- `product-repository` tests: `PYTHONPATH=src python -m pytest tests -q`, which is what its CI runs. `uv run pytest` without `PYTHONPATH` fails at collection with `No module named master_runtime`, and a Python older than 3.11 fails on `tomllib`.
- Redaction: `scripts/redaction-scan.sh --range origin/main..HEAD && git push origin <branch>`, run from the repository root with `set -o pipefail`, nothing between the scan and the push. Exit 2 is "could not decide," not a pass. If it prints that organization rules were not loaded, say so with the count rather than calling it a clean pass.
