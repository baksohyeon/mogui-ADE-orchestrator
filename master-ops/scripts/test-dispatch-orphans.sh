#!/usr/bin/env bash
# Proof for scripts/dispatch-orphans, against a stubbed orca and git.
# Each row runs twice: once on a copy of the script with that row's own behavior undone
# (sed, no chmod needed since both copies run through `python3 <path>`), which must NOT
# match the row's expectation, and once on the real script, which must. A row that passes
# both ways is not proof.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT=${DISPATCH_ORPHANS:-$ROOT/scripts/dispatch-orphans}
TMP=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-orphans-test.XXXXXX")
TMP=${TMP//\/\//\/}
trap 'rm -rf -- "${TMP:?}"' EXIT
command -v jq >/dev/null || { echo "test-dispatch-orphans: jq is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "test-dispatch-orphans: python3 is required" >&2; exit 2; }

BIN=$TMP/bin FX=$TMP/fx STATE=$TMP/state ROOT_FIXTURE=$TMP/workspace
export FX
mkdir -p "$BIN"

cat > "$BIN/orca" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "orchestration run-list") cat "$FX/runs.json" ;;
  "orchestration worker-list") cat "$FX/workers.json" ;;
  "terminal list") cat "$FX/terminals.json" ;;
  *) echo "orca stub: unexpected $*" >&2; exit 9 ;;
esac
STUB
cat > "$BIN/git" <<'STUB'
#!/usr/bin/env bash
# invoked either as: git -C <dir> rev-parse --path-format=absolute --git-common-dir
# or as: git -C <path> status --porcelain
if [ "$3" = "rev-parse" ]; then
  cat "$FX/git.common-dir.out" 2>/dev/null
  exit 0
fi
name=$(basename "$2")
[ -f "$FX/git.$name.out" ] && cat "$FX/git.$name.out"
exit 0
STUB
chmod +x "$BIN"/*

runs_are_one() { jq -n '{result:{runs:[{id:"run_test"}]}}' > "$FX/runs.json"; }
workers_are() { printf '%s\n' "$@" | jq -s '{result:{workers:map(select(. != null))}}' > "$FX/workers.json"; }
worker() { # dispatch_id task_id terminal outcome workspace [state]
  jq -n --arg d "$1" --arg t "$2" --arg h "$3" --arg o "$4" --arg w "$5" --arg s "${6:-}" \
    '{dispatchId:$d, taskId:$t, terminal:$h, outcome:$o, workspace:$w} + (if $s == "" then {} else {state:$s} end)'
}
terminals_are() { printf '%s\n' "$@" | jq -s '{result:{terminals:map(select(. != null))}}' > "$FX/terminals.json"; }
term() { jq -n --arg h "$1" '{handle:$h}'; }
ledger_row() { # job_id task_id pane worktree_path
  jq -nc --arg j "$1" --arg t "$2" --arg p "$3" --arg w "$4" \
    '{decision:"ALLOW", job_id:$j, orchestration_task:$t, pane:$p, worktree_path:$w}'
}
fresh() { # fixtures common to every row; each row adds its own workers/terminals/ledger
  rm -rf "$FX" "$STATE"; mkdir -p "$FX" "$STATE" "$ROOT_FIXTURE/ops-checkout"
  runs_are_one
  # workspace_root() takes this script to live in <root>/ops-checkout/scripts/...,
  # same as the real checkout, one level under its repository's workspace root.
  printf '%s\n' "$ROOT_FIXTURE/ops-checkout/.git" > "$FX/git.common-dir.out"
}

FAILS=0 ROWS=0

run_real() { OUT=$(PATH="$BIN:$PATH" MOGUI_STATE_DIR="$STATE" python3 "$SCRIPT" "$@" 2>&1); RC=$?; }
run_undone() { # sed-expr [extra script args...]
  local sed_expr=$1; shift
  local undone="$TMP/undone.py"
  sed "$sed_expr" "$SCRIPT" > "$undone"
  OUT=$(PATH="$BIN:$PATH" MOGUI_STATE_DIR="$STATE" python3 "$undone" "$@" 2>&1); RC=$?
}

# $1 label  $2 sed-expr-undoing-the-behavior  $3 expected rc  $4 expected egrep pattern in output
assert_row() {
  ROWS=$((ROWS + 1))
  local label=$1 sed_expr=$2 want_rc=$3 want_pattern=$4
  run_undone "$sed_expr"
  if [ "$RC" = "$want_rc" ] && printf '%s' "$OUT" | grep -qE "$want_pattern"; then
    echo "FAIL - $label: undone copy still matches the expectation (rc=$RC); the undo did not remove the behavior"
    FAILS=$((FAILS + 1))
  else
    echo "ok   - $label: undone copy fails -- rc=$RC, first line: $(printf '%s' "$OUT" | head -1)"
  fi
  run_real
  if [ "$RC" = "$want_rc" ] && printf '%s' "$OUT" | grep -qE "$want_pattern"; then
    echo "ok   - $label: real script matches the expectation (rc=$RC)"
  else
    echo "FAIL - $label: real script rc=$RC, output: $OUT"
    FAILS=$((FAILS + 1))
  fi
}

# ---- row 1: no orphans. One dispatch is open with a live handle; one has a dead handle but
# a final outcome. Both must be absent, proving the final-outcome filter, not just the
# liveness check, is what keeps the second one out. ----------------------------------------
fresh
mkdir -p "$ROOT_FIXTURE/wt-live" "$ROOT_FIXTURE/wt-done"
workers_are \
  "$(worker ctx_live1 task_live1 term_live1 in_progress "repo::$ROOT_FIXTURE/wt-live")" \
  "$(worker ctx_done1 task_done1 term_dead1 succeeded "repo::$ROOT_FIXTURE/wt-done")"
terminals_are "$(term term_live1)"
: > "$STATE/dispatch-ledger.jsonl"
assert_row "no orphans" \
  's/w\.get("outcome") in FINAL_OUTCOMES/False/' \
  0 '^dispatch-orphans: no orphan found$'

# ---- row 2: one orphan with a dirty worktree. Orca has dropped the workspace for it (the
# card's own failure mode), so the worktree comes from the ledger's own worktree_path, and
# the task id from the ledger's orchestration_task (the ledger, not worker-list, wins when
# both are present). ---------------------------------------------------------------------
fresh
mkdir -p "$ROOT_FIXTURE/wt-orphan"
workers_are "$(worker ctx_orphan1 task_from_worker_list term_orphan1 in_progress "")"
terminals_are
printf ' M file1\n?? file2\n M file3\n' > "$FX/git.wt-orphan.out"
ledger_row ctx_orphan1 task_from_ledger term_orphan1 "$ROOT_FIXTURE/wt-orphan" > "$STATE/dispatch-ledger.jsonl"
assert_row "one orphan with a dirty worktree" \
  's/if handle and handle in live:/if handle:/' \
  1 'ctx_orphan1 task=task_from_ledger handle=term_orphan1 worktree=.*wt-orphan dirty=3'

# ---- row 3: an unreadable ledger (file absent under an existing MOGUI_STATE_DIR) exits 2,
# fail closed, before any orca call that could otherwise hide a live pane. -----------------
fresh
workers_are
terminals_are
assert_row "unreadable ledger exits 2" \
  's/.*cannot read ledger.*/        return {}, None/' \
  2 '^dispatch-orphans: cannot read ledger'

# ---- row 4 (found while building round 1): a non-terminal handle (an agy structworker_
# dispatch, say) is never listed by `orca terminal list`, so it must be left out of this
# check rather than reported as a false orphan on every tick. ------------------------------
fresh
mkdir -p "$ROOT_FIXTURE/wt-struct"
workers_are "$(worker ctx_struct1 task_struct1 structworker_abc in_progress "repo::$ROOT_FIXTURE/wt-struct")"
terminals_are
: > "$STATE/dispatch-ledger.jsonl"
assert_row "a non-terminal handle is not reported" \
  's/if handle and not handle\.startswith("term_"):/if False:/' \
  0 '^dispatch-orphans: no orphan found$'

# ---- row 5 (found while building round 2): a run-scoped worker-list row that omits
# "outcome" (measured live 2026-12-11) but carries the same value in "state" must still
# count as final, not as a dead-handle orphan. ---------------------------------------------
fresh
mkdir -p "$ROOT_FIXTURE/wt-final"
workers_are "$(worker ctx_final1 task_final1 term_final1 "" "" succeeded)"
terminals_are
ledger_row ctx_final1 task_final1 term_final1 "$ROOT_FIXTURE/wt-final" > "$STATE/dispatch-ledger.jsonl"
assert_row "a final state with no outcome is not reported" \
  's/is_final = w.get("outcome") in FINAL_OUTCOMES or w.get("state") in FINAL_OUTCOMES/is_final = w.get("outcome") in FINAL_OUTCOMES/' \
  0 '^dispatch-orphans: no orphan found$'

# ---- row 6 (master's round 2 ask): the dispatch ledger is shared by every workspace on this
# machine. A dispatch outside this repository's own workspace root is left out by default and
# included with --all. ----------------------------------------------------------------------
ROWS=$((ROWS + 1))
fresh
mkdir -p "$ROOT_FIXTURE/wt-inroot" "$TMP/elsewhere/wt-outroot"
workers_are \
  "$(worker ctx_inroot1 task_inroot1 term_inroot1 in_progress "")" \
  "$(worker ctx_outroot1 task_outroot1 term_outroot1 in_progress "")"
terminals_are
{
  ledger_row ctx_inroot1 task_inroot1 term_inroot1 "$ROOT_FIXTURE/wt-inroot"
  ledger_row ctx_outroot1 task_outroot1 term_outroot1 "$TMP/elsewhere/wt-outroot"
} > "$STATE/dispatch-ledger.jsonl"

run_undone 's/if not include_all and not in_workspace(worktree, root):/if False:/'
if printf '%s' "$OUT" | grep -q ctx_outroot1; then
  echo "ok   - scope: undone copy reports the out-of-root dispatch by default (rc=$RC) -- the filter mattered"
else
  echo "FAIL - scope: undone copy still left the out-of-root dispatch out by default (rc=$RC, out=$OUT)"
  FAILS=$((FAILS + 1))
fi

run_real
if printf '%s' "$OUT" | grep -q ctx_inroot1 && ! printf '%s' "$OUT" | grep -q ctx_outroot1; then
  echo "ok   - scope: real script, no flag, reports only the in-root dispatch"
else
  echo "FAIL - scope: real script with no flag, rc=$RC, output: $OUT"
  FAILS=$((FAILS + 1))
fi

run_real --all
if printf '%s' "$OUT" | grep -q ctx_inroot1 && printf '%s' "$OUT" | grep -q ctx_outroot1; then
  echo "ok   - scope: real script, --all, reports both"
else
  echo "FAIL - scope: real script --all, rc=$RC, output: $OUT"
  FAILS=$((FAILS + 1))
fi

echo "dispatch-orphans: $ROWS row(s) run, $FAILS check(s) failed"
[ "$FAILS" -eq 0 ]
