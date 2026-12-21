#!/usr/bin/env bash
# dispatch cleans up after a failed inject or a CLI that rejects the model (mgm-uba8).
# Runs the real wrapper against a fake orca, bd and gate. DISPATCH=<path> points at a mutant.
set -u

S="$(cd "$(dirname "$0")" && pwd)"
DISPATCH=${DISPATCH:-$S/dispatch}
T="$(mktemp -d "${TMPDIR:-/tmp}/dispatch-rejected.XXXXXX")"
trap 'rm -rf "${T:?}"' EXIT
F=0
ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*" >&2; F=1; }

H="$T/fx/scripts"
RT="$T/runtime/scripts"
RULES="$T/fx/rules/standing-rules.md"
mkdir -p "$T/bin" "$H/lib" "${RULES%/*}" "$T/home" "$RT"
cp "$S/fixtures/fake-dispatch-gate" "$RT/dispatch-gate"
sed "s|{{RUNTIME_ROOT}}|$T/runtime|g" "$DISPATCH" > "$H/dispatch"
cp "$S/approval-prompt-markers.txt" "$S/mogui_log.py" "$H/"
cp "$S/lib/orca_json.py" "$H/lib/"
cp -R "$S/hooks" "$H/hooks"
printf '#!/bin/sh\necho "Summary: trusted 1"\n' > "$RT/claude-worker-pretrust"
cp "$RT/claude-worker-pretrust" "$RT/cursor-worker-pretrust"
printf '## required-infra\n\nrequired-tool: bd runtimes=claude\n' > "$RULES"
MODEL_ID=claude-haiku-4-5-20251001
printf '{"tiers":{"efficient":["%s"],"top":[]}}\n' "$MODEL_ID" > "$T/policy.json"
printf '# rejected model fixture\n' > "$T/contract.md"
for c in claude cursor-agent grok sleep; do printf '#!/bin/sh\nexit 0\n' > "$T/bin/$c"; done
# The real interpreter, so a version-manager shim does not run under the fixture HOME.
ln -s "$(python3 -c 'import sys; print(sys.executable)')" "$T/bin/python3"
cat > "$T/bin/bd" <<'BIN'
#!/bin/sh
# test-bd-fakes-match-real runs the read commands without LOG.
[ -z "${LOG:-}" ] || echo "$*" >> "$LOG/bd"
case "$1" in
  create) echo '{"id":"tk-auto1"}';;
  show) printf '[\n  {"id":"%s","status":"open","issue_type":"epic"}\n]\n' "$2";;
  recall)
    [ "$2" != "${BD_SHAPE_PRESENT_KEY:-}" ] || { printf '%s\n' "${BD_SHAPE_VALUE:-}"; exit 0; }
    printf 'No memory with key "%s"\n' "$2" >&2; exit 1;;
  memories)
    printf '{\n  "memories": {\n    "%s": "%s"\n  }\n}\n' "${BD_SHAPE_PRESENT_KEY:-shape-key}" "${BD_SHAPE_VALUE:-shape-value}";;
  kv) printf '%s (not set)\n' "$3" >&2; exit 1;;
esac
BIN
cat > "$T/bin/orca" <<'BIN'
#!/bin/sh
echo "$*" >> "$LOG/orca"
case "$1 $2" in
  "orchestration task-create") echo '{"ok":true,"result":{"task":{"id":"task-test"}}}';;
  "orchestration task-update") [ "${UPDATE_FAILS:-0}" = 0 ];;
  "orchestration dispatch")
    [ "${INJECT_FAILS:-0}" = 0 ] || exit 1
    echo '{"ok":true,"result":{"dispatch":{"id":"disp-test"}}}';;
  "orchestration worker-show") echo '{"ok":true,"result":{}}';;
  "orchestration worker-abandon") [ "${FENCE_FAILS:-0}" = 0 ];;
  "orchestration dispatch-show")
    st=dispatched
    # FINISHES_LATE: the worker completes after the first status read
    [ "${FINISHES_LATE:-0}" = 0 ] || [ "$(grep -c '^orchestration dispatch-show' "$LOG/orca")" = 1 ] || st=completed
    echo "{\"ok\":true,\"result\":{\"dispatch\":{\"id\":\"disp-test\",\"status\":\"$st\"}}}";;
  "terminal create") echo '{"ok":true,"result":{"terminal":{"handle":"term_new"}}}';;
  "terminal list") echo '{"result":{"terminals":[{"handle":"term_new","worktreeId":"repo:test"}]}}';;
  "terminal read")
    # prepared prompt before inject, the case's pane after it
    if grep -q '^orchestration dispatch ' "$LOG/orca"; then printf '%s\n' "$PANE"; else echo 'claude >'; fi;;
  "terminal wait"|"terminal send"|"terminal close") ;;
  *) exit 1;;
esac
BIN
chmod +x "$T/bin/"* "$RT/"*

# run <name> <spec> [extra dispatch args]; PANE and the *_FAILS / FINISHES_LATE knobs come from the caller.
run() {
  name=$1 spec=$2; shift 2
  LOG="$T/$name"; mkdir -p "$LOG/state"; git init -q "$LOG/wt"
  : > "$LOG/orca"; : > "$LOG/bd"; : > "$LOG/state/dispatch-ledger.jsonl"
  out=$(LOG="$LOG" PANE="${PANE:-claude >}" INJECT_FAILS="${INJECT_FAILS:-0}" UPDATE_FAILS="${UPDATE_FAILS:-0}" \
    FENCE_FAILS="${FENCE_FAILS:-0}" FINISHES_LATE="${FINISHES_LATE:-0}" \
    HOME="$T/home" MOGUI_STATE_DIR="$LOG/state" MOGUI_MASTER_HOST_RUNTIME=codex \
    DISPATCH_STANDING_RULES="$RULES" \
    ORCA_BIN="$T/bin/orca" PATH="$T/bin:$PATH" bash "$H/dispatch" \
      --contract "$T/contract.md" --spec "$spec" --runtime "${RUNTIME:-claude}" --model "${MODEL:-$MODEL_ID}" \
      --tier-policy "$T/policy.json" --parent epic-1 "$@" 2>&1)
  status=$?
}
called() { grep -q -- "$1" "$LOG/orca"; }
cancelled() { called '^orchestration task-update .*--id task-test --status completed --result Cancelled: dispatch failed: '; }
closed() { called '^terminal close --terminal term_new'; }
released() { grep -q '^unclaim tk-auto1' "$LOG/bd"; }
report() { fail "$1: rc=$status out=$out calls=$(tr '\n' ';' < "$LOG/orca") bd=$(tr '\n' ';' < "$LOG/bd")"; }

# A mutant run sets ONLY to its row, so it costs one dispatch.
want() { [ -z "${ONLY:-}" ] || [ "$ONLY" = "$1" ]; }

if want "inject failure"; then
  INJECT_FAILS=1 run inject-failure inject-failure --worktree "path:$T/inject-failure/wt"
  if [ "$status" = 3 ] && cancelled && closed && released \
      && printf '%s\n' "$out" | grep -q '✗ dispatch failed · task task-test cancelled · tracker claim released'; then
    ok "inject failure cancels the task, closes the created pane, releases the claim"
  else report "inject failure"; fi
fi

if want "task-update failure"; then
  INJECT_FAILS=1 UPDATE_FAILS=1 run update-failure update-failure --worktree "path:$T/update-failure/wt"
  if [ "$status" = 3 ] && closed && released \
      && printf '%s\n' "$out" | grep -q 'task task-test could not be cancelled'; then
    ok "a failed task-update is reported and cleanup continues"
  else report "task-update failure"; fi
fi

if want "reused inject failure"; then
  INJECT_FAILS=1 run reused-inject reused-inject --terminal term_new
  if [ "$status" = 3 ] && cancelled && ! closed && released; then
    ok "inject failure on a reused pane cancels and releases, never closes it"
  else report "reused inject failure"; fi
fi

rejected() { # name pane
  want "$1" || return 0
  PANE=$2 run "$1" work --worktree "path:$T/$1/wt"
  if [ "$status" = 5 ] && cancelled && closed && released \
      && printf '%s\n' "$out" | grep -q "delivery FAILED · claude rejected model $MODEL_ID · task task-test cancelled"; then
    ok "$1: rejection cancels, closes, releases, exits 5"
  else report "$1"; fi
}
CLI_LINE="There's an issue with the selected model ($MODEL_ID). It may not exist or you may not have access to it."
rejected one-line "  $CLI_LINE"
rejected wrapped "⏺ There's an issue with the selected model ($MODEL_ID). It
  may not exist or you may not have access to it."
# A marker above the classifier's window is an answered prompt.
rejected scrollback-approval "  Do you want to proceed?
  ❯ 1. Yes
$(printf '⏺ step %s\n' 1 2 3 4 5 6 7 8)
  $CLI_LINE"

# Above the classifier's window the phrase is scrollback: an idle worker quoted it.
if want quoted-above; then
  PANE="⏺ $CLI_LINE
$(printf '⏺ step %s\n' 1 2 3 4 5 6 7)
claude >" run quoted-above work --worktree "path:$T/quoted-above/wt"
  # An idle pane is the unverified-delivery class (exit 5, pane kept), not a rejection.
  if [ "$status" = 5 ] && printf '%s\n' "$out" | grep -q 'delivery-stage-unreadable' \
      && ! called task-update && ! called worker-abandon && ! closed && ! released; then
    ok "quoted-above: no cleanup"
  else report "quoted-above"; fi
fi

if want "reused pane"; then
  PANE=$CLI_LINE run reused work --terminal term_new
  if [ "$status" = 0 ] && ! called task-update && ! released && ! closed; then
    ok "a reused pane keeps its dispatch despite a rejection in scrollback"
  else report "reused pane"; fi
fi

other_runtime() { # runtime model pane
  want "$1" || return 0
  PANE=$3 RUNTIME=$1 MODEL=$2 run "$1" work --worktree "path:$T/$1/wt"
  if [ "$status" = 5 ] && cancelled && closed && released \
      && printf '%s\n' "$out" | grep -q "delivery FAILED · $1 rejected model $2"; then
    ok "$1: rejection cancels, closes, releases, exits 5"
  else report "$1"; fi
}
other_runtime cursor "$MODEL_ID" "Cannot use this model: $MODEL_ID"
other_runtime grok "$MODEL_ID" "Couldn't switch model: unknown model id"

working() { # name spec pane
  want "$1" || return 0
  PANE=$3 run "$1" "$2" --worktree "path:$T/$1/wt"
  if [ "$status" = 0 ] && ! called task-update && ! closed && ! released; then
    ok "$1: no failure"
  else report "$1"; fi
}
working echoed-spec "Report when you see There's an issue with the selected model in a pane" \
  "> Report when you see There's an issue with the selected model
  in a pane"
working prose work "⏺ The model may not exist in this configuration."
working own-words work "⏺ $CLI_LINE
✻ Working… (esc to interrupt)"
# An approval prompt still exits 5 as its own delivery class; only the cleanup is skipped.
waiting() { # name pane
  want "$1" || return 0
  PANE=$2 run "$1" work --worktree "path:$T/$1/wt"
  if [ "$status" = 5 ] && ! called task-update && ! called worker-abandon && ! closed && ! released \
      && printf '%s\n' "$out" | grep -q 'waiting on an approval prompt'; then
    ok "$1: no cleanup"
  else report "$1"; fi
}
waiting approval-prose "⏺ The model may not exist in this configuration.
  Do you want to proceed?
  ❯ 1. Yes"
waiting approval "⏺ $CLI_LINE
  Do you want to proceed?
  ❯ 1. Yes"
FINISHES_LATE=1 working finished-late work "⏺ $CLI_LINE"

line_of() { grep -n -m1 -- "$1" "$LOG/orca" | cut -d: -f1; }
if want fence-order; then
  PANE=$CLI_LINE run fence-order work --worktree "path:$T/fence-order/wt"
  fence=$(line_of '^orchestration worker-abandon --dispatch disp-test$')
  if [ -n "$fence" ] && [ "$fence" -lt "$(line_of '^orchestration task-update ')" ] \
      && [ "$fence" -lt "$(line_of '^terminal close ')" ]; then
    ok "fence-order: the worker is fenced before the task is cancelled and the pane closed"
  else report "fence-order"; fi
fi

if want fence-failure; then
  PANE=$CLI_LINE FENCE_FAILS=1 run fence-failure work --worktree "path:$T/fence-failure/wt"
  if [ "$status" = 5 ] && cancelled && closed && released \
      && printf '%s\n' "$out" | grep -q 'worker could not be fenced · dispatch=disp-test'; then
    ok "fence-failure: a failed fence is reported and cleanup continues"
  else report "fence-failure"; fi
fi

# Test helpers take the markers path from dispatch's own assignment, so a rename reaches them.
own_path=$(grep -lE 'APPROVAL_MARKERS_FILE=(%q|\$\()' "$S"/test-*.sh)
if [ -z "$own_path" ]; then ok "markers-path: no test spells the markers path itself"
else fail "markers-path: $own_path"; fi

# The marker file path is one variable: only its assignment names the file.
if [ "$(grep -v '^[[:space:]]*#' "$DISPATCH" | grep -c 'approval-prompt-markers\.txt')" = 1 ]; then
  ok "the marker file is named once"
else fail "marker path"; fi

# Each row bites: undo one behavior in a copy, rerun this file on it, expect that row to fail.
mutant() { # row sed-expression
  # A row that already fails would make its mutant look like it bites.
  [ -z "${MUTANT:-}" ] && [ "$F" -eq 0 ] || return 0
  sed "$2" "$DISPATCH" > "$T/mutant"
  if cmp -s "$T/mutant" "$DISPATCH"; then fail "mutant for '$1' did not change the source"; return; fi
  if MUTANT=1 ONLY="$1" DISPATCH="$T/mutant" bash "$S/test-dispatch-rejected-model.sh" 2>&1 | grep -q "FAIL: $1"; then
    ok "mutant bites: $1"
  else fail "mutant survived: $1"; fi
}
mutant "inject failure" 's/^ORCA_OPEN_TASK=\$TASK$/:/'
mutant "task-update failure" 's/could not be cancelled/cancelled/'
mutant "reused inject failure" 's/^echo "→ \$TASK .*/CREATED_TERMINAL=$TERMINAL; &/'
mutant one-line 's/^  model_rejection_guard "\$(.*/  :/'
mutant echoed-spec 's/case "\$echoed" in .*esac/return 0/'
mutant quoted-above 's/"$2" | tail -n "\$PANE_TAIL_LINES")$/"$2")/'
mutant wrapped 's/"$2" | tail -n "\$PANE_TAIL_LINES")$/"$2" | tail -n 1)/'
mutant prose 's/^  markers=$(model_rejection_markers "$1")$/  markers="may not exist"/'
mutant approval '/grep -Eiq -f <(grep -vE/d'
mutant scrollback-approval 's/| tail -n "\$PANE_TAIL_LINES" | grep -Eiq -f </| grep -Eiq -f </'
mutant finished-late 's/"${status:-$DISPATCH_STATUS}"/"$DISPATCH_STATUS"/'
mutant fence-order 's/orchestration worker-abandon --dispatch "$DISP"/orchestration noop/'
mutant fence-failure 's/^    || echo "⚠ worker could not be fenced.*/    || true/'
mutant own-words '/grep -Eiq "\$WORKING_MARKERS" || return 0$/d'
mutant "reused pane" 's/^if \[ -n "\${OWNED_TERMINAL:-}" \] \&\& /if /'
mutant cursor '/^# model-rejected/d;s/model_rejection_markers "\$1")/model_rejection_markers claude)/'
mutant "marker path" 's|"\$APPROVAL_MARKERS_FILE" 2>/dev/null \| paste|"$SCRIPTS_DIR/approval-prompt-markers.txt" 2>/dev/null \| paste|'

[ "$F" -eq 0 ] && echo "test-dispatch-rejected-model: OK" || { echo "test-dispatch-rejected-model: FAILED" >&2; exit 1; }
