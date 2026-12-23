#!/bin/bash
# Regression coverage for the codex CLI's prepared-prompt placeholder. A new
# file because test-dispatch-runtime.sh is past the 1,000-line rule
# (CONTRIBUTING.md "When a file is full").
#
# 2026-11-08 20:58 KST: a fresh `codex` pane (codex-cli 0.159.3) carries its
# own placeholder ("Ask Codex to do anything") next to the arrow instead of
# the claude placeholder or a bare arrow, so PREPARED_UNICODE_PROMPT_MARKERS
# read it as unknown before and after inject, and a worker that finished
# inside the delivery window never registered as delivered. Extracts
# pane_classify_text and the four marker variables from dispatch, the
# convention test-dispatch-runtime.sh already uses, and runs them against
# the three measured pane lines.
set -u

dispatch=$(cd "$(dirname "$0")" && pwd)/dispatch
dispatch=${1:-$dispatch}

markers=$(grep -E '^(LIMIT_MARKERS|HOOK_TRUST_MARKERS|PREPARED_PROMPT_MARKERS|PREPARED_UNICODE_PROMPT_MARKERS|WORKING_MARKERS|PANE_TAIL_LINES|CLOUD_MEMORY_TITLE)=' "$dispatch")
classify_fn=$(awk '$0=="pane_shows_cloud_memory_dialog() {"||$0=="pane_classify_text() {"{f=1} f{print} f&&$0=="}"{f=0}' "$dispatch")

[ "$(printf '%s\n' "$markers" | grep -c .)" = 7 ] || { echo "FAIL: could not extract all seven marker variables" >&2; exit 1; }
[ -n "$classify_fn" ] || { echo "FAIL: could not extract pane_classify_text" >&2; exit 1; }
# pane_classify_text reads approval-prompt-markers.txt beside dispatch.
markers="$markers"$'\n'"SCRIPTS_DIR=$(printf '%q' "$(dirname "$dispatch")")"$'\n'"$(grep '^APPROVAL_MARKERS_FILE=' "$dispatch")"

work="${TMPDIR:-/tmp}/mogui-dispatch-codex-prompt-marker.$$"
mkdir -p "$work"
trap 'rm -rf "$work"' EXIT

pane=$(printf '%s\n%s\n%s' \
  '› Ask Codex to do anything' \
  '  GPT-6-Astra high · ~/worktree' \
  '  ? for shortcuts                                                                      ⚠ 4 warnings · f2 to view')

write_script() {
  local outfile="$1" markers_body="$2"
  {
    echo 'set -u'
    printf '%s\n' "$markers_body"
    printf '%s\n' "$classify_fn"
    printf 'pane_classify_text %s\n' "$(printf '%q' "$pane")"
  } > "$outfile"
}

script_file="$work/run.sh"
write_script "$script_file" "$markers"
out=$(bash "$script_file" 2>&1)
status=$?
if [ "$status" -ne 0 ] || [ "$out" != "prepared-prompt" ]; then
  echo "FAIL: a fresh codex TUI prompt pane should classify as prepared-prompt, got '$out' (status=$status)" >&2
  exit 1
fi
echo "ok   : a fresh codex TUI prompt's placeholder arrow line classifies as prepared-prompt"

# Failability: dropping the codex placeholder group must misclassify the
# same pane as unknown.
mutant_markers=${markers/'([\xc2\xa0 ]+Ask Codex to do anything)?'/}
if [ "$mutant_markers" = "$markers" ]; then
  echo "FAIL: codex-marker mutant did not change the source" >&2
  exit 1
fi
write_script "$script_file" "$mutant_markers"
out=$(bash "$script_file" 2>&1)
status=$?
if [ "$status" -ne 0 ] || [ "$out" != "unknown" ]; then
  echo "FAIL: failability: mutant dropping the codex placeholder should have classified the pane as unknown, got '$out' (status=$status)" >&2
  exit 1
fi
echo "ok   : failability: dropping the codex placeholder misclassifies the fresh prompt pane as unknown"

# Test: working class detection
pane_with_working=$(printf '%s\n%s\n%s\n%s' \
  '• Working (4s • esc to interrupt)' \
  '› Ask Codex to do anything' \
  '  GPT-6-Astra high · ~/worktree' \
  '  ? for shortcuts                                                                      ⚠ 4 warnings · f2 to view')

{
  echo 'set -u'
  printf '%s\n' "$markers"
  printf '%s\n' "$classify_fn"
  printf 'pane_classify_text %s\n' "$(printf '%q' "$pane_with_working")"
} > "$script_file"
out=$(bash "$script_file" 2>&1)
status=$?
if [ "$status" -ne 0 ] || [ "$out" != "working" ]; then
  echo "FAIL: pane with 'esc to interrupt' should classify as working, got '$out' (status=$status)" >&2
  exit 1
fi
echo "ok   : pane with 'esc to interrupt' classifies as working"

# Test: prepared-prompt without working marker
pane_without_working=$(printf '%s\n%s\n%s' \
  '› Ask Codex to do anything' \
  '  GPT-6-Astra high · ~/worktree' \
  '  ? for shortcuts                                                                      ⚠ 4 warnings · f2 to view')

{
  echo 'set -u'
  printf '%s\n' "$markers"
  printf '%s\n' "$classify_fn"
  printf 'pane_classify_text %s\n' "$(printf '%q' "$pane_without_working")"
} > "$script_file"
out=$(bash "$script_file" 2>&1)
status=$?
if [ "$status" -ne 0 ] || [ "$out" != "prepared-prompt" ]; then
  echo "FAIL: pane without working marker should classify as prepared-prompt, got '$out' (status=$status)" >&2
  exit 1
fi
echo "ok   : pane without working marker classifies as prepared-prompt"

# Test: bare "working" text without esc marker
bare_working=$(printf '%s\n' 'the working directory is set')

{
  echo 'set -u'
  printf '%s\n' "$markers"
  printf '%s\n' "$classify_fn"
  printf 'pane_classify_text %s\n' "$(printf '%q' "$bare_working")"
} > "$script_file"
out=$(bash "$script_file" 2>&1)
status=$?
if [ "$status" -ne 0 ] || [ "$out" != "unknown" ]; then
  echo "FAIL: bare 'working' text should classify as unknown, got '$out' (status=$status)" >&2
  exit 1
fi
echo "ok   : bare 'working' text classifies as unknown"

# Test: esc to interrupt outside parentheses
esc_outside_parens=$(printf '%s\n' 'the contract says "esc to interrupt" twice')

{
  echo 'set -u'
  printf '%s\n' "$markers"
  printf '%s\n' "$classify_fn"
  printf 'pane_classify_text %s\n' "$(printf '%q' "$esc_outside_parens")"
} > "$script_file"
out=$(bash "$script_file" 2>&1)
status=$?
if [ "$status" -ne 0 ] || [ "$out" != "unknown" ]; then
  echo "FAIL: 'esc to interrupt' outside parentheses should classify as unknown, got '$out' (status=$status)" >&2
  exit 1
fi
echo "ok   : 'esc to interrupt' outside parentheses classifies as unknown"

# Test: esc:cancel at line start
esc_cancel_working=$(printf '%s\n%s\n%s\n%s' \
  'esc:cancel' \
  '› Ask Codex to do anything' \
  '  GPT-6-Astra high · ~/worktree' \
  '  ? for shortcuts                                                                      ⚠ 4 warnings · f2 to view')

{
  echo 'set -u'
  printf '%s\n' "$markers"
  printf '%s\n' "$classify_fn"
  printf 'pane_classify_text %s\n' "$(printf '%q' "$esc_cancel_working")"
} > "$script_file"
out=$(bash "$script_file" 2>&1)
status=$?
if [ "$status" -ne 0 ] || [ "$out" != "working" ]; then
  echo "FAIL: line starting with 'esc:cancel' should classify as working, got '$out' (status=$status)" >&2
  exit 1
fi
echo "ok   : line starting with 'esc:cancel' classifies as working"

echo "dispatch codex prepared-prompt marker regression tests passed"
