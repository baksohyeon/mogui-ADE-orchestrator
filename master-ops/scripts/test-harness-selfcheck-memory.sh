#!/usr/bin/env bash
# Focused shell coverage for the memory block in harness-selfcheck.sh.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CURATE="$ROOT/scripts/memory-curate"
FAKE_BD="$ROOT/scripts/fixtures/fake_bd.py"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT
if ! TEST_PYTHON="$(python3 -c 'import sys; print(sys.executable)')" || [ -z "$TEST_PYTHON" ]; then
  echo 'FAIL: python3 is required to run this test' >&2
  exit 1
fi
export PATH="$(dirname "$TEST_PYTHON"):$PATH"
FAILED=0
requested_python="${MOGUI_PYTHON:-}"

resolve_harness_python() {
  local requested="$1" resolved directory basename
  if [[ "$requested" == */* ]]; then
    resolved="$requested"
  else
    resolved="$(command -v "$requested" 2>/dev/null || true)"
  fi
  [[ -n "$resolved" ]] || return 1
  if [[ "$resolved" != /* ]]; then
    directory="$(dirname -- "$resolved")" || return 1
    basename="$(basename -- "$resolved")" || return 1
    resolved="$(cd -- "$directory" && printf '%s/%s\n' "$(pwd -P)" "$basename")" || return 1
  fi
  [[ -x "$resolved" ]] || return 1
  printf '%s\n' "$resolved"
}

if [[ -n "$requested_python" ]]; then
  harness_python="$(resolve_harness_python "$requested_python" 2>/dev/null || true)"
  if [[ -z "$harness_python" ]]; then
    echo "FAIL: MOGUI_PYTHON is not executable: $requested_python" >&2
    exit 1
  fi
else
  harness_python="$TEST_PYTHON"
fi

# Each test owns its home, state, and release report paths.
export MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"
export HOME="$WORK/test-home"
export MOGUI_STATE_DIR="$WORK/test-state"
export STATE_DIR="$MOGUI_STATE_DIR"
export ORCA_RELEASE_STATE="$STATE_DIR/orca-release-state.json"
export ORCA_RELEASE_REPORT="$STATE_DIR/orca-release-report.md"
mkdir -p "$HOME" "$STATE_DIR"

expect_contains() {
  local haystack="$1" needle="$2" label="$3"
  if printf '%s\n' "$haystack" | grep -F -- "$needle" >/dev/null 2>&1; then
    echo "  ok:   $label"
  else
    echo "  FAIL: $label missing '$needle'"
    FAILED=1
  fi
}

if [[ -f "$ROOT/scripts/harness-selfcheck.sh" ]]; then
  expect_contains "$(grep -F 'Memory: not migrated (INFO)' "$ROOT/scripts/harness-selfcheck.sh")" \
    'Memory: not migrated (INFO)' 'absent memory is informational'
  expect_contains "$(grep -F 'memory_output=' "$ROOT/scripts/harness-selfcheck.sh")" \
    'memory_output=' 'self-check captures the curator result'
else
  echo '  ok:   harness-selfcheck.sh is instance-owned in this template checkout'
fi

if [[ -f "$ROOT/scripts/harness-selfcheck.sh" ]]; then
  fixture_ops="$WORK/ops"
  fixture_workspace="$WORK/workspace"
  fixture_home="$WORK/home"
  mkdir -p "$fixture_ops/scripts" "$fixture_workspace/.claude" "$fixture_home"
  printf '%s\n' '{}' >"$fixture_workspace/.claude/settings.json"
  ln -s "$harness_python" "$fixture_ops/scripts/python3"
  cp "$ROOT/scripts/harness-selfcheck.sh" "$fixture_ops/scripts/harness-selfcheck.sh"
  cp "$FAKE_BD" "$fixture_ops/scripts/bd"
  chmod +x "$fixture_ops/scripts/bd"
  # The Dolt remote check needs a reachable remote holding refs/dolt/data.
  dolt_remote="$WORK/dolt-remote.git"
  git init -q --bare "$dolt_remote"
  # A commit, as Dolt writes that ref, not an empty blob.
  dolt_seed="$WORK/dolt-seed"
  git init -q "$dolt_seed"
  git -C "$dolt_seed" -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m seed
  git -C "$dolt_seed" push -q "$dolt_remote" HEAD:refs/dolt/data
  mkdir -p "$fixture_ops/.beads"
  export FAKE_BD_DOLT_REMOTE="git+file://$dolt_remote"
  cat >"$fixture_ops/scripts/orca" <<'ORCA'
#!/bin/bash
if [ "${1:-}" = '--version' ]; then
  echo 'orca fixture 0.0.0'
  exit 0
fi
if [ "${1:-}" = 'search' ]; then
  printf '%s\n' '{"ok":true,"result":{"sessionsByAgent":{"claude":1,"codex":0}}}'
  exit 0
fi
exit 0
ORCA
  chmod +x "$fixture_ops/scripts/orca"
  cat >"$fixture_ops/scripts/ctx" <<'CTX'
#!/bin/bash
if [ "${1:-}" = "status" ]; then
  printf '%s\n' '{"daemon":{"jobs":{"core_refresh":{"progress":{"providers":["claude"]}}}}}'
  exit 0
fi
if [ "${1:-}" = "sources" ]; then
  printf '%s\n' 'all sources available'
  exit 0
fi
if [ "${1:-}" = "upgrade" ] && [ "${2:-}" = "status" ] && [ "${3:-}" = "--format" ] && [ "${4:-}" = "json" ]; then
  printf '%s\n' '{"current_version":"2.4.1","state":{"status":"up_to_date","latest_version":"2.4.1"}}'
  exit 0
fi
exit 1
CTX
  chmod +x "$fixture_ops/scripts/ctx"
  cat >"$fixture_ops/scripts/code-review-graph" <<'CRG'
#!/bin/bash
echo 'code-review-graph 2.4.0'
CRG
  chmod +x "$fixture_ops/scripts/code-review-graph"
  mkdir -p "$fixture_ops/.code-review-graph" "$fixture_ops/config"
  touch "$fixture_ops/.code-review-graph/graph.db"
  fixture_product="$WORK/fixture-product"
  mkdir -p "$fixture_product/.code-review-graph"
  touch "$fixture_product/.code-review-graph/graph.db"
  printf '%s\n' "{\"product_repositories\":[\"$fixture_product\"]}" >"$fixture_ops/config/instance-runtime.json"
  printf '%s\n' "{\"repos\":[{\"path\":\"$fixture_ops\",\"alias\":\"ops\"},{\"path\":\"$fixture_product\",\"alias\":\"fixture-product\"}]}" >"$fixture_home/registry.json"
  printf '%s\n' '{"mcpServers":{"ctx":{},"code-review-graph":{}}}' >"$fixture_home/.claude.json"
  printf '%s\n' '{"mcpServers":{"code-review-graph":{"command":"code-review-graph","args":["code-review-graph@2.4.0","serve"]}}}' >"$fixture_home/mcp-servers.json"
  printf '%s\n' '{"memories":{},"kv":{},"audit":{}}' >"$WORK/harness-state.json"
  export MOGUI_MASTER_HOST_RUNTIME=claude
  export CURATE_ARGS_FILE="$WORK/curate-args"
  harness_cmd=(
    env
    "OPS_DIR=$fixture_ops"
    "OPS_REPO=$fixture_ops"
    "WORKSPACE_ROOT=$fixture_workspace"
    "HOME=$fixture_home"
    "CLAUDE_MCP_CONFIG=$fixture_home/.claude.json"
    "CODE_REVIEW_GRAPH_REGISTRY=$fixture_home/registry.json"
    "MCP_SERVERS_CONFIG=$fixture_home/mcp-servers.json"
    "FAKE_BD_STATE=$WORK/harness-state.json"
    "CURATE_ARGS_FILE=$CURATE_ARGS_FILE"
    "MOGUI_PYTHON=$harness_python"
    "PATH=$fixture_ops/scripts:$PATH"
    "$fixture_ops/scripts/harness-selfcheck.sh"
  )
  harness_config="$fixture_ops/config/instance-runtime.json"
  harness_out=""
  harness_rc=0
  harness_out=$(MOGUI_INSTANCE_RUNTIME_CONFIG="$harness_config" "${harness_cmd[@]}" 2>&1) || harness_rc=$?
  expect_contains "$harness_out" 'Memory: not migrated (INFO)' 'self-check executes the absent-memory branch'
  expect_contains "$harness_out" 'Tracker: Dolt remote has refs/dolt/data' 'self-check reaches the Dolt probe and finds the seeded ref'
  [[ "$harness_rc" -ne 0 ]] && echo "  ok:   isolated self-check reports other fixture gaps (exit $harness_rc)" || \
    echo '  ok:   isolated self-check completed'
  mkdir -p "$fixture_ops/memory"
  cat >"$fixture_ops/scripts/memory-curate" <<'CURATE'
#!/bin/bash
echo 'curator input could not be measured' >&2
exit 2
CURATE
  chmod +x "$fixture_ops/scripts/memory-curate"
  harness_out=""
  harness_rc=0
  harness_out=$(MOGUI_INSTANCE_RUNTIME_CONFIG="$harness_config" "${harness_cmd[@]}" 2>&1) || harness_rc=$?
  expect_contains "$harness_out" 'Self-check summary: 1 blocking warning(s), 0 informational warning(s)' \
    'unmeasurable memory curator contributes to the warning summary'

  cat >"$fixture_ops/scripts/memory-curate" <<'CURATE'
#!/bin/bash
printf '%s\n' 'INFO I4 bd prime: SessionStart output is 7536 characters and will be cut by the host at the measured host inline size of 5897; use a compact .beads/PRIME.md to reduce workflow text'
printf '%s\n' 'Summary: 1 informational finding(s)'
exit 0
CURATE
  chmod +x "$fixture_ops/scripts/memory-curate"
  harness_out=""
  harness_rc=0
  harness_out=$(MOGUI_INSTANCE_RUNTIME_CONFIG="$harness_config" "${harness_cmd[@]}" 2>&1) || harness_rc=$?
expect_contains "$harness_out" 'will be cut by the host' \
    'a bd-prime size warning names host truncation and the PRIME.md remedy'
expect_contains "$harness_out" 'Self-check summary: 0 blocking warning(s), 1 informational warning(s)' \
    'a bd-prime size warning is informational'
expect_contains "$harness_out" 'Memory: 1 informational curator finding(s)' \
    'an INFO-only curator exit reports the finding in self-check output'

cat >"$fixture_ops/scripts/memory-curate" <<'CURATE'
#!/bin/bash
printf '%s\n' 'WARN I2 memory/MEMORY.md: derived index differs from Git bodies'
printf '%s\n' 'INFO I4 bd prime: SessionStart output is 7536 characters and will be cut by the host at the measured host inline size of 5897; use a compact .beads/PRIME.md to reduce workflow text'
printf '%s\n' 'Summary: 1 violation(s)'
exit 1
CURATE
chmod +x "$fixture_ops/scripts/memory-curate"
harness_out=""
harness_rc=0
harness_out=$(MOGUI_INSTANCE_RUNTIME_CONFIG="$harness_config" "${harness_cmd[@]}" 2>&1) || harness_rc=$?
expect_contains "$harness_out" 'Memory: WARN curator found invariant drift; boot continues for owner review' \
  'a WARN-plus-INFO curator run matches the installed summary pattern'
expect_contains "$harness_out" 'Self-check summary: 0 blocking warning(s), 1 informational warning(s)' \
  'a WARN-plus-INFO curator run remains an informational self-check result'

cat >"$fixture_ops/scripts/memory-curate" <<'CURATE'
#!/bin/bash
printf '%s\n' 'WARN I2 memory/MEMORY.md: derived index differs from Git bodies'
printf '%s\n' 'INFO I4 bd prime: SessionStart output is 7536 characters and will be cut by the host at the measured host inline size of 5897; use a compact .beads/PRIME.md to reduce workflow text'
printf '%s\n' 'Summary: 1 violation(s) trailing text'
exit 1
CURATE
chmod +x "$fixture_ops/scripts/memory-curate"
harness_out=""
harness_rc=0
harness_out=$(MOGUI_INSTANCE_RUNTIME_CONFIG="$harness_config" "${harness_cmd[@]}" 2>&1) || harness_rc=$?
expect_contains "$harness_out" 'BLOCK: Memory: curator exited unexpectedly (1)' \
  'a stub summary with trailing text remains blocking'
expect_contains "$harness_out" 'Self-check summary: 1 blocking warning(s), 0 informational warning(s)' \
  'a stub summary with trailing text updates the blocking summary'

cat >"$fixture_ops/scripts/memory-curate" <<'CURATE'
#!/bin/bash
printf '%s\n' 'WARN I4 bd prime: SessionStart output is missing memory headings: newest-rule'
printf '%s\n' 'Summary: 1 violation(s)'
exit 1
CURATE
chmod +x "$fixture_ops/scripts/memory-curate"
harness_out=""
harness_rc=0
harness_out=$(MOGUI_INSTANCE_RUNTIME_CONFIG="$harness_config" "${harness_cmd[@]}" 2>&1) || harness_rc=$?
expect_contains "$harness_out" 'BLOCK: Memory: curator found an injection-budget violation' \
  'a missing-heading I4 violation remains blocking'
expect_contains "$harness_out" 'Self-check summary: 1 blocking warning(s), 0 informational warning(s)' \
  'a missing-heading I4 violation remains blocking in the summary'

  config_override="$WORK/selected-runtime.json"
  printf '%s\n' '{}' >"$config_override"
  cat >"$fixture_ops/scripts/memory-curate" <<'CURATE'
#!/bin/bash
printf '%s\n' "$*" > "$CURATE_ARGS_FILE"
exit 0
CURATE
  chmod +x "$fixture_ops/scripts/memory-curate"
  harness_out=""
  harness_rc=0
  harness_config="$config_override"
  harness_out=$(MOGUI_INSTANCE_RUNTIME_CONFIG="$harness_config" "${harness_cmd[@]}" 2>&1) || harness_rc=$?
  expect_contains "$(cat "$WORK/curate-args")" "--config $config_override" \
    'self-check passes the selected instance runtime config to memory curator'
fi

memory="$WORK/memory"
mkdir -p "$memory"
state="$WORK/state.json"
printf '%s\n' '{"memories":{},"kv":{},"audit":{}}' >"$state"
config="$WORK/instance-runtime.json"
printf '%s\n' '{}' >"$config"
cat >"$memory/broken.md" <<'BODY'
not front matter
BODY
out=$(FAKE_BD_STATE="$state" BD_BIN="$FAKE_BD" "$CURATE" --check --memory-dir "$memory" --config "$config" 2>&1); rc=$?
[ "$rc" -eq 1 ] && echo '  ok:   broken body exits 1' || { echo "  FAIL: broken body exit $rc"; FAILED=1; }
expect_contains "$out" 'WARN I1' 'I1 is graded WARN'

printf '%s\n' '{"memories":{"orphan":"manual"},"kv":{"memory-curator.keys":"[\"orphan\"]"},"audit":{}}' >"$state"
out=$(FAKE_BD_STATE="$state" BD_BIN="$FAKE_BD" "$CURATE" --check --memory-dir "$memory" --config "$config" 2>&1)
expect_contains "$out" 'WARN I6' 'I6 is graded WARN'

python3 - "$state" <<'PY'
import json
import sys
path = sys.argv[1]
state = {"memories": {"item-00": "x" * 6000}, "kv": {}, "audit": {}}
with open(path, "w", encoding="utf-8") as handle:
    json.dump(state, handle)
PY
out=$(FAKE_BD_STATE="$state" BD_BIN="$FAKE_BD" "$CURATE" --check --memory-dir "$memory" --config "$config" 2>&1)
expect_contains "$out" 'INFO I4' 'I4 size is graded INFO'
expect_contains "$out" 'will be cut by the host' 'I4 names host truncation'
expect_contains "$out" '.beads/PRIME.md' 'I4 names the compact PRIME.md remedy'

if ! python3 - "$CURATE" "$FAKE_BD" "$WORK" <<'PY'
import importlib.util
import json
import os
import subprocess
import sys
import time
from importlib.machinery import SourceFileLoader
from pathlib import Path

curate_path, fake_bd_path, work_root = map(Path, sys.argv[1:])
loader = SourceFileLoader("memory_curate_gap_tests", str(curate_path))
spec = importlib.util.spec_from_loader(loader.name, loader)
module = importlib.util.module_from_spec(spec)
sys.modules[loader.name] = module
spec.loader.exec_module(module)

failed = 0


def case(name, callback):
    global failed
    try:
        callback()
    except Exception as exc:
        failed += 1
        print(f"  FAIL: {name}: {exc}")
    else:
        print(f"  ok:   {name}")


def write_body(memory_dir: Path, name: str = "rule"):
    memory_dir.mkdir(parents=True, exist_ok=True)
    (memory_dir / f"{name}.md").write_text(
        "---\n"
        f"name: {name}\n"
        f"description: {name}\n"
        "type: reference\n"
        "tier: L1\n"
        "status: active\n"
        "superseded_by: \n"
        "superseded_on: \n"
        "updated: 2026-12-01\n"
        "source: test\n"
        "---\n"
        "A stable test rule.\n",
        encoding="utf-8",
    )


def state_file(path: Path, memories=None, kv=None):
    path.write_text(
        json.dumps({"memories": memories or {}, "kv": kv or {}, "audit": {}}, ensure_ascii=False),
        encoding="utf-8",
    )


def command_env(state: Path, **extra):
    env = os.environ.copy()
    env.update({"FAKE_BD_STATE": str(state), "BD_BIN": str(fake_bd_path)})
    env.update({key: str(value) for key, value in extra.items()})
    return env


def run_cli(args, env, cwd=None):
    return subprocess.run(
        [sys.executable, str(curate_path), *map(str, args)],
        cwd=cwd,
        env=env,
        text=True,
        encoding="utf-8",
        capture_output=True,
        check=False,
    )


def gap1_windows_ready_file_handshake():
    root = work_root / "gap1"
    memory = root / "memory"
    host = root / "host"
    state = root / "state.json"
    marker = root / "test-hooks.marker"
    ready = root / "first.ready"
    marker.parent.mkdir(parents=True)
    marker.write_text("memory-curate test hooks\n", encoding="utf-8")
    write_body(memory)
    state_file(state)
    first_env = command_env(
        state,
        MEMORY_CURATE_TESTING="1",
        MEMORY_CURATE_TEST_MARKER=marker,
        MEMORY_CURATE_HOLD="2",
        MEMORY_CURATE_READY_FILE=ready,
    )
    args = ["--apply", "--memory-dir", memory, "--host-dir", host]
    first = subprocess.Popen(
        [sys.executable, str(curate_path), *map(str, args)],
        env=first_env,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    try:
        for _ in range(100):
            if ready.is_file():
                break
            time.sleep(0.05)
        else:
            raise AssertionError("first process did not publish the ready file")
        second = run_cli(
            args,
            command_env(
                state,
                MEMORY_CURATE_TESTING="1",
                MEMORY_CURATE_TEST_MARKER=marker,
            ),
        )
        first_output, _ = first.communicate(timeout=10)
    finally:
        if first.poll() is None:
            first.kill()
            first.communicate()
    assert first.returncode == 0, first_output
    assert second.returncode == 2, second.stdout + second.stderr
    assert "curation lock is held" in second.stdout + second.stderr
    assert (host / "MEMORY.md").is_file(), "the host directory must be passed to both runs"


def gap2_fault_hooks_require_marker():
    root = work_root / "gap2"
    memory = root / "memory"
    state = root / "state.json"
    write_body(memory)
    state_file(state)
    result = run_cli(
        ["--apply", "--memory-dir", memory],
        command_env(state, MEMORY_CURATE_TESTING="1", MEMORY_CURATE_FAIL_AFTER_CLAIM="1"),
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert (memory / "MEMORY.md").is_file()


def gap3_migration_reconciles_ownership_on_rerun():
    root = work_root / "gap3"
    memory = root / "memory"
    host = root / "host"
    host.mkdir(parents=True)
    (host / "from-host.md").write_text("migrated text\n", encoding="utf-8")

    class FlakyBd:
        def __init__(self):
            self.values = {}
            self.fail_once = True

        def memories(self):
            return {}

        def kv_get(self, key):
            return self.values.get(key)

        def kv_set(self, key, value):
            if self.fail_once:
                self.fail_once = False
                raise RuntimeError("simulated interruption after body writes")
            self.values[key] = value

    bd = FlakyBd()
    try:
        module.migrate(memory, host, bd)
    except RuntimeError:
        pass
    else:
        raise AssertionError("the first migration must simulate an interruption")
    assert (memory / "from-host.md").is_file()
    module.migrate(memory, host, bd)
    owned = json.loads(bd.values[module.OWNERSHIP_KEY])
    assert "from-host" in owned, owned


def gap4_fallback_accepts_only_bd_key_shape():
    root = work_root / "gap4"
    fake = root / "flat_bd.py"
    root.mkdir(parents=True)
    fake.write_text(
        "#!/usr/bin/env python3\n"
        "import sys\n"
        "if sys.argv[1:3] == ['memories', '--json']:\n"
        "    print('status: memory service ready')\n"
        "    print('valid_key')\n"
        "    print('also-valid-key')\n"
        "    print('free text from bd')\n"
        "elif sys.argv[1:2] == ['recall']:\n"
        "    print('value for ' + sys.argv[2])\n"
        "else:\n"
        "    raise SystemExit(2)\n",
        encoding="utf-8",
    )
    fake.chmod(0o755)
    bd = module.BdClient(str(fake))
    assert bd.memories() == {
        "also-valid-key": "value for also-valid-key\n",
        "valid_key": "value for valid_key\n",
    }


def gap5_migrate_requires_explicit_memory_dir():
    root = work_root / "gap5"
    root.mkdir(parents=True)
    host = root / "host"
    host.mkdir()
    (host / "note.md").write_text("note\n", encoding="utf-8")
    state = root / "state.json"
    state_file(state)
    result = run_cli(
        ["--migrate", "--from-host", host],
        command_env(state),
        cwd=root,
    )
    assert result.returncode == 2, result.stdout + result.stderr
    assert not (root / "memory" / ".curate").exists()

    outside = root / "outside" / "memory"
    result = run_cli(
        ["--migrate", "--memory-dir", outside, "--from-host", host],
        command_env(state),
        cwd=root,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert (outside / "note.md").is_file()
    assert (outside / ".curate").is_dir()


def gap6_curate_ignore_hint():
    root = work_root / "gap6"
    memory = root / "memory"
    state = root / "state.json"
    memory.mkdir(parents=True)
    state_file(state)
    result = run_cli(["--check", "--memory-dir", memory], command_env(state))
    output = result.stdout + result.stderr
    assert "Hint: add .curate/ to memory/.gitignore" in output, output
    assert not (memory / ".gitignore").exists()


def gap7_missing_heading_is_reported():
    class HookBd:
        def hook_prime(self):
            return "### item-00\nx\n"

    violations = module._budget_violations(
        {"item-00": "x", "item-01": "x"}, HookBd()
    )
    assert any(
        violation.invariant == "I4"
        and "missing memory headings" in violation.message
        and "item-01" in violation.message
        for violation in violations
    ), violations


case("gap1_windows_ready_file_handshake", gap1_windows_ready_file_handshake)
case("gap2_fault_hooks_require_marker", gap2_fault_hooks_require_marker)
case("gap3_migration_reconciles_ownership_on_rerun", gap3_migration_reconciles_ownership_on_rerun)
case("gap4_fallback_accepts_only_bd_key_shape", gap4_fallback_accepts_only_bd_key_shape)
case("gap5_migrate_requires_explicit_memory_dir", gap5_migrate_requires_explicit_memory_dir)
case("gap6_curate_ignore_hint", gap6_curate_ignore_hint)
case("gap7_missing_heading_is_reported", gap7_missing_heading_is_reported)

if failed:
    print(f"memory-curate gap cases: FAILED ({failed} case(s))")
    raise SystemExit(1)
print("memory-curate gap cases: OK")
PY
then
  FAILED=1
fi

if [[ -z "$requested_python" ]]; then
  bare_python_name="$(basename "$harness_python")"
  bare_python_dir="$(dirname "$harness_python")"
  old_path="$PATH"
  PATH="$bare_python_dir:$PATH"
  bare_resolved="$(resolve_harness_python "$bare_python_name" 2>/dev/null || true)"
  PATH="$old_path"
  if [[ "$bare_resolved" == "$harness_python" ]]; then
    echo '  ok:   bare MOGUI_PYTHON name resolves through PATH'
  else
    echo '  FAIL: bare MOGUI_PYTHON name did not resolve through PATH'
    FAILED=1
  fi

  if ! resolve_harness_python /nonexistent >/dev/null 2>&1; then
    echo '  ok:   missing MOGUI_PYTHON path fails before fixture rows'
  else
    echo '  FAIL: missing MOGUI_PYTHON path did not fail fast'
    FAILED=1
  fi

  relative_python_dir="$WORK/relative-python"
  mkdir -p "$relative_python_dir"
  ln -s "$harness_python" "$relative_python_dir/pyrel"
  original_pwd="$PWD"
  cd "$relative_python_dir" || exit 1
  relative_resolved="$(resolve_harness_python ./pyrel 2>/dev/null || true)"
  cd "$original_pwd" || exit 1
  if [[ "$relative_resolved" = /* && -x "$relative_resolved" ]]; then
    echo '  ok:   relative MOGUI_PYTHON path resolves to an absolute executable'
  else
    echo '  FAIL: relative MOGUI_PYTHON path did not resolve to an absolute executable'
    FAILED=1
  fi
fi

[ "$FAILED" -eq 0 ] && echo 'test-harness-selfcheck-memory: OK' || { echo 'test-harness-selfcheck-memory: FAILED'; exit 1; }
