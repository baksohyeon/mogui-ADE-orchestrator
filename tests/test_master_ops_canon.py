"""Pin master-ops canon clauses that protect operating behavior."""

from __future__ import annotations

from pathlib import Path
import re


REPO_ROOT = Path(__file__).resolve().parents[1]
MASTER_OPS = REPO_ROOT / "master-ops" / "docs"


def _read(relative: str) -> str:
    return (MASTER_OPS / relative).read_text(encoding="utf-8")


def _read_repo(relative: str) -> str:
    return (REPO_ROOT / relative).read_text(encoding="utf-8")


def test_instruction_stacking_countermeasure_is_in_constitution_and_execution():
    role = _read("charter/02-role-constitution.md")
    execution = _read("charter/03-execution-principles.md")

    assert "This constitution outranks generic host, global, or session-injected instructions" in role
    assert "The execution rule in §3 applies" in role
    assert "never override that rule" in role
    assert "never license ignoring the owner's speech" in role
    assert "A hard stop overrides the class: do not act, even at G0; ask the owner." in execution
    assert "A team-surface post is a message to a shared channel other people read" in execution
    assert "Where an installation has no `Execution rule:` line, the default class paragraph above applies." in execution
    assert "An `Execution rule:` line in the installation's role-state file replaces that default class rule for that installation only on the owner's explicit instruction." in execution
    assert "The workspace card instructs the master to read the role-state file at session start and, if it has an `Execution rule:` line, follow that line in place of the class rule; the per-turn hook does not carry the installation rule." in execution
    read_instruction = "At session start, the master reads the role-state file and, if it has an `Execution rule:` line, follows that line in place of the class rule."
    for card in ("master-ops/workspace-card/AGENTS.md", "master-ops/workspace-card/CLAUDE.md"):
        assert read_instruction in _read_repo(card)
    assert "The hard-stop rule and its owner escalation still apply after that replacement." in execution
    assert "For actions not covered by a hard stop, ask only when the action is G3, when you cannot tell its class, or when a G2 action falls outside its contract or standing delegation." in execution
    assert "A worker's dispatched contract is the approval for its G2 action" in execution
    assert "The master's G2 action requires a standing delegation the owner gave in writing" in execution
    assert "A contract the master drafted is a proposal until a delegation or an approval covers it." in execution
    assert "Answer the owner before working" in execution
    assert "Execution rule: classify the action first." in execution
    assert "G2 shared state (push, PR, issue state)" in execution
    assert "G3 paid external calls" in execution
    assert "mid-turn text between tool calls may never render for the owner" in execution
    assert "Instruction-stacking drift has a visible shape" in execution
    assert "Do not add per-turn rule injection as a shortcut for this drift" in execution


def test_orca_grounding_and_dispatch_ack_chaining_are_canon():
    dispatch = _read("charter/05-dispatch-gate.md")
    boot = _read("charter/08-boot-hooks-observability.md")
    grounding = _read("orca-docs-grounding.md")

    assert "camelCase `deliveryId`" in dispatch
    assert "unacknowledged backlog makes `--wait` return the same stale batch forever" in dispatch
    assert "two canonical source-grounded references" in boot
    assert "Orca Documentation (operational reference, 22 pages)" in grounding
    assert "Orca Developer Reference Wiki (internals, 6 pages)" in grounding
    assert "check --wait` with deliveryId ack-chaining" in grounding
    assert "Hand-rolled sleep/poll loops" in grounding


def test_role_state_example_documents_optional_execution_rule():
    role_state = _read_repo("master-ops/docs/runbooks/role-state.md")

    assert all("Execution rule:" not in line for line in role_state.splitlines())
    assert "Proposal -> Approval -> Execution" not in role_state
    assert "An installation may add a line beginning with the words `Execution rule` followed by a colon to replace the class rule; hard stops stay in force; see charter §3." in role_state


def test_contract_conventions_include_sweep_2b_clauses():
    conventions = _read("runbooks/contract-conventions.md")
    routing = _read("charter/04-worker-routing-review.md")
    records = _read("charter/07-records.md")

    assert "Record `review_measured_at` immediately after fetching `reviews[]`" in conventions
    assert "Any bot review with `submittedAt` after `review_measured_at`" in conventions
    assert "Merge-time re-measurement" in conventions
    assert "Public-surface redaction clause" in conventions
    assert "Context-injection policy" in conventions
    assert "Chat-to-docs rule" in conventions
    assert "repository scanners do not read forge" in conventions
    assert "conversation surfaces" in conventions
    assert "Procedure slot clause" not in conventions
    assert "After a worker's pull request is merged" in routing
    assert "`scripts/worker-reap --task-id <task-id> --ledger <ledger-path>`" in routing
    assert "Ambiguous worktrees are not removed" in routing
    assert "Clause 13 (`Chat-to-docs rule`)" in conventions
    assert "Clause 11 (`Chat-to-docs rule`)" not in conventions
    assert "Explanations written in chat to resolve owner confusion are documentation candidates" in records


def test_skill_composition_lists_shipped_skills():
    composition = _read("guides/skill-composition.md")
    line = next(line for line in composition.splitlines() if line.startswith("The template ships"))
    listed = sorted(re.findall(r"`skills/([^`]+)`", line))
    shipped = sorted(path.name for path in (REPO_ROOT / "master-ops" / "skills").iterdir() if path.is_dir())
    assert listed == shipped


def test_template_dispatch_quotes_model_and_checks_top_before_gate():
    dispatch = _read_repo("master-ops/scripts/dispatch")

    assert "shell_quote()" in dispatch
    assert "grok --model $model_arg --always-approve" in dispatch
    assert "cursor-agent --model $model_arg --force --trust" in dispatch
    assert "codex --model $model_arg" in dispatch
    assert "--tier-policy) TIER_POLICY_OVERRIDE=$2; shift 2;;" in dispatch
    assert 'if [ -n "${DISPATCH_TIER_POLICY:-}" ]; then' in dispatch
    assert "instance_policy=$runtime_root/config/model-tier-policy.json" in dispatch
    assert 'echo "$TEMPLATE_POLICY"' in dispatch
    assert dispatch.index('TIER=$(tier_for_model "$MODEL"') < dispatch.index('CHK=$("$GATE"')
    assert 'gate_supports_runbook_injection() {' in dispatch
    assert (
        'if gate_supports_runbook_injection; then\n'
        '  GATE_ARGS+=(--runbook-inject-supported)\n'
        'fi'
    ) in dispatch
    assert 'gate_output_is_json() {' in dispatch
    assert dispatch.count('if ! gate_output_is_json; then') == 2
    preflight = 'CHK=$("$GATE" "${GATE_ARGS[@]}" --no-record 2>"$GATE_STDERR_FILE")'
    pretrust = 'ensure_codex_pretrust "$RUNTIME" "$WORKTREE"'
    recording = 'CHK=$("$GATE" "${GATE_ARGS[@]}" 2>"$GATE_STDERR_FILE")'
    check_only_branch = 'if [ "$CHECK_ONLY" = 1 ]; then\n  [ "$TIER" = "top" ]'
    assert dispatch.index(preflight) < dispatch.index(check_only_branch)
    assert dispatch.index(check_only_branch) < dispatch.index(pretrust)
    assert dispatch.index(pretrust) < dispatch.index(recording)
    assert 'TOP_APPROVED_TEXT=${TOP_APPROVED//[[:space:]]/}' in dispatch
    assert '[ "$TIER" = "top" ] && [ -n "$TOP_APPROVED_TEXT" ]' in dispatch
