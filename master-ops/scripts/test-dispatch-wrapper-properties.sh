#!/usr/bin/env bash
# Property tests for the dispatch wrapper findings BUG-19a, 19b and 19c. Every property drives the
# whole scripts/dispatch (never an extracted fragment) through fakes for orca, bd and the gate on a private PATH, so a run
# never touches the live seat, the tracker or Orca. Each half prints its own result lines with its id, and a failure
# prints `FAIL BUG19x:` so the half is named.
#   BUG19a  for every failure point after `orchestration dispatch --inject` succeeded (register denied, approval prompt,
#           unverified delivery, provider limit, hook-trust screen), the bd card is never unclaimed while the injected
#           worker is live: either the card stays claimed and the exit names the live worker, or the pane is closed first
#           and the card is released after the close.
#   BUG19b  when append_codex_authorized_egress fails the claimed card is released; and two dispatches of one contract,
#           the second run between the first's copy and its compare, never fail the delivery compare and leave one
#           acknowledgement block.
#   BUG19c  for any N failed `--ledger-event worker_done` settles followed by a good one, the main checkout baseline
#           survives until the successful settle and the recorded row carries the round's diff, never `skipped: no baseline`.
# Nothing here can hang: the fakes never wait, `sleep` is a no-op on the private PATH, and every dispatch is one bounded
# script run (the race's second dispatch runs inside the first's compare, so the two never wait on each other).
#
# usage: test-dispatch-wrapper-properties.sh [DISPATCH_FILE]
#   DISPATCH_FILE  the dispatch to test instead of the sibling one (a mutant copy); DISPATCH in the environment does the
#                  same. ONLY=19a|19b|19c runs one half.
set -u

here=$(cd "$(dirname "$0")" && pwd)
dispatch=${1:-${DISPATCH:-$here/dispatch}}
work=$(mktemp -d "${TMPDIR:-/tmp}/mogui-dispatch-wrapper-prop.XXXXXX") || exit 2
trap 'rm -rf "${work:?}"' EXIT
FAILED=0
want() { [ -z "${ONLY:-}" ] || [ "$ONLY" = "$1" ]; }
ok() { echo "ok   BUG$1: $2"; }
bad() { echo "FAIL BUG$1: $2"; FAILED=1; }
git_clean() { env -u GIT_DIR -u GIT_COMMON_DIR git "$@"; }
tail_of() { printf '%s' "$1" | tail -n "${2:-3}" | tr '\n' ' '; }

# ------------------------------------------------------------------ the shared fixture
fake_bin="$work/bin"
policy="$work/policy.json"
gate="$work/dispatch-gate"
mkdir -p "$fake_bin" "$work/scripts"
printf '{"tiers":{"efficient":["claude-sonnet-5-5","gpt-5.5"],"top":["claude-opus-5-5"]}}\n' > "$policy"
cp "$here/fixtures/fake-dispatch-gate" "$gate"
chmod +x "$gate"
printf -- '---\ntier: efficient\n---\n# efficient contract\n\nBody.\n' > "$work/contract.md"

# make_fixture DIR [SED_PROGRAM]: DIR/scripts/dispatch is the dispatch under test with its gate pointed at the fake gate
# (and SED_PROGRAM applied when given); the files it reads from its own directory are copied beside it.
make_fixture() {
  local dir=$1 prog=${2:-}
  mkdir -p "$dir/scripts/lib" "$dir/scripts/hooks" "$dir/rules"
  cp "$here/lib/orca_json.py" "$dir/scripts/lib/orca_json.py"
  cp "$here/mogui_log.py" "$dir/scripts/mogui_log.py"
  cp "$here/approval-prompt-markers.txt" "$dir/scripts/approval-prompt-markers.txt"
  printf '\n' > "$dir/rules/standing-rules.md"
  printf '#!/bin/bash\nexit 0\n' > "$dir/scripts/hooks/product-path-guard.sh"
  chmod +x "$dir/scripts/hooks/product-path-guard.sh"
  # dispatch carries {{RUNTIME_ROOT}} and {{OPS_REPO}} placeholders: render them to this fixture.
  render() { sed -e "s|^GATE=.*|GATE=$gate|" -e "s|{{RUNTIME_ROOT}}|$work|g" -e "s|{{OPS_REPO}}|$dir|g" "$dispatch"; }
  if [ -n "$prog" ]; then
    render | sed -e "$prog" > "$dir/scripts/dispatch"
  else
    render > "$dir/scripts/dispatch"
  fi
  chmod +x "$dir/scripts/dispatch"
}
fixture="$work/master-ops"
make_fixture "$fixture"
[ -s "$fixture/scripts/dispatch" ] || { echo "no dispatch to test: $dispatch" >&2; exit 2; }

# One ordered event log: both fakes append to $EVENTS, so "the pane was closed before the card was released" is a line
# order, not a guess.
cat > "$fake_bin/orca" <<'EOF'
#!/bin/bash
printf 'orca %s\n' "$*" >> "$EVENTS"
case "$1:$2" in
  orchestration:task-create) printf '{"ok":true,"result":{"taskId":"task_t1"}}\n';;
  orchestration:dispatch) printf '{"ok":true,"result":{"dispatchId":"ctx_live1"}}\n';;
  orchestration:dispatch-show) printf '{"ok":true,"result":{"status":"dispatched"}}\n';;
  orchestration:worker-show) printf '{"ok":true,"result":{"projection":{"stage":{"worker":"unsupervised","dispatch":"dispatched","detail":null,"activity":"%s"}}}}\n' "${FAKE_ACTIVITY:-working}";;
  terminal:create) printf '{"ok":true,"result":{"terminal":{"handle":"term_live"}}}\n';;
  terminal:close) printf '{"ok":true,"result":{"close":{"ptyKilled":true}}}\n';;
  terminal:read)
    # FAKE_PANE_SWITCH=N: the first N reads show FAKE_PANE, later ones FAKE_PANE_AFTER (a footer that changes after delivery)
    n=$(( $(cat "$EVENTS.reads" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$EVENTS.reads"
    if [ -n "${FAKE_PANE_SWITCH:-}" ] && [ "$n" -gt "$FAKE_PANE_SWITCH" ]; then printf '%s\n' "$FAKE_PANE_AFTER"
    else printf '%s\n' "${FAKE_PANE:-unknown}"; fi;;
  terminal:list) printf '{"result":{"terminals":[{"handle":"term_live"}]}}\n';;
  *) printf '{}\n';;
esac
EOF
cat > "$fake_bin/bd" <<'EOF'
#!/bin/bash
printf 'bd %s\n' "$*" >> "$EVENTS"
case "$1" in
  show) printf '[{"id":"%s","status":"open","issue_type":"epic"}]\n' "$2";;
  create) printf '{"id":"prop-card1"}\n';;
esac
exit 0
EOF
# cmp runs the second dispatch of a race once, just before the first one compares its delivered copy with the source.
real_cmp=$(command -v cmp) || { echo "cmp is required" >&2; exit 2; }
cat > "$fake_bin/cmp" <<EOF
#!/bin/bash
if [ -n "\${RACE_SECOND:-}" ] && [ "\$1" = -s ] && [ "\$2" = "\${RACE_CONTRACT:-}" ] && [ ! -e "\$RACE_FLAG" ]; then
  : > "\$RACE_FLAG"
  bash "\$RACE_SECOND" > "\$RACE_SECOND.out" 2>&1; echo \$? > "\$RACE_SECOND.rc"
fi
exec "$real_cmp" "\$@"
EOF
pinned_python=$("${MOGUI_PYTHON:-python3}" -c 'import sys; print(sys.executable)') \
  || { echo "cannot resolve the interpreter to pin" >&2; exit 2; }
printf '#!/bin/sh\nexec "%s" "$@"\n' "$pinned_python" > "$fake_bin/python3"
printf '#!/bin/bash\nexit 0\n' > "$fake_bin/sleep"
# claude pre-trust runs from MOGUI_RUNTIME_ROOT/scripts and must print a Summary line
printf '#!/bin/bash\necho "Summary: trusted=1"\n' > "$work/scripts/claude-worker-pretrust"
cp "$work/scripts/claude-worker-pretrust" "$work/scripts/codex-worker-pretrust"
chmod +x "$fake_bin/orca" "$fake_bin/bd" "$fake_bin/cmp" "$fake_bin/python3" "$fake_bin/sleep" \
  "$work/scripts/claude-worker-pretrust" "$work/scripts/codex-worker-pretrust"

# new_run NAME [HOME_DIR]: a fresh state and worktree under $work/run-NAME; sets run, events.
new_run() {
  run="$work/run-$1"
  rm -rf "$run"; mkdir -p "$run/state" "$run/home"
  : > "$run/state/dispatch-ledger.jsonl"
  events="$run/events.log"; : > "$events"
  git_clean init -q "$run/wt"
  git_clean -C "$run/wt" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
}
# write_cmd FIXTURE HOME [ENV=VALUE...] -- DISPATCH_ARGS...: writes "$run/cmd.sh", one real dispatch with a clean environment.
write_cmd() {
  local fx=$1 home=$2; shift 2
  local envs=()
  while [ "${1:-}" != "--" ]; do envs+=("$1"); shift; done
  shift
  {
    printf 'exec env -i PATH=%q HOME=%q EVENTS=%q MOGUI_OPS_REPO=%q MOGUI_RUNTIME_ROOT=%q MOGUI_STATE_DIR=%q \\\n' \
      "$fake_bin:$PATH" "$home" "$events" "$fx" "$work" "${RUN_STATE:-$run/state}"
    printf '  DISPATCH_STANDING_RULES=%q BEADS_ACTOR=prop-test' "$fx/rules/standing-rules.md"
    local e
    for e in ${envs[@]+"${envs[@]}"}; do printf ' %q' "$e"; done
    printf ' \\\n  bash %q' "$fx/scripts/dispatch"
    local a
    for a in "$@"; do printf ' %q' "$a"; done
    printf '\n'
  } > "$run/cmd.sh"
}
# run_dispatch NAME [ENV=VALUE...] -- EXTRA_ARGS...: a fresh run of the default fixture. Sets out, status, events.
run_dispatch() {
  local name=$1; shift
  new_run "$name"
  local envs=()
  while [ "${1:-}" != "--" ]; do envs+=("$1"); shift; done
  shift
  write_cmd "${DISPATCH_FIXTURE:-$fixture}" "$run/home" ${envs[@]+"${envs[@]}"} -- --contract "$work/contract.md" --runtime claude \
    --tier-policy "$policy" --worktree "path:$run/wt" --parent prop-epic --spec prop-spec "$@"
  out=$(bash "$run/cmd.sh" 2>&1)
  status=$?
}
# first line number in $events matching an ERE, or empty
first_line() { grep -nE "$1" "$events" | head -n 1 | cut -d: -f1; }

# ------------------------------------------------------------------ BUG19a
if want 19a; then
  # NAME PANE ACTIVITY GATE_DENY [ENV=VALUE... -- DISPATCH_ARGS...]: one failure point after the inject.
  check_19a() {
    local name=$1 pane=$2 activity=$3 deny=$4
    shift 4
    [ $# -gt 0 ] || set -- --
    run_dispatch "19a-$name" FAKE_PANE="$pane" FAKE_ACTIVITY="$activity" FAKE_GATE_DENY="$deny" "$@"
    local inject unclaim close
    inject=$(first_line '^orca orchestration dispatch .*--inject')
    unclaim=$(first_line '^bd unclaim ')
    close=$(first_line '^orca terminal close ')
    if [ -z "$inject" ]; then
      bad 19a "$name: the run never reached dispatch --inject, so the property was not exercised (exit $status): $(tail_of "$out")"
    elif [ "$status" -eq 0 ]; then
      bad 19a "$name: the failure after the inject was not hit (exit 0): $(tail_of "$out")"
    elif [ -z "$unclaim" ]; then
      if printf '%s\n' "$out" | grep -Eiq 'claim kept|worker (is|IS) (live|running)'; then
        ok 19a "$name: exit $status, the card stays claimed and the exit names the live worker"
      else
        bad 19a "$name: the card stays claimed but the exit does not name the live worker: $(tail_of "$out" 2)"
      fi
    elif [ -n "$close" ] && [ "$close" -lt "$unclaim" ]; then
      ok 19a "$name: exit $status, the pane was closed before the card was released"
    else
      bad 19a "$name: the card was unclaimed (event line $unclaim) while the injected worker is live, pane close at line ${close:-none}: $(tail_of "$out" 2)"
    fi
  }
  check_19a register unknown working 'register:NO_MATCHING_TICKET:2'
  check_19a approval 'Do you want to proceed?
1. Yes' idle ''
  check_19a unverified unknown unknown ''
  check_19a limit 'usage limit reached' idle ''
  check_19a hooktrust 'Welcome to Claude' idle ''
  # codex: the start screen shows the default effort for the first six pane reads, then the footer settles on another one
  check_19a effort 'gpt-5.5 default ·' working '' FAKE_PANE_SWITCH=6 FAKE_PANE_AFTER='gpt-5.5 low ·' -- --runtime codex --model gpt-5.5
fi

# ------------------------------------------------------------------ BUG19b
if want 19b; then
  # The egress call site is real; only the function's body is replaced so that it fails (a real run cannot make it fail).
  egress_fixture="$work/master-ops-egress"
  make_fixture "$egress_fixture" 's/^append_codex_authorized_egress() {$/append_codex_authorized_egress() { return 1; }\
append_codex_authorized_egress_unused() {/'
  grep -q '^append_codex_authorized_egress() { return 1; }$' "$egress_fixture/scripts/dispatch" \
    || { bad 19b "egress: the failing stand-in was not installed, so the property would test nothing"; }
  DISPATCH_FIXTURE=$egress_fixture run_dispatch 19b-egress --
  claim=$(first_line '^bd update prop-card1 --claim')
  unclaim=$(first_line '^bd unclaim prop-card1')
  if [ -z "$claim" ]; then
    bad 19b "egress: the run never claimed the card, so the property was not exercised (exit $status): $(tail_of "$out")"
  elif [ "$status" -eq 0 ]; then
    bad 19b "egress: an egress-append failure did not stop the dispatch (exit 0)"
  elif [ -n "$unclaim" ] && [ "$unclaim" -gt "$claim" ]; then
    ok 19b "egress: an egress-append failure exits $status and releases the claimed card"
  else
    bad 19b "egress: an egress-append failure exits $status and leaves the card claimed (no unclaim after the claim): $(tail_of "$out" 2)"
  fi

  # Two dispatches of one contract: the second runs to the end inside the first's compare of its delivered copy.
  # The delivered copy lives under the state directory, so both dispatches share one.
  race_home="$work/race-home"; RUN_STATE="$work/race-state"
  mkdir -p "$race_home" "$RUN_STATE"; : > "$RUN_STATE/dispatch-ledger.jsonl"
  new_run 19b-race-second
  second_run=$run
  write_cmd "$fixture" "$race_home" FAKE_ACTIVITY=working -- --contract "$work/contract.md" --runtime claude \
    --tier-policy "$policy" --worktree "path:$run/wt" --parent prop-epic --spec prop-spec-second
  cp "$second_run/cmd.sh" "$work/race-second.sh"
  new_run 19b-race-first
  write_cmd "$fixture" "$race_home" FAKE_ACTIVITY=working RACE_SECOND="$work/race-second.sh" RACE_CONTRACT="$work/contract.md" \
    RACE_FLAG="$work/race-flag" -- --contract "$work/contract.md" --runtime claude \
    --tier-policy "$policy" --worktree "path:$run/wt" --parent prop-epic --spec prop-spec-first
  rm -f "$work/race-flag"
  first_out=$(bash "$run/cmd.sh" 2>&1); first_rc=$?
  second_rc=$(cat "$work/race-second.sh.rc" 2>/dev/null || echo none)
  delivered=$(find "$RUN_STATE/dispatch-contracts" -type f -name '*-contract.md' 2>/dev/null)
  # One delivered file is the passing case; two files, or an unreadable one, must not read as a pass or crash the compare.
  tokens=0
  if [ -n "$delivered" ]; then
    tokens=$(cat $delivered 2>/dev/null | grep -c '^## Acknowledgement token')
    [ "$(printf '%s\n' "$delivered" | wc -l | tr -d ' ')" -eq 1 ] || tokens=-1
  fi
  leftover=$(find "$RUN_STATE/dispatch-contracts" -name '.stage-*' 2>/dev/null | wc -l | tr -d ' ')
  RUN_STATE=
  if [ ! -e "$work/race-flag" ]; then
    bad 19b "race: the second dispatch never ran inside the first's compare, so the property was not exercised: $(tail_of "$first_out")"
  elif [ "$first_rc" -ne 0 ] || [ "$second_rc" != 0 ]; then
    bad 19b "race: the dispatches exited $first_rc and $second_rc; first: $(tail_of "$first_out" 2) second: $(tail_of "$(cat "$work/race-second.sh.out" 2>/dev/null)" 2)"
  elif [ "$tokens" -ne 1 ] || [ "$leftover" -ne 0 ]; then
    bad 19b "race: $tokens acknowledgement blocks and $leftover staging files after two dispatches of one contract"
  else
    ok 19b "race: two dispatches of one contract both exit 0 and leave one acknowledgement block and no staging file"
  fi
fi

# ------------------------------------------------------------------ BUG19c
if want 19c; then
  main="$work/main-checkout"
  mkdir -p "$main"
  git_clean -C "$main" init -q -b main
  git_clean -C "$main" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
  printf 'stray\n' > "$main/stray.txt"
  fake_rt="$work/fake-rt"
  mkdir -p "$fake_rt/scripts"
  cp "$gate" "$fake_rt/scripts/dispatch-gate"
  # NAME FAILS: FAILS settles fail with the gate's own denial, then one succeeds.
  check_19c() {
    local fails=$1 id="disp-retry-$1" st="$work/state-19c-$1" i=0 verdict=""
    local base="$st/main-checkout-baseline/$id"
    mkdir -p "$st/main-checkout-baseline"
    printf '%s\n' "$main" > "$base"
    event() { # $1: gate deny spec or empty
      MOGUI_RUNTIME_ROOT="$fake_rt" FAKE_GATE_STATE="$st/gate" FAKE_GATE_DENY="$1" MOGUI_STATE_DIR="$st" \
        bash "$fixture/scripts/dispatch" --ledger-event worker_done --dispatch-id "$id" 2>&1
    }
    local o rc
    while [ "$i" -lt "$fails" ]; do
      i=$((i + 1)); rc=0
      o=$(event settle:NO_MATCHING_TICKET:2) || rc=$?
      if [ "$rc" -ne 4 ]; then verdict="failed settle $i exited $rc, not 4: $(tail_of "$o" 2)"; break; fi
      if [ ! -f "$base" ]; then verdict="the baseline was gone after failed settle $i"; break; fi
    done
    if [ -z "$verdict" ]; then
      rc=0; o=$(event "") || rc=$?
      local row
      row=$(grep -F "\"job_id\":\"$id\"" "$st/dispatch-ledger.jsonl" | tail -n 1)
      if [ "$rc" -ne 0 ]; then verdict="the successful settle exited $rc: $(tail_of "$o" 2)"
      elif ! printf '%s\n' "$row" | grep -Fq '"main_checkout_check":"ok"'; then verdict="the recorded row lost the round's checkout diff: $row"
      elif ! printf '%s\n' "$row" | grep -Fq 'stray.txt'; then verdict="the recorded row does not name the changed file: $row"
      elif grep -Fq 'no baseline' "$st/dispatch-ledger.jsonl"; then verdict="a row says there was no baseline"
      elif [ -f "$base" ]; then verdict="the baseline outlived the successful settle"
      fi
    fi
    if [ -n "$verdict" ]; then bad 19c "$fails failed settle(s) then a good one: $verdict"
    else ok 19c "$fails failed settle(s) then a good one: the baseline survived each failure and the row carries the diff"; fi
  }
  for n in 0 1 2 3; do check_19c "$n"; done
fi

[ "$FAILED" -eq 0 ] && echo "dispatch wrapper property tests passed"
exit "$FAILED"
