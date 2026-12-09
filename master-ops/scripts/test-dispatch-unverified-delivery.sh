#!/usr/bin/env bash
# Rows for the unverified-delivery branch of scripts/dispatch.
#
# Measured 2026-12-08 on a peer installation: a claude dispatch registered its task and
# opened the pane but never injected the prompt; the wrapper printed class=unknown, a
# "delivery UNVERIFIED" warning and exited 0. The step-6 delivery block now asks Orca for
# the worker's activity when the class is unknown: no turn shown fails closed with a reason
# code and is never re-injected (a first prompt that lands late would arrive twice); an
# unreadable activity fails too; a started turn keeps the warning and exit 0.
#
# Runs the extracted step-6 block against scripts/fixtures/fake-orca-delivery (ORCA_BIN),
# with a guard `orca` on PATH so a row that reaches the real orca fails. Each row is then
# run against a mutant that removes its branch, and must fail there.
set -u

DISPATCH="$(cd "$(dirname "$0")" && pwd)/dispatch"
FAKE_ORCA="$(cd "$(dirname "$0")" && pwd)/fixtures/fake-orca-delivery"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" MOGUI_STATE_DIR="$WORK/home/state"
mkdir -p "$HOME" "$MOGUI_STATE_DIR" "$WORK/bin" "$WORK/state"
FAILED=0

fail() { echo "  FAIL: $*"; FAILED=1; }
ok()   { echo "  ok:   $*"; }

# The guard orca: reached only when a row escapes ORCA_BIN.
printf '#!/bin/sh\necho REAL >> "%s/real-orca-called"\nexit 1\n' "$WORK" > "$WORK/bin/orca"
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/sleep"
chmod +x "$WORK/bin/orca" "$WORK/bin/sleep" "$FAKE_ORCA"

extract_fn() { awk -v h="$1() {" '$0==h{f=1} f{print} f&&$0=="}"{exit}' "$DISPATCH"; }

FNS=""
for name in orca_json_read pane_classify_text pane_classification delivery_result \
    orca_turn_stage orca_worker_activity resolve_unknown_delivery; do
  fn=$(extract_fn "$name")
  [ -n "$fn" ] || { echo "FAIL: could not extract $name" >&2; exit 1; }
  FNS="$FNS$fn"$'\n'
done
MARKERS=$(grep -E '^(LIMIT_MARKERS|HOOK_TRUST_MARKERS|PREPARED_PROMPT_MARKERS|PREPARED_UNICODE_PROMPT_MARKERS|WORKING_MARKERS|ORCA_TURN_POLLS|UNVERIFIED_NO_TURN|UNVERIFIED_STAGE_UNREADABLE)=' "$DISPATCH")
BLOCK=$(sed -n '/^# 6\. delivery check/,$p' "$DISPATCH")
[ -n "$BLOCK" ] || { echo "FAIL: could not extract the step-6 block" >&2; exit 1; }

# run_row <functions-text> <activity-seq>; sets OUT and STATUS. The script makes the one
# step-4 dispatch call itself, then runs the delivery block; worker-show is polled five
# times by the turn-signal check before the unknown branch reads the activity.
run_row() {
  rm -f "$WORK/state/worker-show-count" "$WORK/calls" "$WORK/real-orca-called"
  : > "$WORK/calls"
  {
    echo 'set -u'
    printf 'SCRIPTS_DIR=%q\n' "$(dirname "$DISPATCH")"
    printf 'export ORCA_BIN=%q FAKE_CALLS=%q FAKE_STATE_DIR=%q FAKE_ACTIVITY_SEQ=%q FAKE_RETRY_JSON=%q FAKE_PANE=%q\n' \
      "$FAKE_ORCA" "$WORK/calls" "$WORK/state" "$2" '{"ok":true,"result":{"dispatch":{"id":"ctx_fake"},"prompt":{"stages":["input_accepted"],"observation":"unsupported"}}}' "❯ "
    printf '%s\n' "$MARKERS" "$1"
    # The template still has bare orca calls in the earlier delivery probes.
    # Route those through the fixture while the PATH guard catches subprocess leaks.
    echo 'orca() { "$ORCA_BIN" "$@"; }'
    echo 'DISPATCH_FROM_ARGS=()'
    echo 'record_dispatch_launched() { echo "FIRELOG outcome=$1 reason=$2"; }'
    echo 'fail_after_tracker_claim() { echo "FAILED: $1"; exit "${2:-3}"; }'
    echo 'TERMINAL=term_fake TASK=task_fake DISP=ctx_fake RUNTIME=claude PRE_INJECT_CLASS=unknown'
    echo 'DISP_RAW=$("$ORCA_BIN" orchestration dispatch --task "$TASK" --to "$TERMINAL" --inject --json)'
    printf '%s\n' "$BLOCK"
  } > "$WORK/run.sh"
  OUT=$(PATH="$WORK/bin:$PATH" bash "$WORK/run.sh" 2>&1)
  STATUS=$?
  [ ! -e "$WORK/real-orca-called" ] || fail "a row reached the real orca"
}

dispatch_calls() { grep -c '^orchestration dispatch$' "$WORK/calls"; }

row_a() {  # unknown activity: no turn, exit 5 with the reason, exactly one dispatch call
  run_row "$1" "unknown"
  [ "$STATUS" -eq 5 ] && [ "$(dispatch_calls)" -eq 1 ] \
    && printf '%s\n' "$OUT" | grep -q 'reason=delivery-unverified-no-turn' \
    && printf '%s\n' "$OUT" | grep -q 'FIRELOG outcome=finding reason=delivery-unverified-no-turn' \
    && printf '%s\n' "$OUT" | grep -q 'read it before any re-dispatch'
}
row_b() {  # stage unreadable
  run_row "$1" "unreadable"
  [ "$STATUS" -eq 5 ] && printf '%s\n' "$OUT" | grep -q 'reason=delivery-stage-unreadable'
}
row_c() {  # a started turn, only seen after the turn-signal poll
  run_row "$1" "idle idle idle idle idle working"
  [ "$STATUS" -eq 0 ] && printf '%s\n' "$OUT" | grep -q 'delivery UNVERIFIED' \
    && [ "$(dispatch_calls)" -eq 1 ]
}
row_d() {  # idle after a short finished turn: fail closed, never re-injected
  run_row "$1" "idle"
  [ "$STATUS" -eq 5 ] && [ "$(dispatch_calls)" -eq 1 ] \
    && printf '%s\n' "$OUT" | grep -q 'reason=delivery-unverified-no-turn'
}

mutate() {  # <old> <new>; applied to the extracted functions, must change them
  local out="${FNS/"$1"/"$2"}"
  [ "$out" != "$FNS" ] || { echo "FAIL: mutant did not change the source: $1" >&2; exit 1; }
  printf '%s' "$out"
}

NO_TURN='  UNVERIFIED_REASON=$UNVERIFIED_NO_TURN'
M_A=$(mutate "$NO_TURN" '  "${ORCA_BIN:-orca}" orchestration dispatch --task x >/dev/null; UNVERIFIED_REASON=$UNVERIFIED_NO_TURN')
M_B=$(mutate '    unreadable) UNVERIFIED_REASON=$UNVERIFIED_STAGE_UNREADABLE; return;;' '    unreadable) return;;')
M_C=$(mutate '    working|done) return;;' '    working|done) UNVERIFIED_REASON=$UNVERIFIED_NO_TURN; return;;')
M_D=$(mutate '    working|done) return;;' '    working|done|idle) return;;')

for row in a b c d; do
  case $row in
    a) label="no turn: exit 5 with the reason, exactly one dispatch call"; mutant=$M_A;;
    b) label="stage unreadable: exit 5 with the reason"; mutant=$M_B;;
    c) label="started turn: exit 0 with the warning"; mutant=$M_C;;
    d) label="idle after a short turn: exit 5, never re-injected"; mutant=$M_D;;
  esac
  if "row_$row" "$FNS"; then ok "row $row · $label"; else fail "row $row · $label (status=$STATUS)"; printf '%s\n' "$OUT"; fi
  if "row_$row" "$mutant"; then fail "row $row · mutant survived"; else ok "row $row · mutant fails the row"; fi
done

# The failure exit lives in the block: remove it and rows a, b and d must fail.
BLOCK_MUTANT=${BLOCK/'fail_after_tracker_claim "delivery FAILED · reason='/': "delivery FAILED · reason='}
[ "$BLOCK_MUTANT" != "$BLOCK" ] || { echo "FAIL: block mutant did not change the source" >&2; exit 1; }
BLOCK_SAVED=$BLOCK; BLOCK=$BLOCK_MUTANT
for row in a b d; do
  if "row_$row" "$FNS"; then fail "row $row · block mutant survived"; else ok "row $row · block mutant (no failure exit) fails the row"; fi
done
BLOCK=$BLOCK_SAVED

exit "$FAILED"
