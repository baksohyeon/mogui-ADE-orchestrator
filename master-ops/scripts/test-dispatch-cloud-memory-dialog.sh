#!/usr/bin/env bash
# dispatch stops before inject on claude's cloud-memory first-run dialog (mgm-l9oa).
# Runs the real wrapper against a fake orca, bd and gate. DISPATCH=<path> points at a mutant.
set -u

S="$(cd "$(dirname "$0")" && pwd)"
DISPATCH=${DISPATCH:-$S/dispatch}
T="$(mktemp -d "${TMPDIR:-/tmp}/dispatch-cloud-memory.XXXXXX")"
trap 'rm -rf "${T:?}"' EXIT
F=0
ok() { echo "  ok:   $*"; }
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
    if grep -q '^orchestration dispatch ' "$LOG/orca"; then
      echo read >> "$LOG/postreads"
      # POST_FAIL_AFTER=n: every post-inject read after the n-th one fails.
      if [ -n "$POST_FAIL_AFTER" ] && [ "$(wc -l < "$LOG/postreads")" -gt "$POST_FAIL_AFTER" ]; then exit 1; fi
      printf '%s\n' "${POST:-✻ Working… (esc to interrupt)}"
    elif [ "$PANE" = READ_FAILS ]; then exit 1
    else printf '%s\n' "$PANE"; fi;;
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
  : > "$LOG/orca"; : > "$LOG/postreads"; : > "$LOG/bd"; : > "$LOG/state/dispatch-ledger.jsonl"
  out=$(LOG="$LOG" PANE="$pane" POST="${POST:-}" POST_FAIL_AFTER="${POST_FAIL_AFTER:-}" \
    HOME="$T/home" MOGUI_STATE_DIR="$LOG/state" MOGUI_MASTER_HOST_RUNTIME=codex \
    DISPATCH_STANDING_RULES="$RULES" \
    ORCA_BIN="$T/bin/orca" PATH="$T/bin:$PATH" bash "$H/dispatch" \
      --contract "$T/contract.md" --spec work --runtime claude --model "$MODEL_ID" \
      --tier-policy "$T/policy.json" "$@" 2>&1)
  status=$?
}
called() { grep -q -- "$1" "$LOG/orca"; }
injected() { called '^orchestration dispatch '; }
report() { fail "$1: rc=$status out=$out calls=$(tr '\n' ';' < "$LOG/orca") bd=$(tr '\n' ';' < "$LOG/bd")"; }

# The box layout is assumed; only the title is measured. The dialog sits inside the last
# PANE_TAIL_LINES (8) lines of the pane, the window every other pane check uses.
DIALOG='╭──────────────────────────────────────────╮
│ Turn on cloud memory for local sessions? │
│                                          │
│ ❯ 1. Turn on                             │
│   2. Not now                             │
╰──────────────────────────────────────────╯'

UNBOXED='Turn on cloud memory for local sessions?

❯ 1. Turn on
  2. Not now'

# The retry step must repeat the card choice. --parent claims a card (tk-auto1), so its retry names that card.
stopped() { # name pane term retry-choice [extra args]
  local row=$1 pane=$2 term=$3 choice=$4; shift 4
  run "$row" "$pane" "$@"
  if [ "$status" = 3 ] && ! injected && ! called '^terminal close' && ! called '^terminal send' \
      && called '^orchestration task-update .*--id task-test --status completed --result Cancelled:' \
      && { [ "$choice" != '--card tk-auto1' ] || grep -q '^unclaim tk-auto1' "$LOG/bd"; } \
      && printf '%s\n' "$out" | grep -qF "\"Turn on cloud memory for local sessions?\" dialog in pane $term; choose \"Not now\" in that pane, then dispatch again with --terminal $term $choice · spec NOT injected"; then
    ok "$row: stops before inject, pane kept, task cancelled"
  else report "$row"; fi
}
stopped created-pane "$DIALOG" term_new '--card tk-auto1' --parent epic-1 --worktree "path:$T/created-pane/wt"
stopped reused-pane "$DIALOG" term_old '--card tk-auto1' --parent epic-1 --terminal term_old
stopped unboxed-menu "$UNBOXED" term_new '--card tk-auto1' --parent epic-1 --worktree "path:$T/unboxed-menu/wt"
stopped card-choice "$DIALOG" term_new '--card tk-given' --card tk-given --worktree "path:$T/card-choice/wt"
stopped no-card-choice "$DIALOG" term_new '--no-card spike' --no-card spike --worktree "path:$T/no-card-choice/wt"

delivers() { # name pane [extra args]
  local row=$1 pane=$2; shift 2
  run "$row" "$pane" --parent epic-1 --worktree "path:$T/$row/wt" "$@"
  if [ "$status" = 0 ] && injected && ! called task-update && ! called '^terminal send'; then ok "$row: delivers"; else report "$row"; fi
}
delivers read-failure READ_FAILS
if printf '%s\n' "$out" | grep -qF '⚠ cloud-memory dialog check could not run · terminal read failed for pane term_new'; then
  ok "read-failure: warns"
else report read-failure-warning; fi
delivers prepared-prompt 'claude >'
delivers retry-after-not-now 'Turn on cloud memory for local sessions?
line
❯ Try "fix lint errors"
  claude-haiku-4-5
  ⏵⏵ auto mode on (shift+tab to cycle)'

# A tall dialog puts the title more than eight lines above the bottom; it still stops. Title 12 lines up, no prepared prompt.
TALL='╭──────────────────────────────────────────╮
│ Turn on cloud memory for local sessions? │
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
  footer'
stopped tall-dialog "$TALL" term_new '--card tk-auto1' --parent epic-1 --worktree "path:$T/tall-dialog/wt"
stopped double-box "${DIALOG//│/║}" term_new '--card tk-auto1' --parent epic-1 --worktree "path:$T/double-box/wt"
stopped ansi-title "$(printf '\033[1mTurn on cloud memory for local sessions?\033[0m\n❯ 1. Turn on\n  2. Not now')" term_new '--card tk-auto1' --parent epic-1 --worktree "path:$T/ansi-title/wt"
# A title far above with a prepared prompt in the tail is scrollback: not stopped.
delivers scrollback "Turn on cloud memory for local sessions?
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
run working-tail "$DIALOG
✻ Working… (esc to interrupt)" --parent epic-1 --worktree "path:$T/working-tail/wt"
if injected && ! called '^orchestration task-update .*Cancelled' && ! called '^terminal send'; then ok "working-tail: not stopped"; else report working-tail; fi
# The spec's own line, echoed into the pane, is not the dialog.
ECHO_LINE='Turn on cloud memory for local sessions?'
delivers echoed-spec "$ECHO_LINE
other line" --spec "first line
$ECHO_LINE
last line"
printf 'x\n%s\ny\n' "$ECHO_LINE" > "$T/contract-echo.md"
delivers echoed-contract "$ECHO_LINE
other line" --contract "$T/contract-echo.md"

# A current limit or approval gate in the tail outranks a title left in the same window.
stale_gate() { # name gate-line expected-output
  POST="$DIALOG
$2" run "$1" 'claude >' --parent epic-1 --worktree "path:$T/$1/wt"
  if [ "$status" = 5 ] && printf '%s\n' "$out" | grep -qF "$3" && ! printf '%s\n' "$out" | grep -qF 'dialog is in pane'; then
    ok "$1: gate outranks the title"
  else report "$1"; fi
}
stale_gate limit-over-title 'usage limit reached' 'provider limit is present'
stale_gate approval-over-title 'Do you want to proceed?' 'waiting on an approval prompt'

# A post-inject read that fails after classification found the dialog still names it.
POST_FAIL_AFTER=1 POST="$DIALOG" run late-dialog-read-fails 'claude >' --parent epic-1 --worktree "path:$T/late-dialog-read-fails/wt"
if [ "$status" = 5 ] && printf '%s\n' "$out" | grep -qF '"Turn on cloud memory for local sessions?" dialog is in pane term_new'; then
  ok "late-dialog-read-fails: still named"
else report late-dialog-read-fails; fi

# A dialog that appears after inject, boxed and above the last eight lines, is named.
POST="$DIALOG" run late-dialog 'claude >' --parent epic-1 --worktree "path:$T/late-dialog/wt"
if [ "$status" = 5 ] && printf '%s\n' "$out" | grep -qF '"Turn on cloud memory for local sessions?" dialog is in pane term_new' \
    && printf '%s\n' "$out" | grep -q 'Choose "Not now" in that pane, then dispatch again with --terminal term_new$'; then
  ok "late-dialog: named with the by-hand step"
else report late-dialog; fi

# The title is spelled once in dispatch; every reader goes through the variable.
if [ "$(grep -o 'Turn on cloud memory for local sessions' "$DISPATCH" | grep -c .)" = 1 ]; then ok "title-once: one literal"
else fail "title-once: the title literal is not spelled exactly once"; fi

# Each row bites: undo one behavior in a copy, rerun this file on it, expect that row to fail.
mutant() { # row sed-expression
  [ -z "${MUTANT:-}" ] || return 0
  sed "$2" "$DISPATCH" > "$T/mutant"
  if cmp -s "$T/mutant" "$DISPATCH"; then fail "mutant for '$1' did not change the source"; return; fi
  if MUTANT=1 DISPATCH="$T/mutant" bash "$S/test-dispatch-cloud-memory-dialog.sh" 2>&1 | grep -q "FAIL: $1"; then
    ok "mutant bites: $1"
  else fail "mutant survived: $1"; fi
}
mutant created-pane 's/report_hooks_need_review "claude start screen/: "/'
mutant prepared-prompt 's/^  \[ -n "\${CLOUD_MEMORY_TITLE:-}" \] || return 1$/  return 0/'
mutant retry-after-not-now 's/ -e "\$PREPARED_PROMPT_MARKERS" -e "\$PREPARED_UNICODE_PROMPT_MARKERS" || return 1/ || return 1/'
mutant late-dialog 's/elif pane_shows_cloud_memory_dialog "\$pane"; then/elif false; then/'
mutant reused-pane 's/ || { \[ "\$PARENT_ARG_SET" = 1 \] \&\& \[ -n "\$CARD" \]; }//'
mutant tall-dialog 's/printf .%s\\n. "\$1" | sed -E "\$strip"/printf "%s\\n" "\$tail_text" | sed -E "\$strip"/'
mutant double-box 's/║|//g'
mutant ansi-title 's|\[A-Za-z\]//g;s/^(|[A-Za-z]/X/g;s/^(|'
mutant working-tail 's/-e "\$WORKING_MARKERS" -e "\$PREPARED_PROMPT_MARKERS"/-e "\$PREPARED_PROMPT_MARKERS"/'
mutant echoed-spec 's/^  ! printf .%s\\n. "\$echoed" | grep -Fxq -- "\$CLOUD_MEMORY_TITLE"$/  true/'
mutant limit-over-title 's/elif printf .%s\\n. "\$state" | grep -Eiq "\$LIMIT_MARKERS"; then/elif false; then/'
mutant approval-over-title 's/elif \[ -n "\$approval_re" \] \&\& printf/elif false \&\& printf/'
mutant late-dialog-read-fails 's/\&\& pane_shows_cloud_memory_dialog "\$POST_PANE"; then/\&\& orca terminal read --terminal "\$TERMINAL" --limit 40 2>\/dev\/null | grep -Fq "\$CLOUD_MEMORY_TITLE"; then/'
mutant title-once '$s/$/\
# Turn on cloud memory for local sessions/'
mutant unboxed-menu 's/sed -E "\$strip" | grep -Fxq -- "\$CLOUD_MEMORY_TITLE" || return 1/grep -Fq -- "│ \$CLOUD_MEMORY_TITLE" || return 1/'
mutant card-choice 's/CARD_RETRY=" --card \$CARD"/CARD_RETRY=""/'
mutant no-card-choice 's/CARD_RETRY=" --no-card .*"$/CARD_RETRY=""/'
mutant read-failure-warning '/echo "⚠ cloud-memory dialog check could not run/s/echo/: /'

[ "$F" -eq 0 ]&& echo "test-dispatch-cloud-memory-dialog: OK" || { echo "test-dispatch-cloud-memory-dialog: FAILED" >&2; exit 1; }
