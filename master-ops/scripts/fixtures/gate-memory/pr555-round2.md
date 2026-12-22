---
tier: efficient
runtime: claude
repo: mogui-ADE-orchestrator
budget: [rounds=1, hours=1]
writes: [changelog.d/**, .review/**]
standing_rules: [headless, ack-token, placement, voice]
---

# Contract: template PR #555 round 2, changelog fragment heading (card mgm-l9oa)

Runtime reason: codex panes stop at a "Hooks need review" modal in the shared Orca codex homes (mgm-zqpq); claude.

You are on `fix/cloud-memory-dialog-gate` (PR #555). Fetch and confirm the branch equals its origin (head 9a91f090).

CI `changelog-fragment` failed: "fragment must start with a level-one heading:
changelog.d/2026-12-22-cloud-memory-dialog-gate.md". Make the fragment start with one `# ` heading line, like
its siblings in that folder, then run `scripts/changelog-fragment-check origin/main` locally (exit 0). No other change.

## Gates and egress

`scripts/changelog-fragment-check origin/main`; `git diff --check`; `set -o pipefail; scripts/redaction-scan.sh --range
origin/main..HEAD && git push origin fix/cloud-memory-dialog-gate`. Normal push only, do not merge, no `git stash`, no
`git checkout -- <path>`, no orca worktree or terminal commands. `worker_done` with `--body-file`: head sha, every exit
code, last line `Not done:`. Headless.
