#!/usr/bin/env bash
# The banner must name only hooks that a settings command references, and name the rest as NOT WIRED.
set -u
T="$(cd "$(dirname "$0")" && pwd)/hooks/tracker-check.sh"; TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT; F=0
# Read the same basename tracker-check.sh itself computes from its OPS_REPO
# template value, rendered or not, instead of baking that value (which a
# render turns into a real, home-containing path) into this fixture's source.
ops_repo_value=$(sed -n 's/^OPS_BASENAME="\$(basename "\(.*\)")"$/\1/p' "$T" | head -n1)
[ -n "$ops_repo_value" ] || { echo "FAIL: could not read OPS_BASENAME's source value out of $T" >&2; exit 1; }
OPS_BASENAME=$(basename "$ops_repo_value")
REAL_LOG="${HOME:-$(cd ~ && pwd)}/.mogui/hook-fire-log.jsonl"
HOME="$TMP/home"; mkdir -p "$HOME/.mogui"
PATH="/usr/bin:/bin:$PATH"
LOG="$TMP/fire.jsonl"
TEST_HINT="tracker-check-test-$$"
CONFIG="$TMP/instance-runtime.json"
printf '%s\n' '{}' > "$CONFIG"
mkdir -p "$TMP/hooks" "$TMP/bin"; for n in a-guard.sh b-warn.sh c-unwired.sh tracker-check.sh; do : > "$TMP/hooks/$n"; done
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s/%s/.beads"\n' "$TMP" "$OPS_BASENAME" > "$TMP/bin/bd"; chmod +x "$TMP/bin/bd"
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"command":"bash /x/hooks/a-guard.sh"}]}]}}' > "$TMP/settings.json"
out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/settings.json" MOGUI_HOOKS_DIR="$TMP/hooks" WORKSPACE_ROOT="$TMP" PATH="$TMP/bin:$PATH" bash "$T" 2>/dev/null | grep '^\[protections\]')
[ ! -e "$TMP/.beads" ] && echo "  ok:   root without .beads still reaches the protections banner" || { echo "  FAIL: fixture unexpectedly created .beads"; F=1; }
case "$out" in *"wired: a-guard"*) echo "  ok:   wired hook named active";; *) echo "  FAIL: '$out'"; F=1;; esac
case "$out" in *"NOT WIRED: b-warn"*) echo "  ok:   shipped-but-unwired hook named NOT WIRED";; *) echo "  FAIL: unwired not named: '$out'"; F=1;; esac
wired_part=${out%%|*}; case "$wired_part" in *"b-warn"*) echo "  FAIL: unwired hook listed as wired: '$out'"; F=1;; *) echo "  ok:   unwired hook absent from the wired list";; esac
# A hook whose name appears in settings only inside a comment-like value, not as an invoked path, must stay NOT WIRED.
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"command":"bash /x/hooks/a-guard.sh"},{"command":"echo see-also-b-warn.sh-disabled"}]}]}}' > "$TMP/settings2.json"
out2=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/settings2.json" MOGUI_HOOKS_DIR="$TMP/hooks" WORKSPACE_ROOT="$TMP" PATH="$TMP/bin:$PATH" bash "$T" 2>/dev/null | grep '^\[protections\]')
case "${out2%%|*}" in *"b-warn"*) echo "  FAIL: mentioned-but-not-invoked hook counted as wired: '$out2'"; F=1;; *) echo "  ok:   mentioned-but-not-invoked hook stays NOT WIRED";; esac
# Malformed settings are a warning with no partial hook inventory.
printf '{"hooks":[]}' > "$TMP/invalid-settings.json"
invalid_out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/invalid-settings.json" MOGUI_HOOKS_DIR="$TMP/hooks" WORKSPACE_ROOT="$TMP" PATH="$TMP/bin:$PATH" bash "$T" 2>/dev/null)
case "$invalid_out" in *"settings wiring could not be parsed"*) echo "  ok:   malformed settings produce a distinct warning";; *) echo "  FAIL: malformed settings warning missing: '$invalid_out'"; F=1;; esac
case "$invalid_out" in *"NOT WIRED:"*) echo "  FAIL: malformed settings produced a partial hook inventory: '$invalid_out'"; F=1;; *) echo "  ok:   malformed settings suppress hook inventory";; esac
# A missing settings file is an unconfigured seat, not malformed JSON: every
# shipped hook should remain visible as NOT WIRED.
missing_out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/missing-settings.json" MOGUI_HOOKS_DIR="$TMP/hooks" WORKSPACE_ROOT="$TMP" PATH="$TMP/bin:$PATH" bash "$T" 2>/dev/null)
case "$missing_out" in *"NOT WIRED:"*) echo "  ok:   missing settings list shipped hooks as NOT WIRED";; *) echo "  FAIL: missing settings lost hook inventory: '$missing_out'"; F=1;; esac
case "$missing_out" in *"settings wiring could not be parsed"*) echo "  FAIL: missing settings reported as parse failure: '$missing_out'"; F=1;; esac
# Falsey values supplied where arrays or objects are required must remain
# undecided rather than being coerced into an empty, apparently valid shape.
for malformed_name in null-hooks false-hooks false-nested-hooks nonstring-command; do
  case "$malformed_name" in
    null-hooks) malformed_json='{"hooks":null}' ;;
    false-hooks) malformed_json='{"hooks":false}' ;;
    false-nested-hooks) malformed_json='{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":false}]}}' ;;
    nonstring-command) malformed_json='{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"command":false}]}]}}' ;;
  esac
  printf '%s\n' "$malformed_json" > "$TMP/$malformed_name.json"
  malformed_out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/$malformed_name.json" MOGUI_HOOKS_DIR="$TMP/hooks" WORKSPACE_ROOT="$TMP" PATH="$TMP/bin:$PATH" bash "$T" 2>/dev/null)
  case "$malformed_out" in *"settings wiring could not be parsed"*) echo "  ok:   $malformed_name is rejected as malformed settings";; *) echo "  FAIL: $malformed_name was accepted: '$malformed_out'"; F=1;; esac
  case "$malformed_out" in *"NOT WIRED:"*) echo "  FAIL: $malformed_name produced a partial hook inventory: '$malformed_out'"; F=1;; esac
done
# A non-executable interpreter returns 126, which is the same startup failure
# class as a missing interpreter returning 127 and must not be mislabeled as
# invalid settings JSON.
NON_EXECUTABLE_PYTHON="$TMP/not-executable-python"
printf '#!/bin/sh\nexit 0\n' > "$NON_EXECUTABLE_PYTHON"
chmod 0644 "$NON_EXECUTABLE_PYTHON"
exit126_out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/settings.json" MOGUI_HOOKS_DIR="$TMP/hooks" WORKSPACE_ROOT="$TMP" MOGUI_PYTHON="$NON_EXECUTABLE_PYTHON" PATH="$TMP/bin:$PATH" bash "$T" 2>/dev/null)
case "$exit126_out" in *"MOGUI_PYTHON ("*"failed to execute"*) echo "  ok:   non-executable interpreter reports startup failure";; *) echo "  FAIL: exit 126 startup warning missing: '$exit126_out'"; F=1;; esac
# Failability: a copy of the hook that reads no settings must call the wired hook NOT WIRED.
python3 - "$T" "$TMP/mutant.sh" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text(encoding="utf-8")
needle = 'print("\\n".join(commands))'
if needle not in source:
    raise SystemExit("tracker wiring output anchor not found")
Path(sys.argv[2]).write_text(source.replace(needle, 'print("")', 1), encoding="utf-8")
PY
if [ ! -f "$TMP/mutant.sh" ] || cmp -s "$T" "$TMP/mutant.sh"; then
  echo "FAIL: mutant not generated" >&2
  exit 1
fi
mout=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/settings.json" MOGUI_HOOKS_DIR="$TMP/hooks" WORKSPACE_ROOT="$TMP" PATH="$TMP/bin:$PATH" bash "$TMP/mutant.sh" 2>/dev/null | grep '^\[protections\]')
case "$mout" in *"NOT WIRED:"*"a-guard"*) echo "  ok:   failability: a hook that reads no settings misreports a-guard, so the wired check would fail";; *) echo "  FAIL: failability: mutant still called a-guard wired: '$mout'"; F=1;; esac
last_verdict() {
  python3 - "$LOG" <<'PY'
import json, sys
lines = [ln.strip() for ln in open(sys.argv[1], encoding="utf-8") if ln.strip()]
print(json.loads(lines[-1]).get("verdict", ""))
PY
}
# An install can keep a shipped hook unwired by choice with a reason, while other
# unwired hooks remain warnings.
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"command":"bash /x/hooks/a-guard.sh"}]}]},"intentionally_unwired":{"b-warn.sh":"host settings must be ignored"}}' > "$TMP/settings3.json"
INTENTIONAL_CONFIG="$TMP/instance-intentional.json"
printf '%s\n' '{"intentionally_unwired_hooks":{"b-warn":"superseded by the blocking guard"}}' > "$INTENTIONAL_CONFIG"
out3=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$INTENTIONAL_CONFIG" MOGUI_SETTINGS_FILE="$TMP/settings3.json" MOGUI_HOOKS_DIR="$TMP/hooks" WORKSPACE_ROOT="$TMP" PATH="$TMP/bin:$PATH" bash "$T" 2>/dev/null | grep '^\[protections\]')
case "$out3" in *"unwired by choice: b-warn: superseded by the blocking guard"*) echo "  ok:   intentional unwiring names its reason";; *) echo "  FAIL: intentional unwiring missing reason: '$out3'"; F=1;; esac
case "$out3" in *"NOT WIRED: c-unwired"*) echo "  ok:   non-intentional unwiring remains a warning";; *) echo "  FAIL: non-intentional unwiring not warned: '$out3'"; F=1;; esac
# The established INSTANCE_RUNTIME_CONFIG alias remains a supported fallback when
# the newer MOGUI_INSTANCE_RUNTIME_CONFIG name is absent.
env -u MOGUI_INSTANCE_RUNTIME_CONFIG INSTANCE_RUNTIME_CONFIG="$INTENTIONAL_CONFIG" MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_SETTINGS_FILE="$TMP/settings3.json" MOGUI_HOOKS_DIR="$TMP/hooks" WORKSPACE_ROOT="$TMP" PATH="$TMP/bin:$PATH" bash "$T" >/dev/null 2>&1
alias_out=$(env -u MOGUI_INSTANCE_RUNTIME_CONFIG INSTANCE_RUNTIME_CONFIG="$INTENTIONAL_CONFIG" MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_SETTINGS_FILE="$TMP/settings3.json" MOGUI_HOOKS_DIR="$TMP/hooks" WORKSPACE_ROOT="$TMP" PATH="$TMP/bin:$PATH" bash "$T" 2>/dev/null | grep '^\[protections\]')
case "$alias_out" in *"unwired by choice: b-warn: superseded by the blocking guard"*) echo "  ok:   INSTANCE_RUNTIME_CONFIG alias loads intentional unwiring";; *) echo "  FAIL: INSTANCE_RUNTIME_CONFIG alias was ignored: '$alias_out'"; F=1;; esac
# Malformed instance configuration keeps the banner undecided and names the
# configuration path and parser reason instead of dropping the entries quietly.
printf '%s\n' '{"intentionally_unwired_hooks":[]}' > "$TMP/malformed-instance.json"
malformed_instance_out=$(env -u INSTANCE_RUNTIME_CONFIG MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$TMP/malformed-instance.json" MOGUI_SETTINGS_FILE="$TMP/settings3.json" MOGUI_HOOKS_DIR="$TMP/hooks" WORKSPACE_ROOT="$TMP" PATH="$TMP/bin:$PATH" bash "$T" 2>/dev/null)
case "$malformed_instance_out" in *"instance config could not be read ($TMP/malformed-instance.json): intentionally_unwired_hooks must be an object"*) echo "  ok:   malformed instance config reports its path and shape";; *) echo "  FAIL: malformed instance config diagnostic missing: '$malformed_instance_out'"; F=1;; esac
case "$malformed_instance_out" in *"NOT WIRED:"*) echo "  FAIL: malformed instance config produced a partial hook inventory: '$malformed_instance_out'"; F=1;; esac
# A deliberate omission is quiet when it is the only unwired shipped hook.
mkdir -p "$TMP/choice-hooks"
: > "$TMP/choice-hooks/b-warn.sh"
printf '%s\n' '{"hooks":{}}' > "$TMP/settings4.json"
env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$INTENTIONAL_CONFIG" MOGUI_SETTINGS_FILE="$TMP/settings4.json" MOGUI_HOOKS_DIR="$TMP/choice-hooks" WORKSPACE_ROOT="$TMP" PATH="$TMP/bin:$PATH" bash "$T" >/dev/null 2>&1
v=$(last_verdict 2>/dev/null || true); [ "$v" = "pass" ] && echo "  ok:   intentional-only unwiring -> pass" || { echo "  FAIL: intentional-only unwiring expected pass got ${v:-<none>}"; F=1; }
# Verdict warn: unwired hooks emit NOT WIRED.
env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/settings.json" MOGUI_HOOKS_DIR="$TMP/hooks" WORKSPACE_ROOT="$TMP" PATH="$TMP/bin:$PATH" bash "$T" >/dev/null 2>&1
v=$(last_verdict 2>/dev/null || true); [ "$v" = "warn" ] && echo "  ok:   verdict unwired hooks -> warn" || { echo "  FAIL: verdict for unwired hooks expected warn got ${v:-<none>}"; F=1; }
# Verdict pass: clean wiring and tracker resolution.
PASS_BEADS_DIR="$TMP/pass-root/$OPS_BASENAME/.beads"
mkdir -p "$PASS_BEADS_DIR" "$TMP/pass-hooks" "$TMP/pass-bin"
printf '#!/usr/bin/env bash\necho "%s"\n' "$PASS_BEADS_DIR" > "$TMP/pass-bin/bd"; chmod +x "$TMP/pass-bin/bd"
: > "$TMP/pass-hooks/only-pass.sh"
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"command":"bash /x/hooks/only-pass.sh"}]}]}}' > "$TMP/pass-settings.json"
env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/pass-settings.json" MOGUI_HOOKS_DIR="$TMP/pass-hooks" WORKSPACE_ROOT="$TMP/pass-root" PATH="$TMP/pass-bin:$PATH" bash "$T" >/dev/null 2>&1
v=$(last_verdict 2>/dev/null || true); [ "$v" = "pass" ] && echo "  ok:   verdict clean wiring -> pass" || { echo "  FAIL: verdict for clean wiring expected pass got ${v:-<none>}"; F=1; }
# Verdict skip: workspace root cannot be entered.
env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" WORKSPACE_ROOT="$TMP/missing-root" bash "$T" >/dev/null 2>&1
v=$(last_verdict 2>/dev/null || true); [ "$v" = "skip" ] && echo "  ok:   verdict missing workspace -> skip" || { echo "  FAIL: verdict for missing workspace expected skip got ${v:-<none>}"; F=1; }
real_test_rows=$(grep -F '"runtime_hint":"'"$TEST_HINT"'"' "$REAL_LOG" 2>/dev/null | wc -l | tr -d ' ')
[ "${real_test_rows:-0}" = "0" ] && echo "  ok:   real hook fire log has no fixture rows" || { echo "  FAIL: fixture rows reached the real hook fire log: $real_test_rows"; F=1; }
[ $F -eq 0 ] && echo "test-tracker-check-banner: OK" || { echo "test-tracker-check-banner: FAILED"; exit 1; }
