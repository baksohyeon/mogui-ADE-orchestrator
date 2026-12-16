#!/usr/bin/env bash
# Regression coverage for the merge gate wrapper. A stub merge-ready and a stub gh stand in for
# GitHub; MERGE_PR_OVERRIDE and MERGE_READY_BIN let a mutant run against the same fixtures.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MERGE_PR="${MERGE_PR_OVERRIDE:-$SCRIPT_DIR/merge-pr}"
REVIEW_REPO="Example-Org/Template-Repo"
export MERGE_PR_REVIEW_REPO="$REVIEW_REPO"
REVIEW_REPO_LOWER="example-org/template-repo"
OPS_REPO="owner/ops-repo"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

F=0
ok() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; F=1; }

mkdir -p "$T/bin"

cat >"$T/bin/merge-ready" <<'EOF'
#!/usr/bin/env bash
set -u
echo "${MR_LINE:-ok mergeable: MERGEABLE}"
exit "${MR_EXIT:-0}"
EOF
chmod +x "$T/bin/merge-ready"

# gh stub: "pr view ... --json headRefOid" resolves the full head oid (GH_HEAD_OID, default HEAD);
# "pr view ... --json mergeCommit" resolves the merge commit; "pr merge" records its own argv so a
# row can check which sha reached --match-head-commit.
cat >"$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -u
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "merge" ]; then
  : >"$GH_MARKER_DIR/merge-called"
  printf '%s\n' "$*" >"$GH_MARKER_DIR/merge-args"
  if [ "${GH_MERGE_EXIT:-0}" != "0" ]; then
    echo "gh pr merge failed" >&2
    exit "${GH_MERGE_EXIT}"
  fi
  echo "✓ Squashed and merged"
  exit 0
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "view" ]; then
  if printf '%s\n' "$*" | grep -q 'headRefOid'; then
    echo "${GH_HEAD_OID:-0123456789abcdef0123456789abcdef01234567}"
    exit "${GH_HEAD_EXIT:-0}"
  fi
  if printf '%s\n' "$*" | grep -q 'mergeCommit'; then
    echo "deadbeefcafe0123456789abcdef0123456789"
    exit 0
  fi
  if printf '%s\n' "$*" | grep -q 'headRefName'; then
    echo "${GH_HEAD_REF:-feat/x}"
    exit 0
  fi
fi
echo "unexpected gh call: $*" >&2
exit 8
EOF
chmod +x "$T/bin/gh"

# orca stub for the pane cleanup. $ORCA_TERMS lists "<handle> <branch> <frame> [worktreePath]" rows
# (frame is a file name under $ORCA_FRAMES; unset means no terminals; the path defaults to a worktree
# of the ops repository, ops-repo). "terminal list --worktree branch:X"
# answers only X's rows, a bare "terminal list" (what worker-pane-sweep reads) answers all of them,
# and every close is logged to $ORCA_CALLS. ORCA_PTY_KILLED=false answers a close that left the pty.
cat >"$T/bin/orca" <<'EOF'
#!/usr/bin/env bash
set -u
rows() { [ -n "${ORCA_TERMS:-}" ] && [ -f "$ORCA_TERMS" ] && cat "$ORCA_TERMS"; }
case "${1:-} ${2:-}" in
  "terminal list")
    branch=""
    for a in "$@"; do case "$a" in branch:*) branch="${a#branch:}";; esac; done
    if printf '%s\n' "$*" | grep -q -- '--json'; then
      printf '{"ok":true,"result":{"terminals":['
      first=1
      while read -r h b f w; do
        [ -n "$branch" ] && [ "$b" != "$branch" ] && continue
        [ "$first" -eq 1 ] || printf ','
        first=0
        printf '{"handle":"%s","worktreePath":"%s"}' "$h" "${w:-/ws/ops-repo/.orca/worktrees/x}"
      done < <(rows)
      printf ']}}\n'
    else
      while read -r h b f; do echo "$h  title-$b"; done < <(rows)
    fi
    ;;
  "terminal read")
    h=""; while [ $# -gt 0 ]; do [ "$1" = "--terminal" ] && h="$2"; shift; done
    f=$(rows | awk -v h="$h" '$1==h {print $3}')
    cat "$ORCA_FRAMES/$f"
    ;;
  "terminal close")
    h=""; while [ $# -gt 0 ]; do [ "$1" = "--terminal" ] && h="$2"; shift; done
    echo "close $h" >>"$ORCA_CALLS"
    printf '{"ok":true,"result":{"close":{"handle":"%s","ptyKilled":%s}}}\n' "$h" "${ORCA_PTY_KILLED:-true}"
    ;;
  *) echo "unexpected orca call: $*" >&2; exit 9 ;;
esac
EOF
chmod +x "$T/bin/orca"
export PATH="$T/bin:$PATH"
unset ORCA_TERMINAL_HANDLE
export WORKER_PANE_SWEEP_BIN="$SCRIPT_DIR/worker-pane-sweep"

merged() { [ -e "$1/merge-called" ]; }

HEAD="0123456789abcdef0123456789abcdef01234567"

# Row: merge-ready exit 1 refuses and never calls gh pr merge.
row1="$T/row1"
mkdir -p "$row1"
MR_EXIT=1 MR_LINE="FAIL mergeable: UNKNOWN" MERGE_READY_BIN="$T/bin/merge-ready" GH_MARKER_DIR="$row1" \
  "$MERGE_PR" --repo "$OPS_REPO" --pr 7 --verified-sha "$HEAD" >"$T/row1.out" 2>&1
row1_rc=$?
if [ "$row1_rc" -eq 1 ] && grep -q '^FAIL mergeable: UNKNOWN$' "$T/row1.out"; then
  ok "merge-ready refusal is printed"
else
  fail "merge-ready refusal was not printed (rc=$row1_rc): $(cat "$T/row1.out")"
fi
if merged "$row1"; then
  fail "gh pr merge ran after merge-ready refused"
else
  ok "gh pr merge did not run after merge-ready refused"
fi

# Row: review-repo PR without the review file refuses.
row2="$T/row2"
mkdir -p "$row2"
MR_EXIT=0 MERGE_READY_BIN="$T/bin/merge-ready" GH_MARKER_DIR="$row2" MERGE_PR_REVIEW_ROOT="$row2" \
  "$MERGE_PR" --repo "$REVIEW_REPO" --pr 9 --verified-sha "$HEAD" >"$T/row2.out" 2>&1
row2_rc=$?
if [ "$row2_rc" -eq 1 ] && grep -q 'review_record' "$T/row2.out"; then
  ok "review-repo PR without a review file refuses"
else
  fail "review-repo PR without a review file was not refused (rc=$row2_rc): $(cat "$T/row2.out")"
fi
if merged "$row2"; then
  fail "gh pr merge ran for a review-repo PR with no review file"
else
  ok "gh pr merge did not run for a review-repo PR with no review file"
fi

# Row: review-repo PR with the review record merges.
row3="$T/row3"
mkdir -p "$row3/.review"
printf 'reviewed\n' >"$row3/.review/review-9-${HEAD:0:12}.md"
MR_EXIT=0 MERGE_READY_BIN="$T/bin/merge-ready" GH_MARKER_DIR="$row3" MERGE_PR_REVIEW_ROOT="$row3" \
  "$MERGE_PR" --repo "$REVIEW_REPO" --pr 9 --verified-sha "$HEAD" >"$T/row3.out" 2>&1
row3_rc=$?
if [ "$row3_rc" -eq 0 ] && merged "$row3"; then
  ok "review-repo PR with a review record merges"
else
  fail "review-repo PR with a review record did not merge (rc=$row3_rc): $(cat "$T/row3.out")"
fi

# Row: a 0-byte, whitespace-only, or unreadable review record refuses like a missing one.
for kind in empty blank unreadable; do
  rowk="$T/row3-$kind"
  mkdir -p "$rowk/.review"
  rec="$rowk/.review/review-9-${HEAD:0:12}.md"
  case "$kind" in
    empty) : >"$rec" ;;
    blank) printf ' \n\t\n' >"$rec" ;;
    unreadable) printf 'reviewed\n' >"$rec"; chmod 000 "$rec" ;;
  esac
  if [ "$kind" = unreadable ] && [ -r "$rec" ]; then
    ok "unreadable review record row skipped (file stays readable for this user)"
    continue
  fi
  MR_EXIT=0 MERGE_READY_BIN="$T/bin/merge-ready" GH_MARKER_DIR="$rowk" MERGE_PR_REVIEW_ROOT="$rowk" \
    "$MERGE_PR" --repo "$REVIEW_REPO" --pr 9 --verified-sha "$HEAD" >"$T/row3-$kind.out" 2>&1
  rowk_rc=$?
  if [ "$rowk_rc" -eq 1 ] && grep -q 'review_record' "$T/row3-$kind.out" && ! merged "$rowk"; then
    ok "review-repo PR with a $kind review record refuses"
  else
    fail "review-repo PR with a $kind review record was not refused (rc=$rowk_rc): $(cat "$T/row3-$kind.out")"
  fi
done

# Row: ops PR with merge-ready 0 merges, no review file required.
row4="$T/row4"
mkdir -p "$row4"
MR_EXIT=0 MERGE_READY_BIN="$T/bin/merge-ready" GH_MARKER_DIR="$row4" MERGE_PR_REVIEW_ROOT="$row4" \
  "$MERGE_PR" --repo "$OPS_REPO" --pr 11 --verified-sha "$HEAD" >"$T/row4.out" 2>&1
row4_rc=$?
if [ "$row4_rc" -eq 0 ] && merged "$row4"; then
  ok "ops PR with merge-ready 0 merges"
else
  fail "ops PR with merge-ready 0 did not merge (rc=$row4_rc): $(cat "$T/row4.out")"
fi

# Row: a verified sha that is not the head refuses, through the real merge-ready.
row5="$T/row5"
mkdir -p "$row5/bin"
cat >"$row5/bin/gh" <<EOF
#!/usr/bin/env bash
set -u
if [ "\${1:-}" = "pr" ] && [ "\${2:-}" = "view" ]; then
  cat <<'JSON'
{"state":"OPEN","isDraft":false,"headRefOid":"fedcba9876543210fedcba9876543210fedcba98","mergeable":"MERGEABLE","statusCheckRollup":[{"__typename":"CheckRun","name":"CI","status":"COMPLETED","conclusion":"SUCCESS"}]}
JSON
  exit 0
fi
if [ "\${1:-}" = "api" ] && [ "\${2:-}" = "graphql" ]; then
  if printf '%s\n' "\$*" | grep -q 'statusCheckRollup'; then
    echo '{"data":{"repository":{"pullRequest":{"statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CI","status":"COMPLETED","conclusion":"SUCCESS"}],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}}}}'
    exit 0
  fi
  if printf '%s\n' "\$*" | grep -q 'reviewThreads'; then
    echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}}}'
    exit 0
  fi
  if printf '%s\n' "\$*" | grep -q 'reviews'; then
    echo '{"data":{"repository":{"pullRequest":{"reviews":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}}}'
    exit 0
  fi
fi
if [ "\${1:-}" = "pr" ] && [ "\${2:-}" = "merge" ]; then
  : >"$row5/merge-called"
  exit 0
fi
echo "unexpected gh call: \$*" >&2
exit 8
EOF
chmod +x "$row5/bin/gh"
if ! grep -q -- "--verified-sha" "$SCRIPT_DIR/merge-ready"; then
  echo "skip: scripts/merge-ready does not take --verified-sha yet, so the real-merge-ready row is not exercised"
else
(PATH="$row5/bin:$PATH" MERGE_READY_BIN="$SCRIPT_DIR/merge-ready" "$MERGE_PR" --repo "$OPS_REPO" --pr 13 --verified-sha "$HEAD") >"$T/row5.out" 2>&1
row5_rc=$?
if [ "$row5_rc" -eq 1 ] && grep -q '^FAIL head:' "$T/row5.out"; then
  ok "a verified sha that is not the head refuses"
else
  fail "a mismatched head was not refused by the real merge-ready (rc=$row5_rc): $(cat "$T/row5.out")"
fi
if merged "$row5"; then
  fail "gh pr merge ran for a verified sha that was not the head"
else
  ok "gh pr merge did not run for a verified sha that was not the head"
fi
fi

# Row: an 8-character verified prefix merges, and the full sha reaches the gh stub.
row6="$T/row6"
mkdir -p "$row6"
PREFIX8="${HEAD:0:8}"
MR_EXIT=0 MERGE_READY_BIN="$T/bin/merge-ready" GH_MARKER_DIR="$row6" MERGE_PR_REVIEW_ROOT="$row6" \
  "$MERGE_PR" --repo "$OPS_REPO" --pr 15 --verified-sha "$PREFIX8" >"$T/row6.out" 2>&1
row6_rc=$?
if [ "$row6_rc" -eq 0 ] && merged "$row6"; then
  ok "an 8-character verified prefix merges"
else
  fail "an 8-character verified prefix did not merge (rc=$row6_rc): $(cat "$T/row6.out")"
fi
if grep -q -- "--match-head-commit $HEAD" "$row6/merge-args" 2>/dev/null; then
  ok "the full sha, not the prefix, reached gh pr merge"
else
  fail "the full sha did not reach gh pr merge: $(cat "$row6/merge-args" 2>/dev/null)"
fi

# Row: a prefix that does not match the head refuses before any gh pr merge.
row7="$T/row7"
mkdir -p "$row7"
MR_EXIT=0 MERGE_READY_BIN="$T/bin/merge-ready" GH_MARKER_DIR="$row7" MERGE_PR_REVIEW_ROOT="$row7" \
  GH_HEAD_OID="fedcba9876543210fedcba9876543210fedcba98" \
  "$MERGE_PR" --repo "$OPS_REPO" --pr 17 --verified-sha "$PREFIX8" >"$T/row7.out" 2>&1
row7_rc=$?
if [ "$row7_rc" -eq 1 ] && grep -q '^FAIL head:' "$T/row7.out"; then
  ok "a prefix that does not match the head refuses"
else
  fail "a prefix that does not match the head was not refused (rc=$row7_rc): $(cat "$T/row7.out")"
fi
if merged "$row7"; then
  fail "gh pr merge ran for a prefix that did not match the head"
else
  ok "gh pr merge did not run for a prefix that did not match the head"
fi

# Row: a lower-case review repo without a review file refuses.
row8="$T/row8"
mkdir -p "$row8"
MR_EXIT=0 MERGE_READY_BIN="$T/bin/merge-ready" GH_MARKER_DIR="$row8" MERGE_PR_REVIEW_ROOT="$row8" \
  "$MERGE_PR" --repo "$REVIEW_REPO_LOWER" --pr 19 --verified-sha "$HEAD" >"$T/row8.out" 2>&1
row8_rc=$?
if [ "$row8_rc" -eq 1 ] && grep -q 'review_record' "$T/row8.out"; then
  ok "a lower-case review repo without a review file refuses"
else
  fail "a lower-case review repo without a review file was not refused (rc=$row8_rc): $(cat "$T/row8.out")"
fi
if merged "$row8"; then
  fail "gh pr merge ran for a lower-case review repo with no review file"
else
  ok "gh pr merge did not run for a lower-case review repo with no review file"
fi

# Row: with MERGE_PR_REVIEW_REPO unset no repository needs a review record, so a PR on any repository merges.
row9="$T/row9"
mkdir -p "$row9"
env -u MERGE_PR_REVIEW_REPO MR_EXIT=0 MERGE_READY_BIN="$T/bin/merge-ready" GH_MARKER_DIR="$row9" MERGE_PR_REVIEW_ROOT="$row9" \
  "$MERGE_PR" --repo "$REVIEW_REPO" --pr 21 --verified-sha "$HEAD" >"$T/row9.out" 2>&1
row9_rc=$?
if [ "$row9_rc" -eq 0 ] && merged "$row9"; then
  ok "with MERGE_PR_REVIEW_REPO unset a PR merges without a review record"
else
  fail "with MERGE_PR_REVIEW_REPO unset the review gate still applied (rc=$row9_rc): $(cat "$T/row9.out")"
fi

# Rows: pane cleanup after the merge. Four panes: an idle and a working pane in the PR's worktree
# (branch feat/x), the caller's own idle pane there, and an idle pane in another worktree.
IDLE_PANE="term_a1a1a1a1-0000-0000-0000-000000000001"
WORK_PANE="term_b2b2b2b2-0000-0000-0000-000000000002"
OTHER_PANE="term_c3c3c3c3-0000-0000-0000-000000000003"
OWN_PANE="term_d4d4d4d4-0000-0000-0000-000000000004"

# pane_row <name> <pane rows...>: lay out a fixture; the caller then runs merge-pr with the printed dir.
pane_fixture() {
  local dir="$T/$1"; shift
  mkdir -p "$dir/frames"
  printf '❯ \n' >"$dir/frames/idle"
  printf 'Cooking… (12s · esc to interrupt)\n❯ \n' >"$dir/frames/working"
  : >"$dir/terms"
  for spec in "$@"; do printf '%s\n' "$spec" >>"$dir/terms"; done
  echo "$dir"
}
run_panes() { # <dir> <extra merge-pr args...>; env for the stubs comes from the caller's exports
  local dir="$1"; shift
  ORCA_TERMS="$dir/terms" ORCA_FRAMES="$dir/frames" ORCA_CALLS="$dir/calls" MR_EXIT="${MR_EXIT:-0}" \
    MERGE_READY_BIN="$T/bin/merge-ready" GH_MARKER_DIR="$dir" MERGE_PR_REVIEW_ROOT="$dir" \
    "$MERGE_PR" --repo "$OPS_REPO" --pr 21 --verified-sha "$HEAD" "$@" >"$dir/out" 2>&1
}
closed() { grep -q "^close $2\$" "$1/calls" 2>/dev/null; }

pdir=$(pane_fixture panes-main "$IDLE_PANE feat/x idle" "$WORK_PANE feat/x working" \
  "$OTHER_PANE feat/other idle" "$OWN_PANE feat/x idle")
ORCA_TERMINAL_HANDLE="$OWN_PANE" run_panes "$pdir"
panes_rc=$?
if [ "$panes_rc" -eq 0 ] && closed "$pdir" "$IDLE_PANE" && grep -q "pane $IDLE_PANE closed" "$pdir/out"; then
  ok "an idle pane in the PR's worktree is closed"
else
  fail "an idle pane in the PR's worktree was not closed (rc=$panes_rc): $(cat "$pdir/out")"
fi
if closed "$pdir" "$WORK_PANE"; then
  fail "a working pane in the PR's worktree was closed"
elif grep -q "pane $WORK_PANE left, sweep reads it as working" "$pdir/out"; then
  ok "a working pane in the PR's worktree is left"
else
  fail "a working pane was not reported as left: $(cat "$pdir/out")"
fi
if closed "$pdir" "$OTHER_PANE" || grep -q "$OTHER_PANE" "$pdir/out"; then
  fail "a pane in another worktree was touched: $(cat "$pdir/out")"
else
  ok "a pane in another worktree is left alone"
fi
if closed "$pdir" "$OWN_PANE"; then
  fail "the caller's own pane was closed"
elif grep -q "pane $OWN_PANE left, it is this session's own pane" "$pdir/out"; then
  ok "the caller's own pane is left"
else
  fail "the caller's own pane was not reported as left: $(cat "$pdir/out")"
fi

# Row: the branch: selector matches a same-named branch in another repository; only the merged
# repository's own worktree is touched, and the other pane is reported as left.
FOREIGN_PANE="term_e5e5e5e5-0000-0000-0000-000000000005"
pdir=$(pane_fixture panes-foreign "$IDLE_PANE feat/x idle" "$FOREIGN_PANE feat/x idle /ws/other-repo/.orca/worktrees/x")
run_panes "$pdir"
panes_rc=$?
if [ "$panes_rc" -eq 0 ] && closed "$pdir" "$IDLE_PANE" && ! closed "$pdir" "$FOREIGN_PANE" \
  && grep -q "pane $FOREIGN_PANE left, its worktree belongs to another repository" "$pdir/out"; then
  ok "an idle pane on the same branch in another repository is left"
else
  fail "a same-branch pane in another repository was closed or not reported (rc=$panes_rc): $(cat "$pdir/out")"
fi

pdir=$(pane_fixture panes-pty "$IDLE_PANE feat/x idle")
ORCA_PTY_KILLED=false run_panes "$pdir"
panes_rc=$?
if [ "$panes_rc" -eq 0 ] && grep -q "pane $IDLE_PANE left, close was not confirmed" "$pdir/out" \
  && ! grep -q "pane $IDLE_PANE closed" "$pdir/out"; then
  ok "a close that returns ptyKilled false is reported as left"
else
  fail "a close with ptyKilled false was not reported as left (rc=$panes_rc): $(cat "$pdir/out")"
fi

pdir=$(pane_fixture panes-optout "$IDLE_PANE feat/x idle")
run_panes "$pdir" --no-close-panes
panes_rc=$?
if [ "$panes_rc" -eq 0 ] && merged "$pdir" && [ ! -e "$pdir/calls" ]; then
  ok "--no-close-panes merges and closes nothing"
else
  fail "--no-close-panes closed a pane or did not merge (rc=$panes_rc): $(cat "$pdir/out")"
fi

pdir=$(pane_fixture panes-failed "$IDLE_PANE feat/x idle")
GH_MERGE_EXIT=1 run_panes "$pdir"
panes_rc=$?
if [ "$panes_rc" -eq 1 ] && [ ! -e "$pdir/calls" ]; then
  ok "a failed merge closes nothing and keeps its exit code"
else
  fail "a failed merge closed a pane or changed the exit code (rc=$panes_rc): $(cat "$pdir/out")"
fi

pdir=$(pane_fixture panes-mainbranch "$IDLE_PANE main idle")
GH_HEAD_REF=main run_panes "$pdir"
panes_rc=$?
if [ "$panes_rc" -eq 0 ] && [ ! -e "$pdir/calls" ]; then
  ok "a PR whose head branch is main closes nothing"
else
  fail "a PR whose head branch is main closed a pane (rc=$panes_rc): $(cat "$pdir/out")"
fi

pdir=$(pane_fixture panes-orcafail "$IDLE_PANE feat/x idle")
mkdir -p "$pdir/bin"
printf '#!/usr/bin/env bash\necho "orca is down" >&2\nexit 3\n' >"$pdir/bin/orca"
chmod +x "$pdir/bin/orca"
PATH="$pdir/bin:$PATH" run_panes "$pdir"
panes_rc=$?
if [ "$panes_rc" -eq 0 ] && grep -q '^WARN panes:' "$pdir/out"; then
  ok "an orca failure after the merge prints WARN and keeps exit 0"
else
  fail "an orca failure changed the exit code or printed no WARN (rc=$panes_rc): $(cat "$pdir/out")"
fi

if [ -z "${SKIP_FAILABILITY:-}" ]; then
  # Each mutant undoes one gate. The fixtures above must then fail to catch the hole, so the
  # suite run against the mutant must itself fail.
  for mutation in ready_exit review_gate review_content template_scope match_head_full head_prefix_check template_case review_unset \
    pane_idle_gate pane_worktree_filter pane_repo_filter pane_own_guard pane_pty_check pane_opt_out pane_after_failed_merge pane_warn_only pane_shared_branch; do
    mutant="$T/merge-pr-$mutation-mutant"
    case "$mutation" in
      ready_exit) sed 's/if ready.returncode != 0:/if False:/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      review_gate) sed 's/if not review_record_usable(path):/if False:/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      review_content) sed 's/return bool(text.strip())/return True/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      template_scope) sed 's/if REVIEW_REPO and args.repo.casefold() == REVIEW_REPO.casefold():/if True:/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      match_head_full) sed 's/run_gh_merge(args, head_oid)/run_gh_merge(args, args.verified_sha)/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      head_prefix_check) sed 's/if not head_oid or not head_oid.lower().startswith(args.verified_sha.lower()):/if False:/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      review_unset) sed 's/if REVIEW_REPO and args.repo.casefold() == REVIEW_REPO.casefold():/if args.repo.casefold() == (REVIEW_REPO or args.repo).casefold():/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      template_case) sed 's/args.repo.casefold() == REVIEW_REPO.casefold()/args.repo == REVIEW_REPO/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      pane_idle_gate) sed 's/elif verdict != "idle":/elif False:/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      pane_worktree_filter) sed 's/\["terminal", "list", "--worktree", f"branch:{head_ref}"\]/["terminal", "list"]/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      pane_repo_filter) sed 's/name = repo.rsplit("\/", 1)\[-1\]/return True/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      pane_own_guard) sed 's/if handle == own:/if False:/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      pane_pty_check) sed 's/close.get("ptyKilled") is True/True/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      pane_opt_out) sed 's/if not args.no_close_panes:/if True:/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      pane_after_failed_merge) sed 's/if merge.returncode != 0:/if False:/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      pane_warn_only) sed 's/except Exception as error:/except ZeroDivisionError as error:/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
      pane_shared_branch) sed 's/if not head_ref or head_ref in SHARED_BRANCHES:/if not head_ref:/' "$SCRIPT_DIR/merge-pr" >"$mutant" ;;
    esac
    chmod +x "$mutant"
    if SKIP_FAILABILITY=1 MERGE_PR_OVERRIDE="$mutant" bash "$0" >"$T/$mutation-mutant.out" 2>&1; then
      fail "$mutation gate mutant survived the regression suite"
    else
      ok "$mutation gate is covered by failability"
    fi
  done
fi

if [ "$F" -ne 0 ]; then
  echo "test-merge-pr: FAIL" >&2
  exit 1
fi
echo "test-merge-pr: PASS"
