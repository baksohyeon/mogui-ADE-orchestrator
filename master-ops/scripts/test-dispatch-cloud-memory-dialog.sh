#!/usr/bin/env bash
# dispatch stops before inject on claude's cloud-memory first-run dialog (mgm-l9oa, mgm-ylfn).
# Runs the real wrapper against a fake orca, bd and gate. DISPATCH=<path> points at a mutant.
set -u

S="$(cd "$(dirname "$0")" && pwd)"
DISPATCH=${DISPATCH:-$S/dispatch}
T="$(mktemp -d "${TMPDIR:-/tmp}/dispatch-cloud-memory.XXXXXX")"
trap 'rm -rf "${T:?}"' EXIT
F=0
# The dialog title, defined once for every fixture below. dispatch has its own copy of the literal.
TITLE='Turn on cloud memory for local sessions?'
# Every row name goes to rows; the mutant runner lists the rows it killed in covered.
ok() { echo "  ok:   $*"; case "$1" in "mutant bites"*) ;; *) echo "${1%%:*}" >> "$T/rows";; esac; }
fail() { echo "  FAIL: $*" >&2; F=1; }

H="$T/fx/scripts"
RT="$T/runtime/scripts"
RULES="$T/fx/rules/standing-rules.md"
mkdir -p "$T/bin" "$H/lib" "${RULES%/*}" "$T/home" "$RT"
cp "$S/fixtures/fake-dispatch-gate" "$RT/dispatch-gate"
sed "s|{{RUNTIME_ROOT}}|$T/runtime|g" "$DISPATCH" > "$H/dispatch"
cp "$S/approval-prompt-markers.txt" "$S/mogui_log.py" "$H/"
cp "$S/lib/orca_json.py" "$H/lib/"
cp -R "$S/hooks" "$H/hooks"
printf '#!/bin/sh\necho "Summary: trusted 1"\n' > "$RT/claude-worker-pretrust"
printf '## required-infra\n\nrequired-tool: bd runtimes=claude\n' > "$RULES"
MODEL_ID=claude-haiku-4-5-20251001
printf '{"tiers":{"efficient":["%s"],"top":[]}}\n' "$MODEL_ID" > "$T/policy.json"
printf '# cloud memory dialog fixture\n' > "$T/contract.md"
for c in claude sleep; do printf '#!/bin/sh\nexit 0\n' > "$T/bin/$c"; done
# The real interpreter, so a version-manager shim does not run under the fixture HOME.
ln -s "$(python3 -c 'import sys; print(sys.executable)')" "$T/bin/python3"
cat > "$T/bin/bd" <<'BIN'
#!/bin/sh
# test-bd-fakes-match-real runs the read commands without LOG.
[ -z "${LOG:-}" ] || echo "$*" >> "$LOG/bd"
case "$1" in
  create) echo '{"id":"tk-auto1"}';;
  show) printf '[\n  {"id":"%s","status":"open","issue_type":"epic"}\n]\n' "$2";;
  recall)
    [ "$2" != "${BD_SHAPE_PRESENT_KEY:-}" ] || { printf '%s\n' "${BD_SHAPE_VALUE:-}"; exit 0; }
    printf 'No memory with key "%s"\n' "$2" >&2; exit 1;;
  memories)
    printf '{\n  "memories": {\n    "%s": "%s"\n  }\n}\n' "${BD_SHAPE_PRESENT_KEY:-shape-key}" "${BD_SHAPE_VALUE:-shape-value}";;
  kv) printf '%s (not set)\n' "$3" >&2; exit 1;;
esac
BIN
cat > "$T/bin/orca" <<'BIN'
#!/bin/sh
echo "$*" >> "$LOG/orca"
case "$1 $2" in
  "orchestration task-create") echo '{"ok":true,"result":{"task":{"id":"task-test"}}}';;
  "orchestration task-update") ;;
  "orchestration dispatch") echo '{"ok":true,"result":{"dispatch":{"id":"disp-test"}}}';;
  "orchestration worker-show") echo '{"ok":true,"result":{}}';;
  "orchestration dispatch-show") echo '{"ok":true,"result":{"dispatch":{"id":"disp-test","status":"dispatched"}}}';;
  "terminal create") echo '{"ok":true,"result":{"terminal":{"handle":"term_new"}}}';;
  "terminal list") echo '{"result":{"terminals":[{"handle":"term_new","worktreeId":"repo:test"}]}}';;
  "terminal read")
    # --limit n returns the last n lines, like the real read.
    LIMIT=""; PREV=""
    for a in "$@"; do [ "$PREV" = --limit ] && LIMIT=$a; PREV=$a; done
    if grep -q '^orchestration dispatch ' "$LOG/orca"; then
      echo read >> "$LOG/postreads"
      # POST_FAIL_AFTER=n: every post-inject read after the n-th one fails.
      if [ -n "$POST_FAIL_AFTER" ] && [ "$(wc -l < "$LOG/postreads")" -gt "$POST_FAIL_AFTER" ]; then exit 1; fi
      printf '%s\n' "${POST:-✻ Working… (esc to interrupt)}" | tail -n "${LIMIT:-1000}"
    elif [ "$PANE" = READ_FAILS ]; then exit 1
    elif [ "$PANE" = READ_FAILS_ONCE ]; then
      # The first pre-inject read fails; a second one would see the dialog.
      echo read >> "$LOG/prereads"
      if [ "$(wc -l < "$LOG/prereads")" -le 1 ]; then exit 1; fi
      tail -n "${LIMIT:-1000}" "$LOG/../dialog.txt"
    else printf '%s\n' "$PANE" | tail -n "${LIMIT:-1000}"; fi;;
  "terminal wait"|"terminal send"|"terminal close") ;;
  *) exit 1;;
esac
BIN
# Only the files written above: $T/bin also holds the python3 symlink to the real interpreter.
chmod +x "$T/bin/claude" "$T/bin/sleep" "$T/bin/bd" "$T/bin/orca" "$RT/dispatch-gate" "$RT/claude-worker-pretrust"

# run <name> <pane before inject> [extra dispatch args]
run() {
  name=$1 pane=$2; shift 2
  LOG="$T/$name"; mkdir -p "$LOG/state"; git init -q "$LOG/wt"
  : > "$LOG/orca"; : > "$LOG/postreads"; : > "$LOG/prereads"; : > "$LOG/bd"; : > "$LOG/state/dispatch-ledger.jsonl"
  out=$(LOG="$LOG" PANE="$pane" POST="${POST:-}" POST_FAIL_AFTER="${POST_FAIL_AFTER:-}" \
    HOME="$T/home" MOGUI_STATE_DIR="$LOG/state" MOGUI_MASTER_HOST_RUNTIME=codex \
    DISPATCH_STANDING_RULES="$RULES" \
    ORCA_BIN="$T/bin/orca" PATH="$T/bin:$PATH" bash "$H/dispatch" \
      --contract "$T/contract.md" --spec work --runtime claude --model "$MODEL_ID" \
      --tier-policy "$T/policy.json" "$@" 2>&1)
  status=$?
}
# want <row>...: status 0 when this run executes any of the rows. A normal run executes every row; a mutant run
# (MUTANT_ROWS, the rows that mutant lists) executes only those. Every row name asked about goes to known.
want() {
  local row hit=1
  for row in "$@"; do
    echo "$row" >> "$T/known"
    [ -z "${MUTANT_ROWS:-}" ] && hit=0
    case " ${MUTANT_ROWS:-} " in *" $row "*) hit=0;; esac
  done
  return $hit
}
called() { grep -q -- "$1" "$LOG/orca"; }
injected() { called '^orchestration dispatch '; }
report() { fail "$1: rc=$status out=$out calls=$(tr '\n' ';' < "$LOG/orca") bd=$(tr '\n' ';' < "$LOG/bd")"; }
# Pane reads dispatch made before it injected.
pre_reads() { awk '/^orchestration dispatch /{exit} /^terminal read/{n++} END{print n+0}' "$LOG/orca"; }

# The box layout is assumed; only the title is measured. The dialog sits inside the last
# PANE_TAIL_LINES (8) lines of the pane, the window every other pane check uses.
DIALOG="╭──────────────────────────────────────────╮
│ $TITLE │
│                                          │
│ ❯ 1. Turn on                             │
│   2. Not now                             │
╰──────────────────────────────────────────╯"
printf '%s\n' "$DIALOG" > "$T/dialog.txt"

UNBOXED="$TITLE

❯ 1. Turn on
  2. Not now"

# The retry step must repeat the card choice. --parent claims a card (tk-auto1), so its retry names that card.
stopped() { # name pane term retry-choice [extra args]
  local row=$1 pane=$2 term=$3 choice=$4; shift 4
  want "$row" || return 0
  run "$row" "$pane" "$@"
  if [ "$status" = 3 ] && ! injected && ! called '^terminal close' && ! called '^terminal send' \
      && called '^orchestration task-update .*--id task-test --status completed --result Cancelled:' \
      && { [ "$choice" != '--card tk-auto1' ] || grep -q '^unclaim tk-auto1' "$LOG/bd"; } \
      && printf '%s\n' "$out" | grep -qF "\"$TITLE\" dialog in pane $term; choose \"Not now\" in that pane, then dispatch again with --terminal $term $choice · spec NOT injected"; then
    ok "$row: stops before inject, pane kept, task cancelled"
  else report "$row"; fi
}
stopped created-pane "$DIALOG" term_new '--card tk-auto1' --parent epic-1 --worktree "path:$T/created-pane/wt"
stopped reused-pane "$DIALOG" term_old '--card tk-auto1' --parent epic-1 --terminal term_old
stopped unboxed-menu "$UNBOXED" term_new '--card tk-auto1' --parent epic-1 --worktree "path:$T/unboxed-menu/wt"
stopped card-choice "$DIALOG" term_new '--card tk-given' --card tk-given --worktree "path:$T/card-choice/wt"
stopped no-card-choice "$DIALOG" term_new '--no-card spike' --no-card spike --worktree "path:$T/no-card-choice/wt"

printf 'x\n%s\ny\n' "$TITLE" > "$T/contract-echo.md"

delivers_run() { # name pane [extra args]: the run and its delivery check, for a row already wanted
  local row=$1 pane=$2; shift 2
  run "$row" "$pane" --parent epic-1 --worktree "path:$T/$row/wt" "$@"
  if [ "$status" = 0 ] && injected && ! called task-update && ! called '^terminal send'; then ok "$row: delivers"; else report "$row"; fi
}
delivers() { # name pane [extra args]
  want "$1" || return 0
  delivers_run "$@"
}
# One run serves the row and its warning check.
if want read-failure read-failure-warning; then
  delivers_run read-failure READ_FAILS
  if ! want read-failure-warning; then :
  elif printf '%s\n' "$out" | grep -qF '⚠ cloud-memory dialog check could not run · terminal read failed for pane term_new'; then
    ok "read-failure-warning: warns"
  else report read-failure-warning; fi
fi
# One pre-inject read: when it fails, a second read must not decide the inject, even if it would show the dialog.
if want first-read-fails; then
  delivers_run first-read-fails READ_FAILS_ONCE
  if [ "$(pre_reads)" = 1 ] && printf '%s\n' "$out" | grep -qF '⚠ cloud-memory dialog check could not run'; then
    ok "first-read-fails: one pre-inject read, one warning"
  else report first-read-fails; fi
fi
delivers prepared-prompt 'claude >'
delivers retry-after-not-now "$TITLE
line
❯ Try \"fix lint errors\"
  claude-haiku-4-5
  ⏵⏵ auto mode on (shift+tab to cycle)"
# The title inside a longer line is not the dialog's title line.
delivers whole-line-title "Earlier question: $TITLE (answered)
other line"

# A tall dialog puts the title more than eight lines above the bottom; it still stops. Title 12 lines up, no prepared prompt.
TALL="╭──────────────────────────────────────────╮
│ $TITLE │
│ line 1
│ line 2
│ line 3
│ line 4
│ line 5
│ line 6
│ ❯ 1. Turn on                             │
│   2. Not now                             │
╰──────────────────────────────────────────╯
  Enter to confirm · Esc to cancel
  footer"
stopped tall-dialog "$TALL" term_new '--card tk-auto1' --parent epic-1 --worktree "path:$T/tall-dialog/wt"
stopped double-box "${DIALOG//│/║}" term_new '--card tk-auto1' --parent epic-1 --worktree "path:$T/double-box/wt"
stopped ansi-title "$(printf '\033[1m%s\033[0m\n❯ 1. Turn on\n  2. Not now' "$TITLE")" term_new '--card tk-auto1' --parent epic-1 --worktree "path:$T/ansi-title/wt"
# A title far above with a prepared prompt in the tail is scrollback: not stopped.
delivers scrollback "$TITLE
l1
l2
l3
l4
l5
l6
l7
l8
l9
l10
l11
❯ Try \"fix lint errors\"
  claude-haiku-4-5
  ⏵⏵ auto mode on (shift+tab to cycle)"
# A turn running in the tail means the title is scrollback, even inside the window.
if want working-tail; then
  run working-tail "$DIALOG
✻ Working… (esc to interrupt)" --parent epic-1 --worktree "path:$T/working-tail/wt"
  if injected && ! called '^orchestration task-update .*Cancelled' && ! called '^terminal send'; then ok "working-tail: not stopped"; else report working-tail; fi
fi

# A title line the spec or the contract spells out is not excused, before inject or after: the dialog is named,
# delivery fails and no "delivery" tick prints.
echo_is_named() { # name [extra dispatch args]
  local row=$1; shift
  want "$row" || return 0
  POST="$TITLE
other line" run "$row" 'claude >' --parent epic-1 --worktree "path:$T/$row/wt" "$@"
  if [ "$status" = 5 ] && printf '%s\n' "$out" | grep -qF "\"$TITLE\" dialog is in pane term_new" \
      && printf '%s\n' "$out" | grep -qF 'delivery FAILED' && ! printf '%s\n' "$out" | grep -qF '✓ delivery'; then ok "$row: echoed line is named as the dialog"; else report "$row"; fi
}
echo_is_named echoed-spec --spec "first line
$TITLE
last line"
echo_is_named echoed-contract --contract "$T/contract-echo.md"

# A pane before inject that holds an invalid UTF-8 byte above the dialog still stops (macOS sed fails on it
# outside LC_ALL=C).
stopped invalid-byte "$(printf '\377 junk\n%s' "$DIALOG")" term_new '--card tk-auto1' --parent epic-1 --worktree "path:$T/invalid-byte/wt"

# Only claude has this dialog: another runtime's pane that shows the title is not stopped before inject, and
# after inject it gets the generic hook/trust wording, not the dialog's.
if want non-claude-pre non-claude-post; then
  POST="$DIALOG" run non-claude "$DIALOG" --parent epic-1 --worktree "path:$T/non-claude/wt" --runtime grok --model claude-haiku-4-5-20251001
  if ! want non-claude-pre; then :
  elif injected && ! called '^orchestration task-update .*Cancelled' && ! printf '%s\n' "$out" | grep -qF 'spec NOT injected'; then
    ok "non-claude-pre: not stopped before inject"
  else report non-claude-pre; fi
  if ! want non-claude-post; then :
  elif [ "$status" = 5 ] && printf '%s\n' "$out" | grep -qF 'hook/trust gate is still present' \
      && ! printf '%s\n' "$out" | grep -qF 'dialog is in pane'; then
    ok "non-claude-post: generic wording"
  else report non-claude-post; fi
fi

# A current limit or approval gate in the tail outranks a title left in the same window.
stale_gate() { # name gate-line expected-text
  want "$1" || return 0
  POST="$DIALOG
$2" run "$1" 'claude >' --parent epic-1 --worktree "path:$T/$1/wt"
  if [ "$status" = 5 ] && printf '%s\n' "$out" | grep -qF "$3" && ! printf '%s\n' "$out" | grep -qF 'dialog is in pane'; then
    ok "$1: gate outranks the title"
  else report "$1"; fi
}
stale_gate limit-over-title 'usage limit reached' 'provider limit is present'
stale_gate approval-over-title 'Do you want to proceed?' 'waiting on an approval prompt'

# A post-inject read that fails after classification found the dialog still names it.
if want late-dialog-read-fails; then
  POST_FAIL_AFTER=1 POST="$DIALOG" run late-dialog-read-fails 'claude >' --parent epic-1 --worktree "path:$T/late-dialog-read-fails/wt"
  if [ "$status" = 5 ] && printf '%s\n' "$out" | grep -qF "\"$TITLE\" dialog is in pane term_new"; then
    ok "late-dialog-read-fails: still named"
  else report late-dialog-read-fails; fi
fi

# A dialog that appears after inject, boxed and above the last eight lines, is named.
if want late-dialog; then
  POST="$TALL" run late-dialog 'claude >' --parent epic-1 --worktree "path:$T/late-dialog/wt"
  if [ "$status" = 5 ] && printf '%s\n' "$out" | grep -qF "\"$TITLE\" dialog is in pane term_new" \
      && printf '%s\n' "$out" | grep -q 'Choose "Not now" in that pane, then dispatch again with --terminal term_new$'; then
    ok "late-dialog: named with the by-hand step"
  else report late-dialog; fi
fi

# A hook-trust class that is not this dialog reports the folder-trust wording, not the dialog's.
if want hook-trust-folder; then
  POST='Do you trust the files in this folder?' run hook-trust-folder 'claude >' --parent epic-1 --worktree "path:$T/hook-trust-folder/wt"
  if [ "$status" = 5 ] && printf '%s\n' "$out" | grep -qF "folder-trust dialog" \
      && ! printf '%s\n' "$out" | grep -qF 'dialog is in pane' && ! printf '%s\n' "$out" | grep -qF 'Not now'; then
    ok "hook-trust-folder: folder-trust wording"
  else report hook-trust-folder; fi
fi

# The title is spelled once in dispatch; every reader goes through the variable.
if ! want title-once; then :
elif [ "$(grep -o "${TITLE%\?}" "$DISPATCH" | grep -c .)" = 1 ]; then ok "title-once: one literal"
else fail "title-once: the title literal is not spelled exactly once"; fi

# A mutant run must have executed every row it lists; a row that never ran would pass it silently.
if [ -n "${MUTANT_ROWS:-}" ]; then
  for row in $MUTANT_ROWS; do
    grep -qxF -- "$row" "$T/known" || fail "mutant-row-missing: $row never ran"
  done
fi

# Each row bites: undo one behavior in a copy, rerun this file on it, expect each listed row to fail by
# its exact name ("FAIL: <row>:"). A row that no mutant lists is reported at the end.
mutant() { # rows (space separated) sed-expression
  [ -z "${MUTANT:-}" ] || return 0
  local row
  for row in $1; do
    grep -qxF -- "$row" "$T/known" || { fail "mutant names a row that does not exist: $row"; return; }
  done
  sed "$2" "$DISPATCH" > "$T/mutant"
  if cmp -s "$T/mutant" "$DISPATCH"; then fail "mutant for '$1' did not change the source"; return; fi
  # The mutant copy runs only the rows this mutant lists; its output goes to a file so grep reads it whole.
  MUTANT=1 MUTANT_ROWS="$1" DISPATCH="$T/mutant" bash "$S/test-dispatch-cloud-memory-dialog.sh" > "$T/mutant.out" 2>&1
  for row in $1; do
    if grep -qF "FAIL: $row:" "$T/mutant.out"; then
      ok "mutant bites: $row"; echo "$row" >> "$T/covered"
    else fail "mutant survived: $row"; fi
  done
}
mutant created-pane 's/report_hooks_need_review "claude start screen/: "/'
mutant prepared-prompt 's/^  \[ -n "\${CLOUD_MEMORY_TITLE:-}" \] || return 1$/  return 0/'
mutant "retry-after-not-now scrollback" 's/ -e "\$PREPARED_PROMPT_MARKERS" -e "\$PREPARED_UNICODE_PROMPT_MARKERS" || return 1/ || return 1/'
mutant late-dialog 's/elif pane_shows_cloud_memory_dialog "\$pane"; then/elif false; then/'
# The classifier passes the whole read, not only the tail: a tall dialog's title is above the tail.
mutant late-dialog 's/elif pane_shows_cloud_memory_dialog "\$pane"; then/elif pane_shows_cloud_memory_dialog "$state"; then/'
mutant reused-pane 's/ || { \[ "\$PARENT_ARG_SET" = 1 \] \&\& \[ -n "\$CARD" \]; }//'
mutant tall-dialog 's/printf .%s\\n. "\$1" | LC_ALL=C sed -E "\$strip"/printf "%s\\n" "\$tail_text" | LC_ALL=C sed -E "\$strip"/'
mutant double-box 's/║|//g'
mutant ansi-title 's|\[A-Za-z\]//g;s/^(|[A-Za-z]/X/g;s/^(|'
mutant working-tail 's/-e "\$WORKING_MARKERS" -e "\$PREPARED_PROMPT_MARKERS"/-e "\$PREPARED_PROMPT_MARKERS"/'
# The deleted echo rule, put back once for the spec and once for the contract.
mutant echoed-spec 's/^\(  printf .%s\\n. "\$1" | LC_ALL=C sed -E "\$strip" | grep -Fxq -- "\$CLOUD_MEMORY_TITLE"\)$/\1 \&\& ! printf "%s\\n" "${SPEC:-}" | grep -Fxq -- "$CLOUD_MEMORY_TITLE"/'
mutant echoed-contract 's/^\(  printf .%s\\n. "\$1" | LC_ALL=C sed -E "\$strip" | grep -Fxq -- "\$CLOUD_MEMORY_TITLE"\)$/\1 \&\& ! grep -Fxq -- "$CLOUD_MEMORY_TITLE" "${CONTRACT:-\/dev\/null}"/'
# This mutant bites only where the host sed rejects an invalid UTF-8 byte outside the C locale (macOS sed does, GNU
# sed accepts it). Where the host accepts the byte the mutant cannot differ, so print one SKIP line and count the row.
if printf '\377\n' | sed -E 's/x/y/' > /dev/null 2>&1; then
  echo "SKIP: mutant invalid-byte: this host's sed accepts an invalid UTF-8 byte, so the mutant cannot bite here"
  [ -n "${MUTANT:-}" ] || echo invalid-byte >> "$T/covered"
else
  mutant invalid-byte 's/| LC_ALL=C sed -E "\$strip"/| sed -E "$strip"/'
fi
# The runtime gate at step 3c and in the post-inject report.
mutant non-claude-pre '/^# 3c\./,/^# 4\. dispatch/s/^if \[ "\$RUNTIME" = claude \]; then$/if true; then/'
mutant non-claude-post 's/if \[ "\$RUNTIME" = claude \] \&\& pane_shows_cloud_memory_dialog "\$POST_PANE"; then/if pane_shows_cloud_memory_dialog "$POST_PANE"; then/'
# The pre-inject read keeps 40 lines: a tall dialog's title is above the last eight.
mutant tall-dialog 's/terminal read --terminal "\$TERMINAL" --limit 40 2>\/dev\/null) ||/terminal read --terminal "$TERMINAL" --limit 8 2>\/dev\/null) ||/'
mutant first-read-fails 's/^PRE_INJECT_CLASS=\$(pane_classify_text "\$PRE_PANE")$/PRE_INJECT_CLASS=$(pane_classification "$TERMINAL")/'
mutant whole-line-title 's/LC_ALL=C sed -E "\$strip" | grep -Fxq -- "\$CLOUD_MEMORY_TITLE"/sed -E "$strip" | grep -Fq -- "$CLOUD_MEMORY_TITLE"/'
mutant hook-trust-folder 's/ \&\& pane_shows_cloud_memory_dialog "\$POST_PANE"; then/; then/'
mutant limit-over-title 's/elif printf .%s\\n. "\$state" | grep -Eiq "\$LIMIT_MARKERS"; then/elif false; then/'
mutant approval-over-title 's/elif \[ -n "\$approval_re" \] \&\& printf/elif false \&\& printf/'
mutant late-dialog-read-fails 's/\&\& pane_shows_cloud_memory_dialog "\$POST_PANE"; then/\&\& orca terminal read --terminal "\$TERMINAL" --limit 40 2>\/dev\/null | grep -Fq "\$CLOUD_MEMORY_TITLE"; then/'
mutant title-once '$s/$/\
# Turn on cloud memory for local sessions/'
mutant unboxed-menu 's/LC_ALL=C sed -E "\$strip" | grep -Fxq -- "\$CLOUD_MEMORY_TITLE"/grep -Fq -- "│ \$CLOUD_MEMORY_TITLE"/'
mutant card-choice 's/CARD_RETRY=" --card \$CARD"/CARD_RETRY=""/'
mutant no-card-choice 's/CARD_RETRY=" --no-card .*"$/CARD_RETRY=""/'
mutant read-failure-warning '/echo "⚠ cloud-memory dialog check could not run/s/echo/: /'
mutant read-failure '/echo "⚠ cloud-memory dialog check could not run/s/>&2$/>\&2; exit 9/'

if [ -z "${MUTANT:-}" ]; then
  uncovered=$(sort -u "$T/rows" | comm -23 - <(sort -u "$T/covered") | tr '\n' ' ')
  [ -z "$uncovered" ] || fail "rows with no mutant: $uncovered"
fi

[ "$F" -eq 0 ]&& echo "test-dispatch-cloud-memory-dialog: OK" || { echo "test-dispatch-cloud-memory-dialog: FAILED" >&2; exit 1; }
