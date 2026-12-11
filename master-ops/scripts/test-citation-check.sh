#!/usr/bin/env bash
# scripts/citation-check: every path the template cites resolves or is
# allowlisted with a reason; an unshipped citation, a stale allowlist row, or
# a reason-less row fails.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/citation-check"
F=0

expect() {
  want="$1" got="$2" label="$3" out="$4"
  [ "$got" = "$want" ] && echo "  ok:   $label" || { echo "  FAIL: $label want=$want got=$got: $out"; F=1; }
}

mk_tree() {
  d="$(mktemp -d)"
  mkdir -p "$d/root/docs" "$d/root/scripts"
  printf 'x\n' >"$d/root/docs/real.md"
  printf '%s\n' "$d"
}

run() { python3 "$SCRIPT" --root "$1/root" "${@:2}" 2>&1; }

# Cases 1 and 2 read the real tree, so they run only in the template
# repository (the directory above the tree ships scripts/generate-manifest);
# an installed ops tree cites its own instance files and is not this gate.
if [ -f "$ROOT/../scripts/generate-manifest" ]; then
  # Case 1: the shipped tree has no unresolved citation.
  out=$(python3 "$SCRIPT" 2>&1); rc=$?
  expect 0 "$rc" "shipped tree is clean" "$out"

  # Case 2: removing a cited file from a copy of the shipped tree fails it.
  t="$(mktemp -d)"; mkdir -p "$t/tree"
  cp -R "$ROOT/." "$t/tree/"
  rm "$t/tree/scripts/workstream-render.sh"
  out=$(python3 "$SCRIPT" --root "$t/tree" 2>&1); rc=$?
  expect 1 "$rc" "copy missing a cited script fails" "$out"
  case "$out" in *workstream-render.sh*) echo "  ok:   names the missing citation" ;; *) echo "  FAIL: names the missing citation: $out"; F=1 ;; esac
  rm -rf "$t"
else
  echo "  SKIP: shipped-tree cases (not a template checkout)"
fi

# Case 3: a backticked and a linked unshipped path both fail.
d="$(mk_tree)"
printf 'See `docs/real.md` and `config/gone.json`, and [x](docs/gone.md).\n' >"$d/root/docs/a.md"
out=$(run "$d"); rc=$?
expect 1 "$rc" "unshipped backtick and link fail" "$out"
[ "$(printf '%s\n' "$out" | grep -c cites)" = 2 ] && echo "  ok:   resolved path is not reported" || { echo "  FAIL: want 2 reports: $out"; F=1; }
rm -rf "$d"

# Case 4: fenced code, globs, placeholders, and link-syntax examples are not citations.
d="$(mk_tree)"
printf '```\nconfig/gone.json\n```\n`docs/*.md` `docs/<name>.md` `scripts/$X` `[t](gone.md)`\n' >"$d/root/docs/a.md"
out=$(run "$d"); rc=$?
expect 0 "$rc" "fences, globs, placeholders and examples pass" "$out"
rm -rf "$d"

# Case 5: an allowlisted citation passes; a stale row fails; a reason-less row is an error.
d="$(mk_tree)"
printf 'Uses `config/mine.json`.\n' >"$d/root/docs/a.md"
printf 'docs/a.md\tconfig/mine.json\tinstance-owned\n' >"$d/al.txt"
out=$(run "$d" --allowlist "$d/al.txt"); rc=$?
expect 0 "$rc" "allowlisted citation passes" "$out"
printf 'docs/a.md\tconfig/mine.json\tinstance-owned\n*\tconfig/other.json\tstale\n' >"$d/al.txt"
out=$(run "$d" --allowlist "$d/al.txt"); rc=$?
expect 1 "$rc" "stale allowlist row fails" "$out"
printf 'docs/a.md\tconfig/mine.json\t\n' >"$d/al.txt"
out=$(run "$d" --allowlist "$d/al.txt"); rc=$?
expect 2 "$rc" "allowlist row with no reason is an error" "$out"
rm -rf "$d"

# Case 6: the repository root above the tree is not a base: a path that exists
# only there does not ship, so a backticked citation of it is reported.
d="$(mk_tree)"
mkdir -p "$d/scripts" "$d/docs"; printf 'x\n' >"$d/scripts/tool"; printf 'x\n' >"$d/docs/repo-only.md"
printf 'Run `scripts/tool` and read `docs/repo-only.md`.\n' >"$d/root/docs/a.md"
out=$(run "$d"); rc=$?
expect 1 "$rc" "repository-root-only citations are reported" "$out"
[ "$(printf '%s\n' "$out" | grep -c cites)" = 2 ] && echo "  ok:   both reported" || { echo "  FAIL: want 2 reports: $out"; F=1; }
rm -rf "$d"

# Case 7: a leading ./, a reference definition, and an anchor on a backticked
# token are handled: the first two are reported when unshipped, the third
# resolves when the file exists.
d="$(mk_tree)"
printf 'See `./docs/gone.md`.\n\n[ref]: docs/gone2.md\n[ok]: real.md#top\nAnd `docs/real.md#sec`.\n' >"$d/root/docs/a.md"
out=$(run "$d"); rc=$?
expect 1 "$rc" "dot-slash and reference definition are reported" "$out"
[ "$(printf '%s\n' "$out" | grep -c cites)" = 2 ] && echo "  ok:   exactly the two unshipped are reported" || { echo "  FAIL: want 2 reports: $out"; F=1; }
rm -rf "$d"

# Case 8: a link that climbs out of the root to an existing file above it is
# reported; a link that climbs and comes back inside still resolves.
d="$(mk_tree)"
mkdir -p "$d/config"; printf '{}\n' >"$d/config/example.json"
printf 'See [x](../../config/example.json) and [y](../docs/real.md).\n' >"$d/root/docs/a.md"
out=$(run "$d"); rc=$?
expect 1 "$rc" "link climbing out of the root is reported" "$out"
[ "$(printf '%s\n' "$out" | grep -c cites)" = 1 ] && echo "  ok:   only the escaping link is reported" || { echo "  FAIL: want 1 report: $out"; F=1; }
rm -rf "$d"

# Case 9: a whole-file row and a narrower row on the same citation are both used.
d="$(mk_tree)"
printf 'Uses `config/mine.json`.\n' >"$d/root/docs/a.md"
printf 'docs/a.md\t*\twhole file\ndocs/a.md\tconfig/mine.json\tnarrow\n' >"$d/al.txt"
out=$(run "$d" --allowlist "$d/al.txt"); rc=$?
expect 0 "$rc" "overlapping allowlist rows both count as used" "$out"
rm -rf "$d"

# Case 10: a missing --root and an unreadable allowlist are errors (exit 2).
d="$(mk_tree)"
out=$(python3 "$SCRIPT" --root "$d/nope" 2>&1); rc=$?
expect 2 "$rc" "missing --root is an error" "$out"
printf 'x\n' >"$d/al.txt"; chmod 000 "$d/al.txt"
out=$(run "$d" --allowlist "$d/al.txt"); rc=$?
if [ "$(id -u)" = 0 ]; then echo "  SKIP: unreadable allowlist (running as root)"; else expect 2 "$rc" "unreadable allowlist is an error" "$out"; fi
chmod 600 "$d/al.txt"; rm -rf "$d"

# Case 11: footnote definitions and glob-like tokens are not citations.
d="$(mk_tree)"
printf 'Note[^1] and `docs/file?.md` and `docs/[ab].md`.\n\n[^1]: Some note text\n' >"$d/root/docs/a.md"
out=$(run "$d"); rc=$?
expect 0 "$rc" "footnote definitions and ?/[ globs pass" "$out"
rm -rf "$d"

# Case 12: inside a git work tree a citation that resolves only to an
# untracked or ignored file is reported; a tracked one still resolves; outside
# git the filesystem is the fallback.
d="$(mk_tree)"
git -C "$d/root" init -q
printf '__pycache__/\n' >"$d/root/.gitignore"
mkdir -p "$d/root/scripts/__pycache__"; printf 'x\n' >"$d/root/scripts/__pycache__/m.pyc"
printf 'x\n' >"$d/root/docs/untracked.md"
printf 'Cites `docs/real.md`, `docs/untracked.md`, `scripts/__pycache__/`.\n' >"$d/root/docs/a.md"
git -C "$d/root" add .gitignore docs/real.md docs/a.md
out=$(run "$d"); rc=$?
expect 1 "$rc" "untracked and ignored citations are reported in a git tree" "$out"
[ "$(printf '%s\n' "$out" | grep -c cites)" = 2 ] && echo "  ok:   only the untracked and ignored are reported" || { echo "  FAIL: want 2 reports: $out"; F=1; }
git -C "$d/root" add -f scripts/__pycache__/m.pyc; git -C "$d/root" add docs/untracked.md
out=$(run "$d"); rc=$?
expect 0 "$rc" "tracked files and directories resolve in a git tree" "$out"
rm -rf "$d/root/.git"
out=$(run "$d"); rc=$?
expect 0 "$rc" "outside git the filesystem fallback resolves them" "$out"
case "$out" in *filesystem*) echo "  ok:   fallback says so" ;; *) echo "  FAIL: fallback silent: $out"; F=1 ;; esac
rm -rf "$d"

exit "$F"
