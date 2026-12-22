---
tier: efficient
runtime: claude
repo: mogui-ADE-orchestrator
budget: [rounds=1, hours=2]
writes: [scripts/dispatch, scripts/test-*.sh, docs/**, changelog.d/**, .review/**]
standing_rules: [headless, ack-token, placement, voice]
---

# Contract: dispatch refuses a model the runtime does not offer, before any task or pane (card mgm-uba8)

Runtime reason: codex panes stop at a "Hooks need review" modal in the shared Orca codex homes (mgm-zqpq); claude.

You are placed in `.orca/worktrees/t-refuse-unoffered-model` on branch `fix/refuse-unoffered-model`, from template `origin/main`.

Measured at a peer seat on 2026-12-18, twice: `--runtime cursor` derived `claude-haiku-4-5-20251001`, the gate printed
"cursor does not offer model=... dispatch proceeds", cursor-agent exited "Cannot use this model", and a task and a pane
were left behind; `claude-sonnet-5-5-high` passed the gate for runtime claude and Claude Code rejected it, the worker
stopped without worker_done. In `scripts/dispatch` a model the runtime does not accept is marked "needs
measurement" and the dispatch proceeds (around the `runtime_accepts_vendor` check and the "dispatch proceeds" warning).

Change: when the runtime's offered models are known (from `orca agent models` for that agent, or the vendor map when that
call is unavailable) and the chosen or derived model is not among them, stop before the task, worktree and pane exist,
with a message naming the runtime, the model and the models it offers, and a non-zero exit. When the offered list cannot
be measured, keep today's behaviour (warn and proceed) and say so in the message. Tests: cursor with a claude model is
refused before any orca task call; claude with an unknown claude id is refused; a known pair passes; the offered list
unavailable keeps the warning. Each fails before and passes after.

## Gates and egress

The dispatch shell tests you touch and the full `PYTHONPATH=src python -m pytest tests -q`; `git diff --check`;
changelog fragment; `set -o pipefail; scripts/redaction-scan.sh --range origin/main..HEAD && git push -u origin
fix/refuse-unoffered-model`; `gh pr create`. Do not wait for CI, do not merge. Normal push only, no `git stash`, no `git
checkout -- <path>`, no orca worktree or terminal commands. `worker_done` with `--body-file`: PR number, head sha, every
exit code, last line `Not done:`. Headless.
