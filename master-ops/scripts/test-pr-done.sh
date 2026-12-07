#!/usr/bin/env bash
# Regression coverage for post-merge worktree cleanup.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PR_DONE="${PR_DONE_OVERRIDE:-$SCRIPT_DIR/pr-done}"
if ! T="$(mktemp -d)"; then
  echo "test-pr-done: failed to create temporary directory" >&2
  exit 2
fi
trap 'rm -rf "${T:?}"' EXIT
TEST_BIN="$T/bin"
TEST_REPOSITORY="owner/repo"
TEST_GIT_EMAIL="pr-done-test@example.invalid"
TEST_GIT_NAME="pr-done test"
CFG="$T/instance-runtime.json"
ACTOR_JSON='{"tracker_dispatch_actor":"fixed-dispatch","tracker_dispatch_actor_aliases":["old-dispatch"]}'
CARD_OK="mg""m-okp1"
CARD_FOLLOWUP="mg""m-followup"
CARD_MIGRATION="mg""m-migration"
CARD_LEDGER_A="mg""m-ledger-a"
CARD_UNRELATED="mg""m-unrelated"
CARD_SHOW_FAIL="mg""m-show-fail"
CARD_LEDGER_B="mg""m-ledger-b"
CARD_OTHER="mg""m-other"
CARD_CLOSED="mg""m-closed"

# Distinct from every fixture PR head, so a close reason built from headRefOid cannot match.
TEST_MERGE_SHA_FIXTURE="0123456789abcdef0123456789abcdef01234567"

F=0
ok() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; F=1; }

mkdir -p "$TEST_BIN"
cat >"$TEST_BIN/gh" <<'EOF'
#!/usr/bin/env bash
set -u
printf 'gh %s\n' "$*" >>"$TEST_LOG"
printf '%s\n' '{"state":"'"${GH_STATE:-MERGED}"'","headRefOid":"'"${TEST_PR_HEAD}"'","headRefName":"'"${TEST_PR_HEAD_NAME}"'","mergeCommit":{"oid":"'"${TEST_MERGE_SHA}"'"}}'
EOF
cat >"$TEST_BIN/orca" <<'EOF'
#!/usr/bin/env bash
set -u
printf 'orca %s\n' "$*" >>"$TEST_LOG"
if [ "${1:-}" = "worktree" ] && [ "${2:-}" = "rm" ]; then
  git -C "$TEST_CHECKOUT" worktree remove --force "$TEST_WORKTREE"
  if [ "${ADD_BRANCH_WORKTREE_ON_REMOVE:-}" = 1 ]; then
    git -C "$TEST_CHECKOUT" worktree add --quiet "$TEST_SECOND_WORKTREE" "$TEST_PR_HEAD_NAME"
  fi
  if [ "${MOVE_BRANCH_ON_REMOVE:-}" = 1 ]; then
    moved_tree="$(git -C "$TEST_CHECKOUT" rev-parse "$TEST_PR_HEAD^{tree}")"
    moved_commit="$(printf 'moved\n' | git -C "$TEST_CHECKOUT" commit-tree "$moved_tree" -p "$TEST_PR_HEAD")"
    git -C "$TEST_CHECKOUT" update-ref "refs/heads/$TEST_PR_HEAD_NAME" "$moved_commit"
  fi
fi
EOF
cat >"$TEST_BIN/bd" <<'EOF'
#!/usr/bin/env bash
set -u
printf 'bd %s\n' "$*" >>"$TEST_LOG"
stub_actor=""
stub_previous=""
for stub_arg in "$@"; do
  if [ "$stub_previous" = "--actor" ]; then
    stub_actor="$stub_arg"
  fi
  stub_previous="$stub_arg"
done
if [ "${1:-}" = recall ]; then
  if [ "${2:-}" = "${BD_SHAPE_PRESENT_KEY:-}" ]; then
    printf '%s\n' "${BD_SHAPE_VALUE:-shape-value}"
    exit 0
  fi
  printf 'No memory with key "%s"\n' "$2" >&2
  exit 1
fi
if [ "${1:-}" = memories ] && [ "${2:-}" = --json ]; then
  printf '{\n  "memories": {\n    "%s": "%s"\n  }\n}\n' \
    "${BD_SHAPE_PRESENT_KEY:-shape-key}" "${BD_SHAPE_VALUE:-shape-value}"
  exit 0
fi
if [ "${1:-}" = kv ] && [ "${2:-}" = get ] \
    && [ "${3:-}" = "${BD_SHAPE_ABSENT_KEY:-}" ]; then
  printf '%s (not set)\n' "$3" >&2
  exit 1
fi
if [ "${1:-}" = show ]; then
  if [ "${BD_SHOW_FAIL:-}" = 1 ]; then
    printf 'bd show failed for %s\n' "$2" >&2
    exit 1
  fi
  if [ "${2:-}" = "${BD_CLOSED_CARD:-}" ]; then
    printf '[\n  {"id":"%s","status":"closed"}\n]\n' "$2"
  elif [ -n "${BD_HOLDER:-}" ]; then
    printf '[\n  {"id":"%s","status":"open","assignee":"%s"}\n]\n' "$2" "$BD_HOLDER"
  else
    printf '[\n  {"id":"%s","status":"open"}\n]\n' "$2"
  fi
fi
if [ "${1:-}" = close ] && [ -n "${BD_HOLDER:-}" ] && [ "$stub_actor" != "$BD_HOLDER" ]; then
  printf 'cannot close %s: assignee is "%s", actor is "%s"\n' "$2" "$BD_HOLDER" "$stub_actor" >&2
  exit 1
fi
EOF
chmod +x "$TEST_BIN/gh" "$TEST_BIN/orca" "$TEST_BIN/bd"
export PATH="$TEST_BIN:$PATH"

make_repo() {
  local name="$1"
  local origin="$T/$name-origin.git" repo="$T/$name-repo" wt="$T/$name-wt"
  git init --quiet --bare --initial-branch=main "$origin"
git clone --quiet "$origin" "$repo" 2>/dev/null
  git -C "$repo" config user.email "$TEST_GIT_EMAIL"
  git -C "$repo" config user.name "$TEST_GIT_NAME"
  printf 'base\n' >"$repo/README.md"
  git -C "$repo" add README.md
  git -C "$repo" commit --quiet -m base
  git -C "$repo" push --quiet origin HEAD:main
  git -C "$repo" branch -M main
  TEST_PR_HEAD_NAME="merge-ready-tool"
  git -C "$repo" worktree add --quiet -b "$TEST_PR_HEAD_NAME" "$wt" main
  TEST_CHECKOUT="$repo"
  TEST_WORKTREE="$wt"
  TEST_PR_HEAD="$(git -C "$wt" rev-parse HEAD)"
  TEST_MERGE_SHA="$TEST_MERGE_SHA_FIXTURE"
  TEST_GIT_COMMON_DIR="$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir)"
  TEST_LOG="$T/$name.log"
  TEST_LEDGER="$T/$name-ledger.jsonl"
  : >"$TEST_LOG"
  : >"$TEST_LEDGER"
  export TEST_CHECKOUT TEST_WORKTREE TEST_PR_HEAD TEST_PR_HEAD_NAME TEST_MERGE_SHA TEST_GIT_COMMON_DIR TEST_LOG TEST_LEDGER
}

add_ignored_fixture() {
  printf 'dist/\n' >"$TEST_WORKTREE/.gitignore"
  git -C "$TEST_WORKTREE" add .gitignore
  git -C "$TEST_WORKTREE" commit --quiet -m "ignore build output"
  TEST_PR_HEAD="$(git -C "$TEST_WORKTREE" rev-parse HEAD)"
  TEST_MERGE_SHA="$TEST_MERGE_SHA_FIXTURE"
  mkdir -p "$TEST_WORKTREE/dist"
  printf 'build output\n' >"$TEST_WORKTREE/dist/output.txt"
  export TEST_PR_HEAD TEST_MERGE_SHA
}

run_done() {
  local name="$1" expected_rc="$2" card_args="${3:-}"
  GH_STATE="${GH_STATE:-MERGED}" "$PR_DONE" --repo "$TEST_REPOSITORY" --pr 7 --worktree "$TEST_WORKTREE" --checkout "$TEST_CHECKOUT" --ledger "$TEST_LEDGER" $card_args >"$T/$name.out" 2>&1
  local rc=$?
  if [ "$rc" -eq "$expected_rc" ]; then
    ok "$name exits $expected_rc"
  else
    fail "$name exits $rc, expected $expected_rc: $(cat "$T/$name.out")"
  fi
}

make_repo clean
GH_STATE=MERGED run_done clean 0 "--card $CARD_OK --card $CARD_FOLLOWUP"
[ ! -d "$TEST_WORKTREE" ] || fail "clean path left the worktree"
if git -C "$TEST_CHECKOUT" show-ref --verify --quiet "refs/heads/$TEST_PR_HEAD_NAME"; then
  fail "clean path left the branch"
else
  ok "clean path removes the branch after the worktree"
fi
grep -q '^orca terminal close ' "$TEST_LOG" || fail "clean path did not close terminals"
grep -q '^orca worktree rm ' "$TEST_LOG" || fail "clean path did not remove the worktree through Orca"
terminal_line="$(grep -n '^orca terminal close ' "$TEST_LOG" | cut -d: -f1)"
remove_line="$(grep -n '^orca worktree rm ' "$TEST_LOG" | cut -d: -f1)"
[ -n "$terminal_line" ] && [ -n "$remove_line" ] && [ "$terminal_line" -lt "$remove_line" ] || fail "clean path closed terminals after removal"
grep -Fq "bd close $CARD_OK --reason ${TEST_REPOSITORY}#7 merged $TEST_MERGE_SHA" "$TEST_LOG" || fail "first card was not closed with the merge sha"
grep -Fq "bd close $CARD_FOLLOWUP --reason ${TEST_REPOSITORY}#7 merged $TEST_MERGE_SHA" "$TEST_LOG" || fail "second card was not closed with the merge sha"

make_repo migration
printf '%s\n' "$ACTOR_JSON" >"$CFG"
export MOGUI_INSTANCE_RUNTIME_CONFIG="$CFG"
BD_HOLDER=old-dispatch BEADS_ACTOR=master-gen44 GH_STATE=MERGED run_done migration 0 "--card $CARD_MIGRATION"
grep -q "bd close $CARD_MIGRATION --reason ${TEST_REPOSITORY}#7 merged $TEST_MERGE_SHA .*--actor fixed-dispatch" "$TEST_LOG" \
  || fail "migration did not try the configured dispatcher actor"
grep -q "bd close $CARD_MIGRATION --reason ${TEST_REPOSITORY}#7 merged $TEST_MERGE_SHA .*--actor old-dispatch" "$TEST_LOG" \
  || fail "migration did not retry through the configured alias holder"
unset BD_HOLDER MOGUI_INSTANCE_RUNTIME_CONFIG

make_repo unrelated-holder
printf '%s\n' "$ACTOR_JSON" >"$CFG"
export MOGUI_INSTANCE_RUNTIME_CONFIG="$CFG"
BD_HOLDER=unrelated BEADS_ACTOR=master-gen45 GH_STATE=MERGED run_done unrelated-holder 2 "--card $CARD_UNRELATED"
[ -d "$TEST_WORKTREE" ] || fail "unrelated holder failure removed the worktree before card recovery"
grep -q '^FAIL card close: worktree is retained for recovery$' "$T/unrelated-holder.out" \
  || fail "unrelated holder failure did not report that the worktree was retained"
if grep -q '^orca ' "$TEST_LOG"; then fail "unrelated holder failure ran destructive cleanup before card close"; fi
[ "$(grep -c "bd close $CARD_UNRELATED " "$TEST_LOG")" -eq 1 ] \
  || fail "unrelated holder was retried"
unset BD_HOLDER MOGUI_INSTANCE_RUNTIME_CONFIG

make_repo show-fail
printf '%s\n' "$ACTOR_JSON" >"$CFG"
export MOGUI_INSTANCE_RUNTIME_CONFIG="$CFG"
BD_HOLDER=old-dispatch BD_SHOW_FAIL=1 BEADS_ACTOR=master-gen46 GH_STATE=MERGED run_done show-fail 2 "--card $CARD_SHOW_FAIL"
grep -q "cannot close $CARD_SHOW_FAIL: assignee is \"old-dispatch\", actor is \"fixed-dispatch\"" "$T/show-fail.out" \
  || fail "bd show failure did not preserve the original close refusal"
[ "$(grep -c "bd close $CARD_SHOW_FAIL " "$TEST_LOG")" -eq 1 ] \
  || fail "bd show failure retried close"
unset BD_HOLDER BD_SHOW_FAIL MOGUI_INSTANCE_RUNTIME_CONFIG

make_repo ledger-cards
printf '%s\n' \
  '{"card":"'"$CARD_LEDGER_A"'","worktree_branch":"'"$TEST_PR_HEAD_NAME"'","git_common_dir":"'"$TEST_GIT_COMMON_DIR"'"}' \
  '{"card":"'"$CARD_LEDGER_A"'","worktree_branch":"'"$TEST_PR_HEAD_NAME"'","git_common_dir":"'"$TEST_GIT_COMMON_DIR"'"}' \
  '{"card":"'"$CARD_LEDGER_B"'","worktree_branch":"other-branch","git_common_dir":"'"$TEST_GIT_COMMON_DIR"'"}' \
  '{"card":"'"$CARD_OTHER"'","worktree_branch":"'"$TEST_PR_HEAD_NAME"'","git_common_dir":"'"$T/another-repo/.git"'"}' \
  '{"card":"'"$CARD_CLOSED"'","worktree_branch":"'"$TEST_PR_HEAD_NAME"'","git_common_dir":"'"$TEST_GIT_COMMON_DIR"'"}' >"$TEST_LEDGER"
BD_CLOSED_CARD="$CARD_CLOSED"
export BD_CLOSED_CARD
GH_STATE=MERGED run_done ledger-cards 0
grep -Fq "bd close $CARD_LEDGER_A --reason ${TEST_REPOSITORY}#7 merged $TEST_MERGE_SHA" "$TEST_LOG" || fail "ledger card A was not closed"
[ "$(grep -c "bd close $CARD_LEDGER_A " "$TEST_LOG")" -eq 1 ] || fail "duplicate ledger card A was closed more than once"
if grep -q "bd close $CARD_LEDGER_B " "$TEST_LOG"; then fail "ledger card from another branch was closed"; fi
if grep -q "bd close $CARD_OTHER " "$TEST_LOG"; then fail "ledger card from another repository was closed"; fi
grep -q "skip card $CARD_CLOSED: already closed" "$T/ledger-cards.out" || fail "closed ledger card was not skipped"
if grep -q "bd close $CARD_CLOSED " "$TEST_LOG"; then fail "closed ledger card was closed again"; fi
unset BD_CLOSED_CARD

make_repo no-ledger-card
GH_STATE=MERGED run_done no-ledger-card 0
grep -q "^no ledger card for $TEST_PR_HEAD_NAME$" "$T/no-ledger-card.out" || fail "missing ledger card line was not printed"
if grep -q '^bd close ' "$TEST_LOG"; then fail "no-ledger-card path attempted a tracker close"; fi

make_repo branch-mismatch
TEST_PR_HEAD_NAME="different-branch"; export TEST_PR_HEAD_NAME
GH_STATE=MERGED run_done branch-mismatch 1
[ -d "$TEST_WORKTREE" ] || fail "branch mismatch refusal removed the worktree"
grep -q '^FAIL worktree branch:' "$T/branch-mismatch.out" || fail "branch mismatch refusal was not reported"
if grep -q '^orca ' "$TEST_LOG"; then fail "branch mismatch refusal closed or removed anything"; else ok "branch mismatch refuses before cleanup"; fi

make_repo detached
git -C "$TEST_WORKTREE" checkout --detach --quiet
GH_STATE=MERGED run_done detached 1
[ -d "$TEST_WORKTREE" ] || fail "detached refusal removed the worktree"
grep -q '^FAIL worktree branch: worktree is detached' "$T/detached.out" || fail "detached refusal was not reported"
if grep -q '^orca ' "$TEST_LOG"; then fail "detached refusal closed or removed anything"; else ok "detached worktree refuses before cleanup"; fi

make_repo open
GH_STATE=OPEN run_done not-merged 1
[ -d "$TEST_WORKTREE" ] || fail "not-merged refusal removed the worktree"
grep -q '^FAIL pr state:' "$T/not-merged.out" || fail "not-merged refusal was not reported"
if grep -q '^orca ' "$TEST_LOG"; then fail "not-merged refusal ran cleanup"; else ok "not-merged refusal runs no cleanup"; fi

make_repo dirty
printf 'uncommitted\n' >"$TEST_WORKTREE/dirty.txt"
GH_STATE=MERGED run_done dirty 1
[ -d "$TEST_WORKTREE" ] || fail "dirty refusal removed the worktree"
grep -q '^FAIL worktree status:' "$T/dirty.out" || fail "dirty refusal was not reported"
if grep -q '^orca ' "$TEST_LOG"; then fail "dirty refusal closed or removed a dirty worktree"; else ok "dirty refusal stops before terminal close"; fi

make_repo ignored
add_ignored_fixture
GH_STATE=MERGED run_done ignored 1
[ -d "$TEST_WORKTREE" ] || fail "ignored-file refusal removed the worktree"
grep -q '^FAIL worktree status: ignored files are present' "$T/ignored.out" || fail "ignored-file refusal was not named"
grep -q '^!! dist/' "$T/ignored.out" || fail "ignored file was not listed"
if grep -q '^orca ' "$TEST_LOG"; then fail "ignored-file refusal closed or removed anything"; else ok "ignored-file refusal stops before terminal close"; fi

make_repo allow-ignored
add_ignored_fixture
GH_STATE=MERGED run_done allow-ignored 0 "--allow-ignored"
[ ! -d "$TEST_WORKTREE" ] || fail "allow-ignored did not remove the worktree"
ok "allow-ignored permits cleanup"

make_repo missing-merge
TEST_MERGE_SHA=""; export TEST_MERGE_SHA
GH_STATE=MERGED run_done missing-merge 2
[ -d "$TEST_WORKTREE" ] || fail "missing merge sha removed the worktree"
grep -q '^FAIL merge commit:' "$T/missing-merge.out" || fail "missing merge sha refusal was not reported"
if grep -q '^orca ' "$TEST_LOG"; then fail "missing merge sha closed or removed anything"; else ok "missing merge sha stops before cleanup"; fi

make_repo extra
base_head="$TEST_PR_HEAD"
printf 'extra\n' >"$TEST_WORKTREE/extra.txt"
git -C "$TEST_WORKTREE" add extra.txt
git -C "$TEST_WORKTREE" commit --quiet -m extra
TEST_PR_HEAD="$base_head"; export TEST_PR_HEAD
GH_STATE=MERGED run_done extra-commit 1
[ -d "$TEST_WORKTREE" ] || fail "unreachable-commit refusal removed the worktree"
grep -q '^FAIL worktree history: commits are not reachable' "$T/extra-commit.out" || fail "unreachable commit was not named"

make_repo ledger-error
TEST_LEDGER="$T/ledger-error"; mkdir -p "$TEST_LEDGER"; export TEST_LEDGER
GH_STATE=MERGED run_done ledger-error 2
[ -d "$TEST_WORKTREE" ] || fail "ledger read failure removed the worktree"
grep -q '^FAIL dispatch ledger: cannot read dispatch ledger:' "$T/ledger-error.out" \
  || fail "ledger read failure was not reported"
if grep -q '^orca ' "$TEST_LOG"; then fail "ledger read failure ran cleanup"; fi

make_repo ledger-invalid
printf '\377\n' >"$TEST_LEDGER"
GH_STATE=MERGED run_done ledger-invalid 2
[ -d "$TEST_WORKTREE" ] || fail "invalid ledger encoding removed the worktree"
grep -q '^FAIL dispatch ledger: cannot read dispatch ledger:' "$T/ledger-invalid.out" \
  || fail "invalid ledger encoding was not reported"
if grep -q '^orca ' "$TEST_LOG"; then fail "invalid ledger encoding ran cleanup"; fi

make_repo git-env
export GIT_DIR="$T/missing.git" GIT_WORK_TREE="$T/missing-tree" GIT_COMMON_DIR="$T/missing-common"
GH_STATE=MERGED run_done git-env 0
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
[ ! -d "$TEST_WORKTREE" ] || fail "inherited Git environment blocked cleanup"

make_repo checkout-mismatch
foreign="$T/foreign-checkout"
git init --quiet --initial-branch=main "$foreign"
git -C "$foreign" config user.email "$TEST_GIT_EMAIL"
git -C "$foreign" config user.name "$TEST_GIT_NAME"
printf 'foreign\n' >"$foreign/README.md"
git -C "$foreign" add README.md
git -C "$foreign" commit --quiet -m foreign
TEST_CHECKOUT="$foreign"; export TEST_CHECKOUT
GH_STATE=MERGED run_done checkout-mismatch 1
[ -d "$TEST_WORKTREE" ] || fail "checkout repository mismatch removed the worktree"
grep -q '^FAIL checkout Git common directory:' "$T/checkout-mismatch.out" \
  || fail "checkout repository mismatch was not reported"
if grep -q '^orca ' "$TEST_LOG"; then fail "checkout repository mismatch ran cleanup"; fi

make_repo branch-race
MOVE_BRANCH_ON_REMOVE=1 GH_STATE=MERGED run_done branch-race 2
[ ! -d "$TEST_WORKTREE" ] || fail "branch race did not remove the worktree before revalidation"
grep -q '^FAIL branch safety:' "$T/branch-race.out" \
  || fail "branch race was not reported"
grep -q '^orca worktree rm ' "$TEST_LOG" || fail "branch race did not reach worktree removal"

make_repo checked-out-branch
TEST_SECOND_WORKTREE="$T/checked-out-branch-second"; export TEST_SECOND_WORKTREE
ADD_BRANCH_WORKTREE_ON_REMOVE=1 GH_STATE=MERGED run_done checked-out-branch 2
[ -d "$TEST_SECOND_WORKTREE" ] || fail "checked-out branch race did not create the second worktree"
git -C "$TEST_CHECKOUT" show-ref --verify --quiet "refs/heads/$TEST_PR_HEAD_NAME" \
  || fail "checked-out branch race deleted the branch"
grep -q '^FAIL delete branch: .*remains checked out in another worktree' "$T/checked-out-branch.out" \
  || fail "checked-out branch race was not reported"

make_repo branch-config
git -C "$TEST_CHECKOUT" config "branch.$TEST_PR_HEAD_NAME.remote" origin
git -C "$TEST_CHECKOUT" config "branch.$TEST_PR_HEAD_NAME.merge" "refs/heads/main"
GH_STATE=MERGED run_done branch-config 0
if git -C "$TEST_CHECKOUT" config --get-regexp "^branch\\.$TEST_PR_HEAD_NAME\\." >/dev/null 2>&1; then
  fail "branch cleanup left branch config behind"
else
  ok "branch cleanup removes branch config"
fi

if grep -Eq '^FAIL branch safety: worktree was removed, but .*branch was retained$' "$T/branch-race.out"; then
  ok "branch safety message names the removed worktree and retained branch"
else
  fail "branch safety message does not describe the post-removal outcome"
fi

make_repo branch-race-update-ref
if [ -z "${REAL_GIT_BIN:-}" ]; then
  REAL_GIT_BIN="$(command -v git)"
  export REAL_GIT_BIN
fi
cat >"$TEST_BIN/git" <<'EOF'
#!/usr/bin/env bash
set -u
if [ "${MOVE_BRANCH_ON_UPDATE_REF:-}" = 1 ] && [ "${1:-}" = "-C" ] && [ "${3:-}" = "update-ref" ]; then
  moved_tree="$("$REAL_GIT_BIN" -C "$TEST_CHECKOUT" rev-parse "$TEST_PR_HEAD^{tree}")"
  moved_commit="$(printf 'moved after ancestry\n' | "$REAL_GIT_BIN" -C "$TEST_CHECKOUT" commit-tree "$moved_tree" -p "$TEST_PR_HEAD")"
  "$REAL_GIT_BIN" -C "$TEST_CHECKOUT" update-ref "refs/heads/$TEST_PR_HEAD_NAME" "$moved_commit"
fi
exec "$REAL_GIT_BIN" "$@"
EOF
chmod +x "$TEST_BIN/git"
MOVE_BRANCH_ON_UPDATE_REF=1 GH_STATE=MERGED run_done branch-race-update-ref 2
[ ! -d "$TEST_WORKTREE" ] || fail "update-ref branch race did not remove the worktree"
grep -q '^FAIL delete branch:' "$T/branch-race-update-ref.out" \
  || fail "update-ref branch race was not reported"
if ! moved_branch_tip="$(git -C "$TEST_CHECKOUT" rev-parse --verify "refs/heads/$TEST_PR_HEAD_NAME" 2>/dev/null)"; then
  fail "update-ref branch race deleted the moved branch"
elif [ "$moved_branch_tip" = "$TEST_PR_HEAD" ]; then
  fail "update-ref branch race did not retain the moved commit"
else
  ok "update-ref branch race retains the moved branch commit"
fi

make_repo checkout-branch
git -C "$TEST_CHECKOUT" checkout --quiet -b staging
GH_STATE=MERGED run_done checkout-branch 1
[ -d "$TEST_WORKTREE" ] || fail "non-main checkout refusal removed the worktree"
grep -q '^FAIL branch safety: checkout is on staging; cleanup requires main$' "$T/checkout-branch.out" \
  || fail "non-main checkout refusal was not reported"
if grep -q '^orca ' "$TEST_LOG"; then fail "non-main checkout refusal ran cleanup"; fi

if [ -z "${SKIP_FAILABILITY:-}" ]; then
  # Run the dirty-worktree mutant through the complete suite. The forced Orca
  # fixture removes the path only when the production refusal was removed.
  mutant="$T/pr-done-dirty-mutant"
  sed 's/if dirty:/if False:/' "$PR_DONE" >"$mutant"
  chmod +x "$mutant"
  if SKIP_FAILABILITY=1 PR_DONE_OVERRIDE="$mutant" bash "$0" >"$T/dirty-mutant.out" 2>&1; then
    fail "dirty predicate mutant survived the regression suite"
  else
    ok "dirty predicate is covered by failability"
  fi
fi

if [ "$F" -ne 0 ]; then
  echo "test-pr-done: FAIL" >&2
  exit 1
fi
echo "test-pr-done: PASS"
