#!/bin/bash
# End-of-round boundary of dispatch (template #289, #464, #296 items 1-3).
#   #289 a dirty main checkout is named at the round-end event
#   #464 the brief tells workers to send report bodies with --body-file
#   #296 shared-git-surface snapshot: entry cap, routine config writes ignored,
#        config.worktree, info/ and hook subdirectories covered
# Behavioural rows run against the real dispatch; each row is paired with a
# mutant below that removes the behaviour and must make this script fail.
set -u

dispatch=$(cd "$(dirname "$0")" && pwd)/dispatch
dispatch=${DISPATCH:-$dispatch}
self=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")

work=$(mktemp -d "${TMPDIR:-/tmp}/mogui-dispatch-worker-round.XXXXXX") || exit 1
trap 'rm -rf "${work:?}"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok   : $*"; }

extract_fn() { awk -v header="$2() {" '$0==header{f=1} f{print} f&&$0=="}"{exit}' "$1"; }
git_clean() { env -u GIT_DIR -u GIT_COMMON_DIR git "$@"; }

# ---------------------------------------------------------------- #289
main="$work/main"
wt="$work/wt"
mkdir -p "$main"
git_clean -C "$main" init -q -b main
git_clean -C "$main" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
printf 'x\n' > "$main/already-dirty.txt"
git_clean -C "$main" worktree add -q "$wt" -b round-branch
state="$work/state"
baseline_subdir=main-checkout-baseline
mkdir -p "$state"

helpers=$(
  for fn in valid_dispatch_id resolve_main_checkout main_checkout_status record_main_checkout_baseline \
            main_checkout_round_changes check_main_checkout_after_round drop_main_checkout_baseline; do
    extract_fn "$dispatch" "$fn"
  done
  grep -E '^MAIN_CHECKOUT_(BASELINE_SUBDIR|CHANGES|CHECK|UNREADABLE_LINE|PATH_CAP)=' "$dispatch"
)
[ -n "$helpers" ] || fail "could not extract the main checkout helpers"

round() { # $1: shell run between baseline and round end; prints the round-end stderr
  {
    echo 'set -u'
    printf 'STATE_DIR=%q\n' "$state"
    printf '%s\n' "$helpers"
    printf 'record_main_checkout_baseline disp-round %q\n' "$wt"
    printf '%s\n' "$1"
    echo 'check_main_checkout_after_round disp-round'; echo 'drop_main_checkout_baseline disp-round'
  } > "$work/round.sh"
  bash "$work/round.sh" 2>&1
}

out=$(round 'printf "stray\n" > '"$(printf %q "$main/stray.txt")")
printf '%s\n' "$out" | grep -Fq 'WARNING: main checkout changed during dispatch disp-round' || fail "stray main checkout file was not named: $out"
printf '%s\n' "$out" | grep -Fq 'stray.txt' || fail "warning does not name the file: $out"
printf '%s\n' "$out" | grep -Fq 'already-dirty.txt' && fail "a file dirty before the round was reported: $out"
ok "a file written into the main checkout during the round is named, a pre-existing one is not"
[ ! -e "$state/$baseline_subdir/disp-round" ] || fail "spent baseline was not removed"

out=$(round ':')
[ -z "$out" ] || fail "an untouched main checkout produced output: $out"
ok "an untouched main checkout is silent"

main_as_worker=$(
  {
    echo 'set -u'
    printf 'STATE_DIR=%q\n' "$state"
    printf '%s\n' "$helpers"
    printf 'record_main_checkout_baseline disp-in-main %q\n' "$main"
    printf 'ls %q\n' "$state/$baseline_subdir"
  } > "$work/in-main.sh"
  bash "$work/in-main.sh" 2>&1
)
[ ! -e "$state/$baseline_subdir/disp-in-main" ] || fail "a worker inside the main checkout got a baseline"
printf '%s\n' "$main_as_worker" | grep -Fq 'check skipped for disp-in-main: the worker' || fail "a worker inside the main checkout was skipped silently: $main_as_worker"
ok "a worker already inside the main checkout records no baseline and says the check is skipped"

launch() { # $1: worktree path argument for the baseline call; prints its stderr
  {
    echo 'set -u'
    printf 'STATE_DIR=%q\n' "$state"
    printf '%s\n' "$helpers"
    printf 'record_main_checkout_baseline disp-launch %q\n' "$1"
  } > "$work/launch.sh"
  bash "$work/launch.sh" 2>&1
}
out=$(launch '')
printf '%s\n' "$out" | grep -Fq 'check skipped for disp-launch: no worktree path' || fail "a launch with no resolvable worktree was skipped silently: $out"
ok "a launch with no worktree path says the check is skipped"
grep -Fq 'record_main_checkout_baseline "$DISP" "${RESOLVED_WORKTREE_PATH:-${REUSED_TERMINAL_WORKTREE_PATH:-}}"' "$dispatch" \
  || fail "a --terminal launch does not fall back to the terminal's worktree"
ok "a --terminal launch without --worktree records its baseline from the terminal's worktree"

# Content changes to files that were already dirty, and new files in an already
# untracked directory, are changes too.
mkdir -p "$main/untracked-dir"
printf 'one\n' > "$main/untracked-dir/a.txt"
out=$(round 'printf "rewritten\n" > '"$(printf %q "$main/already-dirty.txt")")
printf '%s\n' "$out" | grep -Fq 'already-dirty.txt' || fail "a rewrite of an already-dirty file passed: $out"
ok "an already-dirty file rewritten during the round is named"
out=$(round 'printf "two\n" > '"$(printf %q "$main/untracked-dir/b.txt")")
printf '%s\n' "$out" | grep -Fq 'untracked-dir/b.txt' || fail "a new file in an already untracked directory passed: $out"
ok "a new file inside an already untracked directory is named"
out=$(round 'rm '"$(printf %q "$main/already-dirty.txt")")
printf '%s\n' "$out" | grep -Fq 'already-dirty.txt' || fail "deleting an already-dirty file passed: $out"
ok "an already-dirty file deleted during the round is named"
printf 'x\n' > "$main/already-dirty.txt"

# A file whose own name holds " -> " is hashed by that name, so rewriting it is
# seen; only a rename or copy status line is split on the arrow.
printf 'one\n' > "$main/arrow -> name.txt"
out=$(round 'printf "two\n" > '"$(printf %q "$main/arrow -> name.txt")")
printf '%s\n' "$out" | grep -Fq 'arrow -> name.txt' || fail "a rewrite of a file named with an arrow passed: $out"
ok "a file whose name holds an arrow is hashed by its full name"
rm -f "$main/arrow -> name.txt"

# An unreadable status counts as changed at the event and is reported at baseline.
out=$(round 'mv '"$(printf %q "$main/.git")"' '"$(printf %q "$work/main-git-off")")
mv "$work/main-git-off" "$main/.git"
printf '%s\n' "$out" | grep -Fq 'status unreadable' || fail "an unreadable main checkout status at the round end passed: $out"
ok "an unreadable main checkout status at the round end counts as changed"
cp "$main/.git/index" "$work/index-good"; printf "garbage\n" > "$main/.git/index"
out=$(launch "$wt")
cp "$work/index-good" "$main/.git/index"
printf '%s\n' "$out" | grep -Fq 'baseline unavailable' || fail "an unreadable status at baseline time was not reported: $out"
ok "an unreadable main checkout status at baseline time is reported"

# git status must not refresh the main checkout's index.
printf 't\n' > "$main/tracked.txt"
git_clean -C "$main" add tracked.txt
git_clean -C "$main" -c user.name=t -c user.email=t@example.invalid commit -q -m tracked
touch -t 203001010000 "$main/tracked.txt"
index_before=$(cksum < "$main/.git/index")
out=$(round ':')
[ "$(cksum < "$main/.git/index")" = "$index_before" ] || fail "the main checkout status refreshed its index"
ok "the main checkout status leaves the main checkout's index alone"

# A fake runtime so settle succeeds (or is denied) on demand and every settle is logged.
# The gate sleeps on settle so concurrent callers overlap. dispatch carries
# {{OPS_REPO}} and {{RUNTIME_ROOT}} placeholders, so the end-to-end rows run a
# rendered copy (the way the card test does) that sits beside a copy of inbox-drain.
fake_rt="$work/fake-rt"
mkdir -p "$fake_rt/scripts"
script_dir=$(cd "$(dirname "$self")" && pwd)
cp "$script_dir/fixtures/fake-dispatch-gate" "$fake_rt/scripts/fake-gate-real"
printf '%s\n' '#!/bin/bash' 'case " $* " in *" settle "*) sleep 0.4 ;; esac' 'exec "$(dirname "$0")/fake-gate-real" "$@"' > "$fake_rt/scripts/dispatch-gate"
chmod +x "$fake_rt/scripts/dispatch-gate" "$fake_rt/scripts/fake-gate-real"
cp -R "$script_dir/.." "$work/rendered" && rdispatch="$work/rendered/scripts/dispatch"
# The OPS= and GATE= lines are set outright so a dispatch that was already
# rendered by template-apply also points at the fake runtime.
sed -e "s|{{OPS_REPO}}|$work/ops|g" -e "s|{{RUNTIME_ROOT}}|$fake_rt|g" \
  -e "s|^OPS=.*|OPS=$work/ops|" -e "s|^GATE=.*|GATE=$fake_rt/scripts/dispatch-gate|" "$dispatch" > "$rdispatch"
chmod +x "$rdispatch"
export FAKE_GATE_STATE="$work/fake-gate-state"

# End to end through the real round-end entry point: the ledger row keeps the files.
e2e_state="$work/e2e-state"
mkdir -p "$e2e_state/$baseline_subdir"
printf '%s\n' "$main" > "$e2e_state/$baseline_subdir/disp-e2e"
status=0
e2e_out=$(FAKE_GATE_DENY=settle:NO_MATCHING_TICKET:2 MOGUI_STATE_DIR="$e2e_state" bash "$rdispatch" --ledger-event worker_done --dispatch-id disp-e2e 2>&1) || status=$?
# The fake gate denies these dispatch ids with NO_MATCHING_TICKET; the event exits 4.
[ "$status" -eq 4 ] || fail "worker_done event exited $status, not 4: $e2e_out"
printf '%s\n' "$e2e_out" | grep -Fq 'WARNING: main checkout changed during dispatch disp-e2e' || fail "round-end event did not warn: $e2e_out"
grep -Fq '"main_checkout_changed":[' "$e2e_state/dispatch-ledger.jsonl" || fail "ledger row lacks main_checkout_changed"
grep -Fq 'already-dirty.txt' "$e2e_state/dispatch-ledger.jsonl" || fail "ledger row does not name the file"
ok "dispatch --ledger-event worker_done warns, exits 4 on the failed settle and keeps the files in the ledger row"

# An event with no baseline says so on stderr and in the ledger row.
status=0
skip_out=$(FAKE_GATE_DENY=settle:NO_MATCHING_TICKET:2 MOGUI_STATE_DIR="$e2e_state" bash "$rdispatch" --ledger-event worker_done --dispatch-id disp-no-baseline 2>&1) || status=$?
[ "$status" -eq 4 ] || fail "worker_done without a baseline exited $status, not 4: $skip_out"
printf '%s\n' "$skip_out" | grep -Fq 'main checkout check skipped for dispatch disp-no-baseline' || fail "a missing baseline was skipped silently: $skip_out"
grep -F '"job_id":"disp-no-baseline"' "$e2e_state/dispatch-ledger.jsonl" | grep -Fq '"main_checkout_check":"skipped:' || fail "ledger row lacks main_checkout_check skipped"
grep -F '"job_id":"disp-e2e"' "$e2e_state/dispatch-ledger.jsonl" | grep -Fq '"main_checkout_check":"ok"' || fail "a completed check is not marked ok in the ledger row"
ok "an event without a baseline prints one skipped line and records main_checkout_check"

grep -Fq 'record_main_checkout_baseline "$DISP" "${RESOLVED_WORKTREE_PATH:-' "$dispatch" \
  || fail "launch does not record the baseline"
ok "launch records the baseline once the dispatch id exists"

# One record per dispatch: a second worker_done appends and settles nothing,
# and a reap after a worker_done says the check already ran.
ledger_rows() { grep -F "\"job_id\":\"$1\"" "$e2e_state/dispatch-ledger.jsonl" | grep -Fc "\"kind\":\"$2\""; }
settle_log="$work/settle-log"
: > "$settle_log"
run_event() {
  MOGUI_RUNTIME_ROOT="$fake_rt" FAKE_GATE_STATE="$work/fake-gate-state" FAKE_GATE_LOG="$settle_log" \
    MOGUI_STATE_DIR="$e2e_state" bash "$rdispatch" --ledger-event "$1" --dispatch-id "$2" 2>&1
}
settle_calls() { grep -Fc "settle --dispatch-id $1" "$settle_log"; }
run_event worker_done disp-twice >/dev/null
[ "$(ledger_rows disp-twice worker_done)" -eq 1 ] || fail "first worker_done was not recorded once"
twice_out=$(run_event worker_done disp-twice)
printf '%s\n' "$twice_out" | grep -Fq 'worker_done for dispatch disp-twice was already recorded; nothing appended' || fail "a repeated worker_done was not reported: $twice_out"
[ "$(ledger_rows disp-twice worker_done)" -eq 1 ] || fail "a repeated worker_done appended a second row"
# A crash after the row was written but before the drop leaves a baseline; the
# already-recorded path must drop it too.
mkdir -p "$e2e_state/$baseline_subdir"
printf '%s\n' "$main" > "$e2e_state/$baseline_subdir/disp-twice"
run_event worker_done disp-twice >/dev/null
[ ! -e "$e2e_state/$baseline_subdir/disp-twice" ] || fail "the already-recorded worker_done path left its baseline on disk"
ok "a second worker_done for one dispatch appends nothing and says it was already recorded"
reap_out=$(run_event reap disp-twice)
printf '%s\n' "$reap_out" | grep -Fq 'main checkout check already ran for dispatch disp-twice' || fail "a reap after worker_done did not say the check already ran: $reap_out"
printf '%s\n' "$reap_out" | grep -Fq 'skipped' && fail "a reap after worker_done printed a false skip: $reap_out"
grep -F '"job_id":"disp-twice"' "$e2e_state/dispatch-ledger.jsonl" | grep -F '"kind":"reap"' | grep -Fq '"main_checkout_check":"already-ran"' || fail "reap row lacks main_checkout_check already-ran"
ok "a reap after a recorded worker_done says the check already ran, not skipped"

# Six simultaneous callers for one dispatch: one row, one settle. The guard read and
# the append share one ledger lock hold.
for _ in 1 2 3 4 5 6; do run_event worker_done disp-race >/dev/null & done
wait
[ "$(ledger_rows disp-race worker_done)" -eq 1 ] || fail "concurrent worker_done calls left $(ledger_rows disp-race worker_done) rows, not one"
[ "$(settle_calls disp-race)" -eq 1 ] || fail "concurrent worker_done calls settled $(settle_calls disp-race) times, not once"
ok "six concurrent worker_done calls for one dispatch leave one row and one settle"

# A failed settle leaves the dispatch retryable: the row is marked, stderr says so,
# and a later call settles and records again. Once settled, a third is refused.
fail_status=0
fail_out=$(FAKE_GATE_DENY=settle:NO_MATCHING_TICKET:2 run_event worker_done disp-retry) || fail_status=$?
[ "$fail_status" -eq 4 ] || fail "a failed settle exited $fail_status, not 4: $fail_out"
printf '%s\n' "$fail_out" | grep -Fq 'not settled' || fail "a failed settle did not say the dispatch is retryable: $fail_out"
grep -F '"job_id":"disp-retry"' "$e2e_state/dispatch-ledger.jsonl" | grep -Fq '"settle_failed":true' || fail "a failed settle left no settle_failed mark on the row"
retry_out=$(run_event worker_done disp-retry)
printf '%s\n' "$retry_out" | grep -Fq 'was already recorded' && fail "a retry after a failed settle was refused: $retry_out"
[ "$(settle_calls disp-retry)" -eq 2 ] || fail "the retry did not call settle again"
[ "$(ledger_rows disp-retry worker_done)" -eq 2 ] || fail "the retry did not record a row"
final_out=$(run_event worker_done disp-retry)
printf '%s\n' "$final_out" | grep -Fq 'was already recorded' || fail "a worker_done after a settled retry was not refused: $final_out"
ok "a failed settle stays retryable, and a settled retry closes the dispatch"

# The drain presents the same message twice and the ledger still holds one record.
drain_bin="$work/drain-bin"
mkdir -p "$drain_bin"
printf '%s\n' '#!/bin/sh' "echo '{\"ok\":true,\"result\":{\"messages\":[{\"id\":\"m1\",\"type\":\"worker_done\",\"from\":\"t\",\"subject\":\"d\",\"payload\":{\"dispatchId\":\"disp-drained\"}}]}}'" > "$drain_bin/orca"
chmod +x "$drain_bin/orca"
drain_script="$work/rendered/scripts/inbox-drain"
for _ in 1 2; do
  PATH="$drain_bin:$PATH" MOGUI_RUNTIME_ROOT="$fake_rt" FAKE_GATE_STATE="$work/fake-gate-state" MOGUI_STATE_DIR="$e2e_state" python3 "$drain_script" --run run_x --dir "$work/drain-raw" >/dev/null 2>&1 || true
done
[ "$(ledger_rows disp-drained worker_done)" -eq 1 ] || fail "draining the same worker_done twice did not leave one record"
ok "draining the same worker_done message twice leaves one ledger record"

# Hashing is one process, and the path count is capped with a recorded skip.
real_git=$(command -v git)
shim_bin="$work/shim-bin"
mkdir -p "$shim_bin"
git_calls="$work/git-calls"
printf '%s\n' '#!/bin/sh' "echo \"\$*\" >> $(printf %q "$git_calls")" "exec $(printf %q "$real_git") \"\$@\"" > "$shim_bin/git"
chmod +x "$shim_bin/git"
many="$work/many"
mkdir -p "$many"
git_clean -C "$many" init -q
mkdir "$many/ud"
for n in $(seq 1 40); do printf '%s\n' "$n" > "$many/ud/f$n"; done
: > "$git_calls"
{
  echo 'set -u'
  printf '%s\n' "$helpers"
  printf 'PATH=%q:$PATH main_checkout_status %q | wc -l\n' "$shim_bin" "$many"
} > "$work/many.sh"
bash "$work/many.sh" > /dev/null 2>&1
[ "$(grep -c 'hash-object' "$git_calls")" -eq 1 ] || fail "hashing 40 files used $(grep -c 'hash-object' "$git_calls") hash-object processes"
ok "hashing 40 untracked files uses one hash-object process"

cap_main="$work/cap-main"
cap_wt="$work/cap-wt"
mkdir -p "$cap_main"
git_clean -C "$cap_main" init -q -b main
git_clean -C "$cap_main" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
git_clean -C "$cap_main" worktree add -q "$cap_wt" -b cap-branch
mkdir "$cap_main/ud"
for n in $(seq 1 600); do : > "$cap_main/ud/f$n"; done
out=$(launch "$cap_wt")
printf '%s\n' "$out" | grep -Fq 'check skipped for disp-launch: 600 paths over cap 500' || fail "a baseline over the cap was not reported: $out"
cap_event=$(MOGUI_STATE_DIR="$state" bash "$rdispatch" --ledger-event worker_done --dispatch-id disp-launch 2>&1)
printf '%s\n' "$cap_event" | grep -Fq '600 paths over cap 500' || fail "the event did not report the capped baseline: $cap_event"
grep -F '"job_id":"disp-launch"' "$state/dispatch-ledger.jsonl" | grep -Fq '"main_checkout_check":"skipped:600 paths over cap 500"' || fail "ledger row lacks the over-cap skip"
ok "a baseline over the path cap records skipped:<n> paths over cap <cap> and says so"
rm -rf "${cap_main:?}/ud"
mkdir "$cap_main/ud"
printf 'one\n' > "$cap_main/ud/a"
out=$(
  {
    echo 'set -u'
    printf 'STATE_DIR=%q\n' "$state"
    printf '%s\n' "$helpers"
    printf 'record_main_checkout_baseline disp-late %q\n' "$cap_wt"
    printf 'for n in $(seq 1 600); do : > %q/ud/g$n; done\n' "$cap_main"
    echo 'check_main_checkout_after_round disp-late; echo "CHECK=$MAIN_CHECKOUT_CHECK"'
  } > "$work/late.sh"
  bash "$work/late.sh" 2>&1
)
printf '%s\n' "$out" | grep -Fq 'CHECK=skipped:601 paths over cap 500' || fail "a snapshot over the cap at the round end was not recorded as skipped: $out"
ok "a round-end snapshot over the path cap records skipped too"

# ---------------------------------------------------------------- #464
rule_block=$(awk '/^# 1\.6e report-body/{f=1} f{print} f&&/^echo "📎 report bodies/{exit}' "$dispatch")
[ -n "$rule_block" ] || fail "could not extract the report-body block"
spec=$(
  SPEC="base brief"
  eval "$rule_block" >/dev/null
  printf '%s' "$SPEC"
)
printf '%s' "$spec" | grep -Fq -- '--body-file <path>' || fail "brief does not name --body-file: $spec"
printf '%s' "$spec" | grep -Fq 'backtick' || fail "brief does not say why: $spec"
printf '%s' "$spec" | grep -Fq -- '--question' || fail "brief does not cover ask: $spec"
rule_line=$(grep -F 'REPORT_BODY_RULE="' "$dispatch")
case "$rule_line" in *'`'*|*'$('*) fail "the brief text holds a backtick or command substitution, which dispatch itself would run";; esac
ok "every brief carries the --body-file rule, written without shell-active characters"

# ---------------------------------------------------------------- #296
capture_fn=$(extract_fn "$dispatch" capture_codex_shared_git_surface)
warn_fn=$(extract_fn "$dispatch" warn_codex_shared_git_surface_changes)
surface_vars=$(grep -E '^CODEX_(SHARED_GIT_DIR|SHARED_GIT_CONFIG_HASH|SHARED_GIT_HOOKS_LISTING|SHARED_GIT_SURFACE_CAPTURED)=' "$dispatch")
[ -n "$capture_fn" ] && [ -n "$warn_fn" ] || fail "could not extract the shared git surface functions"

fresh_shared() {
  rm -rf "${work:?}/shared"
  mkdir -p "$work/shared/hooks/sub" "$work/shared/info"
  printf '[core]\n\trepositoryformatversion = 0\n[remote "origin"]\n\turl = u\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n[branch "main"]\n\tremote = origin\n' > "$work/shared/config"
  : > "$work/shared/hooks/original"
  : > "$work/shared/hooks/sub/inner"
  : > "$work/shared/info/exclude"
}

surface_output() { # $1: shell run between the two captures, with $S set to the shared dir
  fresh_shared
  {
    echo 'set -u'
    printf '%s\n' "$surface_vars" "$capture_fn" "$warn_fn"
    printf 'S=%q\n' "$work/shared"
    printf 'CODEX_SHARED_GIT_DIR=%q\n' "$work/shared"
    echo 'capture_codex_shared_git_surface "$CODEX_SHARED_GIT_DIR"'
    printf '%s\n' "$1"
    echo 'warn_codex_shared_git_surface_changes'
  } > "$work/surface.sh"
  bash "$work/surface.sh" 2>&1
}

expect_warning() { # $1: label, $2: mutation, $3: text the warning must hold
  local output
  output=$(surface_output "$2")
  printf '%s\n' "$output" | grep -Fq "$3" || fail "$1: expected '$3', got: $output"
  ok "$1"
}

out=$(surface_output ':')
[ -z "$out" ] || fail "unchanged surface warned: $out"
out=$(surface_output 'printf "[branch \"feat\"]\n\tremote = origin\n\tmerge = refs/heads/feat\n" >> "$S/config"; sed -i.bak "s#fetch = .*#fetch = +refs/heads/feat:refs/remotes/origin/feat#" "$S/config"')
[ -z "$out" ] || fail "a branch.* and remote fetch write warned: $out"
ok "git push -u / checkout -b / fetch style config writes do not warn"

expect_warning "a remote url change warns (only remote fetch lines are ignored)" \
  'sed -i.bak "s#url = u#url = https://elsewhere.invalid/r.git#" "$S/config"' 'config hash'
expect_warning "a security-relevant config key warns" \
  'printf "[core]\n\thooksPath = /elsewhere\n" >> "$S/config"' 'config hash'
expect_warning "an unrecognised config section still warns" \
  'printf "[alias]\n\tx = !true\n" >> "$S/config"' 'config hash'
expect_warning "a new config.worktree warns" \
  'printf "[core]\n\tfsmonitor = x\n" > "$S/config.worktree"' 'config hash'
expect_warning "a file inside a hooks subdirectory warns" \
  'printf "changed\n" > "$S/hooks/sub/inner"' 'hooks listing'
expect_warning "info/exclude warns" \
  'printf "changed\n" > "$S/info/exclude"' 'hooks listing'
expect_warning "more entries than the cap say the comparison was skipped" \
  'for n in $(seq 1 300); do : > "$S/hooks/h$n"; done' 'exceeds the entry cap'

# ---------------------------------------------------------------- mutants
if [ "${MUTANT_EXPECTED:-0}" != 1 ]; then
  mutant_must_fail() { # $1: label, $2: sed expression; the edit must change the file
    local mutant="$work/mutant-dispatch"
    sed "$2" "$dispatch" > "$mutant"
    cmp -s "$dispatch" "$mutant" && fail "mutant '$1' changed nothing"
    # The run must stop on one of this script's own assertions ("FAIL: ..."),
    # not on a syntax error or a missing file in the mutated copy.
    local mutant_out mutant_status=0
    mutant_out=$(MUTANT_EXPECTED=1 DISPATCH="$mutant" bash "$self" 2>&1) || mutant_status=$?
    [ "$mutant_status" -ne 0 ] || fail "mutant '$1' survived"
    printf '%s\n' "$mutant_out" | grep -q '^FAIL: ' || fail "mutant '$1' stopped without one of this script's assertions: $(printf '%s\n' "$mutant_out" | tail -n 2)"
    echo "ok   : mutant failed as expected: $1 (MUTANT_EXPECTED=1 DISPATCH=<mutated dispatch> $(basename "$self"))"
  }
  mutant_must_fail "round-end event skips the main checkout check" \
    's/^        check_main_checkout_after_round "\$LEDGER_EVENT_DISPATCH_ID"$/        :/'
  mutant_must_fail "launch skips the baseline" \
    '/^\[ "\$CHECK_ONLY" = 1 \] || record_main_checkout_baseline "\$DISP"/d'
  mutant_must_fail "a repeated worker_done is not recognised" \
    's/^  \[ -f "\$LEDGER" \] && grep -F/  false \&\& grep -F/'
  mutant_must_fail "the already-recorded path keeps the baseline" \
    '/^          drop_main_checkout_baseline "\$LEDGER_EVENT_DISPATCH_ID"$/d'
  mutant_must_fail "the worker_done guard reads outside the ledger lock" \
    's/^      if \[ -z "\${DISPATCH_LEDGER_LOCK_FD:-}" \]; then$/      if false; then/'
  mutant_must_fail "a failed settle is counted as recorded" \
    "s/grep -Fvq '\"settle_failed\":true'/grep -Fq '\"kind\":\"worker_done\"'/"
  mutant_must_fail "a reap after worker_done is not told the check already ran" \
    's/MAIN_CHECKOUT_CHECK=already-ran/MAIN_CHECKOUT_CHECK=skipped:no baseline/'
  mutant_must_fail "hashing forks one process per file" \
    's#printf .%s\\n. "\${paths\[@\]}" | env -u GIT_DIR -u GIT_COMMON_DIR git -C "\$1" hash-object --stdin-paths#for p in "${paths[@]}"; do echo "$p" | git -C "$1" hash-object --stdin-paths; done#'
  mutant_must_fail "the path cap is removed" \
    's/^MAIN_CHECKOUT_PATH_CAP=500$/MAIN_CHECKOUT_PATH_CAP=100000/'
  mutant_must_fail "an over-cap snapshot at the round end reads as unreadable" \
    '/^  \[ "\$current_status" -ne 3 \] || /d'
  mutant_must_fail "content hash is ignored" \
    "s/printf '%s\\\\t%s\\\\n' \"\\\$line\" \"\\\$hash\"/printf '%s\\\\t%s\\\\n' \"\\\$line\" same/"
  mutant_must_fail "every ' -> ' in a status path is read as a rename" \
    's/^      R?|C?|?R|?C) path=\${path##\* -> } ;;$/      *) path=${path##* -> } ;;/'
  mutant_must_fail "untracked files are not listed one by one" \
    's/status --porcelain -uall/status --porcelain/'
  mutant_must_fail "an unreadable status at the round end reads as no change" \
    's/{ echo "\$MAIN_CHECKOUT_UNREADABLE_LINE"; return 0; }/{ return 0; }/'
  mutant_must_fail "an unreadable status at baseline time is not reported" \
    's/^    \*) echo "WARNING: main checkout baseline unavailable.*/    *) : ;;/'
  mutant_must_fail "a launch with no worktree path is silent" \
    '/^  if \[ -z "\$2" \]; then$/,/^  fi$/d'
  mutant_must_fail "a missing baseline is silent" \
    '/^    echo "WARNING: main checkout check skipped for dispatch/d'
  mutant_must_fail "the skip is not in the ledger row" \
    's/^    MAIN_CHECKOUT_CHECK="skipped:/    MAIN_CHECKOUT_UNUSED="skipped:/'
  mutant_must_fail "git status may refresh the index" \
    's/git --no-optional-locks -C/git -C/'
  mutant_must_fail "every remote line is ignored" \
    's/(in_remote and not header and FETCH_KEY.match(line))/(in_remote and not header)/'
  mutant_must_fail "brief drops --body-file" \
    's/pass --body-file <path>, or/pass a path, or/'
  mutant_must_fail "brief text runs a command" \
    's/pass --question with single-quoted text\./pass --question with single-quoted text `true`./'
  mutant_must_fail "branch and fetch config writes count" \
    's/body = transform(content) if transform else content/body = content/'
  mutant_must_fail "config.worktree is not read" \
    's/for name in ("config", "config.worktree")/for name in ("config",)/'
  mutant_must_fail "info/ is not listed" \
    's/for name in ("hooks", "info")/for name in ("hooks",)/'
  mutant_must_fail "hook subdirectories are not walked" \
    's/^        dirnames.sort()$/        dirnames[:] = []/'
  mutant_must_fail "entry cap removed" \
    's/^MAX_LISTING_ENTRIES = 128$/MAX_LISTING_ENTRIES = 100000/'
fi
echo "dispatch worker-round regression tests passed"
