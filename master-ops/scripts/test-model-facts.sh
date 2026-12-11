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
from model_facts import ModelFactsConfigError, classify, family, load_facts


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
        "if [ \"$1\" = --version ]; then exit 2; fi\n"
        "if [ \"${MOGUI_FAKE_ORCA_FAIL:-0}\" = 1 ]; then exit 1; fi\n"
        "if [ \"$1\" = status ]; then printf '{\"result\":{\"runtime\":{\"appVersion\":\"%s\"}}}\\n' \"${MOGUI_FAKE_ORCA_VERSION:-1.4.test}\"; exit 0; fi\n"
        "if [ \"${MOGUI_FAKE_ORCA_MODELS_FAIL:-0}\" = 1 ]; then exit 1; fi\n"
        "cat \"$MOGUI_MODEL_FIXTURE\"\n",
        encoding="utf-8",
    )
    fake_orca.chmod(fake_orca.stat().st_mode | stat.S_IXUSR)
    os.environ["MOGUI_ORCA_BIN"] = str(fake_orca)
    os.environ["MOGUI_MODEL_FIXTURE"] = str(fixture)
    cache = temp_path / "model-facts.json"

    live = load_facts("codex", cache_path=cache, window_seconds=3600, now=1000)
    check(live["source"] == "live", "live facts source")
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

    # finding 3: a non-UTF-8 cache falls back like a corrupt one
    cache.write_bytes(b"\xff\xfe{\x00")
    warning = io.StringIO()
    with contextlib.redirect_stderr(warning):
        undecodable = load_facts("codex", cache_path=cache, window_seconds=3600, now=1004)
    check(undecodable["source"] == "none", "non-UTF-8 cache with no live facts")
    check("corrupt" in warning.getvalue().lower(), "non-UTF-8 cache warning")
    os.environ.pop("MOGUI_FAKE_ORCA_FAIL")
    cache.write_bytes(b"\xff\xfe{\x00")
    with contextlib.redirect_stderr(io.StringIO()):
        recovered = load_facts("codex", cache_path=cache, window_seconds=3600, now=1005)
    check(recovered["source"] == "live", "non-UTF-8 cache retries live")

    # finding 4: the cache is tied to the version `orca status --json` reports
    # (the fake exits 2 on --version, so a --version call would skip validation)
    load_facts("codex", cache_path=cache, window_seconds=3600, now=1006)
    os.environ["MOGUI_FAKE_ORCA_MODELS_FAIL"] = "1"
    same_version = load_facts("codex", cache_path=cache, window_seconds=3600, now=1007)
    check(same_version["source"] == "cache", "cache accepted at the same Orca version")
    os.environ["MOGUI_FAKE_ORCA_VERSION"] = "9.9.test"
    other_version = load_facts("codex", cache_path=cache, window_seconds=3600, now=1008)
    check(other_version["source"] == "none", "cache rejected after an Orca version change")
    os.environ.pop("MOGUI_FAKE_ORCA_MODELS_FAIL")
    os.environ.pop("MOGUI_FAKE_ORCA_VERSION")

cli = [sys.executable, str(root / "scripts" / "lib" / "model_facts.py")]


def run_cli(*args, classes=None):
    env = os.environ.copy()
    env["MOGUI_MODEL_POLICY"] = str(root / "model-tier-policy.json")
    if classes is not None:
        env["MOGUI_MODEL_CLASSES"] = str(classes)
    return subprocess.run([*cli, *args], env=env, capture_output=True, text=True, check=False)


with tempfile.TemporaryDirectory(prefix="model-facts-cfg-") as cfg:
    cfg_path = Path(cfg)

    # finding 1: an absent overrides file means "no overrides", not exit 2
    absent = run_cli("classify", "claude-opus-5-5", classes=cfg_path / "absent.json")
    check(absent.returncode == 0, f"absent overrides file keeps facts path (rc={absent.returncode})")
    check(absent.stdout.strip() == "top family:claude-opus", "absent overrides fall to family rule")

    # an unreadable (malformed) overrides file is still a config error
    malformed = cfg_path / "malformed.json"
    malformed.write_text("{broken", encoding="utf-8")
    bad_cli = run_cli("classify", "gpt-5.6-sol", classes=malformed)
    check(bad_cli.returncode == 2, "malformed overrides exit 2")
    check("overrides" in bad_cli.stderr, "malformed overrides warning")

    # finding 2: an unrecognized class is a config error, never a silent skip
    typo = cfg_path / "typo.json"
    typo.write_text(json.dumps({"claude-opus-5-5": {"class": "topp"}}), encoding="utf-8")
    typo_cli = run_cli("classify", "claude-opus-5-5", classes=typo)
    check(typo_cli.returncode == 2, "override with unknown class exits 2")
    check("topp" in typo_cli.stderr, "override typo is named in the warning")
    try:
        classify("claude-opus-5-5", {"family_rules": {"claude-opus": "top"}}, {"claude-opus-5-5": {"class": "topp"}})
    except ModelFactsConfigError:
        pass
    else:
        raise AssertionError("classify must raise on an unrecognized override class")

# finding 5: the unused `default` path is gone from the helper CLI
removed = run_cli("default", "codex")
check(removed.returncode == 2, "default subcommand is removed")

policy_path = Path(os.environ.get("MOGUI_TEST_MODEL_POLICY", root / "model-tier-policy.json"))
ops_policy = json.loads(policy_path.read_text(encoding="utf-8"))
# The efficient list is ordered for unnamed runtime selection: the first Claude ids are Sonnet,
# while both Haiku ids remain available to an explicit model selection.
efficient_claude = [model_id for model_id in ops_policy["tiers"]["efficient"] if model_id.startswith("claude-")]
check(efficient_claude[:2] == ["claude-sonnet-5-5", "claude-sonnet-5"], "Claude efficient defaults lead with Sonnet")
check(efficient_claude[2:4] == ["claude-haiku-4-5", "claude-haiku-4-5-20251001"], "Haiku remains reachable explicitly")
check(classify("claude-haiku-4-5", ops_policy, {}) == ("efficient", "family:claude-haiku"), "explicit Haiku remains efficient")
classes_path = root / "config" / "model-classes.json"
if classes_path.exists():
    ops_overrides = json.loads(classes_path.read_text(encoding="utf-8"))
    # finding 9: fixtures ship to the public template, so no live capture identity
    for fixture_file in sorted((root / "scripts" / "fixtures" / "orca-agent-models").glob("*.json")):
        fixture_doc = json.loads(fixture_file.read_text(encoding="utf-8"))
        check(fixture_doc["id"] == "fixture", f"{fixture_file.name} request id is neutral")
        check(fixture_doc["_meta"]["runtimeId"] == "fixture-runtime", f"{fixture_file.name} runtime id is neutral")
        check(fixture_doc["result"]["fetchedAt"] == 0, f"{fixture_file.name} fetchedAt is neutral")
    check(ops_policy["version"] == 2, "policy v2 compatibility shape")
    check(ops_policy["top_requires_reason"] is True, "top reason intent")
    check("worker_default_class" not in ops_policy, "unused worker_default_class is dropped")
    for expected_class, model_ids in ops_policy["tiers"].items():
        for model_id in model_ids:
            klass, basis = classify(model_id, ops_policy, ops_overrides)
            check(klass == expected_class, f"v2 tiers preserve {model_id}")
            check(basis == "override" or basis.startswith("family:"), f"basis for {model_id}")
    # finding 10: an override that repeats what a family rule already says is noise
    for override_model, override in ops_overrides.items():
        check(
            classify(override_model, ops_policy, {}) != (override["class"], f"family:{family(override_model)}"),
            f"override duplicates a family rule: {override_model}",
        )
    # finding 7: sol and grok versions differ in class inside one family, so only
    # exact overrides can hold them; the policy notes record that reason
    for model_id, expected_class in {
        "gpt-5.6-sol": "top",
        "gpt-6.1-sol": "efficient",
        "grok-4.6": "top",
        "grok-4.5": "efficient",
    }.items():
        check(classify(model_id, ops_policy, ops_overrides) == (expected_class, "override"), f"{model_id} stays pinned")
        check(model_id in ops_overrides, f"{model_id} is an exact override")
    check("gpt-sol" not in ops_policy["family_rules"], "no gpt-sol family rule")
    check("grok" not in ops_policy["family_rules"], "no grok family rule")
    check("gpt-sol" in ops_policy["_notes"] and "grok" in ops_policy["_notes"], "notes say why sol and grok have no rule")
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

# finding 6: the gate reads top_requires_reason from the tier policy
sed 's/"top_requires_reason": true/"top_requires_reason": false/' "$ROOT/model-tier-policy.json" > "$work/policy-no-reason.json"
grep -q '"top_requires_reason": false' "$work/policy-no-reason.json" || { echo "FAIL policy copy did not flip top_requires_reason" >&2; exit 1; }
set +e
out=$(run_dispatch --runtime claude --model claude-opus-9 --tier-policy "$work/policy-no-reason.json")
rc=$?
set -e
if printf '%s\n' "$out" | grep -q 'top tier needs owner approval'; then
  echo "FAIL top_requires_reason=false should not demand a reason (rc=$rc)" >&2; printf '%s\n' "$out" >&2; exit 1
fi
printf '%s\n' "$out" | grep -q 'model class: top (family:claude-opus)' || { echo "FAIL top class output without reason gate" >&2; printf '%s\n' "$out" >&2; exit 1; }
echo "PASS dispatch top tier skips the reason when the policy says so"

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
