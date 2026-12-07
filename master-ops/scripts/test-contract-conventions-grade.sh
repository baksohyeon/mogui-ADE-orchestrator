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
TMP_DIR=$(mktemp -d)
[ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ] || exit 1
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

check_clauses() {
  local path="$1" failed=0
  if ! grep -Fq "Questions for the owner" "$path"; then
    echo "FAIL: $path is missing 'Questions for the owner'"
    failed=1
  fi
  if ! grep -Fq "Reviewer check for this clause:" "$path"; then
    echo "FAIL: $path is missing 'Reviewer check for this clause:'"
    failed=1
  fi
  if ! grep -Eq '^## 25\. Prior measurements clause:.*\[prose\]$' "$path"; then
    echo "FAIL: $path is missing Clause 25 [prose] heading"
    failed=1
  fi
  if [ "$failed" -ne 0 ]; then
    return 1
  fi
  echo "ok   - clause 17 owner-questions/reviewer-check and clause 25 heading are present"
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

NO_QUESTIONS_PATH="$TMP_DIR/contract-conventions-no-questions.md"
grep -Fv "Questions for the owner" "$CONVENTIONS_PATH" > "$NO_QUESTIONS_PATH"
if check_clauses "$NO_QUESTIONS_PATH" >/dev/null 2>&1; then
  echo "FAIL - failability: removing Questions for the owner still passed"
  exit 1
fi
echo "ok   - failability: removing Questions for the owner fails the clause check"

NO_CHECKLIST_PATH="$TMP_DIR/contract-conventions-no-checklist.md"
grep -Fv "Reviewer check for this clause:" "$CONVENTIONS_PATH" > "$NO_CHECKLIST_PATH"
if check_clauses "$NO_CHECKLIST_PATH" >/dev/null 2>&1; then
  echo "FAIL - failability: removing Reviewer check for this clause: still passed"
  exit 1
fi
echo "ok   - failability: removing Reviewer check for this clause: fails the clause check"

NO_CLAUSE_25_PATH="$TMP_DIR/contract-conventions-no-clause-25.md"
grep -Ev '^## 25\. Prior measurements clause:.*\[prose\]$' "$CONVENTIONS_PATH" > "$NO_CLAUSE_25_PATH"
if check_clauses "$NO_CLAUSE_25_PATH" >/dev/null 2>&1; then
  echo "FAIL - failability: removing clause 25 heading still passed"
  exit 1
fi
echo "ok   - failability: removing clause 25 heading fails the clause check"

GIT_PREFIX=$(git rev-parse --show-prefix 2>/dev/null || true)
BASE_BLOB="367ab4c7:${GIT_PREFIX}${CONVENTIONS_PATH}"
if [ -z "$CONVENTIONS_WAS_SET" ] && git cat-file -e "$BASE_BLOB" 2>/dev/null; then
  BASE_PATH="$TMP_DIR/contract-conventions-367ab4c7.md"
  if ! git show "$BASE_BLOB" > "$BASE_PATH"; then
    echo "FAIL - could not extract $BASE_BLOB"
    exit 1
  fi
  if grep -Fq "Questions for the owner" "$BASE_PATH" \
    || grep -Fq "Reviewer check for this clause:" "$BASE_PATH" \
    || grep -Eq '^## 25\. Prior measurements clause:.*\[prose\]$' "$BASE_PATH" \
    || check_clauses "$BASE_PATH" >/dev/null 2>&1; then
    echo "FAIL - failability: base 367ab4c7 unexpectedly passed new clause checks"
    exit 1
  fi
  echo "ok   - failability: base 367ab4c7 fails the new clause checks before the fix"
fi
