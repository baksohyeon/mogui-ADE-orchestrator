#!/usr/bin/env bash
# Detect deletion or line removal from generation logs in a branch diff.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASE="${1:-origin/main}"
if ! git -C "$ROOT" rev-parse --verify "$BASE" >/dev/null 2>&1; then
  echo "FAIL: base revision does not resolve: $BASE"
  exit 2
fi

diff=$(git -C "$ROOT" diff --unified=0 "$BASE...HEAD" -- 'docs/travelog/gen-*.md' 'master-ops/docs/travelog/gen-*.md')
if grep -Eq '^-[^-]' <<<"$diff" || grep -Eq '^diff --git .*gen-[^ ]+ b/dev/null$' <<<"$diff"; then
  echo "FAIL: a travelog generation log deletes existing content"
  exit 1
fi
echo "PASS: travelog generation logs are append-only"
