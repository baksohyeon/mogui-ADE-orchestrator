#!/usr/bin/env bash
# Compare the output framing of every tracker double that models bd reads.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 2
T="$(mktemp -d)" || exit 2
trap 'rm -rf "${T:?}"' EXIT
DISPATCH_CARD_TEST="scripts/test-dispatch-card.sh"
PR_DONE_TEST="scripts/test-pr-done.sh"
DISPATCH_UNAVAILABLE_TEST="scripts/test-dispatch-unavailable-runtime.sh"
DISPATCH_RUNTIME_TEST="scripts/test-dispatch-runtime.sh"
BD_FAKES_TEST="scripts/test-bd-fakes-match-real.sh"
DISPATCH_REJECTED_TEST="scripts/test-dispatch-rejected-model.sh"
DISPATCH_CLOUD_MEMORY_TEST="scripts/test-dispatch-cloud-memory-dialog.sh"
FAKE_BD_FIXTURE="scripts/fixtures/fake_bd.py"
F=0

ok() { printf '  ok:   %s\n' "$*"; }
fail() { printf '  FAIL: %s\n' "$*" >&2; F=1; }
skip() {
  if [ "$F" -ne 0 ]; then
    printf 'test-bd-fakes-match-real: FAIL\n' >&2
    exit 1
  fi
  printf 'SKIP: %s\n' "$*"
  exit 0
}

run_capture() {
  local stdout_path="$1" stderr_path="$2"
  shift 2
  "$@" >"$stdout_path" 2>"$stderr_path"
  CAPTURE_RC=$?
}

json_first_id() {
  python3 - "$1" <<'PY'
import json
import sys

try:
    payload = json.loads(open(sys.argv[1], encoding="utf-8").read())
except (OSError, ValueError, json.JSONDecodeError):
    raise SystemExit(0)

if isinstance(payload, list):
    items = payload
elif isinstance(payload, dict) and isinstance(payload.get("issues"), list):
    items = payload["issues"]
else:
    items = [payload]
for item in items:
    if isinstance(item, dict) and isinstance(item.get("id"), str) and item["id"].strip():
        print(item["id"].strip())
        break
PY
}

json_first_memory_key() {
  python3 - "$1" <<'PY'
import json
import re
import sys

try:
    payload = json.loads(open(sys.argv[1], encoding="utf-8").read())
except (OSError, ValueError, json.JSONDecodeError):
    raise SystemExit(0)

if isinstance(payload, dict) and isinstance(payload.get("memories"), dict):
    values = payload["memories"]
elif isinstance(payload, dict):
    values = payload
elif isinstance(payload, list):
    values = {
        str(item["key"]): item
        for item in payload
        if isinstance(item, dict) and isinstance(item.get("key"), str)
    }
else:
    values = {}

for key in values:
    if key != "schema_version" and re.fullmatch(r"[A-Za-z0-9._-]+", str(key)):
        print(key)
        break
PY
}

signature() {
  local label="$1" stdout_path="$2" stderr_path="$3" rc="$4" probe_key="${5:-}"
  python3 - "$label" "$stdout_path" "$stderr_path" "$rc" "$probe_key" <<'PY'
import json
import sys

label, stdout_path, stderr_path, rc, probe_key = sys.argv[1:]
stdout = open(stdout_path, "rb").read()
stderr = open(stderr_path, "rb").read()
stdout_text = stdout.decode("utf-8", errors="replace")
stderr_text = stderr.decode("utf-8", errors="replace")

try:
    value = json.loads(stdout_text) if stdout_text else None
except ValueError:
    value = None

if not stdout_text:
    framing = "empty"
    json_kind = "none"
elif isinstance(value, list):
    framing = "json-array"
    json_kind = "array"
elif isinstance(value, dict):
    framing = "json-object"
    json_kind = "object"
elif value is not None:
    framing = "json-scalar"
    json_kind = "scalar"
else:
    framing = "text"
    json_kind = "none"

if label.startswith("recall-") and framing.startswith("json-"):
    framing = "text"
    json_kind = "none"

stderr_lines = stderr_text.splitlines()
if probe_key:
    stderr_lines = [line.replace(probe_key, "<key>") for line in stderr_lines]

record = {
    "label": label,
    "rc": int(rc),
    "stdout_framing": framing,
    "stdout_json_kind": json_kind,
    "stdout_pretty": bool(json_kind != "none" and len(stdout_text.splitlines()) > 1),
    "stdout_trailing_newline": stdout.endswith(b"\n"),
    "stderr_lines": stderr_lines,
    "stderr_trailing_newline": stderr.endswith(b"\n"),
}
print(json.dumps(record, sort_keys=True, separators=(",", ":")))
PY
}

: >"$T/empty-recall.out"
: >"$T/empty-recall.err"
empty_recall_shape="$(signature recall-absent "$T/empty-recall.out" "$T/empty-recall.err" 1 absent-key)"
if printf '%s' "$empty_recall_shape" | grep -Fq '"stdout_framing":"empty"' \
    && printf '%s' "$empty_recall_shape" | grep -Fq '"stdout_json_kind":"none"'; then
  ok "empty recall keeps empty output framing"
else
  fail "empty recall was converted to text output framing"
fi

extract_bd_stub() {
  local source="$1" destination="$2"
  awk '/cat >.*\/bd[\047\"]?[[:space:]]*<<[[:space:]]*[\047\"]?BIN[\047\"]?[[:space:]]*$/ { capture=1; delimiter="BIN"; next } /cat >.*\/bd[\047\"]?[[:space:]]*<<[[:space:]]*[\047\"]?EOF[\047\"]?[[:space:]]*$/ { capture=1; delimiter="EOF"; next } capture && $0 == delimiter { exit } capture { print }' \
    "$source" >"$destination"
  chmod +x "$destination"
  [ -s "$destination" ]
}

assert_refusal() {
  local fake="$1" command_name="$2" expected="$3" stdout_path="$4" stderr_path="$5"
  shift 5
  run_capture "$stdout_path" "$stderr_path" "$@"
  local actual
  actual="$(cat "$stderr_path")"
  if [ "$CAPTURE_RC" -eq 1 ] && [ "$actual" = "$expected" ] && [ ! -s "$stdout_path" ]; then
    ok "$fake $command_name refusal matches the expected refusal text"
  else
    fail "$fake $command_name refusal differs (expected $expected, rc 1, got rc $CAPTURE_RC: $actual)"
  fi
}

PRE_CARD="mgm-bd-fakes-placeholder"
PRE_HOLDER="shape-holder"
PRE_ACTOR="shape-dispatcher"
PRE_FAKE_STATE="$T/pre-fake-bd-state.json"
python3 - "$PRE_FAKE_STATE" "$PRE_CARD" <<'PY'
import json
import sys

state_path, card = sys.argv[1:]
state = {"issues": {card: {"id": card, "status": "open"}}, "memories": {}, "kv": {}, "audit": {}}
with open(state_path, "w", encoding="utf-8") as stream:
    json.dump(state, stream, ensure_ascii=False)
PY

PRE_UNKNOWN_CARD="mgm-bd-fakes-pre-skip-missing-${BASHPID:-$$}"
pre_missing_status=0
env FAKE_BD_STATE="$PRE_FAKE_STATE" python3 "$FAKE_BD_FIXTURE" show "$PRE_UNKNOWN_CARD" --json \
  >"$T/pre-fake-missing-show.out" 2>"$T/pre-fake-missing-show.err" || pre_missing_status=$?
if [ "$pre_missing_status" -eq 1 ] && [ ! -s "$T/pre-fake-missing-show.out" ]; then
  ok "pre-skip fake_bd.py rejects an unknown card"
else
  fail "pre-skip fake_bd.py accepted an unknown card (rc $pre_missing_status)"
fi

DISPATCH_STUB="$T/dispatch-bd"
PR_DONE_STUB="$T/pr-done-bd"
DISPATCH_UNAVAILABLE_STUB="$T/dispatch-unavailable-bd"
DISPATCH_RUNTIME_STUB="$T/dispatch-runtime-bd"
DISPATCH_REJECTED_STUB="$T/dispatch-rejected-bd"
DISPATCH_CLOUD_MEMORY_STUB="$T/dispatch-cloud-memory-bd"
if ! extract_bd_stub "$DISPATCH_CLOUD_MEMORY_TEST" "$DISPATCH_CLOUD_MEMORY_STUB"; then
  fail "could not extract the dispatch-cloud-memory-dialog bd stub before the real bd probe"
else
  ok "dispatch-cloud-memory-dialog bd stub extracted before the real bd probe"
fi
if ! extract_bd_stub "$DISPATCH_REJECTED_TEST" "$DISPATCH_REJECTED_STUB"; then
  fail "could not extract the dispatch-rejected-model bd stub before the real bd probe"
else
  ok "dispatch-rejected-model bd stub extracted before the real bd probe"
fi
if ! extract_bd_stub "$DISPATCH_CARD_TEST" "$DISPATCH_STUB"; then
  fail "could not extract the dispatch-card bd stub before the real bd probe"
else
  ok "dispatch-card bd stub extracted before the real bd probe"
fi
if ! extract_bd_stub "$PR_DONE_TEST" "$PR_DONE_STUB"; then
  fail "could not extract the pr-done bd stub before the real bd probe"
else
  ok "pr-done bd stub extracted before the real bd probe"
fi
if ! extract_bd_stub "$DISPATCH_UNAVAILABLE_TEST" "$DISPATCH_UNAVAILABLE_STUB"; then
  fail "could not extract the dispatch-unavailable-runtime bd stub before the real bd probe"
else
  ok "dispatch-unavailable-runtime bd stub extracted before the real bd probe"
fi
if ! extract_bd_stub "$DISPATCH_RUNTIME_TEST" "$DISPATCH_RUNTIME_STUB"; then
  fail "could not extract the dispatch-runtime bd stub before the real bd probe"
else
  ok "dispatch-runtime bd stub extracted before the real bd probe"
fi
if ! grep -Fq 'if [ "${1:-}" = recall ]; then' "$PR_DONE_STUB" \
    || grep -Fq 'make_repo()' "$PR_DONE_STUB"; then
  fail "heredoc delimiter extraction did not isolate the pr-done bd stub"
else
  ok "failability: matching BIN anywhere in the opener would capture the pr-done test instead of its bd stub"
fi

CLAIM_REFUSAL='issue claimed by a different actor: %s is held by %s'
CLOSE_REFUSAL='cannot close %s: assignee is "%s", actor is "%s"'
export CARD_LOG="$T/pre-dispatch-card.log" TEST_LOG="$T/pre-pr-done.log"
assert_refusal dispatch-card update \
  "$(printf "$CLAIM_REFUSAL" "$PRE_CARD" "$PRE_HOLDER")" "$T/pre-dispatch-claim.out" "$T/pre-dispatch-claim.err" \
  env BD_HOLDER="$PRE_HOLDER" "$DISPATCH_STUB" update "$PRE_CARD" --claim --actor "$PRE_ACTOR"
assert_refusal dispatch-card unclaim \
  "$(printf "$CLAIM_REFUSAL" "$PRE_CARD" "$PRE_HOLDER")" "$T/pre-dispatch-unclaim.out" "$T/pre-dispatch-unclaim.err" \
  env BD_HOLDER="$PRE_HOLDER" "$DISPATCH_STUB" unclaim "$PRE_CARD" --actor "$PRE_ACTOR"
assert_refusal pr-done close \
  "$(printf "$CLOSE_REFUSAL" "$PRE_CARD" "$PRE_HOLDER" "$PRE_ACTOR")" "$T/pre-pr-close.out" "$T/pre-pr-close.err" \
  env BD_HOLDER="$PRE_HOLDER" "$PR_DONE_STUB" close "$PRE_CARD" --reason merge --actor "$PRE_ACTOR"

if ! command -v rg >/dev/null 2>&1; then
  fail "stub scan requires rg"
  pre_stub_candidates=""
elif ! pre_stub_candidates="$(rg -l --glob '*.sh' --glob '*.py' 'cat >.*bin/bd|BD_STUB=|cat >.*[/]bd' scripts)"; then
  fail "stub scan failed"
  pre_stub_candidates=""
fi
if ! printf '%s\n' "$pre_stub_candidates" | grep -Fxq "$BD_FAKES_TEST"; then
  fail "stub scan sentinel missing: scanner returned no self-match"
fi
for candidate in $pre_stub_candidates; do
  case "$candidate" in
    "$DISPATCH_CARD_TEST"|"$PR_DONE_TEST"|"$DISPATCH_UNAVAILABLE_TEST"|"$DISPATCH_RUNTIME_TEST"|"$DISPATCH_REJECTED_TEST"|"$DISPATCH_CLOUD_MEMORY_TEST") ;;
    "$FAKE_BD_FIXTURE") ;;
    "$BD_FAKES_TEST") ;;
    scripts/test-compact-rehydration-hook.sh|scripts/test-harness-selfcheck-boot-integrity.sh|scripts/test-harness-selfcheck-grading.sh|scripts/test-hook-verdict.sh) ;;
    scripts/test-dispatch-wrapper-properties.sh) ;;
    *) fail "unlisted bd stub $candidate is not checked against real bd output shapes" ;;
  esac
done

if ! command -v bd >/dev/null 2>&1; then
  skip "real bd is not on PATH"
fi

if ! bd where >"$T/where.out" 2>"$T/where.err"; then
  skip "real bd store is unreachable"
fi

capture_baseline() {
  local name="$1" probe_key="$2" allow_failure="${3:-0}"
  shift 3
  run_capture "$T/real-$name.out" "$T/real-$name.err" "$@"
  if [ "$CAPTURE_RC" -ne 0 ] && [ "$allow_failure" -ne 1 ]; then
    skip "real bd store is unreachable while probing $name"
  fi
  signature "$name" "$T/real-$name.out" "$T/real-$name.err" "$CAPTURE_RC" "$probe_key" >"$T/real-$name.shape"
}

run_capture "$T/open-cards.out" "$T/open-cards.err" bd list --status=open --json
[ "$CAPTURE_RC" -eq 0 ] || skip "real bd store is unreachable while finding an open card"
CARD="$(json_first_id "$T/open-cards.out")"
[ -n "$CARD" ] || skip "real bd returned no known open card"

run_capture "$T/memories.out" "$T/memories.err" bd memories --json
[ "$CAPTURE_RC" -eq 0 ] || skip "real bd store is unreachable while finding a present memory"
MEMORIES_RC="$CAPTURE_RC"
PRESENT_KEY="$(json_first_memory_key "$T/memories.out")"
[ -n "$PRESENT_KEY" ] || skip "real bd returned no present memory key"

PRESENT_VALUE="shape-value"
ABSENT_KEY="bd-fakes-match-real-absent-${BASHPID:-$$}"

capture_baseline show "" 0 bd show "$CARD" --json
capture_baseline recall-present "$PRESENT_KEY" 0 bd recall "$PRESENT_KEY"
capture_baseline recall-absent "$ABSENT_KEY" 1 bd recall "$ABSENT_KEY"
signature memories "$T/memories.out" "$T/memories.err" "$MEMORIES_RC" "" >"$T/real-memories.shape"

run_capture "$T/real-kv-absent.out" "$T/real-kv-absent.err" bd kv get "$ABSENT_KEY"
if [ "$CAPTURE_RC" -eq 0 ]; then
  skip "chosen kv probe key is present in real bd"
fi
signature kv-absent "$T/real-kv-absent.out" "$T/real-kv-absent.err" "$CAPTURE_RC" "$ABSENT_KEY" >"$T/real-kv-absent.shape"

compare_shape() {
  local fake="$1" command_name="$2" baseline="$3" probe_key="$4" stdout_path="$5" stderr_path="$6"
  shift 6
  run_capture "$stdout_path" "$stderr_path" "$@"
  local actual
  actual="$(signature "$command_name" "$stdout_path" "$stderr_path" "$CAPTURE_RC" "$probe_key")"
  local expected
  expected="$(cat "$baseline")"
  if [ "$actual" = "$expected" ]; then
    ok "$fake $command_name matches real bd output shape"
  else
    fail "$fake $command_name shape differs (expected $expected, got $actual)"
  fi
}

FAKE_STATE="$T/fake-bd-state.json"
python3 - "$FAKE_STATE" "$CARD" "$PRESENT_KEY" "$PRESENT_VALUE" <<'PY'
import json
import sys

state_path, card, key, value = sys.argv[1:]
state = {
    "issues": {card: {"id": card, "status": "open"}},
    "memories": {key: value},
    "kv": {},
    "audit": {},
}
with open(state_path, "w", encoding="utf-8") as stream:
    json.dump(state, stream, ensure_ascii=False)
PY

compare_shape fixture-fake_bd.py show "$T/real-show.shape" "" "$T/fake-show.out" "$T/fake-show.err" \
  env FAKE_BD_STATE="$FAKE_STATE" python3 "$FAKE_BD_FIXTURE" show "$CARD" --json
compare_shape fixture-fake_bd.py recall-present "$T/real-recall-present.shape" "$PRESENT_KEY" "$T/fake-recall-present.out" "$T/fake-recall-present.err" \
  env FAKE_BD_STATE="$FAKE_STATE" python3 "$FAKE_BD_FIXTURE" recall "$PRESENT_KEY"
compare_shape fixture-fake_bd.py recall-absent "$T/real-recall-absent.shape" "$ABSENT_KEY" "$T/fake-recall-absent.out" "$T/fake-recall-absent.err" \
  env FAKE_BD_STATE="$FAKE_STATE" python3 "$FAKE_BD_FIXTURE" recall "$ABSENT_KEY"
compare_shape fixture-fake_bd.py memories "$T/real-memories.shape" "" "$T/fake-memories.out" "$T/fake-memories.err" \
  env FAKE_BD_STATE="$FAKE_STATE" python3 "$FAKE_BD_FIXTURE" memories --json
compare_shape fixture-fake_bd.py kv-absent "$T/real-kv-absent.shape" "$ABSENT_KEY" "$T/fake-kv.out" "$T/fake-kv.err" \
  env FAKE_BD_STATE="$FAKE_STATE" python3 "$FAKE_BD_FIXTURE" kv get "$ABSENT_KEY"

export BD_SHAPE_PRESENT_KEY="$PRESENT_KEY" BD_SHAPE_VALUE="$PRESENT_VALUE" BD_SHAPE_ABSENT_KEY="$ABSENT_KEY"
export CARD_LOG="$T/dispatch-card.log" TEST_LOG="$T/pr-done.log"

for fake_spec in \
  "dispatch-card:$DISPATCH_STUB" \
  "pr-done:$PR_DONE_STUB" \
  "dispatch-unavailable-runtime:$DISPATCH_UNAVAILABLE_STUB" \
  "dispatch-runtime:$DISPATCH_RUNTIME_STUB" \
  "dispatch-rejected-model:$DISPATCH_REJECTED_STUB" \
  "dispatch-cloud-memory-dialog:$DISPATCH_CLOUD_MEMORY_STUB"; do
  fake="${fake_spec%%:*}"
  stub="${fake_spec#*:}"
  compare_shape "$fake" show "$T/real-show.shape" "" "$T/$fake-show.out" "$T/$fake-show.err" \
    "$stub" show "$CARD" --json
  compare_shape "$fake" recall-present "$T/real-recall-present.shape" "$PRESENT_KEY" "$T/$fake-recall-present.out" "$T/$fake-recall-present.err" \
    "$stub" recall "$PRESENT_KEY"
  compare_shape "$fake" recall-absent "$T/real-recall-absent.shape" "$ABSENT_KEY" "$T/$fake-recall-absent.out" "$T/$fake-recall-absent.err" \
    "$stub" recall "$ABSENT_KEY"
  compare_shape "$fake" memories "$T/real-memories.shape" "" "$T/$fake-memories.out" "$T/$fake-memories.err" \
    "$stub" memories --json
  compare_shape "$fake" kv-absent "$T/real-kv-absent.shape" "$ABSENT_KEY" "$T/$fake-kv.out" "$T/$fake-kv.err" \
    "$stub" kv get "$ABSENT_KEY"
done

if [ "$F" -ne 0 ]; then
  exit 1
fi
printf 'PASS: bd fake output shapes match real bd\n'
