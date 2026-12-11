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

run_range() {
  (cd "$REPO" && bash scripts/redaction-scan.sh --range "$1")
}

# The mutant restores -m and first-parent merge logging. It must charge the
# merge's main-only file, so the clean merge range fails before the real
# combined-diff rows are exercised.
cp "$REPO/scripts/redaction-scan.sh" "$T/scanner-good"
sed -e 's/ -c -z/ -m -z/' -e 's/--diff-merges=combined/--diff-merges=first-parent/' \
  "$T/scanner-good" >"$REPO/scripts/redaction-scan.sh"
out="$(run_range "$NETDIFF_MAIN_SHA..$NETDIFF_MERGE_SHA" 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q "main-only.txt"; then
  ok "mutant -m/first-parent fails the merge netdiff row"
else
  fail "mutant -m/first-parent did not fail the merge netdiff row (exit=$rc)"; echo "       got: $out"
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

echo "----"
[ "$F" -eq 0 ] && echo "pass" || echo "fail"
exit "$F"
