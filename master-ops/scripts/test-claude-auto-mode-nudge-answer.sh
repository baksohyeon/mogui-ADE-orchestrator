#!/usr/bin/env bash
# The auto-mode question handler must send nothing when the question is absent, reach the
# "No, keep" line by arrow keys before any Enter, never send Enter while the cursor is on
# "Yes", and fail when the question survives the answer. A fake orca on PATH replays the
# screen the master saw on 2026-12-02; the cursor moves only when the fake accepts a key.
set -u
S="$(cd "$(dirname "$0")" && pwd)/claude-auto-mode-nudge-answer"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; FAILED=0
fail() { echo "  FAIL: $*"; FAILED=1; }; ok() { echo "  ok:   $*"; }
cat > "$T/orca" <<'FAKE'
#!/usr/bin/env bash
# scenario in $SCN; call log in $LOG; cursor and dialog state in $ST
echo "$*" >> "$LOG"
[ -f "$ST" ] || echo "0 open" > "$ST"
read -r cur dlg < "$ST"
yes='Yes, set auto mode as my default permission mode'
no='No, keep bypass permissions'
case "$SCN" in reversed) first=$no; second=$yes;; *) first=$yes; second=$no;; esac
screen() {
  if [ "$dlg" = open ]; then
    printf '%s\n' '' ' Make auto mode your default permission mode?' '' \
      ' Auto mode lets Claude handle permission prompts automatically. Claude checks each tool call' \
      ' for risky actions and prompt injection before executing.' ''
    if [ "$cur" = 0 ]; then printf ' ❯ %s\n   %s\n' "$first" "$second"; else printf '   %s\n ❯ %s\n' "$first" "$second"; fi
  else
    printf '%s\n' '' '❯ ' '  ⏵⏵ bypass permissions on (shift+tab to cycle)'
  fi
}
case "$1 $2" in
  "terminal read")
    case "$SCN" in
      unreachable) ;;
      absent) printf '%s\n' '❯ ' '  ⏵⏵ bypass permissions on (shift+tab to cycle)';;
      mentioned) printf '%s\n' '⏺ The question "Make auto mode your default permission mode?" no longer appears.' '❯ ';;
      *) screen;;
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

run() { : > "$T/log"; rm -f "$T/st"; SCN=$1 LOG="$T/log" ST="$T/st" ORCA_BIN="$T/orca" NUDGE_PAUSE_SECONDS=0 "${2:-$S}" term_x >"$T/out" 2>&1; }
sends() { grep -c 'terminal send' "$T/log"; }
enters() { grep -c -- $'--text \r' "$T/log"; }

run absent; rc=$?
[ $rc -eq 0 ] && grep -q 'not shown' "$T/out" && [ "$(sends)" -eq 0 ] && ok "absent: exit 0, no key sent" || fail "absent: exit $rc, $(sends) sends: $(cat "$T/out")"

run mentioned; rc=$?
[ $rc -eq 0 ] && grep -q 'not shown' "$T/out" && [ "$(sends)" -eq 0 ] && ok "title quoted in agent output, no options: exit 0, no key sent" || fail "mentioned: exit $rc, $(sends) sends: $(cat "$T/out")"

run normal; rc=$?
[ $rc -eq 0 ] && grep -q "chose 'No, keep'" "$T/out" && ok "normal order: exit 0, chose 'No, keep'" || fail "normal: exit $rc: $(cat "$T/out")"
[ "$(grep -c 'terminal send' "$T/log")" -eq 2 ] && grep -n 'terminal send' "$T/log" | head -1 | grep -q $'\x1b\[B' && ok "normal order: Down, then Enter" || fail "normal: sends were $(grep 'terminal send' "$T/log" | cat -v | tr '\n' ' ')"
grep -q chose-yes "$T/st" && fail "normal: Enter landed on Yes" || ok "normal order: Yes never chosen"

run reversed; rc=$?
[ $rc -eq 0 ] && [ "$(sends)" -eq 1 ] && [ "$(enters)" -eq 1 ] && ok "options reversed: found 'No, keep' by text, Enter only" || fail "reversed: exit $rc, $(sends) sends: $(cat "$T/out")"

run refuse-down; rc=$?
[ $rc -eq 1 ] && [ "$(enters)" -eq 0 ] && grep -q 'Enter not sent' "$T/out" && ok "Down refused: exit 1, no Enter while the cursor is on Yes" || fail "refuse-down: exit $rc, $(enters) enters: $(cat "$T/out" | head -3)"

run sticky; rc=$?
[ $rc -eq 1 ] && grep -q 'still present' "$T/out" && ok "question survives Enter: exit 1, named" || fail "sticky: exit $rc: $(cat "$T/out" | head -3)"

run unreachable; rc=$?
[ $rc -eq 2 ] && grep -q 'unreachable' "$T/out" && ok "orca unreachable: exit 2" || fail "unreachable: exit $rc: $(cat "$T/out")"

# Failability: a copy that skips the cursor re-check sends Enter on Yes when Down is refused.
sed 's/^\[ "\$STATE" = on-decline \] || give_up .*$/:/' "$S" > "$T/mutant"; chmod +x "$T/mutant"
if cmp -s "$S" "$T/mutant"; then echo "FAIL: mutant not generated" >&2; exit 1; fi
run refuse-down "$T/mutant"
[ "$(enters)" -ge 1 ] && ok "failability: mutant without the cursor check sends Enter on Yes, so the refuse-down check would fail" || fail "failability: mutant sent no Enter"

[ $FAILED -eq 0 ] && echo "test-claude-auto-mode-nudge-answer: OK" || { echo "test-claude-auto-mode-nudge-answer: FAILED"; exit 1; }
