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
INSTANCE_PARSE_PREFIX="instance config parse failed:"
CONFIG="$TMP/instance-runtime.json"
BASE_SETTINGS="$TMP/settings.json"
SETTINGS3="$TMP/settings3.json"
MALFORMED_INSTANCE="$TMP/malformed-instance.json"
CHOICE_HOOKS="$TMP/choice-hooks"
SETTINGS4="$TMP/settings4.json"
FIXTURE_HOOKS="$TMP/hooks"
FIXTURE_PATH="$TMP/bin:$PATH"
printf '%s\n' '{}' > "$CONFIG"
mkdir -p "$FIXTURE_HOOKS" "$TMP/bin"; for n in a-guard.sh b-warn.sh c-unwired.sh tracker-check.sh; do : > "$FIXTURE_HOOKS/$n"; done
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s/%s/.beads"\n' "$TMP" "$OPS_BASENAME" > "$TMP/bin/bd"; chmod +x "$TMP/bin/bd"
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"command":"bash /x/hooks/a-guard.sh"}]}]}}' > "$BASE_SETTINGS"
out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$BASE_SETTINGS" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null | grep '^\[protections\]')
[ ! -e "$TMP/.beads" ] && echo "  ok:   root without .beads still reaches the protections banner" || { echo "  FAIL: fixture unexpectedly created .beads"; F=1; }
case "$out" in *"wired: a-guard"*) echo "  ok:   wired hook named active";; *) echo "  FAIL: '$out'"; F=1;; esac
case "$out" in *"NOT WIRED: b-warn"*) echo "  ok:   shipped-but-unwired hook named NOT WIRED";; *) echo "  FAIL: unwired not named: '$out'"; F=1;; esac
wired_part=${out%%|*}; case "$wired_part" in *"b-warn"*) echo "  FAIL: unwired hook listed as wired: '$out'"; F=1;; *) echo "  ok:   unwired hook absent from the wired list";; esac
# A hook whose name appears in settings only inside a comment-like value, not as an invoked path, must stay NOT WIRED.
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"command":"bash /x/hooks/a-guard.sh"},{"command":"echo see-also-b-warn.sh-disabled"}]}]}}' > "$TMP/settings2.json"
out2=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/settings2.json" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null | grep '^\[protections\]')
case "${out2%%|*}" in *"b-warn"*) echo "  FAIL: mentioned-but-not-invoked hook counted as wired: '$out2'"; F=1;; *) echo "  ok:   mentioned-but-not-invoked hook stays NOT WIRED";; esac
# Malformed settings name the path and parser reason while retaining the hook inventory.
printf '{"hooks":[]}' > "$TMP/invalid-settings.json"
invalid_out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/invalid-settings.json" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null)
case "$invalid_out" in *"settings config could not be read ($TMP/invalid-settings.json): settings wiring parse failed: hooks must be an object"*"NOT WIRED:"*) echo "  ok:   malformed settings report path and parser reason while retaining hook inventory";; *) echo "  FAIL: malformed settings diagnostic or inventory missing: '$invalid_out'"; F=1;; esac
# A missing settings file is an unconfigured seat, not malformed JSON: every
# shipped hook should remain visible as NOT WIRED.
missing_out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/missing-settings.json" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null)
case "$missing_out" in *"NOT WIRED:"*) echo "  ok:   missing settings list shipped hooks as NOT WIRED";; *) echo "  FAIL: missing settings lost hook inventory: '$missing_out'"; F=1;; esac
# Malformed settings are reported as a warning while the hook inventory is retained.
for malformed_name in null-hooks false-hooks false-nested-hooks nonstring-command; do
  case "$malformed_name" in
    null-hooks) malformed_json='{"hooks":null}' ;;
    false-hooks) malformed_json='{"hooks":false}' ;;
    false-nested-hooks) malformed_json='{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":false}]}}' ;;
    nonstring-command) malformed_json='{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"command":false}]}]}}' ;;
  esac
  printf '%s\n' "$malformed_json" > "$TMP/$malformed_name.json"
  malformed_out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$TMP/$malformed_name.json" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null)
  case "$malformed_out" in *"settings config could not be read ($TMP/$malformed_name.json):"*) echo "  ok:   $malformed_name is rejected as malformed settings";; *) echo "  FAIL: $malformed_name was accepted: '$malformed_out'"; F=1;; esac
  case "$malformed_out" in *"NOT WIRED:"*) echo "  ok:   $malformed_name retains the hook inventory";; *) echo "  FAIL: $malformed_name lost the hook inventory: '$malformed_out'"; F=1;; esac
done
# A non-executable interpreter returns 126, which is the same startup failure
# class as a missing interpreter returning 127 and must not be mislabeled as
# invalid settings JSON.
NON_EXECUTABLE_PYTHON="$TMP/not-executable-python"
printf '#!/bin/sh\nexit 0\n' > "$NON_EXECUTABLE_PYTHON"
chmod 0644 "$NON_EXECUTABLE_PYTHON"
exit126_out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$BASE_SETTINGS" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" MOGUI_PYTHON="$NON_EXECUTABLE_PYTHON" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null)
case "$exit126_out" in *"MOGUI_PYTHON ("*"failed to execute"*) echo "  ok:   non-executable interpreter reports startup failure";; *) echo "  FAIL: exit 126 startup warning missing: '$exit126_out'"; F=1;; esac
case "$exit126_out" in *"NOT WIRED:"*) echo "  FAIL: non-executable interpreter produced a partial hook inventory: '$exit126_out'"; F=1;; esac
# An interpreter that runs and returns failure is also unavailable to the parser.
FALSE_PYTHON="$TMP/false-python"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$FALSE_PYTHON"
chmod +x "$FALSE_PYTHON"
false_python_out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_SETTINGS_FILE="$BASE_SETTINGS" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" MOGUI_PYTHON="$FALSE_PYTHON" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null)
case "$false_python_out" in *"undecided: MOGUI_PYTHON ($FALSE_PYTHON) failed to execute; hook-wiring check skipped"*) echo "  ok:   failing interpreter keeps the undecided hook-wiring result";; *) echo "  FAIL: failing interpreter result changed: '$false_python_out'"; F=1;; esac
case "$false_python_out" in *"NOT WIRED:"*) echo "  FAIL: failing interpreter produced a partial hook inventory: '$false_python_out'"; F=1;; esac
# An interpreter exit 2 without the parser prefix remains undecided without
# producing a partial hook inventory.
EXIT_TWO_PYTHON="$TMP/exit-two-python"
printf '#!/bin/sh\nexit 2\n' > "$EXIT_TWO_PYTHON"
chmod +x "$EXIT_TWO_PYTHON"
exit_two_python_out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_SETTINGS_FILE="$BASE_SETTINGS" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" MOGUI_PYTHON="$EXIT_TWO_PYTHON" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null)
case "$exit_two_python_out" in
  *"undecided: MOGUI_PYTHON ($EXIT_TWO_PYTHON) failed to execute; hook-wiring check skipped"*)
    case "$exit_two_python_out" in
      *"NOT WIRED:"*) echo "  FAIL: exit 2 interpreter produced a partial hook inventory: '$exit_two_python_out'"; F=1;;
      *) echo "  ok:   exit 2 without parser prefix stays undecided";;
    esac;;
  *) echo "  FAIL: exit 2 interpreter result changed: '$exit_two_python_out'"; F=1;;
esac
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
mout=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$BASE_SETTINGS" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$TMP/mutant.sh" 2>/dev/null | grep '^\[protections\]')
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
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"command":"bash /x/hooks/a-guard.sh"}]}]},"intentionally_unwired":{"b-warn.sh":"host settings must be ignored"}}' > "$SETTINGS3"
INTENTIONAL_CONFIG="$TMP/instance-intentional.json"
printf '%s\n' '{"intentionally_unwired_hooks":{"b-warn":"superseded by the blocking guard"}}' > "$INTENTIONAL_CONFIG"
out3=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$INTENTIONAL_CONFIG" MOGUI_SETTINGS_FILE="$SETTINGS3" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null | grep '^\[protections\]')
case "$out3" in *"unwired by choice: b-warn: superseded by the blocking guard"*) echo "  ok:   intentional unwiring names its reason";; *) echo "  FAIL: intentional unwiring missing reason: '$out3'"; F=1;; esac
case "$out3" in *"NOT WIRED: c-unwired"*) echo "  ok:   non-intentional unwiring remains a warning";; *) echo "  FAIL: non-intentional unwiring not warned: '$out3'"; F=1;; esac
# The established INSTANCE_RUNTIME_CONFIG alias remains a supported fallback when
# the newer MOGUI_INSTANCE_RUNTIME_CONFIG name is absent.
alias_out=$(env -u MOGUI_INSTANCE_RUNTIME_CONFIG INSTANCE_RUNTIME_CONFIG="$INTENTIONAL_CONFIG" MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_SETTINGS_FILE="$SETTINGS3" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null | grep '^\[protections\]')
case "$alias_out" in *"unwired by choice: b-warn: superseded by the blocking guard"*) echo "  ok:   INSTANCE_RUNTIME_CONFIG alias loads intentional unwiring";; *) echo "  FAIL: INSTANCE_RUNTIME_CONFIG alias was ignored: '$alias_out'"; F=1;; esac
# Malformed instance configuration keeps the banner undecided and names the
# configuration path and parser reason while retaining the hook inventory.
printf '%s\n' '{"intentionally_unwired_hooks":[]}' > "$MALFORMED_INSTANCE"
malformed_instance_out=$(env -u INSTANCE_RUNTIME_CONFIG MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$MALFORMED_INSTANCE" MOGUI_SETTINGS_FILE="$SETTINGS3" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null)
case "$malformed_instance_out" in *"instance config could not be read ($MALFORMED_INSTANCE): ${INSTANCE_PARSE_PREFIX} intentionally_unwired_hooks must be an object"*) echo "  ok:   malformed instance config reports its path and shape";; *) echo "  FAIL: malformed instance config diagnostic missing: '$malformed_instance_out'"; F=1;; esac
case "$malformed_instance_out" in *"NOT WIRED:"*"b-warn"*) echo "  ok:   malformed instance config retains the hook inventory";; *) echo "  FAIL: malformed instance config lost the hook inventory: '$malformed_instance_out'"; F=1;; esac
# Invalid instance-config JSON shape reports the parser prefix while retaining
# the shipped-hook inventory.
INVALID_INSTANCE_CONFIG="$TMP/invalid-instance.json"
printf '%s\n' '[]' > "$INVALID_INSTANCE_CONFIG"
invalid_instance_out=$(env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$INVALID_INSTANCE_CONFIG" MOGUI_SETTINGS_FILE="$SETTINGS3" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null)
case "$invalid_instance_out" in *"instance config could not be read ($INVALID_INSTANCE_CONFIG): ${INSTANCE_PARSE_PREFIX} instance config must be an object"*"NOT WIRED:"*) echo "  ok:   invalid instance JSON shape reports parser prefix while retaining hook inventory";; *) echo "  FAIL: invalid instance JSON diagnostic or inventory missing: '$invalid_instance_out'"; F=1;; esac
# A non-ASCII reason that cannot be encoded by the old parser still reports a warning and inventory.
NON_ASCII_INSTANCE_CONFIG="$TMP/non-ascii-instance.json"
printf '%s\n' '{"intentionally_unwired_hooks":{"b-warn":"bad \ud800 reason"}}' > "$NON_ASCII_INSTANCE_CONFIG"
non_ascii_instance_out=$(env -u BEADS_DIR -u PYTHONIOENCODING LC_ALL=C.UTF-8 MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_SETTINGS_FILE="$BASE_SETTINGS" MOGUI_INSTANCE_RUNTIME_CONFIG="$NON_ASCII_INSTANCE_CONFIG" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$T" 2>/dev/null)
case "$non_ascii_instance_out" in *"instance config could not be read ($NON_ASCII_INSTANCE_CONFIG): ${INSTANCE_PARSE_PREFIX}"*"NOT WIRED:"*) echo "  ok:   non-ASCII instance reason reports parser prefix while retaining hook inventory";; *) echo "  FAIL: non-ASCII instance reason diagnostic or inventory missing: '$non_ascii_instance_out'"; F=1;; esac
# An interpreter that parses settings but fails on the instance config stays
# undecided without a partial inventory. A mutant without the instance-config
# `exit 0` must print the inventory, which proves this row guards that line.
COUNT_FILE="$TMP/python-calls"; SECOND_FAILS_PYTHON="$TMP/second-fails-python"
printf '%s\n' '#!/usr/bin/env bash' "n=\$(cat '$COUNT_FILE' 2>/dev/null || echo 0); echo \$((n + 1)) > '$COUNT_FILE'" '[ "$n" -ge 1 ] && exit 1' 'exec python3 "$@"' > "$SECOND_FAILS_PYTHON"
chmod +x "$SECOND_FAILS_PYTHON"
second_parse_banner() { rm -f "$COUNT_FILE"; env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_SETTINGS_FILE="$BASE_SETTINGS" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" MOGUI_PYTHON="$SECOND_FAILS_PYTHON" PATH="$FIXTURE_PATH" bash "$1" 2>/dev/null; }
second_parse_out=$(second_parse_banner "$T")
case "$second_parse_out" in
  *"undecided: MOGUI_PYTHON ($SECOND_FAILS_PYTHON) failed to execute; hook-wiring check skipped"*)
    case "$second_parse_out" in *"NOT WIRED:"*) echo "  FAIL: instance-config interpreter failure produced a partial inventory: '$second_parse_out'"; F=1;; *) echo "  ok:   instance-config interpreter failure stays undecided";; esac;;
  *) echo "  FAIL: instance-config interpreter failure result changed: '$second_parse_out'"; F=1;;
esac
awk '/^    exit 0$/ { n++; if (n == 2) next } { print }' "$T" > "$TMP/mutant-no-exit.sh"
if cmp -s "$T" "$TMP/mutant-no-exit.sh"; then echo "FAIL: no-exit mutant not generated" >&2; exit 1; fi
case "$(second_parse_banner "$TMP/mutant-no-exit.sh")" in *"NOT WIRED:"*) echo "  ok:   failability: dropping the instance-config exit 0 prints a partial inventory";; *) echo "  FAIL: failability: no-exit mutant survived"; F=1;; esac
# A valid non-ASCII reason must survive an ASCII-only locale; a hook that does
# not force the interpreter encoding reports a parse failure instead.
UTF8_CONFIG="$TMP/utf8-instance.json"
printf '%s\n' '{"intentionally_unwired_hooks":{"b-warn":"café"}}' > "$UTF8_CONFIG"
utf8_banner() { env -u BEADS_DIR -u PYTHONIOENCODING LC_ALL=C PYTHONCOERCECLOCALE=0 PYTHONUTF8=0 MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_SETTINGS_FILE="$BASE_SETTINGS" MOGUI_INSTANCE_RUNTIME_CONFIG="$UTF8_CONFIG" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$1" 2>/dev/null; }
case "$(utf8_banner "$T")" in *"unwired by choice: b-warn: café"*) echo "  ok:   non-ASCII reason survives an ASCII-only locale";; *) echo "  FAIL: non-ASCII reason lost under an ASCII-only locale"; F=1;; esac
sed 's/^PY_ENCODING=.*/PY_ENCODING="ascii"/; s/; PY_ENCODING="utf-8"/; PY_ENCODING="ascii"/' "$T" > "$TMP/mutant-ascii.sh"
if cmp -s "$T" "$TMP/mutant-ascii.sh"; then echo "FAIL: ascii mutant not generated" >&2; exit 1; fi
case "$(utf8_banner "$TMP/mutant-ascii.sh")" in *"could not be read"*) echo "  ok:   failability: dropping the forced UTF-8 encoding breaks a non-ASCII reason";; *) echo "  FAIL: failability: encoding mutant survived"; F=1;; esac
# A deliberate omission is quiet when it is the only unwired shipped hook.
mkdir -p "$CHOICE_HOOKS"
: > "$CHOICE_HOOKS/b-warn.sh"
printf '%s\n' '{"hooks":{}}' > "$SETTINGS4"
env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$INTENTIONAL_CONFIG" MOGUI_SETTINGS_FILE="$SETTINGS4" MOGUI_HOOKS_DIR="$CHOICE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$T" >/dev/null 2>&1
v=$(last_verdict 2>/dev/null || true); [ "$v" = "pass" ] && echo "  ok:   intentional-only unwiring -> pass" || { echo "  FAIL: intentional-only unwiring expected pass got ${v:-<none>}"; F=1; }
# Verdict warn: unwired hooks emit NOT WIRED.
env -u BEADS_DIR MOGUI_HOOK_FIRE_LOG="$LOG" MOGUI_RUNTIME_HINT="$TEST_HINT" MOGUI_INSTANCE_RUNTIME_CONFIG="$CONFIG" MOGUI_SETTINGS_FILE="$BASE_SETTINGS" MOGUI_HOOKS_DIR="$FIXTURE_HOOKS" WORKSPACE_ROOT="$TMP" PATH="$FIXTURE_PATH" bash "$T" >/dev/null 2>&1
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
