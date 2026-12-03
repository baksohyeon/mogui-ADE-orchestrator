#!/usr/bin/env bash
# The auto-mode question handler must send nothing when the question is absent, reach the
# "No, keep" line by arrow keys before any Enter, never send Enter while the cursor is on
# "Yes", fail when the question survives the answer, and judge only from a rendered screen
# it could read. A fake orca on PATH replays the screen measured on 2026-12-03 (claude
# 2.1.335); the cursor moves only when the fake accepts a key.
set -u
S="$(cd "$(dirname "$0")" && pwd)/claude-auto-mode-nudge-answer"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; FAILED=0
fail() { echo "  FAIL: $*"; FAILED=1; }; ok() { echo "  ok:   $*"; }
cat > "$T/orca" <<'FAKE'
#!/usr/bin/env bash
# scenario in $SCN; call log in $LOG; cursor and dialog state in $ST; read count in $ST.reads
echo "$*" >> "$LOG"
[ -f "$ST" ] || echo "0 open" > "$ST"
read -r cur dlg < "$ST"
yes='Yes, set auto mode as my default permission mode'
no='No, keep bypass permissions'
case "$SCN" in reversed) first=$no; second=$yes;; *) first=$yes; second=$no;; esac
banner() { printf '%s\n' ' ▐▛███▛█   Claude Code v2.1.335' '▝▜██████▀  Opus · API Usage Billing' ' ▝▝   ▝▝   ~/work' '────────'; }
prompt() { printf '%s\n' '❯' '────────' '  ⏵⏵ bypass permissions on (shift+tab to cycle)'; }
question() {
  case "$SCN" in
    nbsp) printf '\xc2\xa0\xc2\xa0%s\n' 'Make auto mode your default permission mode?';;
    wrapped) printf '%s\n' '  Make auto mode your default' '  permission mode?';;
    *) printf '%s\n' '  Make auto mode your default permission mode?';;
  esac
  printf '%s\n' \
    '  Auto mode lets Claude handle permission prompts automatically. Claude checks each tool call for risky actions and prompt injection before executing.'
  if [ "$cur" = 0 ]; then printf '  ❯ %s\n    %s\n' "$first" "$second"; else printf '    %s\n  ❯ %s\n' "$first" "$second"; fi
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
    case "$SCN" in
      unreachable) ;;
      ready|stale) { banner; prompt; } | emit screen;;
      other-screen) printf '%s\n' '  New MCP server found in this project: example' '  ❯ Continue without using this MCP server' | emit screen;;
      mentioned) { banner; printf '%s\n' '⏺ The question "Make auto mode your default permission mode?" no longer appears.'; prompt; } | emit screen;;
      unavailable) printf '' | emit screen-unavailable;;
      blank) printf '\n\n\n' | emit screen;;
      late-ready) if [ "$reads" -le 5 ]; then printf '' | emit screen-unavailable; else { banner; prompt; } | emit screen; fi;;
      partial) { banner; printf '%s\n' '  Make auto mode your default permission mode?'; } | emit screen;;
      partial-first) if [ "$reads" = 1 ]; then { banner; printf '%s\n' '  Make auto mode your default permission mode?'; } | emit screen; else screen | emit screen; fi;;
      post-enter-blank) if [ "$dlg" = open ]; then screen | emit screen; else printf '\n\n' | emit screen; fi;;
      post-enter-options) if [ "$dlg" = open ]; then screen | emit screen; else question | tail -n 2 | emit screen; fi;;
      *) screen | emit screen;;
    esac;;
  "terminal send")
    text=""; prev=""; for a in "$@"; do [ "$prev" = --text ] && text=$a; prev=$a; done
    case "$SCN:$text" in
      refuse-down:$'\x1b[B') echo '{"ok":true}';;
      *:$'\x1b[B') echo "1 $dlg" > "$ST"; echo '{"ok":true}';;
      *:$'\x1b[A') echo "0 $dlg" > "$ST"; echo '{"ok":true}';;
      sticky:$'\r') echo '{"ok":true}';;
      *:$'\r')
        if [ "$SCN" = normal ] && [ "$cur" = 0 ]; then echo "$cur chose-yes" > "$ST"; else echo "$cur closed" > "$ST"; fi
        echo '{"ok":true}';;
    esac;;
esac
FAKE
chmod +x "$T/orca"

run() { : > "$T/log"; rm -f "$T/st" "$T/st.reads"; SCN=$1 LOG="$T/log" ST="$T/st" ORCA_BIN="$T/orca" NUDGE_PAUSE_SECONDS=0 NUDGE_POLL_SECONDS=0 "${2:-$S}" term_x >"$T/out" 2>&1; }
sends() { grep -c 'terminal send' "$T/log"; }
enters() { grep -c -- $'--text \r' "$T/log"; }
reads() { grep -c 'terminal read' "$T/log"; }
plain_reads() { grep 'terminal read' "$T/log" | grep -vc -- '--screen'; }
no_key() { [ "$(sends)" -eq 0 ]; }

run ready; rc=$?
[ $rc -eq 0 ] && grep -q 'not shown' "$T/out" && no_key && [ "$(reads)" -eq 2 ] && ok "input prompt on two reads: exit 0 after 2 reads, no key sent" || fail "ready: exit $rc, $(reads) reads, $(sends) sends: $(cat "$T/out")"

run other-screen; rc=$?
[ $rc -eq 0 ] && grep -q 'not shown' "$T/out" && no_key && [ "$(reads)" -eq 6 ] && ok "readable screen without the question or a prompt: exit 0 after the full 6-read window" || fail "other-screen: exit $rc, $(reads) reads: $(cat "$T/out")"

run mentioned; rc=$?
[ $rc -eq 0 ] && grep -q 'not shown' "$T/out" && no_key && ok "title quoted in agent output above the prompt: exit 0, no key sent" || fail "mentioned: exit $rc, $(sends) sends: $(cat "$T/out")"

run stale; rc=$?
[ $rc -eq 0 ] && no_key && [ "$(plain_reads)" -eq 0 ] && ok "retained output holds the dialog, screen shows the prompt: reads the screen only, exit 0, no key sent" || fail "stale: exit $rc, $(plain_reads) non-screen reads, $(sends) sends: $(cat "$T/out")"

run unavailable; rc=$?
[ $rc -eq 1 ] && no_key && grep -q 'no rendered screen' "$T/out" && ok "screen-unavailable (exited pane): exit 1, no key sent" || fail "unavailable: exit $rc: $(cat "$T/out")"

run blank; rc=$?
[ $rc -eq 1 ] && no_key && grep -q 'no rendered screen' "$T/out" && ok "blank screen: exit 1, no key sent" || fail "blank: exit $rc: $(cat "$T/out")"

run late-ready; rc=$?
[ $rc -eq 1 ] && no_key && [ "$(reads)" -eq 6 ] && grep -q 'not confirmed' "$T/out" && ok "five unreadable screens, then one prompt read: exit 1, not confirmed" || fail "late-ready: exit $rc, $(reads) reads: $(head -2 "$T/out")"

run partial; rc=$?
[ $rc -eq 1 ] && no_key && ok "title drawn, options never found: exit 1, no key sent" || fail "partial: exit $rc, $(sends) sends: $(cat "$T/out")"

run partial-first; rc=$?
[ $rc -eq 0 ] && grep -q "chose 'No, keep'" "$T/out" && [ "$(sends)" -eq 2 ] && ok "title drawn before its options: re-read, then answered 'No, keep'" || fail "partial-first: exit $rc, $(sends) sends: $(cat "$T/out")"

run normal; rc=$?
[ $rc -eq 0 ] && grep -q "chose 'No, keep'" "$T/out" && ok "normal order: exit 0, chose 'No, keep'" || fail "normal: exit $rc: $(cat "$T/out")"
[ "$(sends)" -eq 2 ] && grep -n 'terminal send' "$T/log" | head -1 | grep -q $'\x1b\[B' && ok "normal order: Down, then Enter" || fail "normal: sends were $(grep 'terminal send' "$T/log" | cat -v | tr '\n' ' ')"
grep -q chose-yes "$T/st" && fail "normal: Enter landed on Yes" || ok "normal order: Yes never chosen"

run reversed; rc=$?
[ $rc -eq 0 ] && [ "$(sends)" -eq 1 ] && [ "$(enters)" -eq 1 ] && ok "options reversed: found 'No, keep' by text, Enter only" || fail "reversed: exit $rc, $(sends) sends: $(cat "$T/out")"

run refuse-down; rc=$?
[ $rc -eq 1 ] && [ "$(enters)" -eq 0 ] && grep -q 'Enter not sent' "$T/out" && ok "Down refused: exit 1, no Enter while the cursor is on Yes" || fail "refuse-down: exit $rc, $(enters) enters: $(head -3 "$T/out")"

run sticky; rc=$?
[ $rc -eq 1 ] && grep -q 'showed the question closed' "$T/out" && ok "question survives Enter: exit 1, named" || fail "sticky: exit $rc: $(head -3 "$T/out")"

run post-enter-blank; rc=$?
[ $rc -eq 1 ] && [ "$(enters)" -eq 1 ] && grep -q 'showed the question closed' "$T/out" && ok "blank screens after Enter: exit 1, not counted as answered" || fail "post-enter-blank: exit $rc: $(head -3 "$T/out")"

for scn in nbsp wrapped; do
  run $scn; rc=$?
  [ $rc -eq 0 ] && grep -q "chose 'No, keep'" "$T/out" && [ "$(sends)" -eq 2 ] && ok "$scn title line: still read as the question, answered 'No, keep'" || fail "$scn: exit $rc, $(sends) sends: $(cat "$T/out")"
done

run post-enter-options; rc=$?
[ $rc -eq 1 ] && [ "$(enters)" -eq 1 ] && ok "options still drawn without the title after Enter: exit 1, not counted as answered" || fail "post-enter-options: exit $rc: $(head -3 "$T/out")"

run unreachable; rc=$?
[ $rc -eq 1 ] && no_key && grep -q 'no rendered screen' "$T/out" && ok "orca returns nothing: exit 1, no key sent" || fail "unreachable: exit $rc: $(cat "$T/out")"

mutant() { sed "$1" "$S" > "$T/mutant"; chmod +x "$T/mutant"; if cmp -s "$S" "$T/mutant"; then echo "FAIL: mutant not generated: $1" >&2; exit 1; fi; }

mutant 's/^\[ "\$STATE" = on-decline \] || give_up .*$/:/'
run refuse-down "$T/mutant"
[ "$(enters)" -ge 1 ] && ok "failability: without the cursor re-check, Enter lands on Yes when Down is refused" || fail "failability: cursor-check mutant sent no Enter"

mutant 's/ or not any(l.strip() for l in lines)//'
run blank "$T/mutant"; rc=$?
[ $rc -eq 0 ] && ok "failability: counting a blank screen as readable reports 'not shown'" || fail "failability: blank-screen mutant exit $rc"

mutant 's/ --screen / /'
run stale "$T/mutant"; rc=$?
[ $rc -ne 0 ] && ok "failability: reading retained output instead of the screen fails the stale case" || fail "failability: no-screen mutant exit $rc"

[ $FAILED -eq 0 ] && echo "test-claude-auto-mode-nudge-answer: OK" || { echo "test-claude-auto-mode-nudge-answer: FAILED"; exit 1; }
