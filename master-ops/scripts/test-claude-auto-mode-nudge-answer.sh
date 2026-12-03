#!/usr/bin/env bash
# The auto-mode question handler must send no key but Esc, send it only after two reads in a
# row show the whole question, report "not shown" only after two reads in a row show claude's
# input prompt, fail when the question survives Esc, and judge only from a rendered screen it
# could read. A fake orca on PATH replays screens measured on 2026-12-03 (claude 2.1.335); the
# key-hint rows of the hint and hint-exit cases are strings read from that binary, not captures.
set -u
S="$(cd "$(dirname "$0")" && pwd)/claude-auto-mode-nudge-answer"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; FAILED=0
fail() { echo "  FAIL: $*"; FAILED=1; }; ok() { echo "  ok:   $*"; }
cat > "$T/orca" <<'FAKE'
#!/usr/bin/env bash
# scenario in $SCN; call log in $LOG; dialog state, Esc count, pending stale frame, read count in $ST.*
echo "$*" >> "$LOG"
dlg=$(cat "$ST.dlg" 2>/dev/null || echo open)
banner() { printf '%s\n' ' ▐▛███▛█   Claude Code v2.1.335' '▝▜██████▀  Opus · API Usage Billing' ' ▝▝   ▝▝   ~/work' '────────'; }
prompt() { printf '%s\n' '────────' '❯' '────────' '  ⏵⏵ bypass permissions on (shift+tab to cycle)'; }
shell_line() { printf '%s\n' '~/work main' '❯ cd ~/work && claude'; }
question() {
  case "$SCN" in
    nbsp) printf '\xc2\xa0\xc2\xa0%s\n' 'Make auto mode your default permission mode?';;
    hint) printf '%s\n' '  Make auto mode your default permission mode?' '  Auto mode lets Claude handle permission prompts automatically.' \
      '  ❯ Yes, set auto mode as my default permission mode' '    No, keep bypass permissions' '' '  Enter to confirm · Esc to cancel'; return;;
    hint-exit) printf '%s\n' '  Make auto mode your default permission mode?' '  ❯ Yes, set auto mode as my default permission mode' \
      '    No, keep bypass permissions' '' '  Press Ctrl-C again to exit'; return;;
    wrapped) printf '%s\n' '  Make auto mode your default' '  permission mode?';;
    narrow) printf '%s\n' ' Make auto mode your default' ' permission mode?' ' Auto mode lets Claude handle' ' permission prompts' ' automatically.' \
      ' ❯ Yes, set auto mode as my' '   default permission mode' '   No, keep bypass' '   permissions'; return;;
    *) printf '%s\n' '  Make auto mode your default permission mode?';;
  esac
  printf '%s\n' '  Auto mode lets Claude handle permission prompts automatically. Claude checks each tool call for risky actions and prompt injection before executing.' \
    '  ❯ Yes, set auto mode as my default permission mode' '    No, keep bypass permissions'
}
screen() { banner; if [ "$dlg" = open ]; then question; else prompt; fi; }
emit() {
  python3 -I -c 'import json, sys
print(json.dumps({"ok": True, "result": {"terminal": {"handle": "term_x", "status": "running",
  "source": sys.argv[1], "tail": sys.stdin.read().split("\n")[:-1]}}}))' "$1"
}
case "$1 $2" in
  "terminal read")
    reads=$(( $(cat "$ST.reads" 2>/dev/null || echo 0) + 1 )); echo "$reads" > "$ST.reads"
    case " $* " in *" --screen "*) ;; *)
      { banner; question; } | emit stream; exit 0;;
    esac
    if [ -f "$ST.stale" ]; then rm -f "$ST.stale"; { banner; question; } | emit screen; exit 0; fi
    case "$SCN" in
      unreachable) ;;
      ready|stale) { banner; prompt; } | emit screen;;
      other-screen) printf '%s\n' '  New MCP server found in this project: example' '  ❯ Continue without using this MCP server' | emit screen;;
      mentioned) { banner; printf '%s\n' '⏺ The question "Make auto mode your default permission mode?" no longer appears.'; prompt; } | emit screen;;
      unavailable) printf '' | emit screen-unavailable;;
      blank) printf '\n\n\n' | emit screen;;
      late-ready) if [ "$reads" -le 5 ]; then printf '' | emit screen-unavailable; else { banner; prompt; } | emit screen; fi;;
      slow-start) if [ "$reads" -le 12 ]; then shell_line | emit screen; else screen | emit screen; fi;;
      partial) { banner; printf '%s\n' '  Make auto mode your default permission mode?'; } | emit screen;;
      partial-first) if [ "$reads" = 1 ]; then { banner; printf '%s\n' '  Make auto mode your default permission mode?'; } | emit screen; else screen | emit screen; fi;;
      plan-exit) { banner; printf '%s\n' ' Claude has written up a plan and is ready to execute. Would you like to proceed?' \
        '   1. Yes, and bypass permissions' '   2. Yes, manually approve edits' ' ❯ 3. No, keep planning'; } | emit screen;;
      effort-quoted) { banner; printf '%s\n' '⏺ The question "Make auto mode your default permission mode?" no longer appears.' \
        ' Switch your default effort to high?' '   Yes, use high effort by default' ' ❯ No, keep medium'; } | emit screen;;
      quoted-above-effort) { banner; printf '%s\n' 'Make auto mode your default permission mode?' 'Yes, set auto mode as my default permission mode' \
        ' Switch your default effort to high?' '   Yes, use high effort by default' ' ❯ No, keep medium'; } | emit screen;;
      quoted-above-dialog) { banner; question; printf '%s\n' ' Exit and discard this session?' ' ❯ Continue' '   Exit'; } | emit screen;;
      relaunch) { banner; prompt; shell_line; } | emit screen;;
      relaunch-percent) { banner; prompt; printf '%s\n' '' 'Resume this session with:' 'claude --resume abc' 'user@host work % claude'; } | emit screen;;
      statusline) { banner; printf '%s\n' '────────' '❯' '────────' '  [model] ##--- 19% | session:1h2m' '  cache 1h left' '  ⏵⏵ bypass permissions on · 1 shell'; } | emit screen;;
      question-then-shell) { banner; question; printf '%s\n' 'user@host work % claude'; } | emit screen;;
      question-then-hint) { banner; question; printf '%s\n' '  Press Enter to continue'; } | emit screen;;
      options-only) printf '%s\n' '  ❯ Yes, set auto mode as my default permission mode' '    No, keep bypass permissions' | emit screen;;
      post-esc-blank) if [ "$dlg" = open ]; then screen | emit screen; else printf '\n\n' | emit screen; fi;;
      post-esc-options) if [ "$dlg" = open ]; then screen | emit screen; else question | tail -n 2 | emit screen; fi;;
      *) screen | emit screen;;
    esac;;
  "terminal send")
    text=""; prev=""; for a in "$@"; do [ "$prev" = --text ] && text=$a; prev=$a; done
    [ "$text" = $'\x1b' ] || echo "$text" >> "$ST.badkeys"
    escs=$(( $(cat "$ST.escs" 2>/dev/null || echo 0) + 1 )); echo "$escs" > "$ST.escs"
    if [ "$SCN" = refused-send ] && [ "$escs" = 1 ]; then
      echo '{"ok":false,"error":{"code":"agent_prompt_blocked","data":{"orchestrationRequestId":"req_1"}}}'
      exit 0
    fi
    case "$SCN" in
      sticky) ;;
      refuse-first-esc) [ "$escs" -ge 2 ] && echo closed > "$ST.dlg";;
      stale-after-esc) echo closed > "$ST.dlg"; : > "$ST.stale";;
      *) echo closed > "$ST.dlg";;
    esac
    echo '{"ok":true}';;
esac
FAKE
chmod +x "$T/orca"

run() { : > "$T/log"; rm -f "$T"/st.*; SCN=$1 LOG="$T/log" ST="$T/st" ORCA_BIN="$T/orca" NUDGE_PAUSE_SECONDS=0 NUDGE_POLL_SECONDS=0 "${2:-$S}" term_x >"$T/out" 2>&1; }
sends() { grep -c 'terminal send' "$T/log"; }
reads() { grep -c 'terminal read' "$T/log"; }
plain_reads() { grep 'terminal read' "$T/log" | grep -vc -- '--screen'; }
no_key() { [ "$(sends)" -eq 0 ]; }
esc_only() { [ ! -s "$T/st.badkeys" ]; }
declined() { grep -q 'declined the auto-mode question with Esc' "$T/out"; }

run ready; rc=$?
[ $rc -eq 0 ] && grep -q 'not shown' "$T/out" && no_key && [ "$(reads)" -eq 2 ] && ok "input prompt on two reads: exit 0 after 2 reads, no key sent" || fail "ready: exit $rc, $(reads) reads, $(sends) sends: $(cat "$T/out")"

run slow-start; rc=$?
[ $rc -eq 0 ] && declined && ! grep -q 'not shown' "$T/out" && [ "$(sends)" -eq 1 ] && ok "claude drawn after twelve reads of the shell line: waited, then declined with one Esc" || fail "slow-start: exit $rc, $(sends) sends: $(cat "$T/out")"

run other-screen; rc=$?
[ $rc -eq 1 ] && no_key && [ "$(reads)" -eq 30 ] && grep -q 'nothing sent' "$T/out" && ok "readable screen without the question or a prompt: exit 1 after 30 reads, no key sent" || fail "other-screen: exit $rc, $(reads) reads, $(sends) sends: $(head -2 "$T/out")"

run mentioned; rc=$?
[ $rc -eq 0 ] && grep -q 'not shown' "$T/out" && no_key && ok "title quoted in agent output above the prompt: exit 0, no key sent" || fail "mentioned: exit $rc, $(sends) sends: $(cat "$T/out")"

run stale; rc=$?
[ $rc -eq 0 ] && no_key && [ "$(plain_reads)" -eq 0 ] && ok "retained output holds the dialog, screen shows the prompt: reads the screen only, exit 0, no key sent" || fail "stale: exit $rc, $(plain_reads) non-screen reads, $(sends) sends: $(cat "$T/out")"

for scn in unavailable blank unreachable partial; do
  run $scn; rc=$?
  [ $rc -eq 1 ] && no_key && ok "$scn screen: exit 1, no key sent" || fail "$scn: exit $rc, $(sends) sends: $(head -3 "$T/out")"
done

run late-ready; rc=$?
[ $rc -eq 0 ] && no_key && [ "$(reads)" -eq 7 ] && grep -q 'not shown' "$T/out" && ok "five unreadable screens, then the prompt twice: exit 0 after 7 reads" || fail "late-ready: exit $rc, $(reads) reads: $(head -2 "$T/out")"

for scn in plan-exit effort-quoted options-only quoted-above-effort quoted-above-dialog; do
  run $scn; rc=$?
  [ $rc -eq 1 ] && no_key && ok "$scn: another dialog at the bottom of the screen, whatever is quoted above it: exit 1, no key sent" || fail "$scn: exit $rc, $(sends) sends: $(head -3 "$T/out")"
done

for scn in normal partial-first nbsp wrapped narrow hint hint-exit; do
  run $scn; rc=$?
  [ $rc -eq 0 ] && declined && [ "$(sends)" -eq 1 ] && esc_only && ok "$scn: declined with one Esc and no other key" || fail "$scn: exit $rc, $(sends) sends: $(cat "$T/out")"
done

for scn in relaunch relaunch-percent question-then-shell question-then-hint; do
  run $scn; rc=$?
  [ $rc -eq 1 ] && no_key && ok "$scn: a shell line or other text below an old frame is neither the prompt nor the question, exit 1" || fail "$scn: exit $rc, $(sends) sends: $(head -2 "$T/out")"
done

run statusline; rc=$?
[ $rc -eq 0 ] && no_key && grep -q 'not shown' "$T/out" && ok "status-line rows between the input box and the footer: exit 0, no key sent" || fail "statusline: exit $rc: $(head -2 "$T/out")"

run refused-send; rc=$?
[ $rc -eq 0 ] && declined && [ "$(sends)" -eq 2 ] && [ "$(grep -c -- '--retry-request req_1' "$T/log")" -eq 1 ] && esc_only \
  && ok "Esc refused by orca: resent once with --retry-request, declined" || fail "refused-send: exit $rc, $(sends) sends: $(cat "$T/out")"

run refuse-first-esc; rc=$?
[ $rc -eq 0 ] && declined && [ "$(sends)" -eq 2 ] && esc_only && ok "first Esc ignored: question read twice more, Esc sent again, declined" || fail "refuse-first-esc: exit $rc, $(sends) sends: $(cat "$T/out")"

run stale-after-esc; rc=$?
[ $rc -eq 0 ] && declined && [ "$(sends)" -eq 1 ] && ok "one stale frame of the question after Esc: no second Esc" || fail "stale-after-esc: exit $rc, $(sends) sends: $(cat "$T/out")"

run sticky; rc=$?
[ $rc -eq 1 ] && [ "$(sends)" -eq 3 ] && esc_only && grep -q 'stayed open after 3 Esc' "$T/out" && ok "question survives Esc: three Esc, then exit 1, named" || fail "sticky: exit $rc, $(sends) sends: $(head -3 "$T/out")"

for scn in post-esc-blank post-esc-options; do
  run $scn; rc=$?
  [ $rc -eq 1 ] && [ "$(sends)" -eq 1 ] && ok "$scn: not counted as declined, exit 1" || fail "$scn: exit $rc, $(sends) sends: $(head -3 "$T/out")"
done

mutant() { sed "$1" "$S" > "$T/mutant"; chmod +x "$T/mutant"; if cmp -s "$S" "$T/mutant"; then echo "FAIL: mutant not generated: $1" >&2; exit 1; fi; }

mutant 's/case "\$STATE" in ready|question) \[ "\$STATE" = "\$prev" \] && return 0;; esac/case "$STATE" in ready|question|other) [ "$STATE" = "$prev" ] \&\& return 0;; esac/; s/^\[ "\$STATE" = ready \] && { echo "auto-mode-nudge: not shown"/[ "$STATE" != question ] \&\& { echo "auto-mode-nudge: not shown"/'
run slow-start "$T/mutant"
grep -q 'not shown' "$T/out" && ok "failability: taking a screen without the prompt as 'no question' reports 'not shown' before claude draws" || fail "failability: absent-settles mutant did not report 'not shown': $(head -2 "$T/out")"

mutant 's/\[ "\$STATE" = "\$prev" \] && return 0/return 0/'
run stale-after-esc "$T/mutant"
[ "$(sends)" -ge 2 ] && ok "failability: acting on one read sends a second Esc on a stale frame" || fail "failability: single-read mutant sent $(sends) Esc"

mutant 's/No,keep\[A-Za-z\]{1,30}/No,keep[^❯]{1,80}/'
run question-then-shell "$T/mutant"
[ "$(sends)" -ge 1 ] && ok "failability: a loose tail after 'No, keep' takes a shell line for part of the option and sends Esc" || fail "failability: loose-tail mutant sent no key"

mutant 's/question.fullmatch(/question.search(/'
run quoted-above-dialog "$T/mutant"
[ "$(sends)" -ge 1 ] && ok "failability: matching the question anywhere instead of to the bottom of the screen sends Esc to the dialog below it" || fail "failability: search mutant sent no key"

mutant 's/max(inputs\[-1\] + 2, len(rows) - 2)/inputs[-1] + 2/'
run relaunch-percent "$T/mutant"; rc=$?
[ $rc -eq 0 ] && ok "failability: a footer anywhere below the input row reports 'not shown' on a shell line below an old frame" || fail "failability: footer-anywhere mutant exit $rc"

mutant 's/ --screen / /'
run stale "$T/mutant"; rc=$?
[ $rc -ne 0 ] && ok "failability: without --screen the read is not a rendered screen and is refused" || fail "failability: no-screen mutant exit $rc"

[ $FAILED -eq 0 ] && echo "test-claude-auto-mode-nudge-answer: OK" || { echo "test-claude-auto-mode-nudge-answer: FAILED"; exit 1; }
