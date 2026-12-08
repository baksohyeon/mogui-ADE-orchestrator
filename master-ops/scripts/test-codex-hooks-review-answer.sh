#!/usr/bin/env bash
# The modal handler must (1) do nothing when the terminal is already idle, (2) report and
# never send when blocked on the hooks-review prompt, (3) report and never send when blocked
# on anything else. Orca 1.4.290 refuses an agent answer to the hooks-review modal
# (agent_prompt_blocked), so this script never calls `terminal send`; every fixture
# below asserts zero sends.
set -u
S="$(cd "$(dirname "$0")" && pwd)/codex-hooks-review-answer"
S="${1:-$S}"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; FAILED=0
fail() { echo "  FAIL: $*"; FAILED=1; }; ok() { echo "  ok:   $*"; }
cat > "$T/orca" <<'FAKE'
#!/usr/bin/env bash
# scenario in $SCN; call log in $LOG
echo "$*" >> "$LOG"
case "$SCN:$1 $2" in
  idle:"terminal wait")     echo '{"ok":true,"result":{"wait":{"satisfied":true}}}';;
  modal:"terminal wait")    echo '{"ok":true,"result":{"wait":{"satisfied":false,"blockedReason":"agent-hooks-review-prompt"}}}';;
  modal:"terminal read")    echo 'Hooks need review. 2 hooks are new or changed.';;
  ambiguous:"terminal wait") echo '{"ok":true,"result":{"wait":{"satisfied":false}}}';;
  ambiguous:"terminal read") echo 'Hooks need review. 3 hooks are new or changed.';;
  other:"terminal wait")    echo '{"ok":true,"result":{"wait":{"satisfied":false,"blockedReason":"agent-login-prompt"}}}';;
  other:"terminal read")    echo 'Sign in to continue';;
esac
FAKE
chmod +x "$T/orca"

export LOG="$T/log"; : > "$LOG"
SCN=idle ORCA_BIN="$T/orca" "$S" term_x >"$T/out" 2>&1; [ $? -eq 0 ] && grep -q 'not shown' "$T/out" && ok "idle terminal: exit 0, no keystroke sent" || fail "idle: $(cat "$T/out")"
[ "$(grep -c 'terminal send' "$LOG")" -eq 0 ] || fail "idle: sent a keystroke to an idle terminal"

: > "$LOG"
SCN=modal ORCA_BIN="$T/orca" "$S" term_x >"$T/out" 2>&1; rc=$?
[ $rc -eq 1 ] && ok "modal: exit 1, reported, not answered" || fail "modal: exit $rc: $(cat "$T/out")"
grep -q "2 new/changed hook(s) need the owner's trust in pane term_x" "$T/out" && ok "modal: report names the count (2) and the pane" || fail "modal: report missing: $(cat "$T/out")"
grep -q 'not answered' "$T/out" && ok "modal: report says it was not answered" || fail "modal: 'not answered' missing: $(cat "$T/out")"
[ "$(grep -c 'terminal send' "$LOG")" -eq 0 ] || fail "modal: sent a keystroke; this script must never send"
[ "$(grep -c 'terminal wait' "$LOG")" -eq 1 ] && ok "modal: waited exactly once, no re-wait after a send that never happened" || fail "modal: wait count $(grep -c 'terminal wait' "$LOG")"

: > "$LOG"
SCN=other ORCA_BIN="$T/orca" "$S" term_x >"$T/out" 2>&1; rc=$?
[ $rc -eq 4 ] && grep -q 'agent-login-prompt' "$T/out" && ok "other prompt: exit 4, named the reason, did not answer" || fail "other: exit $rc: $(cat "$T/out")"
[ "$(grep -c 'terminal send' "$LOG")" -eq 0 ] || fail "other: sent a keystroke to a non-hook prompt"

: > "$LOG"
SCN=ambiguous ORCA_BIN="$T/orca" "$S" term_x >"$T/out" 2>&1; rc=$?
[ $rc -eq 1 ] && grep -q '3 new/changed hook(s) need the owner' "$T/out" \
  && ok "missing blockedReason: pane text still identifies and reports the hooks-review modal" \
  || fail "missing blockedReason: exit $rc: $(cat "$T/out")"
[ "$(grep -c 'terminal send' "$LOG")" -eq 0 ] || fail "missing blockedReason: sent a keystroke to a hook prompt"

# Failability: if the pane-text fallback stops recognizing the modal, this
# ambiguous wait fixture must return the other-prompt exit instead of reporting
# the hooks-review state.
sed "s/grep -qF 'Hooks need review'/grep -qF 'Different prompt'/" "$S" > "$T/missing-reason-mutant"
chmod +x "$T/missing-reason-mutant"
if [ ! -f "$T/missing-reason-mutant" ] || cmp -s "$S" "$T/missing-reason-mutant"; then
  echo "FAIL: missing-blockedReason mutant not generated" >&2
  exit 1
fi
: > "$LOG"
SCN=ambiguous ORCA_BIN="$T/orca" "$T/missing-reason-mutant" term_x >"$T/out" 2>&1; rc=$?
[ $rc -eq 4 ] && ok "failability: removing the pane-text hooks-review fallback is caught" \
  || fail "failability: missing-blockedReason mutant returned $rc: $(cat "$T/out")"

# Unreachable orca: the fake prints nothing for an unknown scenario, so wait returns empty; exit 2 as documented.
: > "$LOG"
SCN=unreachable ORCA_BIN="$T/orca" "$S" term_x >"$T/out" 2>&1; rc=$?
[ $rc -eq 2 ] && grep -q 'unreachable' "$T/out" && ok "unreachable orca: exit 2, named" || fail "unreachable: exit $rc: $(cat "$T/out" | tr '\n' ' ' | cut -c1-160)"

# Failability: a mutant that reintroduces the send this script used to make (the whole
# point) must be caught by the zero-sends assertions above.
: > "$LOG"
sed 's|^report_hooks_review "\$PANE_TEXT"$|report_hooks_review "\$PANE_TEXT"; "\$ORCA" terminal send --terminal "\$H" --text 2 --enter --json >/dev/null 2>&1|' "$S" > "$T/send-mutant"
chmod +x "$T/send-mutant"
if [ ! -f "$T/send-mutant" ] || cmp -s "$S" "$T/send-mutant"; then
  echo "FAIL: mutant not generated" >&2
  exit 1
fi
SCN=modal ORCA_BIN="$T/orca" "$T/send-mutant" term_x >"$T/out" 2>&1 || true
[ "$(grep -c 'terminal send' "$LOG")" -gt 0 ] && ok "failability: a mutant that sends is caught by the zero-sends check" || fail "failability: send-mutant did not demonstrate the check catches a reintroduced send: $(cat "$T/out")"

[ $FAILED -eq 0 ] && echo "test-codex-hooks-review-answer: OK" || { echo "test-codex-hooks-review-answer: FAILED"; exit 1; }
