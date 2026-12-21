#!/bin/bash
# dispatch refuses a model the runtime does not offer, but only on an
# authoritative list, and before any task or pane (card mgm-uba8). A new file
# because test-dispatch-runtime.sh is past the 1,000-line rule.
#
# Extracts the real gate functions from dispatch by exact-line awk range (the
# convention test-dispatch-runtime.sh uses) and runs them against a fake
# `orca agent models` and fake host CLIs. Every run starts from an empty state
# directory and a cache path inside the test work dir, so nothing leaks between
# cases or in from the machine running the test.
set -u

dispatch=$(cd "$(dirname "$0")" && pwd)/dispatch
dispatch=${1:-$dispatch}
facts_helper=$(dirname "$dispatch")/lib/model_facts.py
policy=$(cd "$(dirname "$dispatch")/.." && pwd)/model-tier-policy.json

extract() { awk -v start="$1" '$0==start{f=1} f{print} f&&$0=="}"{exit}' "$dispatch"; }
vendor_fn=$(extract 'model_vendor() {')
multivendor_fns=$(awk '$0=="MULTI_VENDOR_HOSTS=\"cursor\""{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
facts_fn=$(extract 'run_model_facts() {')
load_fn=$(extract 'load_offered_models() {')
serves_fn=$(extract 'runtime_serves_vendor() {')
mark_fn=$(extract 'mark_model_needs_measurement() {')
refuse_fn=$(extract 'refuse_unoffered_model() {')
capability_fn=$(extract 'check_host_model_capability() {')
orca_fn=$(extract 'check_orca_model_offer() {')
offered_vars=$(grep -x -e 'OFFERED_SOURCE=none' -e 'OFFERED_IDS=""' "$dispatch")
gate_block=$(awk '$0=="load_offered_models \"$RUNTIME\""{f=1} f{print} f&&$0=="fi"{exit}' "$dispatch")
for part in "$vendor_fn" "$multivendor_fns" "$facts_fn" "$load_fn" "$serves_fn" "$mark_fn" "$refuse_fn" \
  "$capability_fn" "$orca_fn" "$offered_vars" "$gate_block"; do
  [ -n "$part" ] || { echo "FAIL: could not extract a gate function from dispatch" >&2; exit 1; }
done

work="${TMPDIR:-/tmp}/mogui-dispatch-unoffered-test.$$"
mkdir -p "$work/bin"
trap 'rm -rf "${work:?}"' EXIT

# Fake orca: `agent models` answers from $FAKE_ORCA_MODELS (unset = unreachable,
# FAKE_ORCA_EMPTY=1 = reachable with no models); every call is logged.
cat > "$work/bin/orca" <<'BIN'
#!/bin/bash
echo "$*" >> "$FAKE_ORCA_LOG"
if [ "$1 $2" = "agent models" ] && { [ -n "${FAKE_ORCA_MODELS:-}" ] || [ "${FAKE_ORCA_EMPTY:-}" = 1 ]; }; then
  printf '{"result":{"models":['
  sep=""
  for m in ${FAKE_ORCA_MODELS:-}; do printf '%s{"id":"%s"}' "$sep" "$m"; sep=","; done
  printf ']}}\n'
  exit 0
fi
exit 1
BIN
chmod +x "$work/bin/orca"

# run_gate <runtime> <model> [gate block] [capability fn] [orca fn]: sets out and status.
# Inputs by environment: FAKE_ORCA_MODELS, FAKE_ORCA_EMPTY, FAKE_CURSOR_MODELS, FAKE_AGY_MODELS, KEEP_STATE.
run_gate() {
  local runtime="$1" model="$2" block="${3:-$gate_block}" capability="${4:-$capability_fn}" orca_check="${5:-$orca_fn}"
  : > "$work/orca.log"
  [ "${KEEP_STATE:-0}" = 1 ] || rm -rf "$work/state"
  mkdir -p "$work/state"
  # Shadow any real host CLI on this machine; an empty list means unavailable.
  printf '#!/bin/bash\n[ "$1" = models ] || exit 1\nfor m in %s; do echo "$m - Vendor"; done\n' "${FAKE_CURSOR_MODELS:-}" > "$work/bin/cursor-agent"
  printf '#!/bin/bash\n[ "$1" = models ] || exit 1\nfor m in %s; do echo "$m  Gemini model"; done\n' "${FAKE_AGY_MODELS:-}" > "$work/bin/agy"
  chmod +x "$work/bin/cursor-agent" "$work/bin/agy"
  {
    echo 'set -u'
    printf '%s\n' "$multivendor_fns" "$facts_fn" "$load_fn" "$serves_fn" "$mark_fn" "$refuse_fn" "$capability" "$orca_check" "$vendor_fn" "$offered_vars"
    echo "MODEL_FACTS_HELPER=$facts_helper"
    echo "POLICY=${POLICY_OVERRIDE:-$policy}"
    echo "MODEL_CLASSES=$work/no-classes.json"
    echo "STATE_DIR=$work/state"
    echo "RUNTIME=$runtime"
    echo "MODEL=$model"
    echo 'MODEL_VENDOR=$(model_vendor "$MODEL")'
    echo 'MODEL_NEEDS_MEASUREMENT=0'
    echo 'MODEL_WARNING_REASON=""'
    echo 'exec 9>&2'
    printf '%s\n' "$block"
    echo 'echo "PASSED measurement=$MODEL_NEEDS_MEASUREMENT reason=$MODEL_WARNING_REASON source=$OFFERED_SOURCE"'
  } > "$work/run.sh"
  out=$(PATH="$work/bin:$PATH" MOGUI_ORCA_BIN="$work/bin/orca" MOGUI_MODEL_FACTS_CACHE="$work/state/model-facts.json" \
    FAKE_ORCA_LOG="$work/orca.log" FAKE_ORCA_MODELS="${FAKE_ORCA_MODELS:-}" FAKE_ORCA_EMPTY="${FAKE_ORCA_EMPTY:-}" \
    bash "$work/run.sh" 2>&1)
  status=$?
}

fail() { echo "FAIL: $1" >&2; printf '%s\n' "$out" | cut -c1-400 >&2; exit 1; }
expect_refused() {
  [ "$status" -eq 2 ] || fail "$1: expected exit 2, got $status"
  printf '%s\n' "$out" | grep -qF -- "runtime=$2 does not offer model=$3" || fail "$1: message lacks runtime and model"
  printf '%s\n' "$out" | grep -qF -- "offered: $4" || fail "$1: message lacks the offered models"
  printf '%s\n' "$out" | grep -q '^PASSED' && fail "$1: gate fell through after refusing"
  ! grep -q 'task-create' "$work/orca.log" || fail "$1: a task was created"
  echo "ok   : $1"
}
expect_passed() {  # <name> <measurement 0|1>
  { [ "$status" -eq 0 ] && printf '%s\n' "$out" | grep -q "^PASSED measurement=$2 "; } || fail "$1: expected a pass with measurement=$2"
  echo "ok   : $1"
}
clear_env() { unset POLICY_OVERRIDE FAKE_ORCA_MODELS FAKE_ORCA_EMPTY FAKE_CURSOR_MODELS FAKE_AGY_MODELS KEEP_STATE; }

# 1. Host list first: cursor with a claude model its own list lacks is refused.
clear_env; FAKE_CURSOR_MODELS="gpt-5.3-codex composer-2.5" run_gate cursor claude-haiku-4-5-20251001
expect_refused "cursor refuses a claude model its host list lacks" cursor claude-haiku-4-5-20251001 "gpt-5.3-codex composer-2.5"

# 2. Orca list live and non-empty, no literal id in the policy: refused.
clear_env; FAKE_ORCA_MODELS="claude-sonnet-5-5 claude-opus-5-5" run_gate claude claude-sonnet-5-5-high
expect_refused "claude refuses an id absent from a live list and the policy" claude claude-sonnet-5-5-high "claude-sonnet-5-5 claude-opus-5-5"

# 3. The tier policy's own codex model passes against a live list that lacks it
#    (measured 17:43 KST 2026-12-21: the codex list held only the luna models).
clear_env; FAKE_ORCA_MODELS="gpt-6-luna gpt-5.6-luna" run_gate codex gpt-6.1-sol
expect_passed "codex gpt-6.1-sol passes though the live list omits it" 0
clear_env; FAKE_ORCA_MODELS="gpt-6-luna gpt-5.6-luna" run_gate codex gpt-5.5
expect_passed "codex gpt-5.5 passes though the live list omits it" 0

# 4. A model in the live list, or in the host list, passes unmarked.
clear_env; FAKE_ORCA_MODELS="claude-sonnet-5-5 claude-opus-5-5" run_gate claude claude-sonnet-5-5
expect_passed "claude with a listed model passes" 0
clear_env; FAKE_CURSOR_MODELS="gpt-5.3-codex" run_gate cursor gpt-5.3-codex
expect_passed "cursor with a listed model passes" 0

# 5. Unmeasured lists warn and proceed with the measurement mark: none, empty, stale cache.
clear_env; run_gate codex claude-opus-5
expect_passed "no list: a cross-vendor model warns and proceeds" 1
clear_env; FAKE_ORCA_EMPTY=1 run_gate claude claude-sonnet-5-5-high
expect_passed "empty list warns and proceeds" 1
clear_env; FAKE_ORCA_MODELS="claude-opus-5-5" run_gate claude claude-opus-5-5          # primes the cache
clear_env; KEEP_STATE=1 run_gate claude claude-sonnet-5-5-high                          # orca now unreachable
expect_passed "a cached list is unmeasured and warns and proceeds" 1
printf '%s\n' "$out" | grep -q 'source=cache' || fail "stale-cache case did not read the cache"
clear_env; run_gate cursor claude-haiku-4-5-20251001
expect_passed "unreadable cursor list warns and proceeds" 1

# 5b. Aliases and suffixed ids that Orca's plain-id list does not hold are not refused.
for alias in default sonnet opus haiku fable 'claude-opus-5-5[1m]' claude-opus-5-5-20260101 'claude-opus-5-5-20260101[1m]'; do
  clear_env; FAKE_ORCA_MODELS="claude-opus-5-5 claude-sonnet-5-5" run_gate claude "$alias"
  expect_passed "claude $alias is not refused against a live plain-id list" 0
done
clear_env; FAKE_ORCA_MODELS="claude-opus-5-5 claude-sonnet-5-5" run_gate claude claude-sonnet-5-5-high
expect_refused "claude-sonnet-5-5-high is still refused" claude claude-sonnet-5-5-high "claude-opus-5-5 claude-sonnet-5-5"

# 5c. Matching ignores case for host lists and Orca lists alike.
clear_env; FAKE_CURSOR_MODELS="gpt-5.3-codex" run_gate cursor GPT-5.3-Codex
expect_passed "host-list matching ignores case" 0
clear_env; FAKE_ORCA_MODELS="claude-opus-5-5" run_gate claude Claude-Opus-5-5
expect_passed "Orca-list matching ignores case" 0

# 5d. A policy file that cannot be read says so; it never claims the runtime does not offer the model.
printf 'not json\n' > "$work/broken-policy.json"
clear_env; POLICY_OVERRIDE="$work/broken-policy.json" FAKE_ORCA_MODELS="gpt-6-luna" run_gate codex gpt-6.1-sol
expect_passed "an unreadable policy warns and proceeds" 1
printf '%s\n' "$out" | grep -q 'tier policy could not be read' || fail "unreadable policy: message does not say the policy could not be read"
printf '%s\n' "$out" | grep -q 'does not offer' && fail "unreadable policy: message claims the runtime does not offer the model"
printf '{"tiers": ["gpt-6.1-sol"]}\n' > "$work/malformed-policy.json"
clear_env; POLICY_OVERRIDE="$work/malformed-policy.json" FAKE_ORCA_MODELS="gpt-6-luna" run_gate codex gpt-6.1-sol
expect_passed "a malformed policy structure warns and proceeds" 1
printf '%s\n' "$out" | grep -q 'tier policy could not be read' || fail "malformed policy: message does not say the policy could not be read"
printf '%s\n' "$out" | grep -q 'does not offer' && fail "malformed policy: message claims the runtime does not offer the model"
MOGUI_MODEL_POLICY="$work/malformed-policy.json" MOGUI_MODEL_CLASSES="$work/no-classes.json" python3 "$facts_helper" listed gpt-6.1-sol 2>/dev/null
[ "$?" -eq 2 ] || fail "listed should exit 2 on a malformed policy structure"

# 6. openclaude: a claude model is refused against its live deepseek list; its own model passes.
clear_env; FAKE_ORCA_MODELS="deepseek-v41-flash-1017" run_gate openclaude claude-haiku-4-5-20251001
expect_refused "openclaude refuses a claude model" openclaude claude-haiku-4-5-20251001 "deepseek-v41-flash-1017"
clear_env; FAKE_ORCA_MODELS="deepseek-v41-flash-1017" run_gate openclaude deepseek-v41-flash-1017
expect_passed "openclaude accepts its own model" 0

# 7. An id outside the known vendor prefixes is checked against the live list too.
clear_env; FAKE_ORCA_MODELS="claude-sonnet-5-5" run_gate claude mystery-model-9
expect_refused "an unknown-vendor id is refused against a live list" claude mystery-model-9 "claude-sonnet-5-5"

# 8. agy: its own list decides before Orca's, so a host-offered id missing from Orca's list passes.
clear_env; FAKE_AGY_MODELS="gemini-3.1-pro" FAKE_ORCA_MODELS="gemini-3-flash" run_gate agy gemini-3.1-pro
expect_passed "agy host list is checked before Orca's list" 0

# 9. The list is read once per dispatch.
clear_env; FAKE_ORCA_MODELS="claude-sonnet-5-5" run_gate claude claude-sonnet-5-5
[ "$(grep -c '^agent models' "$work/orca.log")" -eq 1 ] || fail "orca agent models was called more than once"
echo "ok   : orca agent models is called once per dispatch"

# 10. The refusal sits above the first task-create call in dispatch.
refusal_line=$(grep -n '^  check_orca_model_offer "\$RUNTIME"' "$dispatch" | head -1 | cut -d: -f1)
task_line=$(grep -n 'orca orchestration task-create' "$dispatch" | head -1 | cut -d: -f1)
{ [ -n "$refusal_line" ] && [ -n "$task_line" ] && [ "$refusal_line" -lt "$task_line" ]; } \
  || { echo "FAIL: the gate (line ${refusal_line:-?}) is not above the first task-create (line ${task_line:-?})" >&2; exit 1; }
echo "ok   : the gate runs before the first task-create call"

# 11. model_facts.py: offered prints its source, listed reads literal ids only, usage names both.
FAKE_ORCA_MODELS="claude-opus-5-5" MOGUI_ORCA_BIN="$work/bin/orca" FAKE_ORCA_LOG="$work/orca.log" MOGUI_MODEL_POLICY="$policy" \
  MOGUI_MODEL_CLASSES="$work/no-classes.json" MOGUI_MODEL_FACTS_CACHE="$work/facts11.json" \
  python3 "$facts_helper" offered claude > "$work/offered.out" 2>/dev/null
{ [ "$(sed -n 1p "$work/offered.out")" = "source=live" ] && [ "$(sed -n 2p "$work/offered.out")" = "claude-opus-5-5" ]; } || fail "offered did not print the source line then the ids"
MOGUI_MODEL_POLICY="$policy" MOGUI_MODEL_CLASSES="$work/no-classes.json" python3 "$facts_helper" listed gpt-6.1-sol || fail "listed missed a literal policy id"
MOGUI_MODEL_POLICY="$policy" MOGUI_MODEL_CLASSES="$work/no-classes.json" python3 "$facts_helper" listed claude-sonnet-5-5-high && fail "listed accepted a non-literal id"
python3 "$facts_helper" 2>&1 | grep -q 'offered <runtime>' || fail "usage text omits offered"
echo "ok   : model_facts.py offered prints its source; listed reads literal ids; usage names offered"

# 12. Failability: each mutant restores a former behaviour and the matching case then differs.
mutant_live=${orca_fn/'[ "$OFFERED_SOURCE" != live ] || '/}
[ "$mutant_live" != "$orca_fn" ] || { echo "FAIL: live-source mutant did not change the source" >&2; exit 1; }
clear_env; FAKE_ORCA_MODELS="claude-opus-5-5" run_gate claude claude-opus-5-5
clear_env; KEEP_STATE=1 run_gate claude claude-sonnet-5-5-high "$gate_block" "$capability_fn" "$mutant_live"
[ "$status" -eq 2 ] || { echo "FAIL: failability: refusing on a cached list should break the stale-cache case" >&2; exit 1; }
mutant_policy=${orca_fn/'if runtime_serves_vendor "$runtime" "$vendor_name"; then'/'if false; then'}
[ "$mutant_policy" != "$orca_fn" ] || { echo "FAIL: policy mutant did not change the source" >&2; exit 1; }
clear_env; FAKE_ORCA_MODELS="gpt-6-luna" run_gate codex gpt-6.1-sol "$gate_block" "$capability_fn" "$mutant_policy"
[ "$status" -eq 2 ] || { echo "FAIL: failability: dropping the policy exemption should break the codex case" >&2; exit 1; }
mutant_alias=${orca_fn/'default|sonnet|opus|haiku|fable) return 0;;'/'__none__) return 0;;'}
[ "$mutant_alias" != "$orca_fn" ] || { echo "FAIL: alias mutant did not change the source" >&2; exit 1; }
clear_env; FAKE_ORCA_MODELS="claude-opus-5-5" run_gate claude sonnet "$gate_block" "$capability_fn" "$mutant_alias"
[ "$status" -eq 2 ] || { echo "FAIL: failability: dropping the alias exemption should break the alias case" >&2; exit 1; }
mutant_suffix=${orca_fn/'-[0-9]{8}$'/'@@'}
[ "$mutant_suffix" != "$orca_fn" ] || { echo "FAIL: suffix mutant did not change the source" >&2; exit 1; }
clear_env; FAKE_ORCA_MODELS="claude-opus-5-5" run_gate claude claude-opus-5-5-20260101 "$gate_block" "$capability_fn" "$mutant_suffix"
[ "$status" -eq 2 ] || { echo "FAIL: failability: not stripping the date should break the dated case" >&2; printf "%s\n" "$out" | cut -c1-300 >&2; exit 1; }
mutant_cap=$(printf '%s\n' "$capability_fn" | sed 's|    refuse_unoffered_model .*|    mark_model_needs_measurement "$runtime does not offer model=$model"|')
[ "$mutant_cap" != "$capability_fn" ] || { echo "FAIL: capability mutant did not change the source" >&2; exit 1; }
clear_env; FAKE_CURSOR_MODELS="gpt-5.3-codex" run_gate cursor claude-haiku-4-5-20251001 "$gate_block" "$mutant_cap"
[ "$status" -ne 2 ] || { echo "FAIL: failability: warn-and-proceed should break the cursor case" >&2; exit 1; }
echo "ok   : failability: each restored behaviour breaks its case"

# 13. Optional acceptance against the real lists (MOGUI_UNOFFERED_REAL_LISTS=1): the gate must
#     not refuse the tier policy's own models, nor the tier-derived default, for any installed
#     runtime. Uses the real `orca agent models` and the real host CLIs.
if [ "${MOGUI_UNOFFERED_REAL_LISTS:-0}" = 1 ]; then
  default_fn=$(extract 'default_model_for_runtime() {')
  [ -n "$default_fn" ] || { echo "FAIL: could not extract default_model_for_runtime" >&2; exit 1; }
  real_rc=0
  for rt in claude codex cursor grok gemini agy opencode openclaude; do
    command -v "$rt" >/dev/null 2>&1 || { [ "$rt" = cursor ] && command -v cursor-agent >/dev/null 2>&1; } || { echo "skip : $rt not installed"; continue; }
    derived=$(bash -c "POLICY='$policy'; $default_fn; default_model_for_runtime $rt" 2>/dev/null)
    derived=${derived%% *}
    # No tier-derived model for a host with no vendor of its own (cursor): dispatch keeps its built-in default.
    [ -n "$derived" ] || derived=$(sed -n "s/^MODEL=//p" "$dispatch" | head -1)
    models="$derived $(jq -r '.tiers | to_entries[] | .value[]' "$policy" | tr '\n' ' ')"
    for m in $models; do
      v=$(bash -c "$vendor_fn; model_vendor '$m'")
      case "$rt:$v" in
        agy:gemini|gemini:gemini|claude:claude|codex:codex|grok:grok|openclaude:deepseek) ;;
        *) [ "$m" = "$derived" ] || continue;;
      esac
      {
        echo 'set -u'
        printf '%s\n' "$multivendor_fns" "$facts_fn" "$load_fn" "$serves_fn" "$mark_fn" "$refuse_fn" "$capability_fn" "$orca_fn" "$vendor_fn" "$offered_vars"
        echo "MODEL_FACTS_HELPER=$facts_helper; POLICY=$policy; MODEL_CLASSES=$work/no-classes.json; STATE_DIR=$work/state-real"
        echo "RUNTIME=$rt; MODEL=$m; MODEL_VENDOR=$v; MODEL_NEEDS_MEASUREMENT=0; MODEL_WARNING_REASON=''; exec 9>&2"
        printf '%s\n' "$gate_block"
        echo 'echo "PASSED measurement=$MODEL_NEEDS_MEASUREMENT source=$OFFERED_SOURCE"'
      } > "$work/real.sh"
      mkdir -p "$work/state-real"
      real_out=$(bash "$work/real.sh" 2>&1); real_status=$?
      printf 'real : runtime=%-10s model=%-28s exit=%s %s\n' "$rt" "$m" "$real_status" "$(printf '%s\n' "$real_out" | tail -1 | cut -c1-90)"
      # Two refusals are correct today: agy does not list its tier-derived gemini-3.6-flash and cursor
      # names `auto` as its default. Card mgm-f23y fixes those defaults; any other refusal fails the mode.
      case "$rt:$m" in
        agy:gemini-3.6-flash|cursor:claude-haiku-4-5-20251001)
          if [ "$real_status" -eq 2 ]; then echo "       expected refusal (card mgm-f23y)"; else real_rc=1; echo "       FAIL: expected refusal did not happen"; fi;;
        *) [ "$real_status" -eq 0 ] || real_rc=1;;
      esac
    done
  done
  [ "$real_rc" -eq 0 ] || { echo "FAIL: the gate refused a model other than the expected mgm-f23y refusals, or an expected refusal stopped happening" >&2; exit 1; }
  echo "ok   : only the expected mgm-f23y refusals happen against the real lists"
fi
