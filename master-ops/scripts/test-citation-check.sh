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
  # The copy keeps links to the repository-level scripts/ and config/ that
  # backticked citations may resolve against.
  t="$(mktemp -d)"; mkdir -p "$t/tree"
  cp -R "$ROOT/." "$t/tree/"
  ln -s "$ROOT/../scripts" "$t/scripts"; ln -s "$ROOT/../config" "$t/config"
  rm "$t/tree/scripts/workstream-render.sh"
  out=$(python3 "$SCRIPT" --root "$t/tree" 2>&1); rc=$?
  expect 1 "$rc" "copy missing a cited script fails" "$out"
  case "$out" in *workstream-render.sh*) echo "  ok:   names the missing citation" ;; *) echo "  FAIL: names the missing citation: $out"; F=1 ;; esac
  rm -rf "$t"
else
  echo "  skip: shipped-tree cases (not a template checkout)"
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

# Case 6: a repository-root path resolves for a backticked citation.
d="$(mk_tree)"
printf 'x\n' >"$d/scripts-tool"; mkdir -p "$d/scripts"; printf 'x\n' >"$d/scripts/tool"
printf 'Run `scripts/tool`.\n' >"$d/root/docs/a.md"
out=$(run "$d"); rc=$?
expect 0 "$rc" "repository-root script resolves" "$out"
rm -rf "$d"

exit "$F"
