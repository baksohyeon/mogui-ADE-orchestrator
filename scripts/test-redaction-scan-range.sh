#!/usr/bin/env bash
# Regression rows for merge netdiff handling in scripts/redaction-scan.sh.
set -u

S="$(cd "$(dirname "$0")" && pwd)"
SCAN_SRC="$S/redaction-scan.sh"
CONFIG_SRC="$(cd "$S/.." && pwd)/config/gitleaks.toml"
F=0

ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*"; F=1; }

T="$(mktemp -d)"
trap 'rm -rf -- "$T"' EXIT
REPO="$T/repo"

git_env() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
    GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com \
    GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com \
    git "$@"
}

mkdir -p "$REPO/scripts" "$REPO/config"
(cd "$REPO" && git_env init -q -b main)
cp "$SCAN_SRC" "$REPO/scripts/redaction-scan.sh"
chmod +x "$REPO/scripts/redaction-scan.sh"
: >"$REPO/scripts/redaction-allowlist.txt"
cp "$CONFIG_SRC" "$REPO/config/gitleaks.toml"
(cd "$REPO" && git_env add scripts config && git_env commit -q -m "root: scanner and config")
CLEAN_SHA="$(cd "$REPO" && git_env rev-parse HEAD)"

# Keep the token assembled at runtime so this test source does not trigger the scanner itself.
MAIN_ONLY_TOKEN="ghp_""QQQQRRRRSSSSTTTTUUUUVVVV"
printf 'main-owned secret: %s\n' "$MAIN_ONLY_TOKEN" >"$REPO/main-only.txt"
printf '%s\n' 'main-owned clean shared file' >"$REPO/main-shared.txt"
(cd "$REPO" && git_env add main-only.txt main-shared.txt && git_env commit -q -m "main: add main-only and main-shared files")
NETDIFF_MAIN_SHA="$(cd "$REPO" && git_env rev-parse HEAD)"
(cd "$REPO" && git_env branch netdiff-main "$NETDIFF_MAIN_SHA")

(cd "$REPO" && git_env checkout -q -b netdiff-feature "$CLEAN_SHA")
printf '%s\n' 'feature own clean file' >"$REPO/feature-own.txt"
(cd "$REPO" && git_env add feature-own.txt && git_env commit -q -m "feature: add own clean file")
(cd "$REPO" && git_env merge -q --no-ff netdiff-main -m "merge netdiff-main into netdiff-feature")
NETDIFF_MERGE_SHA="$(cd "$REPO" && git_env rev-parse HEAD)"

(cd "$REPO" && git_env checkout -q -b netdiff-row14 "$NETDIFF_MERGE_SHA")
OWN_COMMIT_TOKEN="ghp_""IIIIJJJJKKKKLLLLMMMMNNNN"
printf 'feature own commit secret: %s\n' "$OWN_COMMIT_TOKEN" >"$REPO/feature-secret.txt"
(cd "$REPO" && git_env add feature-secret.txt && git_env commit -q -m "feature: add own commit secret")
NETDIFF_OWN_COMMIT_SHA="$(cd "$REPO" && git_env rev-parse HEAD)"

(cd "$REPO" && git_env checkout -q -b netdiff-row15 "$NETDIFF_MERGE_SHA")
EDIT_ON_TOP_TOKEN="ghp_""CCCCDDDDEEEEFFFFGGGGHHHH"
printf 'feature edit on top of main secret: %s\n' "$EDIT_ON_TOP_TOKEN" >"$REPO/main-shared.txt"
(cd "$REPO" && git_env add main-shared.txt && git_env commit -q -m "feature: edit main-shared file with secret")
NETDIFF_EDIT_ON_TOP_SHA="$(cd "$REPO" && git_env rev-parse HEAD)"

# Merge-restore fixture (mgm-lr84): a blob a merge restores from a side branch
# is not new to the merge's parents, yet it is absent at the range base. Ancestor
# O holds the file, base A deletes it, the side branch still holds it, the merge
# in A..tip brings it back (an evil merge), and the tip commit deletes it again.
# Neither the merge's combined diff nor the tip tree shows the file.
(cd "$REPO" && git_env checkout -q -b restore-main "$CLEAN_SHA")
RESTORE_TOKEN="ghp_""RRRRSSSSTTTTUUUUVVVVWWWW"
printf 'restored secret: %s\n' "$RESTORE_TOKEN" >"$REPO/restored-leak.txt"
(cd "$REPO" && git_env add restored-leak.txt && git_env commit -q -m "restore: ancestor holds the file")
RESTORE_O_SHA="$(cd "$REPO" && git_env rev-parse HEAD)"
(cd "$REPO" && git_env checkout -q -b restore-side "$RESTORE_O_SHA")
printf '%s\n' 'side branch clean file' >"$REPO/side-only.txt"
(cd "$REPO" && git_env add side-only.txt && git_env commit -q -m "restore: side branch keeps the file")
(cd "$REPO" && git_env checkout -q restore-main)
git_env -C "$REPO" rm -q restored-leak.txt
(cd "$REPO" && git_env commit -q -m "restore: base deletes the file")
RESTORE_BASE_SHA="$(cd "$REPO" && git_env rev-parse HEAD)"
(cd "$REPO" && git_env merge -q --no-ff --no-commit restore-side \
  && git_env checkout restore-side -- restored-leak.txt \
  && git_env commit -q -m "restore: merge brings the file back from the side branch")
git_env -C "$REPO" rm -q restored-leak.txt
(cd "$REPO" && git_env commit -q -m "restore: tip deletes the file again")
RESTORE_TIP_SHA="$(cd "$REPO" && git_env rev-parse HEAD)"

run_range() {
  (cd "$REPO" && bash scripts/redaction-scan.sh --range "$1")
}

# The mutant swaps --no-merges for an explicit first-parent diff on the
# gitleaks git leg (the old origin/main behavior). That leg then walks the
# merge commit and charges it for main-only.txt pulled in unchanged from the
# other parent, so the clean merge range fails before the real rows below
# are exercised.
cp "$REPO/scripts/redaction-scan.sh" "$T/scanner-good"
sed -e 's/ --no-merges --text --no-textconv/ ${RANGE_DIFF_MERGES} --text --no-textconv/' \
  "$T/scanner-good" >"$REPO/scripts/redaction-scan.sh"
out="$(run_range "$NETDIFF_MAIN_SHA..$NETDIFF_MERGE_SHA" 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q "main-only.txt"; then
  ok "mutant with first-parent instead of --no-merges fails the clean merge netdiff row"
else
  fail "mutant with first-parent instead of --no-merges did not fail the clean merge netdiff row (exit=$rc)"; echo "       got: $out"
fi
cp "$T/scanner-good" "$REPO/scripts/redaction-scan.sh"

# A merge of the range start passes when the only finding arrived through it.
out="$(run_range "$NETDIFF_MAIN_SHA..$NETDIFF_MERGE_SHA" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then
  ok "merge of the range start passes when the only finding arrived through it"
else
  fail "merge of the range start did not pass (exit=$rc)"; echo "       got: $out"
fi

# A finding in the branch's own commit still fails, without charging the
# main-only file from the merge.
out="$(run_range "$NETDIFF_MAIN_SHA..$NETDIFF_OWN_COMMIT_SHA" 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q "feature-secret.txt" \
  && ! printf '%s' "$out" | grep -q "main-only.txt"; then
  ok "branch's own commit after the merge still fails without charging main-only.txt"
else
  fail "branch's own commit after the merge did not fail as expected (exit=$rc)"; echo "       got: $out"
fi

# An edit layered on top of a merged-in file still fails under the same
# condition, without charging the unrelated main-only file.
out="$(run_range "$NETDIFF_MAIN_SHA..$NETDIFF_EDIT_ON_TOP_SHA" 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q "main-shared.txt" \
  && ! printf '%s' "$out" | grep -q "main-only.txt"; then
  ok "branch's edit on top of the merged-in file still fails without charging main-only.txt"
else
  fail "branch's edit on top of the merged-in file did not fail as expected (exit=$rc)"; echo "       got: $out"
fi

# A merge whose conflict resolution adds a secret-shaped token, cleaned up by
# a later commit in the same range: neither parent's blob carries the token,
# so it exists only in the merge commit's own resolved snapshot. The cleanup
# commit means the range tip no longer holds it either, so only a scan of
# each commit's own tree (the merge included) can find it.
(cd "$REPO" && git_env checkout -q -b conflict-main "$CLEAN_SHA")
printf '%s\n' 'main line' >"$REPO/conflict-file.txt"
(cd "$REPO" && git_env add conflict-file.txt && git_env commit -q -m "main: add conflict file with main content")

(cd "$REPO" && git_env checkout -q -b conflict-feature "$CLEAN_SHA")
printf '%s\n' 'feature line' >"$REPO/conflict-file.txt"
(cd "$REPO" && git_env add conflict-file.txt && git_env commit -q -m "feature: add conflict file with feature content")

RESOLUTION_TOKEN="ghp_""WWWWYYYYZZZZAAAABBBBCCCC"
(cd "$REPO" && git_env merge --no-ff conflict-main -m "merge conflict-main into conflict-feature") >/dev/null 2>&1
printf 'resolved: %s\n' "$RESOLUTION_TOKEN" >"$REPO/conflict-file.txt"
(cd "$REPO" && git_env add conflict-file.txt && git_env commit -q -m "merge conflict-main into conflict-feature")

printf '%s\n' 'cleaned' >"$REPO/conflict-file.txt"
(cd "$REPO" && git_env add conflict-file.txt && git_env commit -q -m "feature: clean up the resolved conflict file")
CONFLICT_CLEANED_SHA="$(cd "$REPO" && git_env rev-parse HEAD)"

# diff-tree -c lists conflict-file.txt on the merge commit because the
# resolved blob differs from every parent, so scan_commit_trees extracts and
# scans that historical snapshot even though the tip (the cleanup commit) no
# longer carries the secret.
out="$(run_range "$CLEAN_SHA..$CONFLICT_CLEANED_SHA" 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q "conflict-file.txt"; then
  ok "merge conflict resolution with a secret fails the scan even after cleanup"
else
  fail "merge conflict resolution with a secret did not fail as expected (exit=$rc)"; echo "       got: $out"
fi

# The mutant drops -c from the tree leg's diff-tree call. Without it, git
# diff-tree shows no diff at all for a merge commit by default, so the
# resolved snapshot is never listed or scanned; the gitleaks git leg skips
# merges too (--no-merges), and the tip no longer carries the secret after
# cleanup, so nothing catches it.
# The range-base listing for merges also reaches that blob, so the mutant
# switches that listing off too, to isolate what -c alone contributes.
sed -e 's/ -c -z/ -z/' \
  -e 's/\[\[ -n "\${RANGE_BASE}" \]\] && git rev-parse/false \&\& git rev-parse/' \
  "$T/scanner-good" >"$REPO/scripts/redaction-scan.sh"
out="$(run_range "$CLEAN_SHA..$CONFLICT_CLEANED_SHA" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then
  ok "mutant without -c misses the merge conflict resolution secret"
else
  fail "mutant without -c unexpectedly caught the merge conflict resolution secret (exit=$rc)"; echo "       got: $out"
fi
cp "$T/scanner-good" "$REPO/scripts/redaction-scan.sh"

# A blob a merge restores from a side branch (absent at the range base,
# deleted again by the tip) is scanned from the merge commit's tree.
out="$(run_range "$RESTORE_BASE_SHA..$RESTORE_TIP_SHA" 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q "restored-leak.txt"; then
  ok "merge-restored blob deleted by the tip still exits 1"
else
  fail "merge-restored blob was not caught (exit=$rc)"; echo "       got: $out"
fi

# The mutant narrows the base-diff filter from AMT to MT, so a path absent at
# the range base (status A) is no longer listed and the restored blob escapes.
sed -e '/"\${RANGE_BASE}" "\${sha}"/s/--diff-filter=AMT/--diff-filter=MT/' "$T/scanner-good" >"$REPO/scripts/redaction-scan.sh"
if cmp -s "$T/scanner-good" "$REPO/scripts/redaction-scan.sh"; then
  fail "merge-restore mutant did not change the scanner"
else
  out="$(run_range "$RESTORE_BASE_SHA..$RESTORE_TIP_SHA" 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ]; then
    ok "mutant with diff-filter MT misses the merge-restored blob"
  else
    fail "mutant with diff-filter MT still caught the merge-restored blob (exit=$rc)"; echo "       got: $out"
  fi
fi
cp "$T/scanner-good" "$REPO/scripts/redaction-scan.sh"

echo "----"
[ "$F" -eq 0 ] && echo "pass" || echo "fail"
exit "$F"
