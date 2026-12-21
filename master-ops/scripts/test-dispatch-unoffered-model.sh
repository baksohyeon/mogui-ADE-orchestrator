#!/bin/bash
# dispatch refuses a model the runtime does not offer, before any task or pane
# (card mgm-uba8). A new file because test-dispatch-runtime.sh is past the
# 1,000-line rule. Extracts the real gate functions from dispatch by exact-line
# awk range (the convention test-dispatch-runtime.sh uses), runs them against a
# fake `orca agent models` / `cursor-agent models`, and checks the refusal sits
# above the first task-create call in the dispatch source.
set -u

dispatch=$(cd "$(dirname "$0")" && pwd)/dispatch
dispatch=${1:-$dispatch}
facts_helper=$(dirname "$dispatch")/lib/model_facts.py
policy=$(cd "$(dirname "$dispatch")/.." && pwd)/model-tier-policy.json

extract() { awk -v start="$1" '$0==start{f=1} f{print} f&&$0=="}"{exit}' "$dispatch"; }
vendor_fn=$(extract 'model_vendor() {')
multivendor_fns=$(awk '$0=="MULTI_VENDOR_HOSTS=\"cursor\""{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
accepts_fn=$(extract 'runtime_accepts_vendor() {')
mark_fn=$(extract 'mark_model_needs_measurement() {')
refuse_fn=$(extract 'refuse_unoffered_model() {')
capability_fn=$(extract 'check_host_model_capability() {')
offered_fn=$(extract 'offered_models_text() {')
if_block=$(awk '$0=="if is_multi_vendor_host \"$RUNTIME\"; then"{f=1} f{print} f&&$0=="fi"{exit}' "$dispatch")
for part in "$vendor_fn" "$multivendor_fns" "$accepts_fn" "$mark_fn" "$refuse_fn" "$capability_fn" "$offered_fn" "$if_block"; do
  [ -n "$part" ] || { echo "FAIL: could not extract a gate function from dispatch" >&2; exit 1; }
done

work="${TMPDIR:-/tmp}/mogui-dispatch-unoffered-test.$$"
mkdir -p "$work/bin"
trap 'rm -rf "${work:?}"' EXIT

# Fake orca: `agent models` answers from $FAKE_ORCA_MODELS (absent = unreachable);
# every call is logged so a test can prove no task-create happened.
cat > "$work/bin/orca" <<'BIN'
#!/bin/bash
echo "$*" >> "$FAKE_ORCA_LOG"
if [ "$1 $2" = "agent models" ] && [ -n "${FAKE_ORCA_MODELS:-}" ]; then
  printf '{"result":{"models":['
  sep=""
  for m in $FAKE_ORCA_MODELS; do printf '%s{"id":"%s"}' "$sep" "$m"; sep=","; done
  printf ']}}\n'
  exit 0
fi
exit 1
BIN
chmod +x "$work/bin/orca"

# run_gate <runtime> <model> [branch override]: prints the gate's own output and
# sets status. Settings: FAKE_ORCA_MODELS, FAKE_CURSOR_MODELS.
run_gate() {
  local runtime="$1" model="$2" branch="${3:-$if_block}" capability="${4:-$capability_fn}"
  : > "$work/orca.log"
  # Always shadow a real cursor-agent on this machine; an empty list is "unavailable".
  printf '#!/bin/bash\n[ "$1" = models ] || exit 1\nfor m in %s; do echo "$m - Vendor"; done\n' "${FAKE_CURSOR_MODELS:-}" > "$work/bin/cursor-agent"
  chmod +x "$work/bin/cursor-agent"
  {
    echo 'set -u'
    printf '%s\n' "$multivendor_fns" "$accepts_fn" "$mark_fn" "$refuse_fn" "$capability" "$offered_fn" "$vendor_fn"
    echo "MODEL_FACTS_HELPER=$facts_helper"
    echo "POLICY=$policy"
    echo "MODEL_CLASSES=$work/no-classes.json"
    echo "STATE_DIR=$work/state"
    echo "RUNTIME=$runtime"
    echo "MODEL=$model"
    echo 'MODEL_VENDOR=$(model_vendor "$MODEL")'
    echo 'MODEL_NEEDS_MEASUREMENT=0'
    echo 'MODEL_WARNING_REASON=""'
    echo 'exec 9>&2'
    printf '%s\n' "$branch"
    echo 'echo "PASSED measurement=$MODEL_NEEDS_MEASUREMENT reason=$MODEL_WARNING_REASON"'
  } > "$work/run.sh"
  mkdir -p "$work/state"
  out=$(PATH="$work/bin:$PATH" MOGUI_ORCA_BIN="$work/bin/orca" FAKE_ORCA_LOG="$work/orca.log" \
    FAKE_ORCA_MODELS="${FAKE_ORCA_MODELS:-}" bash "$work/run.sh" 2>&1)
  status=$?
}

fail() { echo "FAIL: $1" >&2; printf '%s\n' "$out" >&2; exit 1; }
expect_refused() {
  [ "$status" -eq 2 ] || fail "$1: expected exit 2, got $status"
  printf '%s\n' "$out" | grep -qF -- "runtime=$2 does not offer model=$3" || fail "$1: message lacks runtime and model"
  printf '%s\n' "$out" | grep -qF -- "offered: $4" || fail "$1: message lacks the offered models"
  printf '%s\n' "$out" | grep -q '^PASSED' && fail "$1: gate fell through after refusing"
  ! grep -q 'task-create' "$work/orca.log" || fail "$1: a task was created"
  echo "ok   : $1"
}

# 1. cursor with a claude model its own list does not carry is refused.
FAKE_ORCA_MODELS="" FAKE_CURSOR_MODELS="gpt-5.3-codex composer-2.5" run_gate cursor claude-haiku-4-5-20251001
expect_refused "cursor refuses a claude model it does not offer" cursor claude-haiku-4-5-20251001 "gpt-5.3-codex composer-2.5"

# 2. claude with an unknown claude id is refused, naming what orca offers.
FAKE_ORCA_MODELS="claude-sonnet-5-5 claude-opus-5-5" FAKE_CURSOR_MODELS="" run_gate claude claude-sonnet-5-5-high
expect_refused "claude refuses an id absent from orca agent models" claude claude-sonnet-5-5-high "claude-sonnet-5-5 claude-opus-5-5"

# 3. A known pair passes, for the host list and the orca list.
FAKE_ORCA_MODELS="" FAKE_CURSOR_MODELS="gpt-5.3-codex composer-2.5" run_gate cursor gpt-5.3-codex
{ [ "$status" -eq 0 ] && printf '%s\n' "$out" | grep -q '^PASSED measurement=0'; } || fail "cursor with an offered model should pass unmarked"
FAKE_ORCA_MODELS="claude-sonnet-5-5 claude-opus-5-5" FAKE_CURSOR_MODELS="" run_gate claude claude-sonnet-5-5
{ [ "$status" -eq 0 ] && printf '%s\n' "$out" | grep -q '^PASSED measurement=0'; } || fail "claude with an offered model should pass unmarked"
echo "ok   : an offered model passes"

# 4. An offered list that cannot be measured keeps the warning and proceeds.
FAKE_ORCA_MODELS="" FAKE_CURSOR_MODELS="" run_gate cursor claude-haiku-4-5-20251001
{ [ "$status" -eq 0 ] && printf '%s\n' "$out" | grep -q '^PASSED measurement=1 reason=host model list unavailable for cursor'; } \
  || fail "an unavailable cursor list should warn and proceed"
FAKE_ORCA_MODELS="" FAKE_CURSOR_MODELS="" run_gate claude claude-sonnet-5-5
{ [ "$status" -eq 0 ] && printf '%s\n' "$out" | grep -q '^PASSED'; } || fail "claude with the orca list unreachable and a matching vendor should proceed"
echo "ok   : an unmeasurable list keeps the warning and proceeds"

# 5. With no list, the vendor map still refuses a cross-vendor model and says why.
FAKE_ORCA_MODELS="" FAKE_CURSOR_MODELS="" run_gate codex claude-opus-5
expect_refused "vendor map refuses a cross-vendor model when no list exists" codex claude-opus-5 "(model list unavailable; vendor map rejects vendor=claude)"

# 6. The refusal sits above the first task-create call in dispatch.
refusal_line=$(grep -n '^  refuse_unoffered_model "\$RUNTIME"' "$dispatch" | head -1 | cut -d: -f1)
task_line=$(grep -n 'orca orchestration task-create' "$dispatch" | head -1 | cut -d: -f1)
{ [ -n "$refusal_line" ] && [ -n "$task_line" ] && [ "$refusal_line" -lt "$task_line" ]; } \
  || { echo "FAIL: refusal (line ${refusal_line:-?}) is not above the first task-create (line ${task_line:-?})" >&2; exit 1; }
echo "ok   : the refusal runs before the first task-create call"

# 7. Failability: restoring the old warn-and-proceed makes the refusal cases fail.
mutant_if=${if_block/'refuse_unoffered_model "$RUNTIME" "$MODEL" "$(offered_models_text "$RUNTIME" "$MODEL_VENDOR")"'/'mark_model_needs_measurement "runtime=$RUNTIME does not accept vendor=$MODEL_VENDOR for model=$MODEL"'}
[ "$mutant_if" != "$if_block" ] || { echo "FAIL: vendor-branch mutant did not change the source" >&2; exit 1; }
FAKE_ORCA_MODELS="claude-sonnet-5-5" FAKE_CURSOR_MODELS="" run_gate codex claude-opus-5 "$mutant_if"
[ "$status" -ne 2 ] || { echo "FAIL: failability: warn-and-proceed mutant still refuses" >&2; exit 1; }
mutant_cap=$(printf '%s\n' "$capability_fn" | sed 's|    refuse_unoffered_model .*|    mark_model_needs_measurement "$runtime does not offer model=$model"|')
[ "$mutant_cap" != "$capability_fn" ] || { echo "FAIL: capability mutant did not change the source" >&2; exit 1; }
FAKE_ORCA_MODELS="" FAKE_CURSOR_MODELS="gpt-5.3-codex" run_gate cursor claude-haiku-4-5-20251001 "$if_block" "$mutant_cap"
[ "$status" -ne 2 ] || { echo "FAIL: failability: capability mutant still refuses" >&2; exit 1; }
echo "ok   : failability: restoring warn-and-proceed stops the refusals"
