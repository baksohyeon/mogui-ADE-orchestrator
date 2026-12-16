#!/usr/bin/env bash
# worker-pane-sweep must read the shared approval markers and classify a pane sitting on the codex
# hook-trust modal as `approval`# with exit 1, and must leave an idle pane at `idle` with exit 0. The sweep reads panes through
# bare `orca`, so a fake orca on PATH feeds it one pane whose frame is $SWEEP_FRAME.
set -u
SWEEP="$(cd "$(dirname "$0")" && pwd)/worker-pane-sweep"; FAILED=0
fail() { echo "  FAIL: $*"; FAILED=1; }; ok() { echo "  ok:   $*"; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cat > "$T/orca" <<'FAKE'
#!/usr/bin/env bash
case "$1 $2" in
  "terminal list") echo "term_00000000-0000-0000-0000-000000000001  fake worker pane";;
  "terminal read") printf '%s\n' "$SWEEP_FRAME";;
esac
FAKE
chmod +x "$T/orca"

grep -Fq 'approval-prompt-markers.txt' "$SWEEP" && ok "sweep reads the shared marker file" || fail "sweep does not reference approval-prompt-markers.txt"
# No marker from the file may appear in the sweep's own text, in any quoting: that is an inline copy.
MARKERS="$(dirname "$SWEEP")/approval-prompt-markers.txt"
inline=0; while IFS= read -r m; do grep -qiE -- "$m" "$SWEEP" && { fail "sweep carries marker inline: $m"; inline=1; }; done < <(grep -vE '^[[:space:]]*(#|$)' "$MARKERS")
[ "$inline" -eq 0 ] && ok "sweep carries no inline marker list"
frame_printf_count=$(grep -cF 'printf '\''%s\n'\'' "$frame"' "$SWEEP")
[ "$frame_printf_count" -eq 1 ] && ok "sweep captures frame lines once" || fail "sweep repeats frame-line capture $frame_printf_count times"
lower_tr_count=$(grep -cF "tr '[:upper:]' '[:lower:]'" "$SWEEP")
[ "$lower_tr_count" -eq 1 ] && ok "sweep lowercases the foreground once" || fail "sweep repeats lower-casing $lower_tr_count times"

run() { env -u ORCA_TERMINAL_HANDLE SWEEP_FRAME="$1" PATH="$T:$PATH" "$SWEEP" 2>&1; }
expect() { # label frame verdict exit
  out=$(run "$2"); rc=$?
  line=$(printf '%s\n' "$out" | grep -E "^[A-Za-z]+ +$3 " || true)
  [ -n "$line" ] && [ "$rc" -eq "$4" ] && ok "$1: verdict $3, exit $rc" || fail "$1: expected $3/exit $4, got exit $rc: $(printf '%s' "$out" | head -3 | tr '\n' '|')"
}

# Verbatim pane preview of the codex 0.154.0 modal, 2026-09-15.
MODAL='Hooks need review
6 hooks are new or changed.
Hooks can run outside the sandbox after you trust them.
1. Review hooks
2. Trust all and continue
3. Continue without trusting
Press enter to confirm or esc to go back'
expect "codex hook-trust modal" "$MODAL" approval 1
expect "proceed question" 'Do you want to proceed?' approval 1
# An approval verdict's own row is followed by the re-read check to run
# after answering (#286); scoped to the approval row and the line right
# after it, not a match anywhere in the output. The idle case checks the
# same row's own line stays clear of it.
out=$(run "$MODAL")
printf '%s\n' "$out" | grep -A1 -E '^[A-Za-z]+ +approval ' | grep -qF 'orca terminal read --terminal' && ok "approval row names the re-read check" || fail "approval row does not name the re-read check"
out=$(run '❯ ')
printf '%s\n' "$out" | grep -A1 -E '^[A-Za-z]+ +idle ' | grep -qF 'orca terminal read --terminal' && fail "idle row should not carry the approval re-read check" || ok "idle row carries no re-read check"
# Each new marker alone, so removing any one of them fails here and not only in the modal sample.
expect "marker alone: hooks need review" 'Hooks need review' approval 1
expect "marker alone: trust all and continue" 'Trust all and continue' approval 1
expect "marker alone: press enter to confirm" 'Press enter to confirm' approval 1
# The sweep lowercases the pane; the pattern must still match if a marker is written with capitals.
cp "$MARKERS" "$T/markers.bak"
printf 'Capitalised Test Marker\n' >> "$MARKERS"
expect "capitalised marker in the file" 'capitalised test marker' approval 1
cp "$T/markers.bak" "$MARKERS"
# Stale scrollback: the modal text is still visible above the fold, but the pane has already
# moved on to a bare shell prompt. The foreground is the prompt, not the resolved modal above it.
expect "stale modal above an idle prompt" "$MODAL
❯ " idle 0
# The shell/idle fallback must also classify from the foreground, not the whole chunk: a
# shell-prompt-shaped line in scrollback (here, between the resolved modal and the live prompt)
# must not make an idle pane read as a shell pane that lost its agent.
expect "stale modal, then a shell-prompt-shaped scrollback line, then an idle prompt" "$MODAL
➜ old-worktree (main)
❯ " idle 0
expect "idle prompt" '❯ ' idle 0
CODEX_FINISHED_FRAME='• Round-two worker finished, tested, committed, and pushed.
  Worked for 1h 27m 24s • 4:49 PM
› Ask Codex to do anything
  GPT-5.6-Luna xhigh · ~/repo/.orca/worktrees/guard-refuse-only-pass · You are working inside Orca, a multi-agent IDE.
  You are a dispatched worker.
  ← for agents · ? for shortcuts                                                                                           ⚠ 37 warnings · f2 to view'
expect "finished Codex pane with status line containing working (#441)" "$CODEX_FINISHED_FRAME" idle 0
expect "stale live row above a bulleted Baked summary" '⏺ finished the report
  · Sautéing… (45s · ↓ 1.2k tokens)
  • Baked for 7s
❯ ' idle 0
expect "stale live row above a bulleted Cooked summary" '⏺ finished the report
  · Sautéing… (45s · ↓ 1.2k tokens)
  • Cooked for 12s
❯ ' idle 0
CODEX_LIVE_FRAME='• Working (13m 48s • esc to interrupt)
  └ Tip: Type / to open the command popup; Tab autocompletes slash commands.
› Ask Codex to do anything
  GPT-5.6-Luna xhigh · ~/repo/.orca/worktrees/search-eval-v2-s0 · You are working inside Orca, a multi-agent IDE. You
  are a dispatched worker.
  ← for agents · ? for shortcuts                                                                                           ⚠ 37 warnings · f2 to view'
expect "live Codex pane with status line and tip (#441)" "$CODEX_LIVE_FRAME" working 0
CODEX_LIVE_SPINNER_FRAME='• Working (13m 48s)
  └ Tip: Type / to open the command popup; Tab autocompletes slash commands.
› Ask Codex to do anything
  GPT-5.6-Luna xhigh · You are working inside Orca, a multi-agent IDE.'
expect "live Codex spinner behind a tip without esc marker (#441)" "$CODEX_LIVE_SPINNER_FRAME" working 0
expect "idle prompt under a status line that says always-approve bypass permissions" 'always-approve bypass permissions
❯ ' idle 0

# Verbatim pane preview quoted in issue #321, 2026-11-16: a mid-turn Claude Code worker whose
# live status line (a verb, an ellipsis, a parenthesized elapsed time) sits above an
# always-rendered, empty input line. Working, even though the line right above the empty prompt
# is not one of the esc/thinking/churn words.
CLAUDE_STATUS_PANE='⏺ Bounded poll of PR checks after the malformed-entry fix push · 12s
  ⎿  $ i=0 ... sleep 20 ... (12s)
     (ctrl+b to run in background)
· Sautéing… (1h 15m 48s · ↓ 182.4k tokens)
❯'
expect "mid-turn Claude status line above an empty prompt (#321)" "$CLAUDE_STATUS_PANE" working 0
# One box-drawing separator line between the status line and the empty input is the shape a
# bordered pane actually renders (measured live, 2026-11-16); skip over it to the status line.
expect "mid-turn Claude status line above a border line above an empty prompt" '· Sautéing… (45s · ↓ 1.2k tokens)
──────
❯ ' working 0
# Pane preview measured live by the coordinator, 2026-11-16, PR #322 round 2, with the "Crafting"
# verb: a "⎿ Tip: ..." continuation line sits between the status line and the separator above the
# empty prompt. a311f95 (round 1's fix) only checked the single line directly above the prompt,
# so it found this continuation line instead of the status line and misread the pane as idle;
# walking upward past separator and "⎿" lines to the first other line fixes it. "Percolating" and
# "Whatchamacalliting" are synthetic substitutions of the same shape, confirming the fix matches
# the status-line's form rather than this one verb.
for verb in Crafting Percolating Whatchamacalliting; do
  expect "live mid-turn pane, '$verb', behind a tip continuation line (#322 round 2)" "     (ctrl+b to run in background)
✳ ${verb}… (29m 40s · ↓ 65.6k tokens)
  ⎿  Tip: Did you know you can drag and drop image files into your terminal?
───
❯
───
  Sonnet 5 │ selfcheck-required-infra █████░░░░░ 58%
  ⏵⏵ bypass permissions on (shift+tab to cycle) · PR #319" working 0
done
expect "live mid-turn pane behind a wrapped tip continuation row (#325)" '✳ Crafting… (29m 40s · ↓ 65.6k tokens)
  ⎿ Tip: Did you know you can drag and drop image files into your terminal?
     wrapped continuation row
───
❯' working 0
expect "live mid-turn pane behind a blank row (#325)" '✳ Crafting… (29m 40s · ↓ 65.6k tokens)

───
❯' working 0
# The upward walk keeps the nearest indented row. An older indented row that quotes the live
# status shape is scrollback and must not outrank the row next to the prompt.
expect "older indented status-shaped row behind a finished-turn summary stays idle (#460)" '⏺ finished the report
  · Sautéing… (45s · ↓ 1.2k tokens)
  ✻ Baked for 7s
❯ ' idle 0
expect "finished Claude summary with an arbitrary verb stays idle" '⏺ finished the report
  ✳ Sautéing… (45s · ↓ 1.2k tokens)
  ✻ Cogitated for 30s · done 11:21 AM
❯ ' idle 0
# Plain indented rows between a live status row and the prompt must not hide the live status.
expect "indented live status behind two plain indented rows reads working (#458)" '  ✳ Crafting… (29m 40s · ↓ 65.6k tokens)
  queued row one
  queued row two
───
❯' working 0
# Template #458 sweep items. Each row below fails against the sweep before its fix.
# Frame top: every non-blank row above the ready prompt is indented, so the live status row is the
# first row of the 25-row frame and has no unindented row above it to stop the upward walk.
expect "indented live status at the frame top above an empty prompt (#458)" '  ✳ Crafting… (29m 40s · ↓ 65.6k tokens)
───
❯' working 0
# A live status with no visible prompt row at all (input hidden mid-turn).
expect "live Thinking status with no visible prompt (#458)" 'Thinking… (29m 40s · ↓ 65.6k tokens)' working 0
expect "live Thinking status with no prompt, after output rows (#458)" '⏺ Reading the contract
  ⎿  done
Thinking… (29m 40s · ↓ 65.6k tokens)' working 0
# A prepared Codex prompt that the TUI indents is still a ready prompt.
expect "indented prepared Codex prompt (#458)" '  › Ask Codex to do anything' idle 0
expect "indented live Codex turn above an indented prepared prompt (#458)" '• Working (4s)
  › Ask Codex to do anything' working 0
# The default POSIX locale reads a bracket expression byte by byte, so a multibyte member such as
# the Codex bullet never matched as one character there.
LC_ALL=C expect "live Codex turn without the esc marker under the POSIX locale (#458)" '• Working (4s)
› ' working 0
LC_ALL=C expect "Claude status line behind a box-drawing separator under the POSIX locale (#458)" '· Sautéing… (45s · ↓ 1.2k tokens)
──────
❯ ' working 0
# A past-tense summary at the frame top stays idle: the new frame-top rule must not turn finished
# turns into working ones.
expect "indented finished summary at the frame top above an empty prompt (#458)" '  ✻ Baked for 7s
───
❯' idle 0
# A queued duration is ordinary continuation text, not a complete finished summary. The live
# status above it must remain visible so a finished-summary regression cannot hide active work.
expect "queued duration text is not a finished summary (#458)" '  ✳ Crafting… (29m 40s · ↓ 65.6k tokens)
  wait for 5m
❯' working 0
# The live Codex marker remains a working signal while prompt prose stays inert.
expect "live Codex turn with esc marker" '• Working (4s · esc to interrupt)
› ' working 0
# A finished turn overwrites the same screen row with a past-tense summary. This fixture keeps
# the parenthesized, middle-dot form the status line uses but drops the ellipsis, so it pins the
# ellipsis itself as load-bearing: a status_line_re that dropped `…` would still match this line
# and misread it as working.
expect "finished Claude turn, no ellipsis, parens-and-middle-dot shape only" '⏺ I re-ran the tests from the extracted head.
· Sautéed (7s · ↓ 182.4k tokens)
❯ ' idle 0
# Stale scrollback: the status-line shape is still visible several lines up, but the pane has
# moved well past it to a genuinely idle prompt. Same guard as the stale-modal case above, for
# the new shape: far enough back, it must not pin the pane to working forever.
expect "status-line shape far above a genuinely idle prompt" '· Sautéing… (45s · ↓ 1.2k tokens)
one
two
three
four
five
six
❯ ' idle 0
# Adversarial case a reviewer bot raised: a finished worker's own reply quotes the status-line
# shape, directly followed by its real, genuine finished-turn summary and an empty prompt. The
# quote and the real summary cannot both be live-rendered (they would share one screen row), so
# only the line directly above the prompt counts; the quote one line further up must not.
expect "quoted status-line shape immediately above a real finished-turn line and an empty prompt" '⏺ Example from the bug report:
  · Sautéing… (45s · ↓ 1.2k tokens)
✻ Baked for 7s
❯' idle 0

# Failability: a copy that classifies from the whole captured chunk again, instead of the
# foreground past the last prompt line, must flip the stale-scrollback case back to approval.
MUTANT="$T/worker-pane-sweep-mutant"
python3 - "$SWEEP" > "$MUTANT" <<'PY'
import sys
s = open(sys.argv[1]).read()
s = s.replace('printf \'%s\' "$foreground" | tr', 'printf \'%s\' "$frame" | tr', 1)
sys.stdout.write(s)
PY
chmod +x "$MUTANT"
cp "$MARKERS" "$T/approval-prompt-markers.txt"
if [ ! -f "$MUTANT" ] || cmp -s "$SWEEP" "$MUTANT"; then
  fail "failability: mutant not generated"
else
  SWEEP="$MUTANT" expect "failability: whole-chunk grep on stale scrollback" "$MODAL
❯ " approval 1
fi

# Failability: the shell/idle fallback must also read from the foreground. A copy that reverts
# only the fallback back to the whole chunk must misread the scrollback shell-prompt-shaped line
# as the pane's own state and report shell instead of idle.
FALLBACK_MUTANT="$T/worker-pane-sweep-fallback-mutant"
python3 - "$SWEEP" > "$FALLBACK_MUTANT" <<'PY'
import sys
s = open(sys.argv[1]).read()
old = '''  if [ "$verdict" = unknown ]; then
    if printf '%s' "$foreground" | grep -qE '^[[:space:]]*➜|\\$ $'; then verdict=shell
    elif printf '%s' "$foreground" | grep -qE '❯[[:space:]]*$|^[[:space:]]*›( |$)'; then verdict=idle
    fi
  fi'''
new = old.replace('"$foreground"', '"$frame"')
assert old in s, "fallback block not found"
assert new != old
s = s.replace(old, new, 1)
sys.stdout.write(s)
PY
chmod +x "$FALLBACK_MUTANT"
if [ ! -f "$FALLBACK_MUTANT" ] || cmp -s "$SWEEP" "$FALLBACK_MUTANT"; then
  fail "failability: fallback mutant not generated"
else
  SWEEP="$FALLBACK_MUTANT" expect "failability: whole-chunk fallback on scrollback shell-prompt line" "$MODAL
➜ old-worktree (main)
❯ " shell 0
fi

# --json (BUG-10): three panes, one blocked on approval. The text rows cut every handle to 18
# characters and the whole sweep exits 1, which a caller reads as "nothing measured". --json lists
# each pane with its full handle, verdict, worktree and title, plus the same exit status.
MULTI="$T/multi"; mkdir -p "$MULTI"
HA=term_aaaaaaaa-0000-4000-8000-000000000001; HB=term_bbbbbbbb-0000-4000-8000-000000000002; HC=term_cccccccc-0000-4000-8000-000000000003
printf '%s\n' '❯ ' > "$MULTI/$HA.frame"
printf '%s\n' 'Do you want to proceed?' > "$MULTI/$HB.frame"
printf '%s\n' "$CODEX_LIVE_FRAME" > "$MULTI/$HC.frame"
printf '%s  %s\n' "$HA" "idle worker" "$HB" "blocked worker" "$HC" "busy worker" > "$MULTI/list.txt"
cat > "$MULTI/list.json" <<JSON
{"ok": true, "result": {"terminals": [
  {"handle": "$HA", "worktreePath": "/wt/alpha", "title": "idle worker"},
  {"handle": "$HB", "worktreePath": "/wt/beta", "title": "blocked worker"},
  {"handle": "$HC", "worktreePath": "/wt/gamma", "title": "busy worker"}]}}
JSON
cat > "$MULTI/orca" <<'FAKE'
#!/usr/bin/env bash
case "$1 $2 $3" in
  "terminal list --json") cat "$FIXDIR/list.json";;
  "terminal list ") cat "$FIXDIR/list.txt";;
  "terminal read --terminal") cat "$FIXDIR/$4.frame";;
esac
FAKE
chmod +x "$MULTI/orca"
multi() { local s="${SWEEP_UNDER_TEST:-$SWEEP}"; env -u ORCA_TERMINAL_HANDLE FIXDIR="$MULTI" PATH="$MULTI:$PATH" "$s" "$@"; }
GOLDEN_TEXT='ok     idle          term_aaaaaaaa-0000  idle worker
ACTION approval      term_bbbbbbbb-0000  blocked worker
ok     working       term_cccccccc-0000  busy worker
sweep: at least one pane needs a decision — read it before acting'
out=$(multi 2>/dev/null); rc=$?
[ "$out" = "$GOLDEN_TEXT" ] && [ "$rc" -eq 1 ] && ok "text output for the multi-pane fixture is unchanged, exit 1" || fail "text output changed or exit != 1 (exit $rc): $out"
json=$(multi --json 2>/dev/null); jrc=$?
jq_py() { python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); '"$1" <<<"$json"; }
[ "$(jq_py 'print(" ".join(p["handle"] for p in d["panes"]))' 2>/dev/null)" = "$HA $HB $HC" ] && ok "--json lists the full 41-character handles" || fail "--json handles wrong or not JSON: $json"
[ "$(jq_py 'print(" ".join(p["verdict"] for p in d["panes"]))' 2>/dev/null)" = "idle approval working" ] && ok "--json lists a verdict per pane, blocked pane included, others readable" || fail "--json verdicts wrong: $json"
[ "$(jq_py 'print(" ".join(p["worktree"] for p in d["panes"]))' 2>/dev/null)" = "/wt/alpha /wt/beta /wt/gamma" ] && ok "--json carries the worktree path" || fail "--json worktree wrong: $json"
[ "$(jq_py 'print(d["panes"][1]["title"])' 2>/dev/null)" = "blocked worker" ] && ok "--json carries the title" || fail "--json title wrong: $json"
[ "$(jq_py 'print(d["exit"])' 2>/dev/null)" = 1 ] && [ "$jrc" -eq 1 ] && ok "--json repeats the overall status: exit 1 with one blocked pane" || fail "--json exit field/status wrong (exit $jrc): $json"
[ "$(jq_py 'print(len(d["notes"]))' 2>/dev/null)" = 1 ] && ok "--json carries one note when a pane needs a decision" || fail "--json note count is not 1: $json"
printf '%s\n' '❯ ' > "$MULTI/$HB.frame"
json=$(multi --json 2>/dev/null); jrc=$?
[ "$jrc" -eq 0 ] && [ "$(jq_py 'print(d["exit"])' 2>/dev/null)" = 0 ] && ok "--json: all panes fine gives exit 0" || fail "--json clean sweep status wrong (exit $jrc): $json"
[ "$(jq_py 'print(len(d["notes"]))' 2>/dev/null)" = 0 ] && ok "--json: a clean sweep carries no notes" || fail "--json clean sweep has notes: $json"
printf '%s\n' 'Do you want to proceed?' > "$MULTI/$HB.frame"

# Failability: with the --json handling undone (the flag ignored, so the text rows print), the
# same rows fail. A copy that drops the flag check stands in for the change undone.
JSON_REVERT_MUTANT="$T/worker-pane-sweep-json-revert-mutant"
sed -e 's/^\[ "\${1:-}" = "--json" \] && json_mode=1$/json_mode=0/' "$SWEEP" > "$JSON_REVERT_MUTANT"; chmod +x "$JSON_REVERT_MUTANT"
if cmp -s "$SWEEP" "$JSON_REVERT_MUTANT"; then fail "failability: json-revert mutant not generated"; else
  mjson=$(SWEEP_UNDER_TEST="$JSON_REVERT_MUTANT" multi --json 2>/dev/null)
[ "$mjson" = "$GOLDEN_TEXT" ] && ok "failability: json-revert mutant prints the text rows, so the --json rows above fail" || fail "failability: json-revert mutant did not print the text rows: $mjson"
fi

# Codex's own advisory line ("Tip: When signed in with ChatGPT, use /usage to check your
# account usage and access available usage limit resets.") shares words with Codex's real
# limit-stop message. A working pane with no bare prompt row yet rendered carries that tip in the
# text the limit check matches against.
CODEX_TIP_FRAME='• Refining git diff merge strategies (25m 58s · esc to interrupt)
  └ Tip: When signed in with ChatGPT, use /usage to check your account usage and access available usage limit resets.'
expect "working Codex pane behind its own usage tip" "$CODEX_TIP_FRAME" working 0

# The tip's words must not hide a genuine limit message sitting alongside it.
CODEX_TIP_PLUS_REAL_LIMIT_FRAME='Tip: When signed in with ChatGPT, use /usage to check your account usage and access available usage limit resets.
You have hit your usage limit on this plan. It resets in 2h 15m.'
expect "genuine Codex limit message still classifies as limit next to the tip" "$CODEX_TIP_PLUS_REAL_LIMIT_FRAME" limit 1

# Failability (row 1): a copy with the tip-stripping change undone (the lower_no_tip line
# dropped, its if-condition back on plain $lower) misreads the working pane.
TIP_REVERT_MUTANT="$T/worker-pane-sweep-tip-revert-mutant"
sed -e '/^  lower_no_tip=/d' -e 's/"\$lower_no_tip"/"$lower"/' "$SWEEP" > "$TIP_REVERT_MUTANT"
chmod +x "$TIP_REVERT_MUTANT"
if [ ! -f "$TIP_REVERT_MUTANT" ] || cmp -s "$SWEEP" "$TIP_REVERT_MUTANT"; then
  fail "failability: tip-revert mutant not generated"
else
  out=$(SWEEP="$TIP_REVERT_MUTANT" run "$CODEX_TIP_FRAME")
  line=$(printf '%s\n' "$out" | grep -E '^[A-Za-z]+ +limit ' || true)
  [ -n "$line" ] && ok "failability: tip-revert mutant misreads the working pane: $line" || fail "failability: tip-revert mutant did not reproduce the bug: $(printf '%s' "$out" | head -1)"
fi

# Failability (row 2): a naive fix that disables the whole limit check whenever any "Tip:" line
# is present, instead of dropping only that line's text, loses a real limit message that sits next
# to a tip.
TIP_BLANKET_MUTANT="$T/worker-pane-sweep-tip-blanket-mutant"
sed -e 's/if printf '"'"'%s'"'"' "\$lower_no_tip" | grep -qE/if ! printf '"'"'%s'"'"' "$lower" | grep -qiE "tip:" \&\& printf '"'"'%s'"'"' "$lower" | grep -qE/' "$SWEEP" > "$TIP_BLANKET_MUTANT"
chmod +x "$TIP_BLANKET_MUTANT"
if [ ! -f "$TIP_BLANKET_MUTANT" ] || cmp -s "$SWEEP" "$TIP_BLANKET_MUTANT"; then
  fail "failability: tip-blanket mutant not generated"
else
  out=$(SWEEP="$TIP_BLANKET_MUTANT" run "$CODEX_TIP_PLUS_REAL_LIMIT_FRAME")
  line=$(printf '%s\n' "$out" | grep -E '^[A-Za-z]+ +limit ' || true)
  [ -z "$line" ] && ok "failability: tip-blanket mutant loses the real limit message: $(printf '%s' "$out" | head -1)" || fail "failability: tip-blanket mutant unexpectedly kept the limit verdict: $line"
fi

[ "$FAILED" -eq 0 ] && echo "worker-pane-sweep: all checks passed" || { echo "worker-pane-sweep: FAILED"; exit 1; }
