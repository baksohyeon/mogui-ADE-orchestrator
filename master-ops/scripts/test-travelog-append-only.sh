#!/usr/bin/env bash
# Travelog generation logs (docs/travelog/gen-*.md) are append-only.
#
#   test-travelog-append-only.sh                run the rule against a fixture repository (history-free; CI-safe)
#   test-travelog-append-only.sh --against REV  also run the rule on this checkout, diffing REV...HEAD
#
# The template ships no gen-*.md, so a real run only means something in an instance; the default
# mode proves the rule itself against a throwaway repository.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PATHSPEC='docs/travelog/gen-*.md'

# check_range REPO BASE: exit 0 when no gen log lost a line or a file between BASE and HEAD.
check_range() {
  local repo="$1" base="$2" numstat removed deleted
  git -C "$repo" rev-parse --verify "$base" >/dev/null 2>&1 || { echo "FAIL: base revision does not resolve: $base"; return 2; }
  # Fail closed: a diff that cannot be computed (shallow clone, unrelated base) is an error, not a pass.
  numstat=$(git -C "$repo" diff --numstat "$base...HEAD" -- "$PATHSPEC") \
    || { echo "FAIL: cannot compute $base...HEAD (shallow clone or unrelated base?)"; return 2; }
  deleted=$(git -C "$repo" diff --name-only --diff-filter=D "$base...HEAD" -- "$PATHSPEC") \
    || { echo "FAIL: cannot compute $base...HEAD (shallow clone or unrelated base?)"; return 2; }
  removed=$(awk '$2 ~ /^[0-9]+$/ && $2 > 0 { n += $2 } END { print n + 0 }' <<<"$numstat")
  if [ "$removed" -gt 0 ] || [ -n "$deleted" ]; then
    echo "FAIL: a travelog generation log deletes existing content"
    return 1
  fi
  return 0
}

fixture_commit() {
  git -C "$1" -c user.name=t -c user.email=t@example.invalid commit -q -m "$2"
}

self_test() {
  local repo base_sha orphan rc failures=0
  repo="$(mktemp -d)"
  trap 'rm -rf "$repo"' RETURN
  git -C "$repo" init -q -b main
  mkdir -p "$repo/docs/travelog"
  printf -- '- one\n--- rule\n- two\n' >"$repo/docs/travelog/gen-1.md"
  git -C "$repo" add -A && fixture_commit "$repo" base
  base_sha=$(git -C "$repo" rev-parse HEAD)

  expect() { # expect WANT_EXIT LABEL [BASE]
    check_range "$repo" "${3:-$base_sha}" >/dev/null 2>&1; rc=$?
    if [ "$rc" -eq "$1" ]; then echo "ok   : $2"; else echo "FAIL: $2 (exit $rc, wanted $1)"; failures=$((failures + 1)); fi
    git -C "$repo" reset -q --hard "$base_sha"
  }

  printf -- '- three\n' >>"$repo/docs/travelog/gen-1.md"
  git -C "$repo" add -A && fixture_commit "$repo" append
  expect 0 "an appended line passes"

  sed -i.bak '/^- two$/d' "$repo/docs/travelog/gen-1.md"; rm -f "$repo/docs/travelog/gen-1.md.bak"
  git -C "$repo" add -A && fixture_commit "$repo" drop-line
  expect 1 "a removed ordinary line fails"

  sed -i.bak '/^--- rule$/d' "$repo/docs/travelog/gen-1.md"; rm -f "$repo/docs/travelog/gen-1.md.bak"
  git -C "$repo" add -A && fixture_commit "$repo" drop-dash-line
  expect 1 "a removed line that starts with a dash fails"

  git -C "$repo" rm -q docs/travelog/gen-1.md && fixture_commit "$repo" drop-file
  expect 1 "a deleted generation log fails"

  # No merge base with HEAD: the diff cannot be computed, which must be an error, not a pass.
  orphan=$(git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit-tree -m orphan "$(git -C "$repo" hash-object -t tree -w /dev/null)")
  expect 2 "an unrelated base fails closed" "$orphan"

  [ "$failures" -eq 0 ]
}

if [ "${1:-}" = "--against" ]; then
  [ -n "${2:-}" ] || { echo "usage: $0 [--against REV]"; exit 2; }
  check_range "$ROOT" "$2" || exit $?
fi
self_test || exit 1
echo "PASS: travelog generation logs are append-only"
