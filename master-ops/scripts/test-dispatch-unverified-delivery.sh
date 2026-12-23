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

SCRIPTS_DIR="$(cd "$(dirname "$0")" && pwd)"
DISPATCH="$SCRIPTS_DIR/dispatch"
FAKE_ORCA="$SCRIPTS_DIR/fixtures/fake-orca-delivery"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home"
export MOGUI_STATE_DIR="$HOME/state"
BIN_DIR="$WORK/bin"
STATE_DIR="$WORK/state"
CALLS_FILE="$WORK/calls"
ORCA_GUARD_MARKER="$WORK/real-orca-called"
RUN_SCRIPT="$WORK/run.sh"
ORCA_GUARD="$BIN_DIR/orca"
SLEEP_STUB="$BIN_DIR/sleep"
mkdir -p "$HOME" "$MOGUI_STATE_DIR" "$BIN_DIR" "$STATE_DIR"
FAILED=0

fail() { echo "  FAIL: $*"; FAILED=1; }
ok()   { echo "  ok:   $*"; }

# The guard orca: reached only when a row escapes ORCA_BIN.
printf '#!/bin/sh\necho REAL >> "%s"\nexit 1\n' "$ORCA_GUARD_MARKER" > "$ORCA_GUARD"
printf '#!/bin/sh\nexit 0\n' > "$SLEEP_STUB"
chmod +x "$ORCA_GUARD" "$SLEEP_STUB" "$FAKE_ORCA"

extract_fn() { awk -v h="$1() {" '$0==h{f=1} f{print} f&&$0=="}"{exit}' "$DISPATCH"; }

FNS=""
for name in orca_json_read pane_shows_cloud_memory_dialog pane_classify_text pane_classification delivery_result \
    orca_turn_stage orca_worker_activity resolve_unknown_delivery read_dispatch_status; do
  fn=$(extract_fn "$name")
  [ -n "$fn" ] || { echo "FAIL: could not extract $name" >&2; exit 1; }
  FNS="$FNS$fn"$'\n'
done
MARKERS=$(grep -E '^(LIMIT_MARKERS|HOOK_TRUST_MARKERS|PREPARED_PROMPT_MARKERS|PREPARED_UNICODE_PROMPT_MARKERS|WORKING_MARKERS|PANE_TAIL_LINES|CLOUD_MEMORY_TITLE|ORCA_TURN_POLLS|UNVERIFIED_NO_TURN|UNVERIFIED_STAGE_UNREADABLE)=' "$DISPATCH")
BLOCK=$(sed -n '/^# 6\. delivery check/,$p' "$DISPATCH")
[ -n "$BLOCK" ] || { echo "FAIL: could not extract the step-6 block" >&2; exit 1; }

# run_row <functions-text> <activity-seq>; sets OUT and STATUS. The script makes the one
# step-4 dispatch call itself, then runs the delivery block; worker-show is polled five
# times by the turn-signal check before the unknown branch reads the activity.
run_row() {
  rm -f "$STATE_DIR/worker-show-count" "$CALLS_FILE" "$ORCA_GUARD_MARKER"
  : > "$CALLS_FILE"
  {
    echo 'set -u'
    printf 'SCRIPTS_DIR=%q\n' "$SCRIPTS_DIR"
    grep '^APPROVAL_MARKERS_FILE=' "$DISPATCH"
    printf 'export ORCA_BIN=%q FAKE_CALLS=%q FAKE_STATE_DIR=%q FAKE_ACTIVITY_SEQ=%q FAKE_RETRY_JSON=%q FAKE_PANE=%q\n' \
      "$FAKE_ORCA" "$CALLS_FILE" "$STATE_DIR" "$2" '{"ok":true,"result":{"dispatch":{"id":"ctx_fake"},"prompt":{"stages":["input_accepted"],"observation":"unsupported"}}}' "❯ "
    printf '%s\n' "$MARKERS" "$1"
    # The template still has bare orca calls in the earlier delivery probes.
    # Route those through the fixture while the PATH guard catches subprocess leaks.
    echo 'orca() { "$ORCA_BIN" "$@"; }'
    echo 'DISPATCH_FROM_ARGS=()'
    echo 'record_dispatch_launched() { echo "FIRELOG outcome=$1 reason=$2"; }'
    echo 'fail_after_tracker_claim() { echo "FAILED: $1"; exit "${2:-3}"; }'
    echo 'fail_post_inject() { echo "FAILED: $1"; exit "${2:-3}"; }'
    echo 'TERMINAL=term_fake TASK=task_fake DISP=ctx_fake RUNTIME=claude PRE_INJECT_CLASS=unknown'
    echo 'DISP_RAW=$("$ORCA_BIN" orchestration dispatch --task "$TASK" --to "$TERMINAL" --inject --json)'
    printf '%s\n' "$BLOCK"
  } > "$RUN_SCRIPT"
  OUT=$(PATH="$BIN_DIR:$PATH" "$BASH" "$RUN_SCRIPT" 2>&1)
  STATUS=$?
  [ ! -e "$ORCA_GUARD_MARKER" ] || fail "a row reached the real orca"
}

dispatch_calls() { grep -c '^orchestration dispatch$' "$CALLS_FILE"; }

row_a() {  # unknown activity: no turn, exit 5 with the reason, exactly one dispatch call
  run_row "$1" "unknown"
  [ "$STATUS" -eq 5 ] && [ "$(dispatch_calls)" -eq 1 ] \
    && printf '%s\n' "$OUT" | grep -q 'reason=delivery-unverified-no-turn' \
    && printf '%s\n' "$OUT" | grep -q 'FIRELOG outcome=finding reason=delivery-unverified-no-turn' \
    && printf '%s\n' "$OUT" | grep -q 'read it before any re-dispatch'
}
row_b() {  # stage unreadable
  run_row "$1" "unreadable"
  [ "$STATUS" -eq 5 ] && [ "$(dispatch_calls)" -eq 1 ] \
    && printf '%s\n' "$OUT" | grep -q 'reason=delivery-stage-unreadable'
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
  local out
  out=${FNS/"$1"/"$2"}
  [ "$out" != "$FNS" ] || { echo "FAIL: mutant did not change the source: $1" >&2; exit 1; }
  printf '%s' "$out"
}

NO_TURN='  UNVERIFIED_REASON=$UNVERIFIED_NO_TURN'
M_A=$(mutate "$NO_TURN" '  "${ORCA_BIN:-orca}" orchestration dispatch --task x >/dev/null; UNVERIFIED_REASON=$UNVERIFIED_NO_TURN')
M_B=$(mutate '    unreadable) UNVERIFIED_REASON=$UNVERIFIED_STAGE_UNREADABLE; return;;' '    unreadable) return;;')
M_C=$(mutate '    working|done) return;;' '    working|done) UNVERIFIED_REASON=$UNVERIFIED_NO_TURN; return;;')
M_D=$(mutate '    working|done) return;;' '    working|done|idle) return;;')

check_mutant() {
  local row="$1" functions="$2" label="$3"
  if "row_$row" "$functions"; then
    fail "row $row · $label survived"
  elif ! printf '%s\n' "$OUT" | grep -q '^delivery pre='; then
    fail "row $row · $label did not reach delivery (status=$STATUS dispatch_calls=$(dispatch_calls))"
    printf '%s\n' "$OUT"
  else
    ok "row $row · $label fails the row (status=$STATUS dispatch_calls=$(dispatch_calls))"
  fi
}

for row in a b c d; do
  case $row in
    a) label="no turn: exit 5 with the reason, exactly one dispatch call"; mutant=$M_A;;
    b) label="stage unreadable: exit 5 with the reason"; mutant=$M_B;;
    c) label="started turn: exit 0 with the warning"; mutant=$M_C;;
    d) label="idle after a short turn: exit 5, never re-injected"; mutant=$M_D;;
  esac
  if "row_$row" "$FNS"; then ok "row $row · $label"; else fail "row $row · $label (status=$STATUS)"; printf '%s\n' "$OUT"; fi
  check_mutant "$row" "$mutant" "mutant"
done

# The failure exit lives in the block: remove it and rows a, b and d must fail.
BLOCK_MUTANT=${BLOCK/'fail_post_inject "delivery FAILED · reason='/': "delivery FAILED · reason='}
[ "$BLOCK_MUTANT" != "$BLOCK" ] || { echo "FAIL: block mutant did not change the source" >&2; exit 1; }
BLOCK_SAVED=$BLOCK; BLOCK=$BLOCK_MUTANT
for row in a b d; do
  check_mutant "$row" "$FNS" "block mutant (no failure exit)"
done
BLOCK=$BLOCK_SAVED

exit "$FAILED"
