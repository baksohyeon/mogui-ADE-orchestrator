#!/bin/bash
set -u

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
python3 -I - "$ROOT" <<'PY' || exit 1
import contextlib
import io
import json
import os
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(sys.argv[1])
sys.path.insert(0, str(root / "scripts" / "lib"))
from model_facts import classify, family, load_facts, worker_default


def check(condition, message):
    if not condition:
        raise AssertionError(message)


check(family("gpt-5.6-luna") == "gpt-luna", "gpt family")
check(family("claude-opus-5-5") == "claude-opus", "opus family")
check(family("claude-haiku-4-5-20251001") == "claude-haiku", "haiku family")
check(family("opus") == "opus", "bare alias family")

policy = {
    "family_rules": {
        "claude-opus": "top",
        "gpt-luna": "efficient",
        "gpt-astra": "top",
    },
    "worker_default_class": "efficient",
}
klass, basis = classify("claude-opus-5-5", policy, {"claude-opus-5-5": {"class": "efficient"}})
check((klass, basis) == ("efficient", "override"), "override beats family")
check(classify("CLAUDE-OPUS-6", policy, {}) == ("top", "family:claude-opus"), "case insensitive family")
check(classify("totally-new-x1", policy, {}) == ("unknown", "unknown"), "unknown family")

with tempfile.TemporaryDirectory(prefix="model-facts-test-") as temp:
    temp_path = Path(temp)
    fake_orca = temp_path / "fake-orca"
    fixture = root / "scripts" / "fixtures" / "orca-agent-models" / "codex.json"
    fake_orca.write_text(
        "#!/bin/sh\n"
        "if [ \"$1\" = --version ]; then printf 'orca 1.4.test\\n'; exit 0; fi\n"
        "if [ \"${MOGUI_FAKE_ORCA_FAIL:-0}\" = 1 ]; then exit 1; fi\n"
        "cat \"$MOGUI_MODEL_FIXTURE\"\n",
        encoding="utf-8",
    )
    fake_orca.chmod(fake_orca.stat().st_mode | stat.S_IXUSR)
    os.environ["MOGUI_ORCA_BIN"] = str(fake_orca)
    os.environ["MOGUI_MODEL_FIXTURE"] = str(fixture)
    cache = temp_path / "model-facts.json"

    live = load_facts("codex", cache_path=cache, window_seconds=3600, now=1000)
    check(live["source"] == "live", "live facts source")
    check(live["default"] == "gpt-6-astra", "live default")
    check(cache.exists(), "live facts cache")

    os.environ["MOGUI_FAKE_ORCA_FAIL"] = "1"
    cached = load_facts("codex", cache_path=cache, window_seconds=3600, now=1001)
    check(cached["source"] == "cache", "cache fallback source")
    check(cached["ids"] == live["ids"], "cache fallback ids")

    stale_warning = io.StringIO()
    with contextlib.redirect_stderr(stale_warning):
        stale = load_facts("codex", cache_path=cache, window_seconds=3600, now=100000)
    check(stale["source"] == "cache", "stale cache fallback source")
    check("stale" in stale_warning.getvalue().lower(), "stale cache warning")

    cache.write_text("{broken", encoding="utf-8")
    os.environ.pop("MOGUI_FAKE_ORCA_FAIL")
    warning = io.StringIO()
    with contextlib.redirect_stderr(warning):
        repaired = load_facts("codex", cache_path=cache, window_seconds=3600, now=1002)
    check(repaired["source"] == "live", "corrupt cache retries live")
    check("corrupt" in warning.getvalue().lower(), "corrupt cache warning")

    os.environ["MOGUI_FAKE_ORCA_FAIL"] = "1"
    cache.write_text("{broken", encoding="utf-8")
    no_facts = load_facts("codex", cache_path=cache, window_seconds=3600, now=1003)
    check(no_facts["source"] == "none", "corrupt cache with no live facts")

facts = {"ids": ["gpt-6-astra", "gpt-6.2-sol", "gpt-6-luna"], "default": "gpt-6-astra"}
choice, reason = worker_default("codex", facts, policy, {})
check(choice == "gpt-6-luna", "first efficient fallback")
check("efficient" in reason, "fallback reason")
choice, reason = worker_default(
    "codex",
    facts,
    policy,
    {"gpt-6-astra": {"class": "efficient"}},
)
check(choice == "gpt-6-astra", "efficient Orca default")
check("default" in reason.lower(), "default reason")

bad_env = os.environ.copy()
bad_env["MOGUI_MODEL_CLASSES"] = str(temp_path / "missing-model-classes.json")
bad_cli = subprocess.run(
    [sys.executable, str(root / "scripts" / "lib" / "model_facts.py"), "classify", "gpt-5.6-sol"],
    env=bad_env,
    capture_output=True,
    text=True,
    check=False,
)
check(bad_cli.returncode == 2, "unreadable overrides exit 2")
check("overrides" in bad_cli.stderr, "unreadable overrides warning")

ops_policy = json.loads((root / "model-tier-policy.json").read_text(encoding="utf-8"))
classes_path = root / "config" / "model-classes.json"
if classes_path.exists():
    ops_overrides = json.loads(classes_path.read_text(encoding="utf-8"))
    check(ops_policy["version"] == 2, "policy v2 compatibility shape")
    check(ops_policy["top_requires_reason"] is True, "top reason intent")
    check(ops_policy["worker_default_class"] == "efficient", "worker default intent")
    for expected_class, model_ids in ops_policy["tiers"].items():
        for model_id in model_ids:
            check(
                classify(model_id, ops_policy, ops_overrides) == (expected_class, "override"),
                f"v2 override preserves {model_id}",
            )
    for rule_family, expected_class in ops_policy["family_rules"].items():
        parts = rule_family.split("-")
        candidate = f"{rule_family}-9" if len(parts) == 1 else "-".join(parts[:-1] + ["9", parts[-1]])
        check(
            classify(candidate, ops_policy, {}) == (expected_class, f"family:{rule_family}"),
            f"family rule covers {candidate}",
        )
else:
    print("SKIP policy override assertions: config/model-classes.json is instance-owned")

print("PASS model facts helper")
PY

if [ ! -f "$ROOT/config/model-classes.json" ]; then
  echo "SKIP dispatch integration: template config/model-classes.json is instance-owned"
  exit 0
fi
if grep -Fq '{{OPS_REPO}}' "$ROOT/scripts/dispatch" || grep -Fq '{{RUNTIME_ROOT}}' "$ROOT/scripts/dispatch"; then
  echo "SKIP dispatch integration: template dispatch requires rendering"
  exit 0
fi
work=$(mktemp -d -t model-facts-dispatch-test)
trap 'rm -rf "${work:?}"' EXIT
mkdir -p "$work/bin" "$work/state" "$work/worktree" "$work/runtime/scripts" "$work/fixtures"
printf '# dispatch model facts test\n' > "$work/contract.md"

python3 - "$ROOT" "$work/fixtures" <<'PY'
import json
import sys
from pathlib import Path

root, output = map(Path, sys.argv[1:])
for agent in ("claude", "codex"):
    payload = json.loads((root / "scripts" / "fixtures" / "orca-agent-models" / f"{agent}.json").read_text())
    if agent == "claude":
        payload["result"]["models"].append({"id": "claude-opus-9", "isDefault": False})
    else:
        payload["result"]["models"].append({"id": "gpt-7-luna", "isDefault": False})
    (output / f"{agent}.json").write_text(json.dumps(payload) + "\n")
PY

cat > "$work/bin/orca" <<'BIN'
#!/bin/bash
if [ "$1 $2" = "agent models" ]; then
  agent=""
  for ((i=1; i<=$#; i++)); do
    eval "arg=\${$i}"
    if [ "$arg" = --agent ]; then
      next=$((i + 1))
      eval "agent=\${$next}"
    fi
  done
  cat "$MOGUI_MODEL_FACTS_TEST_FIXTURES/$agent.json"
  exit 0
fi
exit 1
BIN
chmod +x "$work/bin/orca"

cat > "$work/runtime/scripts/dispatch-gate" <<'BIN'
#!/bin/bash
if [ "${3:-}" = lock-path ]; then
  printf '%s\n' "$MOGUI_MODEL_FACTS_TEST_STATE/ledger.lock"
  exit 0
fi
if [ "${3:-}" = session-root ]; then
  printf '%s\n' "$MOGUI_MODEL_FACTS_TEST_STATE/sessions"
  exit 0
fi
if [ "${1:-}" = budget ]; then
  printf '%s\n' '{"token_budget":123,"tokens_basis":"total","source":"declared"}'
  exit 0
fi
printf '%s\n' '{"allow":true,"contract_sha":"abcdef0123456789"}'
BIN
chmod +x "$work/runtime/scripts/dispatch-gate"

run_dispatch() {
  MOGUI_MODEL_FACTS_TEST_FIXTURES="$work/fixtures" \
  MOGUI_MODEL_FACTS_TEST_STATE="$work/state" \
  MOGUI_ORCA_BIN="$work/bin/orca" \
  MOGUI_OPS_REPO="$ROOT" \
  MOGUI_RUNTIME_ROOT="$work/runtime" \
  MOGUI_STATE_DIR="$work/state" \
  MOGUI_MASTER_HOST_RUNTIME=cursor \
  ORCA_RELEASE_CHECK="$work/no-release-check" \
  PATH="$work/bin:$PATH" \
  bash "$ROOT/scripts/dispatch" --contract "$work/contract.md" --spec model-facts \
    --worktree "path:$work/worktree" --no-card test --check-only "$@" 2>&1
}

set +e
out=$(run_dispatch --runtime claude --model claude-opus-9)
rc=$?
set -e
[ "$rc" -eq 2 ] || { echo "FAIL dispatch top family should require approval (rc=$rc)" >&2; printf '%s\n' "$out" >&2; exit 1; }
printf '%s\n' "$out" | grep -q 'model class: top (family:claude-opus)' || { echo "FAIL top family class output" >&2; printf '%s\n' "$out" >&2; exit 1; }
printf '%s\n' "$out" | grep -q 'top tier needs owner approval' || { echo "FAIL top approval refusal" >&2; printf '%s\n' "$out" >&2; exit 1; }
echo "PASS dispatch top family requires approval"

out=$(run_dispatch --runtime codex --model gpt-7-luna)
printf '%s\n' "$out" | grep -q 'model class: efficient (family:gpt-luna)' || { echo "FAIL efficient family class output" >&2; printf '%s\n' "$out" >&2; exit 1; }
if printf '%s\n' "$out" | grep -q 'WARNING: unknown model'; then
  echo "FAIL efficient family should not warn" >&2
  printf '%s\n' "$out" >&2
  exit 1
fi
echo "PASS dispatch efficient family proceeds without unknown warning"

out=$(run_dispatch --runtime claude --model totally-new-x1)
printf '%s\n' "$out" | grep -q 'model class: unknown (unknown)' || { echo "FAIL unknown family class output" >&2; printf '%s\n' "$out" >&2; exit 1; }
printf '%s\n' "$out" | grep -q 'WARNING: unknown model' || { echo "FAIL unknown family warning" >&2; printf '%s\n' "$out" >&2; exit 1; }
echo "PASS dispatch unknown family warns and proceeds"

out=$(run_dispatch --runtime codex)
printf '%s\n' "$out" | grep -q '^model derived for runtime codex from tier policy: gpt-5.6-luna$' || { echo "FAIL codex derived default" >&2; printf '%s\n' "$out" >&2; exit 1; }
printf '%s\n' "$out" | grep -q '^model default: gpt-5.6-luna (policy efficient tier)$' || { echo "FAIL codex default value" >&2; printf '%s\n' "$out" >&2; exit 1; }
echo "PASS dispatch codex default matches main policy"

record_model_facts_fn=$(awk '$0 == "record_model_facts() {" { found=1 } found { print } found && $0 == "}" { exit }' "$ROOT/scripts/dispatch")
[ -n "$record_model_facts_fn" ] || { echo "FAIL record_model_facts function missing" >&2; exit 1; }
printf '%s\n' '{"decision":"ALLOW","job_id":"disp-facts"}' > "$work/model-facts-ledger.jsonl"
{
  echo 'set -u'
  printf 'LEDGER=%q DISP=disp-facts MODEL_CLASS_BASIS=family:gpt-luna FACTS_SOURCE=live CHECK_ONLY=0\n' "$work/model-facts-ledger.jsonl"
  echo 'ledger_locked_command() { "$@"; }'
  printf '%s\n' "$record_model_facts_fn"
  echo 'record_model_facts'
} > "$work/record-model-facts.sh"
bash "$work/record-model-facts.sh" || { echo "FAIL record_model_facts writes class basis and facts source" >&2; exit 1; }
python3 - "$work/model-facts-ledger.jsonl" <<'PY'
import json
import sys
from pathlib import Path

row = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()[0])
assert row["model_class_basis"] == "family:gpt-luna"
assert row["facts_source"] == "live"
PY
echo "PASS record_model_facts writes class basis and facts source"

WORKSPACE_ROOT=$(cd "$ROOT/../../../.." 2>/dev/null && pwd || true)
REAL_RUNTIME_ROOT="${MOGUI_RUNTIME_ROOT:-$WORKSPACE_ROOT/mogui-ADE-orchestrator}"
if [ -x "$REAL_RUNTIME_ROOT/scripts/dispatch-gate" ]; then
  real_worktree="$work/real-worktree"
  real_state="$work/real-state"
  mkdir -p "$real_worktree" "$real_state"
  real_contract="$ROOT/contracts/2026-12-04-model-facts-from-orca-r2.md"
  if [ -f "$real_contract" ]; then
    set +e
    real_out=$(MOGUI_OPS_REPO="$ROOT" MOGUI_RUNTIME_ROOT="$REAL_RUNTIME_ROOT" MOGUI_STATE_DIR="$real_state" \
      MOGUI_MASTER_HOST_RUNTIME=claude bash "$ROOT/scripts/dispatch" --contract "$real_contract" \
      --spec model-facts-round2 --worktree "path:$real_worktree" --no-card test --check-only --runtime codex 2>&1)
    real_rc=$?
    set -e
    [ "$real_rc" -eq 0 ] || { echo "FAIL real dispatch gate (rc=$real_rc)" >&2; printf '%s\n' "$real_out" >&2; exit 1; }
    echo "PASS real dispatch gate check-only"
  else
    echo "SKIP real dispatch gate check-only (contract fixture absent)"
  fi
else
  echo "SKIP real dispatch gate check-only (template checkout absent)"
fi
