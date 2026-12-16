#!/bin/bash
# Dispatch split-brain regressions (ASI wave 1, three bugs). One group of rows per bug,
# each run against the real scripts/dispatch (or DISPATCH=<copy> to check a copy with
# the change undone: every row below must then fail).
#   19a a failure after `dispatch --inject` never unclaims the card of a live worker
#   19b an egress-append failure releases the claim; two dispatches of one contract do
#       not interleave on the delivered copy
#   19c a settle that failed keeps the main checkout baseline for the retry
set -u

dispatch=$(cd "$(dirname "$0")" && pwd)/dispatch
dispatch=${DISPATCH:-$dispatch}

work=$(mktemp -d "${TMPDIR:-/tmp}/mogui-dispatch-split-brain.XXXXXX") || exit 1
trap 'rm -rf "${work:?}"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
want() { [ -z "${ONLY:-}" ] || [ "$ONLY" = "$1" ]; }
ok() { echo "ok   : $*"; }
bin="$work/bin"
mkdir -p "$bin"
extract_fn() { awk -v header="$2() {" '$0==header{f=1} f{print} f&&$0=="}"{exit}' "$1"; }
git_clean() { env -u GIT_DIR -u GIT_COMMON_DIR git "$@"; }

# ---------------------------------------------------------------- 19a
if want 19a; then
# The post-inject failure sites run for real, with the functions they call, against a
# fake bd that logs `unclaim` and a fake orca that logs `terminal close`.
printf '%s\n' '#!/bin/bash' '[ "$1" = unclaim ] && echo UNCLAIMED >> "$BD_MARKER"; exit 0' > "$bin/bd"
printf '%s\n' '#!/bin/bash' '[ "$1 $2" = "terminal close" ] && echo CLOSED >> "$ORCA_MARKER"; exit 0' > "$bin/orca"
chmod +x "$bin/bd" "$bin/orca"

fns=""
for fn in tracker_write tracker_holder_from_card tracker_holder_is_migration_alias release_tracker_claim \
          fail_after_tracker_claim fail_post_inject; do
  body=$(extract_fn "$dispatch" "$fn")
  [ -n "$body" ] || fail "19a: $fn was not found in dispatch, so its row would test nothing"
  fns+="$body"$'\n'
done
# From the register verdict to the last record_* step, the lines between the inject and
# the delivery gate that can fail while the worker is live.
sites=$(awk '/^REG=\$\(ledger_locked_command/{f=1} f&&/^record_host_diversity_audit$/{exit} f{print}' "$dispatch" \
  | awk '/^if \[ "\$\(echo "\$REG"/{f=1} f{print}')
[ -n "$sites" ] || fail "could not extract the post-inject failure sites"

run_site() { # $1: step that fails: register|model|claim|placement
  local marker_dir="$work/m-$1"
  rm -rf "$marker_dir"; mkdir -p "$marker_dir"
  {
    echo 'set -u'
    printf 'export BD_MARKER=%q ORCA_MARKER=%q\n' "$marker_dir/bd" "$marker_dir/orca"
    printf 'ORCA_BIN=%q\n' "$bin/orca"
    printf '%s\n' "$fns"
    echo 'CARD_CLAIMED=1; CARD=card-123; DISPATCH_ACTOR=test-actor; CREATED_TERMINAL=""; DISP=disp-live'
    # MUTATE_POST_INJECT=1 routes fail_post_inject through the claim-releasing path, the regression 19a guards.
    [ "${MUTATE_POST_INJECT:-0}" = 1 ] && echo 'fail_post_inject() { fail_after_tracker_claim "$@"; }'
    echo 'REG=x'
    if [ "$1" = register ]; then echo 'jqf() { echo False; }'; else echo 'jqf() { echo True; }'; fi
    echo "record_model_facts() { [ \"$1\" != model ]; }"
    echo "record_claim_failure_reason() { [ \"$1\" != claim ]; }"
    echo "record_dispatch_placement() { [ \"$1\" != placement ] && [ \"$1\" != register ]; }"
    printf '%s\n' "$sites"
    echo 'echo REACHED_END'
  } > "$work/site.sh"
  PATH="$bin:$PATH" bash "$work/site.sh" > "$work/site.out" 2>&1
  SITE_RC=$?
  SITE_UNCLAIMED=0; [ -f "$marker_dir/bd" ] && SITE_UNCLAIMED=1
  SITE_CLOSED=0; [ -f "$marker_dir/orca" ] && SITE_CLOSED=1
}
for step in register model claim placement; do
  run_site "$step"
  [ "$SITE_RC" -eq 4 ] || fail "19a: a failed $step after inject exited $SITE_RC, not 4: $(cat "$work/site.out")"
  [ "$SITE_UNCLAIMED" -eq 0 ] || fail "19a: a failed $step after inject unclaimed the card while the worker is live: $(cat "$work/site.out")"
  [ "$SITE_CLOSED" -eq 0 ] || fail "19a: a failed $step after inject closed the live worker's pane"
  grep -Fq 'tracker claim kept' "$work/site.out" || fail "19a: a failed $step after inject did not say the claim was kept: $(cat "$work/site.out")"
done
ok "19a: a register, model-facts, claim-reason or placement failure after inject exits 4, keeps the claim and the pane"

# Failability: with the post-inject path routed through the claim-releasing one, the same
# harness must see the card unclaimed.
MUTATE_POST_INJECT=1 run_site register
if [ "$SITE_UNCLAIMED" -eq 1 ]; then
  ok "19a failability: a post-inject failure that releases the claim is seen unclaiming the card"
else
  fail "19a failability: the mutant path was not detected (unclaimed=$SITE_UNCLAIMED): $(cat "$work/site.out")"
fi

# The delivery gate and effort checks sit further down the same path: after the inject
# marker no step may call the claim-releasing failure path.
late=$(awk '/^# 5\. resolve the model probe target/{f=1} f' "$dispatch" | grep -E '^[^#]*fail_after_tracker_claim ' || true)
[ -z "$late" ] || fail "19a: a step after the inject still calls fail_after_tracker_claim: $late"
ok "19a: no step after the inject calls the claim-releasing failure path"

fi
# ---------------------------------------------------------------- 19b
if want 19b || want 19b-egress || want 19b-race; then
if want 19b || want 19b-egress; then
egress_line=$(grep -E '^append_codex_authorized_egress' "$dispatch" | grep -v '() {' || true)
[ "$(printf '%s\n' "$egress_line" | grep -c .)" -eq 1 ] || fail "19b: could not find the egress call site"
{
  echo 'set -u'
  echo 'append_codex_authorized_egress() { return 1; }'
  echo 'fail_after_tracker_claim() { echo "RELEASED:$1"; exit "${2:-3}"; }'
  printf '%s\n' "$egress_line"
  echo 'echo UNREACHABLE'
} > "$work/egress.sh"
egress_out=$(bash "$work/egress.sh" 2>&1); egress_rc=$?
printf '%s\n' "$egress_out" | grep -Fq 'RELEASED:' || fail "19b: an egress-append failure did not go through the claim-release path (rc=$egress_rc): $egress_out"
[ "$egress_rc" -eq 1 ] || fail "19b: an egress-append failure exited $egress_rc, not 1"
ok "19b: an egress-append failure releases the claim and exits 1"

fi
if want 19b || want 19b-race; then
block=$(awk '
  { if (prev ~ /^if \[ -n "\$CONTRACT" \]; then$/ && $0 ~ /^  CONTRACT_DIR=/) { f=1; print prev } }
  /^# 1\.6 append standing rules/ { f=0 }
  f { print }
  { prev=$0 }' "$dispatch")
[ -n "$block" ] || fail "19b: could not extract the contract delivery block"
src="$work/contract.md"
printf '# Contract\n\nBody.\n' > "$src"
home="$work/home"
mkdir -p "$home"
# A cp that lingers after copying lets two dispatches overlap inside the delivery block.
printf '%s\n' '#!/bin/bash' '/bin/cp "$@"; rc=$?; sleep 0.5; exit $rc' > "$bin/cp"
chmod +x "$bin/cp"
deliver() { # $1: output file
  {
    echo 'set -u'
    printf 'CONTRACT=%q SHA=%q HOME=%q SPEC=x\n' "$src" "fixture-0123456789abcdef-sha-value" "$home"
    echo 'fail_after_tracker_claim() { echo "delivery failure: $1" >&2; exit "${2:-3}"; }'
    printf '%s\n' "$block"
  } > "$work/deliver-$(basename "$1").sh"
  PATH="$bin:$PATH" bash "$work/deliver-$(basename "$1").sh" > "$1" 2>&1
}
deliver "$work/d1.out" & p1=$!
deliver "$work/d2.out" & p2=$!
wait $p1; rc1=$?
wait $p2; rc2=$?
dest=$(ls "$home"/.mogui/dispatch-contracts/*-contract.md 2>/dev/null | head -n 1)
[ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ] || fail "19b: concurrent deliveries exited $rc1 and $rc2: $(cat "$work/d1.out" "$work/d2.out")"
[ -n "$dest" ] || fail "19b: no delivered contract"
[ "$(grep -c '^## Acknowledgement token' "$dest")" -eq 1 ] || fail "19b: two dispatches of one contract left $(grep -c '^## Acknowledgement token' "$dest") token blocks"
head -n 3 "$dest" | cmp -s - "$src" || fail "19b: the delivered body differs from the source"
[ -z "$(ls -A "$home"/.mogui/dispatch-contracts | grep '^\.stage-' || true)" ] || fail "19b: a staging file was left behind"
ok "19b: two simultaneous dispatches of one contract deliver one copy with one token block and no staging file left"

fi
fi
# ---------------------------------------------------------------- 19c
if want 19c; then
main="$work/main"
mkdir -p "$main"
git_clean -C "$main" init -q -b main
git_clean -C "$main" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
printf 'stray\n' > "$main/stray.txt"
state="$work/state"
baseline_subdir=main-checkout-baseline
mkdir -p "$state/$baseline_subdir"
fake_rt="$work/fake-rt"
mkdir -p "$fake_rt/scripts"
scripts_src="$(cd "$(dirname "$0")" && pwd)"
cp "$scripts_src/fixtures/fake-dispatch-gate" "$fake_rt/scripts/dispatch-gate"
chmod +x "$fake_rt/scripts/dispatch-gate"
# The template's dispatch carries {{OPS_REPO}} and {{RUNTIME_ROOT}} until an install renders it, so
# run a rendered copy of it (or of $DISPATCH) beside its sibling scripts.
rendered="$work/rendered-scripts"
cp -R "$scripts_src" "$rendered"
sed -e "s|{{OPS_REPO}}|$fake_rt|g" -e "s|{{RUNTIME_ROOT}}|$fake_rt|g" "$dispatch" > "$rendered/dispatch"
chmod +x "$rendered/dispatch"
event() { # $1: dispatch id, $2: gate deny spec or empty
  MOGUI_OPS_REPO="$fake_rt" MOGUI_RUNTIME_ROOT="$fake_rt" FAKE_GATE_STATE="$work/gate-state" FAKE_GATE_DENY="$2" \
    MOGUI_STATE_DIR="$state" bash "$rendered/dispatch" --ledger-event worker_done --dispatch-id "$1" 2>&1
}
ledger="$state/dispatch-ledger.jsonl"
printf '%s\n' "$main" > "$state/$baseline_subdir/disp-retry"
status=0; out=$(event disp-retry settle:NO_MATCHING_TICKET:2) || status=$?
[ "$status" -eq 4 ] || fail "19c: a failed settle exited $status, not 4: $out"
[ -f "$state/$baseline_subdir/disp-retry" ] || fail "19c: the baseline was deleted before the settle succeeded"
status=0; out=$(event disp-retry "") || status=$?
[ "$status" -eq 0 ] || fail "19c: the retry exited $status, not 0: $out"
retry_row=$(grep -F '"job_id":"disp-retry"' "$ledger" | tail -n 1)
printf '%s\n' "$retry_row" | grep -Fq '"main_checkout_check":"ok"' || fail "19c: the retry row lost the round's checkout diff: $retry_row"
printf '%s\n' "$retry_row" | grep -Fq 'stray.txt' || fail "19c: the retry row does not name the changed file: $retry_row"
[ ! -f "$state/$baseline_subdir/disp-retry" ] || fail "19c: the baseline outlived a successful settle"
ok "19c: a retry after a failed settle still sees the baseline; the baseline goes only after settle and the ledger row succeed"

fi
echo "dispatch split-brain regression tests passed"
