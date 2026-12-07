#!/bin/bash
# Keep the contract-conventions grade distribution equal to its tagged clauses.
set -u

CONVENTIONS_WAS_SET="${CONVENTIONS_PATH:+1}"
if [ -n "$CONVENTIONS_WAS_SET" ] && [ -f "$CONVENTIONS_PATH" ]; then
  case "$CONVENTIONS_PATH" in
    /*) ;;
    *) CONVENTIONS_PATH="$(cd -- "$(dirname -- "$CONVENTIONS_PATH")" && pwd)/$(basename -- "$CONVENTIONS_PATH")" ;;
  esac
fi

cd "$(dirname "$0")/.."

CONVENTIONS_PATH="${CONVENTIONS_PATH:-docs/runbooks/contract-conventions.md}"
TMP_DIR=$(mktemp -d) || { echo "FAIL - mktemp -d failed"; exit 1; }
[ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ] || { echo "FAIL - mktemp -d failed"; exit 1; }
trap 'rm -rf "$TMP_DIR"' EXIT

check_distribution() {
  local path="$1" grade expected actual
  for grade in machine-enforced measured prose; do
    expected=$(awk -v grade="$grade" '$1 == "-" && $2 == grade ":" { print $3; exit }' "$path")
    actual=$(grep -Ec "^## [0-9]+\\..*\\[$grade\\]$" "$path")
    if [ -z "$expected" ] || [ "$actual" -ne "$expected" ]; then
      echo "FAIL: $path has $actual [$grade] tags but declares $expected"
      return 1
    fi
  done
  echo "ok   - grade distribution matches tagged clauses"
}

REQUIRED_LINES=(
  'needed". A tooling constraint alone is a reason to ask the owner; defer or drop'
  'requires an additional reason. When that constraint is a missing field in the'
  'End every research or design deliverable with a short **Questions for the owner** list'
  'Reviewer check for this clause:'
  '- Every judgment row has all four required lines: what the item does, sources with retrieval dates, owner relation, and verdict reason.'
  '- Every row marked "owner check needed" appears in the Questions for the owner list.'
  '- No verdict is deferred or dropped when a tooling constraint is its only reason.'
  '- Each tooling-only constraint names the missing field or capability.'
  '## 25. Prior measurements clause: cite the baseline before measuring again [prose]'
  'Before measuring, search the repository and tracker for earlier measurements of the same thing.'
  'Cite each earlier measurement by path and date as the baseline, then re-measure only what is'
  'missing, stale, or in doubt. When a new measurement disagrees with a recorded one, name both'
)

check_clauses() {
  local path="$1" line failed=0
  for line in "${REQUIRED_LINES[@]}"; do
    grep -Fxq -- "$line" "$path" || { echo "FAIL: $path is missing: $line"; failed=1; }
  done
  [ "$failed" -eq 0 ] && echo "ok   - clause 17 and clause 25 required lines are present"
}

check_distribution "$CONVENTIONS_PATH" || exit 1
check_clauses "$CONVENTIONS_PATH" || exit 1

MUTANT_PATH="$TMP_DIR/contract-conventions-mutant.md"
sed '/^## 17\./s/ \[prose\]$//' "$CONVENTIONS_PATH" > "$MUTANT_PATH"
if check_distribution "$MUTANT_PATH" >/dev/null 2>&1; then
  echo "FAIL - failability: removing the new grade tag still passed"
  exit 1
fi
echo "ok   - failability: removing the new grade tag fails the count check"

MUTANT_25_PATH="$TMP_DIR/contract-conventions-mutant-25.md"
sed '/^## 25\./s/ \[prose\]$//' "$CONVENTIONS_PATH" > "$MUTANT_25_PATH"
if check_distribution "$MUTANT_25_PATH" >/dev/null 2>&1; then
  echo "FAIL - failability: removing clause 25 [prose] tag still passed"
  exit 1
fi
echo "ok   - failability: removing clause 25 [prose] tag fails the count check"

i=0
for line in "${REQUIRED_LINES[@]}"; do
  i=$((i + 1))
  mutant="$TMP_DIR/contract-conventions-no-line-$i.md"
  grep -Fxv -- "$line" "$CONVENTIONS_PATH" > "$mutant"
  if check_clauses "$mutant" >/dev/null 2>&1; then
    echo "FAIL - failability: removing required line $i still passed"
    exit 1
  fi
done
echo "ok   - failability: removing any of the ${#REQUIRED_LINES[@]} required lines fails the clause check"
