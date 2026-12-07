#!/usr/bin/env bash
# scripts/changelog-fragment-check: a change under the ops skeleton, outside
# changelog.d/, needs an added, well-named fragment; a changelog.d/-only or
# CHANGELOG.md-only change is exempt.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/scripts/changelog-fragment-check"
TREE="master-ops"
F=0

mk_repo() {
  d="$(mktemp -d)"
  git -C "$d" init -q
  git -C "$d" config user.email t@example.com
  git -C "$d" config user.name test
  mkdir -p "$d/$TREE/changelog.d"
  printf 'placeholder\n' >"$d/$TREE/CHANGELOG.md"
  printf 'placeholder\n' >"$d/$TREE/other.md"
  git -C "$d" add -A
  git -C "$d" commit -q -m base
  printf '%s\n' "$d"
}

commit_all() {
  git -C "$1" add -A
  git -C "$1" commit -q -m change
}

expect() {
  want="$1" got="$2" label="$3" out="$4"
  [ "$got" = "$want" ] && echo "  ok:   $label" || { echo "  FAIL: $label want=$want got=$got: $out"; F=1; }
}

# Case 1: an ops-tree change with no fragment fails.
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf 'changed\n' >"$repo/$TREE/other.md"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base" 2>&1); rc=$?
expect 1 "$rc" "ops-tree change with no fragment fails" "$out"
rm -rf "$repo"

# Case 2: an ops-tree change with a fragment passes.
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf 'changed\n' >"$repo/$TREE/other.md"
printf '# A thing (2026-01-01):\n\n- did it\n' >"$repo/$TREE/changelog.d/2026-01-01-a-thing.md"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base" 2>&1); rc=$?
expect 0 "$rc" "ops-tree change with a fragment passes" "$out"
rm -rf "$repo"

# Case 3: a changelog.d-only change passes.
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf '# A thing (2026-01-01):\n\n- did it\n' >"$repo/$TREE/changelog.d/2026-01-01-a-thing.md"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base" 2>&1); rc=$?
expect 0 "$rc" "changelog.d-only change passes" "$out"
rm -rf "$repo"

# Case 4: bad fragment name fails, even though the ops tree also changed.
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf 'changed\n' >"$repo/$TREE/other.md"
printf 'bad\n' >"$repo/$TREE/changelog.d/BadName.md"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base" 2>&1); rc=$?
expect 1 "$rc" "bad fragment name fails" "$out"
rm -rf "$repo"

# Case 5: a CHANGELOG.md-only change passes (the release-fold commit itself).
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf 'placeholder updated\n' >"$repo/$TREE/CHANGELOG.md"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base" 2>&1); rc=$?
expect 0 "$rc" "CHANGELOG.md-only change passes" "$out"
rm -rf "$repo"

# Case 6: a fragment in a changelog.d/ subdirectory does not satisfy the
# gate — the fold consumers only read the root, so this must still fail.
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf 'changed\n' >"$repo/$TREE/other.md"
mkdir -p "$repo/$TREE/changelog.d/sub"
printf '# A thing (2026-01-01):\n\n- did it\n' >"$repo/$TREE/changelog.d/sub/2026-01-01-a-thing.md"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base" 2>&1); rc=$?
expect 1 "$rc" "subdirectory fragment does not satisfy the gate" "$out"
rm -rf "$repo"

# Case 7: an empty-body fragment fails, mirroring changelog-release's refusal.
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf 'changed\n' >"$repo/$TREE/other.md"
printf '   \n' >"$repo/$TREE/changelog.d/2026-01-01-empty.md"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base" 2>&1); rc=$?
expect 1 "$rc" "empty fragment body fails" "$out"
rm -rf "$repo"

# Case 8: git mv of an existing fragment (re-dating it) alongside a
# master-ops/ change passes: --no-renames must see it as an add, not a rename
# that --diff-filter=A silently drops.
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf '# A thing (2026-01-01):\n\n- did it\n' >"$repo/$TREE/changelog.d/2026-01-01-a-thing.md"
commit_all "$repo"
base2="$(git -C "$repo" rev-parse HEAD)"
printf 'changed\n' >"$repo/$TREE/other.md"
git -C "$repo" mv "$TREE/changelog.d/2026-01-01-a-thing.md" "$TREE/changelog.d/2026-01-02-a-thing.md"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base2" 2>&1); rc=$?
expect 0 "$rc" "git mv of a fragment plus a master-ops/ change passes" "$out"
rm -rf "$repo"

# Case 9: an impossible-date fragment name fails, mirroring changelog-release's
# refusal, so it cannot pass the gate and then block the release-time fold.
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf 'changed\n' >"$repo/$TREE/other.md"
printf '# Alpha (2026-02-30):\n\n- did alpha\n' >"$repo/$TREE/changelog.d/2026-02-30-a-thing.md"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base" 2>&1); rc=$?
expect 1 "$rc" "impossible-date fragment name fails" "$out"
rm -rf "$repo"

# Case 10: a non-.md root-level file (e.g. a stray .DS_Store) is ignored, not
# counted as a fragment and failed as a bad name.
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf 'changed\n' >"$repo/$TREE/other.md"
printf '# A thing (2026-01-01):\n\n- did it\n' >"$repo/$TREE/changelog.d/2026-01-01-a-thing.md"
printf 'junk\n' >"$repo/$TREE/changelog.d/.DS_Store"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base" 2>&1); rc=$?
expect 0 "$rc" "non-.md changelog.d file is ignored" "$out"
rm -rf "$repo"

# Case 11: a release-shaped diff (CHANGELOG.md edited, TEMPLATE-VERSION and
# MANIFEST.json bumped, one fragment deleted, none added) passes with no
# fragment of its own.
repo="$(mk_repo)"
printf '# A thing (2026-01-01):\n\n- did it\n' >"$repo/$TREE/changelog.d/2026-01-01-a-thing.md"
commit_all "$repo"
base="$(git -C "$repo" rev-parse HEAD)"
printf 'placeholder updated\n' >"$repo/$TREE/CHANGELOG.md"
printf 'v0.1.0\n' >"$repo/$TREE/TEMPLATE-VERSION"
printf '{}\n' >"$repo/$TREE/MANIFEST.json"
rm "$repo/$TREE/changelog.d/2026-01-01-a-thing.md"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base" 2>&1); rc=$?
expect 0 "$rc" "release-shaped diff with a deleted fragment passes" "$out"
rm -rf "$repo"

# Case 12: TEMPLATE-VERSION and MANIFEST.json bumped with no fragment
# deleted and none added still fails; a release cut without a fold is not
# release-shaped.
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf 'v0.1.0\n' >"$repo/$TREE/TEMPLATE-VERSION"
printf '{}\n' >"$repo/$TREE/MANIFEST.json"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base" 2>&1); rc=$?
expect 1 "$rc" "TEMPLATE-VERSION and MANIFEST.json bump with no deleted fragment fails" "$out"
rm -rf "$repo"

# Case 13: a release-shaped diff plus an unrelated master-ops/ file still
# fails; the unrelated file is a trigger that is not in RELEASE_FILES, so the
# diff is not release-shaped even with a fragment deleted.
repo="$(mk_repo)"
printf '# A thing (2026-01-01):\n\n- did it\n' >"$repo/$TREE/changelog.d/2026-01-01-a-thing.md"
commit_all "$repo"
base="$(git -C "$repo" rev-parse HEAD)"
printf 'placeholder updated\n' >"$repo/$TREE/CHANGELOG.md"
printf 'v0.1.0\n' >"$repo/$TREE/TEMPLATE-VERSION"
printf '{}\n' >"$repo/$TREE/MANIFEST.json"
printf 'changed\n' >"$repo/$TREE/other.md"
rm "$repo/$TREE/changelog.d/2026-01-01-a-thing.md"
commit_all "$repo"
out=$(cd "$repo" && "$SCRIPT" "$base" 2>&1); rc=$?
expect 1 "$rc" "release-shaped diff plus an unrelated master-ops/ file still fails" "$out"
rm -rf "$repo"

# Failability: without the CHANGELOG.md exemption, case 5 must fail.
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
python3 - "$SCRIPT" >"$T/mut.py" <<'PY'
import sys
s = open(sys.argv[1]).read()
mutant = s.replace(" and p != CHANGELOG_FILE", "")
if mutant == s:
    sys.exit("mutant text not found")
sys.stdout.write(mutant)
PY
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf 'placeholder updated\n' >"$repo/$TREE/CHANGELOG.md"
commit_all "$repo"
out=$(cd "$repo" && python3 "$T/mut.py" "$base" 2>&1); rc=$?
expect 1 "$rc" "failability: dropping the CHANGELOG.md exemption fails case 5" "$out"
rm -rf "$repo"

# Failability: dropping the deleted-fragment condition from release-shaped
# flips case 12 to 0.
python3 - "$SCRIPT" >"$T/mut2.py" <<'PY'
import sys
s = open(sys.argv[1]).read()
mutant = s.replace(" and fragments_deleted", "")
if mutant == s:
    sys.exit("mutant text not found")
sys.stdout.write(mutant)
PY
repo="$(mk_repo)"; base="$(git -C "$repo" rev-parse HEAD)"
printf 'v0.1.0\n' >"$repo/$TREE/TEMPLATE-VERSION"
printf '{}\n' >"$repo/$TREE/MANIFEST.json"
commit_all "$repo"
out=$(cd "$repo" && python3 "$T/mut2.py" "$base" 2>&1); rc=$?
expect 0 "$rc" "failability: dropping the deleted-fragment condition flips case 12 to 0" "$out"
rm -rf "$repo"

[ "$F" -eq 0 ] && exit 0 || exit 1
