#!/usr/bin/env bash
# Verdict coverage for hooks that previously had no dedicated tests.
set -u

S="$(cd "$(dirname "$0")" && pwd)"
TRIM="$S/hooks/bash-output-trim-warn.sh"
INBOX="$S/hooks/orch-inbox-warn.sh"
BD_GAP="$S/hooks/bd-gap-warn.sh"
ROLE="$S/hooks/role-state-inject.sh"
BARE_CD="$S/hooks/bash-bare-cd-warn.sh"
POLL="$S/hooks/bash-poll-warn.sh"
# This script is standalone, so it keeps its expected hook line local.
CUSTOM_RULE='Execution rule: classify the action first.'
EXPECTED_ROLE_OUTPUT="[role-state] Current Role: master | Role Lock: ENABLED | Rules: charter §3. ${CUSTOM_RULE} Product-repo implementation goes to dispatched workers, never inline."
EXPECTED_CONFIGURED_ROLE_OUTPUT="[role-state] Current Role: master | Role Lock: ENABLED | Rules: charter §3. ${CUSTOM_RULE} Product-repo implementation goes to dispatched workers, never inline."
F=0

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
LOG="$T/fire.jsonl"

ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*"; F=1; }
last_verdict() {
  python3 - "$LOG" <<'PY'
import json, sys
lines = [ln.strip() for ln in open(sys.argv[1], encoding="utf-8") if ln.strip()]
print(json.loads(lines[-1]).get("verdict", ""))
PY
}
assert_verdict() {
  expected="$1"; label="$2"; got="$(last_verdict 2>/dev/null || true)"
  [ "$got" = "$expected" ] && ok "$label verdict=$expected" || fail "$label verdict expected=$expected got=${got:-<none>}"
}
build_role_mutant() {
  local source="$1" role_state="$2" out="$3"
  python3 - "$source" "$role_state" > "$out" <<'PY'
import sys
s = open(sys.argv[1]).read()
for line in s.splitlines(True):
    if line.startswith("RS="):
        sys.stdout.write(f"RS={sys.argv[2]}\n")
    else:
        sys.stdout.write(line)
PY
  chmod +x "$out"
}

# bash-output-trim-warn: pass/warn
out=$(printf '{"tool_input":{"command":"git log | head -20"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$TRIM" 2>&1)
[ -z "$out" ] && ok "trim-warn pass path stays silent" || fail "trim-warn pass path printed: $out"
assert_verdict pass "trim-warn pass path"
out=$(printf '{"tool_input":{"command":"git diff"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$TRIM" 2>&1)
printf '%s' "$out" | grep -q '\[trim-warn\]' && ok "trim-warn warn path prints warning" || fail "trim-warn warn path missing warning"
assert_verdict warn "trim-warn warn path"
out=$(printf '{"tool_input":{"command":"git diff | cut -c1-200"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$TRIM" 2>&1)
printf '%s' "$out" | grep -q '\[trim-warn\]' && ok "trim-warn cut path warns" || fail "trim-warn cut path stayed silent"
assert_verdict warn "trim-warn cut path"
out=$(printf '{"tool_input":{"command":"git diff | rg -m 20 pattern"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$TRIM" 2>&1)
[ -z "$out" ] && ok "trim-warn bounded rg path stays silent" || fail "trim-warn bounded rg path printed: $out"
assert_verdict pass "trim-warn bounded rg path"
out=$(printf '{"tool_input":{"command":"git diff | rg pattern"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$TRIM" 2>&1)
printf '%s' "$out" | grep -q '\[trim-warn\]' && ok "trim-warn unbounded rg path warns" || fail "trim-warn unbounded rg path stayed silent"
assert_verdict warn "trim-warn unbounded rg path"
out=$(printf '{"tool_input":{"command":"git diff | grep x"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$TRIM" 2>&1)
printf '%s' "$out" | grep -q '\[trim-warn\]' && ok "trim-warn plain grep path warns" || fail "trim-warn plain grep path stayed silent"
assert_verdict warn "trim-warn plain grep path"
out=$(printf '{"tool_input":{"command":"git diff; grep -q x"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$TRIM" 2>&1)
printf '%s' "$out" | grep -q '\[trim-warn\]' && ok "trim-warn compound path warns" || fail "trim-warn compound path stayed silent"
assert_verdict warn "trim-warn compound path"
out=$(printf '{"tool_input":{"command":"git log --author head"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$TRIM" 2>&1)
printf '%s' "$out" | grep -q '\[trim-warn\]' && ok "trim-warn argument word path warns" || fail "trim-warn argument word path stayed silent"
assert_verdict warn "trim-warn argument word path"
for rg_command in \
  "git diff | rg -m20 pattern" \
  "git diff | rg -m 20 pattern" \
  "git diff | rg --max-count=20 pattern" \
  "git diff | rg -i --max-count 20 pattern"; do
  out=$(printf '{"tool_input":{"command":"%s"}}' "$rg_command" | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$TRIM" 2>&1)
  [ -z "$out" ] && ok "trim-warn rg max-count form stays silent: $rg_command" || fail "trim-warn rg max-count form printed: $rg_command: $out"
  assert_verdict pass "trim-warn rg max-count form: $rg_command"
done
for grep_command in \
  "git diff | grep -cq x" \
  "git diff | grep --count x" \
  "git diff | grep --quiet x"; do
  out=$(printf '{"tool_input":{"command":"%s"}}' "$grep_command" | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$TRIM" 2>&1)
  [ -z "$out" ] && ok "trim-warn grep bounded form stays silent: $grep_command" || fail "trim-warn grep bounded form printed: $grep_command: $out"
  assert_verdict pass "trim-warn grep bounded form: $grep_command"
done
out=$(printf 'not json' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$TRIM" 2>&1)
printf '%s' "$out" | grep -q '\[trim-warn\]' && ok "trim-warn malformed input warns" || fail "trim-warn malformed input missing warning"
assert_verdict warn "trim-warn malformed input"
out=$(printf '%s' '{"tool_input":{"command":"rg pattern"}}' | MOGUI_PYTHON=/nonexistent MOGUI_HOOK_FIRE_LOG="$LOG" bash "$TRIM" 2>&1)
printf '%s' "$out" | grep -q 'MOGUI_PYTHON' && ok "trim-warn interpreter failure warns" || fail "trim-warn interpreter failure missing warning"
assert_verdict warn "trim-warn interpreter failure"

# orch-inbox-warn: pass/warn/skip using a fake orca. run-current answers
# bound by default (FAKE_RUN_JSON overrides it); check answers via
# FAKE_ORCA_JSON. card mgm-7oj: silence must mean one thing only (a
# successful check with zero unread), so every other row below now warns
# instead of the old silent skip.
mkdir -p "$T/bin"
cat > "$T/bin/orca" <<'EOF'
#!/usr/bin/env bash
if [ "$*" = "orchestration run-current --json" ]; then
  printf '%s\n' "${FAKE_RUN_JSON:-{\"ok\":true,\"result\":{\"runId\":\"run-test\"}}}"
  exit 0
elif [ "$*" = "orchestration check --peek --json" ]; then
  if [ -n "${FAKE_ORCA_FILE:-}" ]; then cat "$FAKE_ORCA_FILE"; else printf '%s\n' "$FAKE_ORCA_JSON"; fi
  exit 0
fi
exit 1
EOF
chmod +x "$T/bin/orca"
unset FAKE_RUN_JSON
FAKE_ORCA_JSON='{"ok":true,"result":{"messages":[]}}' PATH="$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$LOG" bash "$INBOX" >"$T/inbox.out" 2>&1
[ ! -s "$T/inbox.out" ] && ok "orch-inbox zero-unread path stays silent" || fail "orch-inbox zero-unread path printed: $(cat "$T/inbox.out")"
assert_verdict pass "orch-inbox zero-unread path"
FAKE_ORCA_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"needs-review"}]}}' PATH="$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$LOG" bash "$INBOX" >"$T/inbox.out" 2>&1
grep -q '\[orch-inbox\] unacked=1' "$T/inbox.out" && ok "orch-inbox unread-present path prints warning" || fail "orch-inbox unread-present path missing warning output"
assert_verdict warn "orch-inbox unread-present path"
FAKE_RUN_JSON='{"ok":true,"result":{"runId":null}}' FAKE_ORCA_JSON='{"ok":true,"result":{"messages":[]}}' PATH="$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$LOG" bash "$INBOX" >"$T/inbox.out" 2>&1
grep -q '\[orch-inbox\] no Run is bound to this terminal' "$T/inbox.out" && ok "orch-inbox no-run-bound path names the cause" || fail "orch-inbox no-run-bound path missing cause: $(cat "$T/inbox.out")"
assert_verdict warn "orch-inbox no-run-bound path"
unset FAKE_RUN_JSON
FAKE_ORCA_JSON='{"ok":false,"error":{"code":"consumer_fenced","message":"fenced"}}' PATH="$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$LOG" bash "$INBOX" >"$T/inbox.out" 2>&1
grep -q '\[orch-inbox\] orchestration check failed (code=consumer_fenced)' "$T/inbox.out" && ok "orch-inbox check-fails path names the cause" || fail "orch-inbox check-fails path missing cause: $(cat "$T/inbox.out")"
assert_verdict warn "orch-inbox check-fails path"
FAKE_ORCA_JSON='not json' PATH="$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$LOG" bash "$INBOX" >"$T/inbox.out" 2>&1
grep -q '\[orch-inbox\] orchestration check failed (code=no_json)' "$T/inbox.out" && ok "orch-inbox non-json-response path names the cause" || fail "orch-inbox non-json-response path missing cause: $(cat "$T/inbox.out")"
assert_verdict warn "orch-inbox non-json-response path"
FAKE_ORCA_JSON='{"ok":true,"result":{}}' PATH="$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$LOG" bash "$INBOX" >"$T/inbox.out" 2>&1
grep -q '\[orch-inbox\] orchestration check reply carried no messages list' "$T/inbox.out" && ok "orch-inbox ok-without-messages path names the cause" || fail "orch-inbox ok-without-messages path read as an empty inbox: $(cat "$T/inbox.out")"
assert_verdict warn "orch-inbox ok-without-messages path"
FAKE_RUN_JSON='not json' FAKE_ORCA_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"needs-review"}]}}' PATH="$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$LOG" bash "$INBOX" >"$T/inbox.out" 2>&1
grep -q '\[orch-inbox\] unacked=1.*run-current failed' "$T/inbox.out" && ok "orch-inbox failed run-current still reports the unread mail" || fail "orch-inbox failed run-current hid the unread mail: $(cat "$T/inbox.out")"
assert_verdict warn "orch-inbox failed run-current still reports the unread mail"
unset FAKE_RUN_JSON
python3 -c 'import json; print(json.dumps({"ok": True, "result": {"messages": [{"type": "worker_done", "subject": "big", "body": "x" * 700000} for _ in range(3)]}}))' > "$T/big-check.json"
FAKE_ORCA_FILE="$T/big-check.json" PATH="$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$LOG" bash "$INBOX" >"$T/inbox.out" 2>&1
grep -q '\[orch-inbox\] unacked=3' "$T/inbox.out" && ok "orch-inbox reads a check reply far past the argv limit" || fail "orch-inbox lost a large check reply: $(head -c 300 "$T/inbox.out")"
assert_verdict warn "orch-inbox large check reply"
mkdir -p "$T/nomktemp"; printf '#!/bin/sh\nexit 1\n' > "$T/nomktemp/mktemp"; chmod +x "$T/nomktemp/mktemp"
FAKE_ORCA_JSON='{"ok":true,"result":{"messages":[]}}' PATH="$T/nomktemp:$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$LOG" bash "$INBOX" >"$T/inbox.out" 2>&1
grep -q '\[orch-inbox\] no temporary directory' "$T/inbox.out" && ok "orch-inbox without a temporary directory says so" || fail "orch-inbox without a temporary directory printed: $(cat "$T/inbox.out")"
assert_verdict warn "orch-inbox without a temporary directory"
cat > "$T/bin/orca-fail" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$T/bin/orca-fail"
ln -sf "$T/bin/orca-fail" "$T/bin/orca"
PATH="$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$LOG" bash "$INBOX" >"$T/inbox.out" 2>&1
grep -q '\[orch-inbox\] run-current failed or returned unparsable output' "$T/inbox.out" && ok "orch-inbox orca-exec-fails path names the cause" || fail "orch-inbox orca-exec-fails path missing cause: $(cat "$T/inbox.out")"
assert_verdict warn "orch-inbox orca-exec-fails path"

# bd-gap-warn: one missing-card row warns with the active tracker count; a
# card-bearing row stays silent.
cat > "$T/bin/bd" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${BD_CALL_LOG:?}"
if [ "$*" = "list --status=in_progress --json" ]; then
  printf '%s\n' '[{"id":"card-active"}]'
  exit 0
fi
exit 1
EOF
chmod +x "$T/bin/bd"
now=$(date +%s)
future=$((now + 172800))
printf '{"ts":%s,"decision":"ALLOW","job_id":"job-future"}\n{"ts":NaN,"decision":"ALLOW","job_id":"job-nan"}\n{"ts":Infinity,"decision":"ALLOW","job_id":"job-infinity"}\n{"ts":%s,"decision":"ALLOW","job_id":"job-gap"}\n{"ts":%s,"decision":"ALLOW","job_id":"job-card","card":"card-1"}\n' "$future" "$now" "$now" > "$T/dispatch-ledger.jsonl"
out=$(BD_CALL_LOG="$T/bd.log" DISPATCH_GATE_LEDGER="$T/dispatch-ledger.jsonl" PATH="$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$LOG" bash "$BD_GAP" 2>&1)
printf '%s' "$out" | grep -q 'today: 1 dispatches without a card · 1 in_progress' \
  && ok "bd-gap warn path prints missing-card count" \
  || fail "bd-gap warn path missing count: $out"
[ "$(grep -c '^list --status=in_progress --json$' "$T/bd.log")" = 1 ] \
  && ok "bd-gap warn path queries active tracker count" \
  || fail "bd-gap warn path active-count query missing"
assert_verdict warn "bd-gap warn path"
printf '{"ts":%s,"decision":"ALLOW","job_id":"job-card","card":"card-1"}\n' "$now" > "$T/dispatch-ledger.jsonl"
 : > "$T/bd.log"
out=$(BD_CALL_LOG="$T/bd.log" DISPATCH_GATE_LEDGER="$T/dispatch-ledger.jsonl" PATH="$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$LOG" bash "$BD_GAP" 2>&1)
[ -z "$out" ] && ok "bd-gap pass path stays silent" || fail "bd-gap pass path printed: $out"
[ ! -s "$T/bd.log" ] && ok "bd-gap pass path does not query tracker" || fail "bd-gap pass path queried tracker"
assert_verdict pass "bd-gap pass path"

# role-state-inject: pass on readable role-state; warn via unreadable-path mutant.
#
# A scratch fixture, not the repository's own docs/runbooks/role-state.md:
# that file is instance-owned (template_common.INSTANCE_OWNED_EXACT) and a
# template-only render never creates one, so pointing this case at it passed
# only in the authoring checkout and warned (file unreadable) in a rendered
# copy: the hook was correct, the test's isolation from instance-owned
# content was not (issue #186).
cat > "$T/role.pass.md" <<'EOF'
Current Role: master
Role Lock: ENABLED
EOF
printf '%s\n' "$CUSTOM_RULE" >> "$T/role.pass.md"
ROLE_STATE="$T/role.pass.md"
build_role_mutant "$ROLE" "$ROLE_STATE" "$T/role.pass.sh"
role_pass_output=$(MOGUI_HOOK_FIRE_LOG="$LOG" bash "$T/role.pass.sh" 2>&1)
assert_verdict pass "role-state pass path"
if [ "$role_pass_output" = "$EXPECTED_CONFIGURED_ROLE_OUTPUT" ]; then
  ok "role-state pass path emits the configured execution rule"
else
  printf '%s\n' "$role_pass_output"
  fail "role-state pass path output changed"
fi
if printf '%s\n' "$role_pass_output" | grep -Fq "$CUSTOM_RULE"; then
  ok "role-state pass path emits execution rule text"
else
  fail "role-state pass path omitted execution rule text"
fi
python3 - "$T/role.pass.sh" > "$T/role.warn.sh" <<'PY'
import sys
s = open(sys.argv[1]).read()
out = []
for line in s.splitlines(True):
    if line.startswith("RS="):
        out.append("RS=/nonexistent/role-state.md\n")
    else:
        out.append(line)
sys.stdout.write("".join(out))
PY
chmod +x "$T/role.warn.sh"
MOGUI_HOOK_FIRE_LOG="$LOG" bash "$T/role.warn.sh" >"$T/role.out" 2>&1
grep -q '\[role-state\] WARNING:' "$T/role.out" && ok "role-state warn path prints warning" || fail "role-state warn path missing warning output"
assert_verdict warn "role-state warn path"
cat > "$T/role.blank.md" <<'EOF'
Current Role:
Role Lock: worker
EOF
build_role_mutant "$ROLE" "$T/role.blank.md" "$T/role.blank.sh"
MOGUI_HOOK_FIRE_LOG="$LOG" bash "$T/role.blank.sh" >"$T/role.blank.out" 2>&1
grep -q '\[role-state\] WARNING:' "$T/role.blank.out" && ok "role-state blank marker value warns" || fail "role-state blank marker value missing warning output"
assert_verdict warn "role-state blank marker value"
python3 - <<'PY' > "$T/role.whitespace.md"
print("Current Role:\t\nRole Lock: worker\n", end="")
PY
build_role_mutant "$ROLE" "$T/role.whitespace.md" "$T/role.whitespace.sh"
MOGUI_HOOK_FIRE_LOG="$LOG" bash "$T/role.whitespace.sh" >"$T/role.whitespace.out" 2>&1
grep -q '\[role-state\] WARNING:' "$T/role.whitespace.out" && ok "role-state whitespace marker value warns" || fail "role-state whitespace marker value missing warning output"
assert_verdict warn "role-state whitespace marker value"
cat > "$T/role.lock.empty.md" <<'EOF'
Current Role: worker
Role Lock:
EOF
build_role_mutant "$ROLE" "$T/role.lock.empty.md" "$T/role.lock.empty.sh"
MOGUI_HOOK_FIRE_LOG="$LOG" bash "$T/role.lock.empty.sh" >"$T/role.lock.empty.out" 2>&1
grep -q '\[role-state\] WARNING:' "$T/role.lock.empty.out" && ok "role-state empty role lock warns" || fail "role-state empty role lock missing warning output"
assert_verdict warn "role-state empty role lock"
python3 - <<'PY' > "$T/role.lock.whitespace.md"
print("Current Role: worker\nRole Lock:\t\n", end="")
PY
build_role_mutant "$ROLE" "$T/role.lock.whitespace.md" "$T/role.lock.whitespace.sh"
MOGUI_HOOK_FIRE_LOG="$LOG" bash "$T/role.lock.whitespace.sh" >"$T/role.lock.whitespace.out" 2>&1
grep -q '\[role-state\] WARNING:' "$T/role.lock.whitespace.out" && ok "role-state whitespace role lock warns" || fail "role-state whitespace role lock missing warning output"
assert_verdict warn "role-state whitespace role lock"

# bash-bare-cd-warn: pass/warn/skip
out=$(printf '{"tool_input":{"command":"git status"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$BARE_CD" 2>&1)
[ -z "$out" ] && ok "bare-cd pass path stays silent" || fail "bare-cd pass path printed: $out"
assert_verdict pass "bare-cd pass path"
out=$(printf '{"tool_input":{"command":"(cd /tmp && pwd)"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$BARE_CD" 2>&1)
[ -z "$out" ] && ok "bare-cd subshell path stays silent" || fail "bare-cd subshell path printed: $out"
assert_verdict pass "bare-cd subshell path"
out=$(printf '{"tool_input":{"command":"cd /tmp"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$BARE_CD" 2>&1)
printf '%s' "$out" | grep -q '\[bash-bare-cd-warn\]' && ok "bare-cd warn path prints warning" || fail "bare-cd warn path missing warning"
case "$out" in
  *"git -C"*"(cd <dir> && ...)"*) ok "bare-cd warn path puts git -C before the subshell hint" ;;
  *) fail "bare-cd warn path missing git-C-first hint: $out" ;;
esac
printf '%s' "$out" | grep -q 'outside a product repository' && ok "bare-cd warn path scopes the subshell form to outside a product repository" || fail "bare-cd warn path missing the product-repository scope: $out"
assert_verdict warn "bare-cd warn path"
out=$(printf 'not json' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$BARE_CD" 2>&1)
[ -z "$out" ] && ok "bare-cd skip path stays silent" || fail "bare-cd skip path printed: $out"
assert_verdict skip "bare-cd skip path"

# bash-poll-warn: pass/warn/skip. Skipped whole when the hook itself is
# absent — the seat retired it 2026-08-05 by owner decision, and this test
# ran its cases unconditionally, which blocked the seat from adopting this
# file's other cases verbatim.
if [ -f "$POLL" ]; then
  out=$(printf '{"tool_input":{"command":"git status"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  [ -z "$out" ] && ok "poll-warn pass path stays silent" || fail "poll-warn pass path printed: $out"
  assert_verdict pass "poll-warn pass path"
  out=$(printf '{"tool_input":{"command":"while true; do sleep 5; orca orchestration check --terminal t --json; done"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  printf '%s' "$out" | grep -q '\[bash-poll-warn\] inbox poll detected' && ok "poll-warn inbox path prints warning" || fail "poll-warn inbox path missing warning"
  printf '%s' "$out" | grep -q 'scripts/inbox-monitor' && ok "poll-warn inbox path names monitor" || fail "poll-warn inbox path missing monitor"
  printf '%s' "$out" | grep -q 'scripts/inbox-drain' && ok "poll-warn inbox path names drain" || fail "poll-warn inbox path missing drain"
  ! printf '%s' "$out" | grep -q 'watch-pr' && ok "poll-warn inbox path omits PR helper" || fail "poll-warn inbox path named PR helper"
  [ "$(printf '%s\n' "$out" | grep -c '\[bash-poll-warn\]')" -eq 1 ] && ok "poll-warn inbox path emits one message" || fail "poll-warn inbox path emitted multiple messages"
  assert_verdict warn "poll-warn inbox path"
  out=$(printf '{"tool_input":{"command":"while true; do sleep 5; git rev-parse --verify HEAD; done"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  printf '%s' "$out" | grep -q '\[bash-poll-warn\] git poll detected' && ok "poll-warn git path prints warning" || fail "poll-warn git path missing warning"
  printf '%s' "$out" | grep -q 'bounded wait' && ok "poll-warn git path names bounded wait" || fail "poll-warn git path missing bounded wait"
  ! printf '%s' "$out" | grep -q 'scripts/inbox-' && ok "poll-warn git path omits inbox helpers" || fail "poll-warn git path named inbox helper"
  [ "$(printf '%s\n' "$out" | grep -c '\[bash-poll-warn\]')" -eq 1 ] && ok "poll-warn git path emits one message" || fail "poll-warn git path emitted multiple messages"
  assert_verdict warn "poll-warn git path"
  out=$(printf '{"tool_input":{"command":"while true; do sleep 5; gh pr view 522; done"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  printf '%s' "$out" | grep -q '\[bash-poll-warn\] PR poll detected' && ok "poll-warn PR path prints warning" || fail "poll-warn PR path missing warning"
  printf '%s' "$out" | grep -q 'orca automations watch-pr' && ok "poll-warn PR path names watch-pr" || fail "poll-warn PR path missing watch-pr"
  printf '%s' "$out" | grep -q 'bounded wait' && ok "poll-warn PR path names bounded wait" || fail "poll-warn PR path missing bounded wait"
  ! printf '%s' "$out" | grep -q 'scripts/inbox-' && ok "poll-warn PR path omits inbox helpers" || fail "poll-warn PR path named inbox helper"
  [ "$(printf '%s\n' "$out" | grep -c '\[bash-poll-warn\]')" -eq 1 ] && ok "poll-warn PR path emits one message" || fail "poll-warn PR path emitted multiple messages"
  assert_verdict warn "poll-warn PR path"
  out=$(printf '{"tool_input":{"command":"sleep 5 && gh pr view 522"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  printf '%s' "$out" | grep -q '\[bash-poll-warn\] PR poll detected' && ok "poll-warn chained PR view path prints warning" || fail "poll-warn chained PR view path missing warning"
  assert_verdict warn "poll-warn chained PR view path"
  for command in 'sleep 5 && gh pr merge 1' 'sleep 3 && gh pr create'; do
    out=$(printf '{"tool_input":{"command":"%s"}}' "$command" | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
    [ -z "$out" ] && ok "poll-warn skips chained mutating PR path: $command" || fail "poll-warn warned on chained mutating PR path: $out"
    assert_verdict pass "poll-warn chained mutating PR path: $command"
  done
  out=$(printf '{"tool_input":{"command":"while true; do sleep 5; curl -fsS https://example.invalid/status; done"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  printf '%s' "$out" | grep -q '\[bash-poll-warn\] HTTP poll detected' && ok "poll-warn HTTP path prints warning" || fail "poll-warn HTTP path missing warning"
  printf '%s' "$out" | grep -q 'bounded wait' && ok "poll-warn HTTP path names bounded wait" || fail "poll-warn HTTP path missing bounded wait"
  ! printf '%s' "$out" | grep -q 'scripts/inbox-' && ok "poll-warn HTTP path omits inbox helpers" || fail "poll-warn HTTP path named inbox helper"
  [ "$(printf '%s\n' "$out" | grep -c '\[bash-poll-warn\]')" -eq 1 ] && ok "poll-warn HTTP path emits one message" || fail "poll-warn HTTP path emitted multiple messages"
  assert_verdict warn "poll-warn HTTP path"
  out=$(printf 'not json' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  [ -z "$out" ] && ok "poll-warn skip path stays silent" || fail "poll-warn skip path printed: $out"
  assert_verdict skip "poll-warn skip path"
else
  echo "skip: bash-poll-warn.sh absent, poll-warn cases not exercised"
fi

# Failability: a trim-warn mutant that downgrades warn to pass should break verdict expectations.
python3 - "$TRIM" > "$T/trim.mut.sh" <<'PY'
import sys
s = open(sys.argv[1]).read()
sys.stdout.write(s.replace('VERDICT="warn"', 'VERDICT="pass"', 1))
PY
if [ ! -f "$T/trim.mut.sh" ] || cmp -s "$TRIM" "$T/trim.mut.sh"; then
  echo "FAIL: mutant not generated" >&2
  exit 1
fi
chmod +x "$T/trim.mut.sh"
printf 'not json' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$T/trim.mut.sh" >/dev/null 2>&1
assert_warn_expectation_fails() {
  expected="$1"; label="$2"
  got="$(last_verdict 2>/dev/null || true)"
  [ "$got" = "$expected" ] && return 0
  echo "mutant caught: $label expected=$expected got=${got:-<none>}" >&2
  return 1
}
if assert_warn_expectation_fails warn "trim mutant"; then
  fail "failability: trim mutant unexpectedly passed the warn assertion"
else
  ok "failability: trim mutant fails the real warn assertion"
fi

[ "$F" -eq 0 ] && echo "test-hook-verdict: OK" || { echo "test-hook-verdict: FAILED"; exit 1; }
