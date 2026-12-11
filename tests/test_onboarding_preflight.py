"""Tests for scripts/onboarding-preflight.sh.

The script had no test of its own, which is the same defect class it exists to
prevent: a gate whose green light is indistinguishable from silence. These
tests drive it against a stubbed host so each verdict is measured, not assumed.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

from windows_exec_surface import skip_windows_exec_surface
from orca_version_cases import (
    BELOW_VERSION,
    MALFORMED_VERSION_CASES,
    MINIMUM_ORCA_VERSION,
    MINIMUM_PARTS,
    VERSION_CASES,
)

REPO_ROOT = Path(__file__).resolve().parents[1]
PREFLIGHT = REPO_ROOT / "scripts" / "onboarding-preflight.sh"

ORCA_STUB = """#!/usr/bin/env bash
[[ -z "${STUB_ORCA_CALL_LOG:-}" ]] || printf '%s\\n' "$*" >> "$STUB_ORCA_CALL_LOG"
case "$*" in
  "status --json")
    [[ -z "${STUB_STATUS_STDERR:-}" ]] || printf '%s\\n' "$STUB_STATUS_STDERR" >&2
    [[ -z "${STUB_STATUS_CALL_LOG:-}" ]] || printf '%s\\n' status >> "$STUB_STATUS_CALL_LOG"
    if [[ "${STUB_STATUS_EXIT:-0}" -ne 0 ]]; then exit "$STUB_STATUS_EXIT"; fi
    printf '%s\\n' '{"ok":true,"result":{"runtime":{"appVersion":"'"${STUB_RUNTIME_VERSION-0.0.0}"'"}}}'
    ;;
  "orchestration run-current --json") printf '%s\\n' "$STUB_RUN_CURRENT" ;;
  *) printf '%s\\n' '{"ok":false}' ; exit 1 ;;
esac
"""

BD_STUB = """#!/usr/bin/env bash
case "$1" in
  where) printf '%s\\n' "$STUB_OPS_REPO/.beads" ;;
  *) exit 1 ;;
esac
"""

GH_STUB = """#!/usr/bin/env bash
if [[ "$1" == "auth" && "$2" == "status" ]]; then
  printf '%s\\n' "  Logged in to github.com account tester"
  printf '%s\\n' "  - Token scopes: 'gist', 'read:org', 'repo', 'workflow'"
  exit 0
fi
exit 0
"""

TRUE_STUB = "#!/usr/bin/env bash\nexit 0\n"
GITLEAKS_STUB = """#!/usr/bin/env bash
case "$1" in
  version) printf '%s\n' 'gitleaks test-version' ;;
  *) exit 0 ;;
esac
"""
CTX_STUB = """#!/usr/bin/env bash
case "$1" in
  status) exit 0 ;;
  --version) printf '%s\n' 'ctx test-version' ;;
  setup) exit 0 ;;
  *) exit 0 ;;
esac
"""

RUN_BOUND = '{"ok":true,"result":{"run":{"id":"run_test","legacy":0}}}'
RUN_NULL = '{"ok":true,"result":{"run":null}}'
RUN_LEGACY_READ_ONLY = (
    '{"ok":false,"error":{"code":"legacy_read_only",'
    '"message":"retained legacy coordinator","data":{"effectsApplied":false}}}'
)
RUN_BOUND_LEGACY = '{"ok":true,"result":{"run":{"id":"run_old","legacy":1}}}'


def _write_stub(path: Path, body: str) -> None:
    path.write_text(body, encoding="utf-8")
    path.chmod(0o755)


def _host(
    tmp_path: Path,
    *,
    rules: str | None = "id|description|abc[0-9]+",
    worker_runtimes: tuple[str, ...] = ("codex", "cursor-agent"),
    sanitized_path: bool = False,
) -> dict:
    """Provision a stub host and return the env for running the preflight."""

    home = tmp_path / "home"
    bin_dir = tmp_path / "bin"
    ops_repo = tmp_path / "ops"
    (home / ".claude" / "skills" / "orca-cli").mkdir(parents=True)
    (home / ".claude" / "skills" / "orchestration").mkdir(parents=True)
    (home / ".claude" / "plugins").mkdir(parents=True)
    (home / ".claude" / "plugins" / "installed_plugins.json").write_text(
        '{"plugins":{"codex@openai-codex":[{"scope":"user"}]}}', encoding="utf-8"
    )
    (home / ".config").mkdir(parents=True)
    if rules is not None:
        (home / ".config" / "redaction-extra.txt").write_text(
            rules + "\n", encoding="utf-8"
        )
    (ops_repo / "docs").mkdir(parents=True)
    (ops_repo / "docs" / "MASTER-OPERATIONS.md").write_text("ops\n", encoding="utf-8")
    (ops_repo / ".beads").mkdir()

    bin_dir.mkdir()
    _write_stub(bin_dir / "orca", ORCA_STUB)
    _write_stub(bin_dir / "bd", BD_STUB)
    _write_stub(bin_dir / "gh", GH_STUB)
    for name in ("claude", "git", *worker_runtimes):
        _write_stub(bin_dir / name, TRUE_STUB)
    _write_stub(bin_dir / "gitleaks", GITLEAKS_STUB)
    _write_stub(bin_dir / "ctx", CTX_STUB)

    env = dict(os.environ)
    # Sanitized PATH keeps a runtime absent even when the developer's machine has
    # it installed; the system directories stay because the script uses sed,
    # grep, dirname, realpath, and python3.
    path = (
        f"{bin_dir}:{Path(sys.executable).parent}:/usr/bin:/bin"
        if sanitized_path
        else f"{bin_dir}:{env['PATH']}"
    )
    env.update(
        {
            "HOME": str(home),
            "PATH": path,
            "ORCA_AGENT_CLI": "claude",
            "ORCA_CLI_COMMAND": "",
            "ORCA_DEV_REPO_ROOT": "",
            "STUB_RUN_CURRENT": RUN_BOUND,
            "STUB_RUNTIME_VERSION": MINIMUM_ORCA_VERSION,
            "STUB_OPS_REPO": str(ops_repo),
            "DISPATCH_GATE_LEDGER": str(tmp_path / "ledger" / "dispatch.jsonl"),
            "REDACTION_EXTRA_PATTERNS": str(
                home / ".config" / "redaction-extra.txt"
            ),
        }
    )
    env.pop("ORCA_SKILLS_DIRS", None)
    # A developer shell that routes its own agent through a proxy must not leak
    # into the agent-route verdict of a stub host.
    for route_var in (
        "ANTHROPIC_BASE_URL",
        "ANTHROPIC_AUTH_TOKEN",
        "ANTHROPIC_API_KEY",
        "CLAUDE_CONFIG_DIR",
        "PREFLIGHT_ALLOW_AGENT_PROXY",
    ):
        env.pop(route_var, None)
    return env


def _run(
    env: dict,
    tmp_path: Path,
    args: tuple[str, ...] = (),
    script: Path = PREFLIGHT,
) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["bash", str(script), *args],
        env=env,
        cwd=str(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )


def _copied_preflight(tmp_path: Path) -> Path:
    """Place the script under a temporary template with a known workspace root."""

    script = tmp_path / "template" / "scripts" / "onboarding-preflight.sh"
    script.parent.mkdir(parents=True)
    script.write_text(PREFLIGHT.read_text(encoding="utf-8"), encoding="utf-8")
    script.chmod(0o755)
    baseline = script.parent.parent / "master-ops" / "scripts" / "orca-surface-baseline.json"
    baseline.parent.mkdir(parents=True)
    baseline.write_text(
        (REPO_ROOT / "master-ops" / "scripts" / "orca-surface-baseline.json").read_text(
            encoding="utf-8"
        ),
        encoding="utf-8",
    )
    return script


def _labels(output: str, verdict: str) -> set[str]:
    return set(re.findall(rf"^{verdict} +(\S+)", output, re.MULTILINE))


@skip_windows_exec_surface
def test_provisioned_host_reports_no_failure_it_can_act_on(tmp_path: Path) -> None:
    """A correctly provisioned host must be able to pass.

    python3 no longer needs an exemption here: presence is the whole check, and
    version floors belong to the tools that have them, stated at their runtime.
    """

    result = _run(_host(tmp_path), tmp_path)
    assert not _labels(result.stdout, "FAIL"), result.stdout
    assert {
        "orchestration",
        "orca-version",
        "skills",
        "redaction-extra",
        "agent-cli",
        "gate-ledger",
        "bd",
    } <= _labels(result.stdout, "PASS"), result.stdout


@skip_windows_exec_surface
def test_orca_below_the_surface_minimum_blocks_preflight(tmp_path: Path) -> None:
    env = _host(tmp_path)
    env["STUB_RUNTIME_VERSION"] = BELOW_VERSION
    result = _run(env, tmp_path)
    assert "orca-version" in _labels(result.stdout, "FAIL"), result.stdout
    assert f"below minimum {MINIMUM_ORCA_VERSION}" in result.stdout, result.stdout
    assert result.returncode == 1


@skip_windows_exec_surface
def test_orca_version_above_the_surface_minimum_passes_comparison(
    tmp_path: Path,
) -> None:
    env = _host(tmp_path)
    env["STUB_RUNTIME_VERSION"] = f"{MINIMUM_PARTS[0] + 1}.0.0"
    result = _run(env, tmp_path)
    assert "orca-version" in _labels(result.stdout, "PASS"), result.stdout
    assert result.returncode == 0, result.stdout


@pytest.mark.parametrize(
    "name,version,below", VERSION_CASES, ids=[case[0] for case in VERSION_CASES]
)
@skip_windows_exec_surface
def test_status_version_cases(
    tmp_path: Path, name: str, version: str, below: bool
) -> None:
    env = _host(tmp_path)
    env["STUB_RUNTIME_VERSION"] = version
    result = _run(env, tmp_path)
    verdict = "FAIL" if below else "PASS"
    assert "orca-version" in _labels(result.stdout, verdict), f"{name}: {result.stdout}"
    assert result.returncode == (1 if below else 0), result.stdout


@skip_windows_exec_surface
def test_status_version_ignores_stderr_noise(tmp_path: Path) -> None:
    env = _host(tmp_path)
    env["STUB_STATUS_STDERR"] = "warning from status 9.9.9"
    result = _run(env, tmp_path)
    assert "orca-version" in _labels(result.stdout, "PASS"), result.stdout
    assert result.returncode == 0, result.stdout


@skip_windows_exec_surface
def test_status_failure_keeps_original_message_without_a_second_call(
    tmp_path: Path,
) -> None:
    env = _host(tmp_path)
    status_log = tmp_path / "status-calls.log"
    env["STUB_STATUS_EXIT"] = "1"
    env["STUB_STATUS_STDERR"] = "status diagnosis"
    env["STUB_STATUS_CALL_LOG"] = str(status_log)
    result = _run(env, tmp_path)
    assert "orca" in _labels(result.stdout, "FAIL"), result.stdout
    assert "orca-version" in _labels(result.stdout, "UNKNOWN"), result.stdout
    assert "orca status --json failed; install guidance:" in result.stdout, result.stdout
    assert "status diagnosis" not in result.stdout, result.stdout
    assert status_log.read_text(encoding="utf-8").splitlines() == ["status"]


@skip_windows_exec_surface
def test_four_part_version_is_unknown(tmp_path: Path) -> None:
    name, version = MALFORMED_VERSION_CASES
    env = _host(tmp_path)
    env["STUB_RUNTIME_VERSION"] = version
    result = _run(env, tmp_path)
    assert "orca-version" in _labels(result.stdout, "UNKNOWN"), f"{name}: {result.stdout}"
    assert result.returncode == 0, result.stdout


@skip_windows_exec_surface
def test_missing_surface_minimum_is_unknown_without_blocking_preflight(
    tmp_path: Path,
) -> None:
    env = _host(tmp_path)
    baseline = tmp_path / "baseline.json"
    baseline.write_text(
        json.dumps({"appVersion": MINIMUM_ORCA_VERSION}), encoding="utf-8"
    )
    env["ORCA_SURFACE_BASELINE"] = str(baseline)
    result = _run(env, tmp_path)
    assert "orca-version" in _labels(result.stdout, "UNKNOWN"), result.stdout
    assert "minimum Orca version could not be read" in result.stdout, result.stdout
    assert result.returncode == 0, result.stdout


@skip_windows_exec_surface
def test_unreadable_surface_minimum_is_unknown_without_blocking_preflight(
    tmp_path: Path,
) -> None:
    env = _host(tmp_path)
    baseline = tmp_path / "baseline-directory"
    baseline.mkdir()
    env["ORCA_SURFACE_BASELINE"] = str(baseline)
    result = _run(env, tmp_path)
    assert "orca-version" in _labels(result.stdout, "UNKNOWN"), result.stdout
    assert "minimum Orca version could not be read" in result.stdout, result.stdout
    assert result.returncode == 0, result.stdout


@skip_windows_exec_surface
def test_unparsable_orca_version_is_reported_as_unknown(tmp_path: Path) -> None:
    env = _host(tmp_path)
    env["STUB_RUNTIME_VERSION"] = "version unavailable"
    result = _run(env, tmp_path)
    assert "orca-version" in _labels(result.stdout, "UNKNOWN"), result.stdout
    assert "Orca appVersion could not be parsed" in result.stdout, result.stdout
    assert result.returncode == 0


@skip_windows_exec_surface
def test_missing_orca_version_is_reported_as_unknown(tmp_path: Path) -> None:
    env = _host(tmp_path)
    env["STUB_RUNTIME_VERSION"] = ""
    result = _run(env, tmp_path)
    assert "orca-version" in _labels(result.stdout, "UNKNOWN"), result.stdout
    assert result.returncode == 0


@skip_windows_exec_surface
def test_preflight_uses_status_for_version_without_cli_version_call(
    tmp_path: Path,
) -> None:
    env = _host(tmp_path)
    call_log = tmp_path / "orca-calls.log"
    env["STUB_ORCA_CALL_LOG"] = str(call_log)
    result = _run(env, tmp_path)

    assert result.returncode == 0, result.stdout
    calls = call_log.read_text(encoding="utf-8").splitlines()
    assert calls.count("status --json") == 1, calls
    assert "--version" not in calls, calls


@skip_windows_exec_surface
def test_empty_home_without_override_fails_gate_ledger_instead_of_guessing(
    tmp_path: Path,
) -> None:
    """Neither side has a sensible default ledger path when HOME is empty.

    `${HOME}/.mogui/...` would silently compose a relative path, so the check
    must say HOME is the problem rather than guess a location.
    """

    env = _host(tmp_path)
    env["HOME"] = ""
    del env["DISPATCH_GATE_LEDGER"]
    result = _run(env, tmp_path)
    assert "gate-ledger" in _labels(result.stdout, "FAIL"), result.stdout
    assert (
        "HOME is unset, the gate's default ledger cannot be resolved; "
        "set DISPATCH_GATE_LEDGER or HOME" in result.stdout
    ), result.stdout


@skip_windows_exec_surface
def test_skills_pass_without_the_installer_cli(tmp_path: Path) -> None:
    """The artifact is the subject; the installer listing is only a fallback."""

    env = _host(tmp_path)
    result = _run(env, tmp_path)
    assert "skills" in _labels(result.stdout, "PASS"), result.stdout
    assert "skills" not in _labels(result.stdout, "FAIL"), result.stdout


@skip_windows_exec_surface
def test_legacy_read_only_coordinator_is_named(tmp_path: Path) -> None:
    env = _host(tmp_path)
    env["STUB_RUN_CURRENT"] = RUN_LEGACY_READ_ONLY
    result = _run(env, tmp_path)
    assert "orchestration" in _labels(result.stdout, "FAIL"), result.stdout
    assert "retained legacy coordinator" in result.stdout
    assert "run-create" in result.stdout


@skip_windows_exec_surface
def test_unbound_run_fails_even_though_rpc_answers(tmp_path: Path) -> None:
    env = _host(tmp_path)
    env["STUB_RUN_CURRENT"] = RUN_NULL
    result = _run(env, tmp_path)
    assert "orchestration" in _labels(result.stdout, "FAIL"), result.stdout
    assert "no Run is bound" in result.stdout


@skip_windows_exec_surface
def test_bound_legacy_run_fails(tmp_path: Path) -> None:
    env = _host(tmp_path)
    env["STUB_RUN_CURRENT"] = RUN_BOUND_LEGACY
    result = _run(env, tmp_path)
    assert "orchestration" in _labels(result.stdout, "FAIL"), result.stdout
    assert "inspect-only" in result.stdout


@skip_windows_exec_surface
def test_unsupported_orca_command_does_not_run_status(tmp_path: Path) -> None:
    env = _host(tmp_path)
    probe_log = tmp_path / "wrong-orca.log"
    _write_stub(
        tmp_path / "bin" / "wrong-orca",
        f"""#!/usr/bin/env bash
printf '%s\\n' "$*" >> {probe_log}
if [[ "$*" == "status --json" ]]; then
  printf '%s\\n' '{{"ok":true}}'
fi
""",
    )
    env["ORCA_CLI_COMMAND"] = "wrong-orca"

    result = _run(env, tmp_path)

    assert "orca" in _labels(result.stdout, "FAIL"), result.stdout
    assert "orca" not in _labels(result.stdout, "PASS"), result.stdout
    assert "not checked because Orca status failed" in result.stdout
    assert not probe_log.exists()


@skip_windows_exec_surface
def test_missing_agent_cli_selection_fails(tmp_path: Path) -> None:
    env = _host(tmp_path)
    env["ORCA_AGENT_CLI"] = ""
    result = _run(env, tmp_path)
    assert "agent-cli" in _labels(result.stdout, "FAIL"), result.stdout


@skip_windows_exec_surface
def test_missing_rules_file_blocks_instead_of_warning(tmp_path: Path) -> None:
    env = _host(tmp_path, rules=None)
    env.pop("REDACTION_EXTRA_PATTERNS")
    result = _run(env, tmp_path, script=_copied_preflight(tmp_path))
    output = result.stdout + result.stderr
    assert "redaction-extra" in _labels(result.stdout, "FAIL"), result.stdout
    assert "redaction-extra" not in _labels(result.stdout, "WARN"), result.stdout
    assert str(tmp_path / ".redaction-extra.txt") in output
    assert str(tmp_path / "home" / ".config" / "redaction-extra.txt") in output
    assert result.returncode == 1


@skip_windows_exec_surface
def test_workspace_root_rules_file_is_found_without_environment_override(
    tmp_path: Path,
) -> None:
    env = _host(tmp_path, rules=None)
    env.pop("REDACTION_EXTRA_PATTERNS")
    (tmp_path / ".redaction-extra.txt").write_text(
        "workspace_rule|workspace marker|WORKSPACE_MARKER\n", encoding="utf-8"
    )
    result = _run(env, tmp_path, script=_copied_preflight(tmp_path))

    assert "redaction-extra" in _labels(result.stdout, "PASS"), result.stdout
    assert "org-rules-source=workspace-root" in result.stdout
    assert str(tmp_path / ".redaction-extra.txt") in result.stdout


@skip_windows_exec_surface
def test_legacy_home_rules_file_remains_a_fallback_without_environment_override(
    tmp_path: Path,
) -> None:
    env = _host(tmp_path)
    env.pop("REDACTION_EXTRA_PATTERNS")
    result = _run(env, tmp_path, script=_copied_preflight(tmp_path))

    assert "redaction-extra" in _labels(result.stdout, "PASS"), result.stdout
    assert "org-rules-source=legacy-home" in result.stdout
    assert str(tmp_path / "home" / ".config" / "redaction-extra.txt") in result.stdout


@skip_windows_exec_surface
def test_malformed_rule_fails_and_nothing_from_the_file_is_printed(
    tmp_path: Path,
) -> None:
    """Report counts, never content: the file is what the scanner protects."""

    env = _host(
        tmp_path,
        rules="canary|canary description|abc(unclosed\ngood|good description|xyz[0-9]",
    )
    result = _run(env, tmp_path)
    output = result.stdout + result.stderr
    assert "redaction-extra" in _labels(result.stdout, "FAIL"), output
    assert "1 of 2" in output, output
    for leaked in ("canary", "abc(unclosed", "xyz[0-9]"):
        assert leaked not in output, output


@skip_windows_exec_surface
def test_waived_failure_is_labeled_and_stops_blocking(tmp_path: Path) -> None:
    """The escape exists so the whole preflight is not skipped, and it is loud."""

    env = _host(tmp_path, rules=None)
    env["PREFLIGHT_WAIVE"] = "redaction-extra"
    result = _run(env, tmp_path)
    assert "redaction-extra" not in _labels(result.stdout, "FAIL"), result.stdout
    assert "WAIVED" in result.stdout
    assert "downgraded from FAIL by PREFLIGHT_WAIVE" in result.stdout
    assert "READY WITH WAIVERS" in result.stdout
    assert "downgraded, not satisfied" in result.stdout
    assert result.returncode == 0, result.stdout


@skip_windows_exec_surface
def test_waiver_that_matched_nothing_keeps_the_check_enforced(tmp_path: Path) -> None:
    """A typo'd waiver must not read as a waiver."""

    env = _host(tmp_path, rules=None)
    env["PREFLIGHT_WAIVE"] = "redaction-extras"
    result = _run(env, tmp_path)
    assert "redaction-extra" in _labels(result.stdout, "FAIL"), result.stdout
    assert "named checks that did not run: redaction-extras" in result.stdout
    assert "still enforced" in result.stdout
    assert result.returncode == 1


@skip_windows_exec_surface
def test_one_missing_worker_runtime_warns_when_another_is_present(
    tmp_path: Path,
) -> None:
    env = _host(tmp_path, worker_runtimes=("codex",), sanitized_path=True)
    result = _run(env, tmp_path)
    assert "worker-runtime" in _labels(result.stdout, "WARN"), result.stdout
    assert "worker-runtime" not in _labels(result.stdout, "FAIL"), result.stdout


@skip_windows_exec_surface
def test_no_worker_runtime_at_all_fails(tmp_path: Path) -> None:
    env = _host(tmp_path, worker_runtimes=(), sanitized_path=True)
    result = _run(env, tmp_path)
    assert "worker-runtime" in _labels(result.stdout, "FAIL"), result.stdout
    assert "cannot delegate" in result.stdout


def _isolate_system_path(tmp_path: Path, env: dict[str, str]) -> None:
    """Point PATH at stub bin plus only the system tools the script needs.

    /usr/bin and /bin stay out: ubuntu runners ship `gh` and `git` there, which
    would satisfy a "missing tool" check.
    """
    system_tools = tmp_path / "system-tools"
    system_tools.mkdir()
    for name in (
        "bash",
        "cat",
        "cut",
        "dirname",
        "find",
        "grep",
        "head",
        "mktemp",
        "realpath",
        "rm",
        "sed",
        "sort",
        "tr",
    ):
        source = shutil.which(name)
        assert source is not None
        (system_tools / name).symlink_to(source)
    (system_tools / "python3").symlink_to(sys.executable)
    env["PATH"] = f"{tmp_path / 'bin'}:{system_tools}"


@skip_windows_exec_surface
def test_missing_git_reports_documented_failure(tmp_path: Path) -> None:
    env = _host(tmp_path, sanitized_path=True)
    (tmp_path / "bin" / "git").unlink()
    _isolate_system_path(tmp_path, env)
    result = _run(env, tmp_path)
    assert result.returncode == 1, result.stdout
    assert "git" in _labels(result.stdout, "FAIL"), result.stdout
    assert "git is required; this repository is managed through pull requests" in result.stdout


@skip_windows_exec_surface
def test_missing_gh_reports_documented_failure(tmp_path: Path) -> None:
    env = _host(tmp_path, sanitized_path=True)
    (tmp_path / "bin" / "gh").unlink()
    _isolate_system_path(tmp_path, env)
    result = _run(env, tmp_path)
    assert result.returncode == 1, result.stdout
    assert "gh" in _labels(result.stdout, "FAIL"), result.stdout
    assert "gh is required; this repository is managed through pull requests" in result.stdout


@skip_windows_exec_surface
def test_unauthenticated_gh_warns_without_blocking(tmp_path: Path) -> None:
    env = _host(tmp_path, sanitized_path=True)
    _write_stub(
        tmp_path / "bin" / "gh",
        "#!/usr/bin/env bash\n"
        "if [[ \"$1\" == \"auth\" && \"$2\" == \"status\" ]]; then\n"
        "  printf '%s\\n' 'You are not logged in to any GitHub hosts.'\n"
        "  exit 1\n"
        "fi\n"
        "exit 0\n",
    )
    result = _run(env, tmp_path)
    assert result.returncode == 0, result.stdout
    assert "gh" not in _labels(result.stdout, "FAIL"), result.stdout
    assert "gh-auth" in _labels(result.stdout, "WARN"), result.stdout


@skip_windows_exec_surface
def test_missing_bd_reports_documented_failure(tmp_path: Path) -> None:
    env = _host(tmp_path, sanitized_path=True)
    (tmp_path / "bin" / "bd").unlink()
    retained_system = tmp_path / "retained-system"
    retained_system.mkdir()
    _write_stub(retained_system / "bd", BD_STUB)
    env["PATH"] = f"{env['PATH']}:{retained_system}"
    _isolate_system_path(tmp_path, env)
    result = _run(env, tmp_path)
    assert result.returncode == 1, result.stdout
    assert "bd" in _labels(result.stdout, "FAIL"), result.stdout
    assert "binary missing; install Beads before onboarding" in result.stdout


@skip_windows_exec_surface
def test_missing_gitleaks_warns_without_blocking(tmp_path: Path) -> None:
    """Publishing needs gitleaks; running a master does not, so its absence warns.

    The essential block still repeats the consequence, because a warning that only
    scrolls past is how this requirement got overstated in the first place.
    """

    env = _host(tmp_path, sanitized_path=True)
    (tmp_path / "bin" / "gitleaks").unlink()
    result = _run(env, tmp_path)
    assert "gitleaks" in _labels(result.stdout, "WARN"), result.stdout
    assert "gitleaks" not in _labels(result.stdout, "FAIL"), result.stdout
    assert "brew install gitleaks" in result.stdout
    assert "ESSENTIAL COMPONENTS MISSING" in result.stdout


@skip_windows_exec_surface
def test_missing_ctx_warns_without_blocking(tmp_path: Path) -> None:
    """Agent history is what the records practice queries; a master runs without it."""

    env = _host(tmp_path, sanitized_path=True)
    (tmp_path / "bin" / "ctx").unlink()
    result = _run(env, tmp_path)
    assert "ctx" in _labels(result.stdout, "WARN"), result.stdout
    assert "ctx" not in _labels(result.stdout, "FAIL"), result.stdout
    assert "ctx.rs" in result.stdout


@skip_windows_exec_surface
def test_no_flag_does_not_run_available_installers(tmp_path: Path) -> None:
    """No-flag preflight is a read-only measurement, even when installers exist."""

    env = _host(tmp_path, sanitized_path=True)
    bin_dir = tmp_path / "bin"
    install_log = tmp_path / "install.log"
    (bin_dir / "gitleaks").unlink()
    (bin_dir / "ctx").unlink()
    _write_stub(
        bin_dir / "brew",
        f"#!/usr/bin/env bash\nprintf '%s\\n' \"$*\" >> {install_log}\nexit 0\n",
    )
    _write_stub(
        bin_dir / "curl",
        f"#!/usr/bin/env bash\nprintf '%s\\n' \"$*\" >> {install_log}\nexit 0\n",
    )

    result = _run(env, tmp_path)

    assert result.returncode == 0, result.stdout
    assert "gitleaks" in _labels(result.stdout, "WARN"), result.stdout
    assert "ctx" in _labels(result.stdout, "WARN"), result.stdout
    assert not install_log.exists()


@skip_windows_exec_surface
def test_fix_installs_and_remeasures_known_dependencies(tmp_path: Path) -> None:
    """--fix reports the install command, then trusts the measured artifact."""

    env = _host(tmp_path, sanitized_path=True)
    bin_dir = tmp_path / "bin"
    ctx_bin_dir = tmp_path / "home" / ".local" / "bin"
    install_log = tmp_path / "install.log"
    (bin_dir / "gitleaks").unlink()
    (bin_dir / "ctx").unlink()
    _write_stub(
        bin_dir / "brew",
        f"""#!/usr/bin/env bash
printf '%s\\n' "$*" >> {install_log}
if [[ "$*" == "install gitleaks" ]]; then
  cat > {bin_dir / "gitleaks"} <<'EOF'
{GITLEAKS_STUB.rstrip()}
EOF
  chmod +x {bin_dir / "gitleaks"}
fi
""",
    )
    _write_stub(
        bin_dir / "curl",
        f"""#!/usr/bin/env bash
printf '%s\\n' "$*" >> {install_log}
cat <<'EOF'
#!/usr/bin/env bash
mkdir -p {ctx_bin_dir}
cat > {ctx_bin_dir / "ctx"} <<'CTX'
{CTX_STUB.rstrip()}
CTX
chmod +x {ctx_bin_dir / "ctx"}
EOF
""",
    )

    result = _run(env, tmp_path, ("--fix",))

    assert result.returncode == 0, result.stdout + result.stderr
    assert "FIX  gitleaks" in result.stdout
    assert "FIX  ctx" in result.stdout
    assert "gitleaks" in _labels(result.stdout, "PASS"), result.stdout
    assert "ctx" in _labels(result.stdout, "PASS"), result.stdout
    assert "gitleaks" not in _labels(result.stdout, "WARN"), result.stdout
    assert "ctx" not in _labels(result.stdout, "WARN"), result.stdout
    log = install_log.read_text(encoding="utf-8")
    assert "install gitleaks" in log
    assert "-fsSL https://ctx.rs/install" in log
    assert "CTX_INSTALL_NO_MODIFY_PATH=1" in result.stdout


@skip_windows_exec_surface
def test_missing_behaviour_packs_warn_with_their_cost(tmp_path: Path) -> None:
    """Behaviour-shaping layers warn: a master runs without them, differently."""

    env = _host(tmp_path)
    home = tmp_path / "home"
    (home / ".claude" / "plugins" / "installed_plugins.json").write_text(
        '{"plugins":{"codex@openai-codex":[{"scope":"user"}]}}', encoding="utf-8"
    )
    result = _run(env, tmp_path)
    assert "skill-stack" in _labels(result.stdout, "WARN"), result.stdout
    assert "skill-stack" not in _labels(result.stdout, "FAIL"), result.stdout
    assert "superpowers" in result.stdout
    assert "ponytail" in result.stdout
    # The consequence travels with the warning, not in a separate document.
    assert "advice rather than procedure" in result.stdout
    assert "pairs with the methodology layer" in result.stdout


@skip_windows_exec_surface
def test_present_behaviour_packs_pass(tmp_path: Path) -> None:
    env = _host(tmp_path)
    home = tmp_path / "home"
    (home / ".claude" / "plugins" / "installed_plugins.json").write_text(
        '{"plugins":{"codex@openai-codex":[{}],"superpowers@official":[{}],'
        '"ponytail@ponytail":[{}]}}',
        encoding="utf-8",
    )
    result = _run(env, tmp_path)
    assert "skill-stack" in _labels(result.stdout, "PASS"), result.stdout
    assert "skill-stack" not in _labels(result.stdout, "WARN"), result.stdout


@skip_windows_exec_surface
def test_behaviour_packs_resolve_from_a_neutral_skill_root(tmp_path: Path) -> None:
    """These packs are not one agent's plugins, so detection must not assume that."""

    env = _host(tmp_path)
    home = tmp_path / "home"
    (home / ".claude" / "plugins" / "installed_plugins.json").write_text(
        "{}", encoding="utf-8"
    )
    for pack in ("superpowers", "ponytail"):
        (home / ".claude" / "skills" / pack).mkdir(parents=True, exist_ok=True)
    result = _run(env, tmp_path)
    assert "skill-stack" in _labels(result.stdout, "PASS"), result.stdout
    assert "skill-stack" not in _labels(result.stdout, "WARN"), result.stdout


@skip_windows_exec_surface
def test_install_hint_follows_the_selected_agent(tmp_path: Path) -> None:
    env = _host(tmp_path)
    (tmp_path / "home" / ".claude" / "plugins" / "installed_plugins.json").write_text(
        "{}", encoding="utf-8"
    )
    env["ORCA_AGENT_CLI"] = "codex"
    (tmp_path / "bin" / "codex").chmod(0o755)
    result = _run(env, tmp_path)
    assert "skill-stack" in _labels(result.stdout, "WARN"), result.stdout
    assert "/plugin install" not in result.stdout, result.stdout
    assert "skill pack for codex" in result.stdout, result.stdout


@skip_windows_exec_surface
def test_essential_gaps_are_repeated_loudly_with_their_consequence(
    tmp_path: Path,
) -> None:
    """Fifteen lines of output is where the important line gets skimmed past."""

    env = _host(tmp_path, rules=None)
    result = _run(env, tmp_path)
    assert "ESSENTIAL COMPONENTS MISSING" in result.stdout, result.stdout
    assert "redaction-extra" in result.stdout
    assert "not preferences" in result.stdout


def test_no_essential_block_when_nothing_essential_is_missing(tmp_path: Path) -> None:
    """The loud block must stay rare, or it becomes decoration."""

    env = _host(tmp_path)
    home = tmp_path / "home"
    for pack in ("superpowers", "ponytail"):
        (home / ".claude" / "skills" / pack).mkdir(parents=True, exist_ok=True)
    result = _run(env, tmp_path)
    assert "ESSENTIAL COMPONENTS MISSING" not in result.stdout, result.stdout


PROXY_URL = "https://proxy.invalid/v1"


def _write_claude_settings(tmp_path: Path, text: str) -> None:
    (tmp_path / "home" / ".claude" / "settings.json").write_text(
        text, encoding="utf-8"
    )


def _write_claude_env(tmp_path: Path, env_block: dict) -> None:
    _write_claude_settings(tmp_path, json.dumps({"env": env_block}))


@skip_windows_exec_surface
def test_agent_route_passes_on_a_clean_host(tmp_path: Path) -> None:
    result = _run(_host(tmp_path), tmp_path)
    assert "agent-route" in _labels(result.stdout, "PASS"), result.stdout


@skip_windows_exec_surface
def test_agent_route_fails_when_settings_env_redirects_claude(tmp_path: Path) -> None:
    """A vendor setup command rewrote the agent config to a proxy once, and the
    proxy did not serve the configured model; every request came back 429."""

    env = _host(tmp_path)
    _write_claude_env(tmp_path, {"ANTHROPIC_BASE_URL": PROXY_URL})
    result = _run(env, tmp_path)
    assert "agent-route" in _labels(result.stdout, "FAIL"), result.stdout
    assert "settings.env.ANTHROPIC_BASE_URL" in result.stdout, result.stdout
    assert "ESSENTIAL COMPONENTS MISSING" in result.stdout, result.stdout


@skip_windows_exec_surface
def test_agent_route_fails_when_the_shell_redirects_claude(tmp_path: Path) -> None:
    env = _host(tmp_path)
    env["ANTHROPIC_BASE_URL"] = PROXY_URL
    result = _run(env, tmp_path)
    assert "agent-route" in _labels(result.stdout, "FAIL"), result.stdout
    assert "shell.ANTHROPIC_BASE_URL" in result.stdout, result.stdout


@skip_windows_exec_surface
def test_agent_route_proxy_passes_when_the_operator_allows_it(tmp_path: Path) -> None:
    """An intentional proxy passes, and the pass names what it is routed through."""

    env = _host(tmp_path)
    _write_claude_env(tmp_path, {"ANTHROPIC_BASE_URL": PROXY_URL})
    env["PREFLIGHT_ALLOW_AGENT_PROXY"] = "1"
    result = _run(env, tmp_path)
    assert "agent-route" in _labels(result.stdout, "PASS"), result.stdout
    assert "agent-route" not in _labels(result.stdout, "FAIL"), result.stdout
    assert "PREFLIGHT_ALLOW_AGENT_PROXY=1" in result.stdout, result.stdout
    assert "settings.env.ANTHROPIC_BASE_URL" in result.stdout, result.stdout


@skip_windows_exec_surface
def test_agent_route_fails_when_the_shell_sets_an_api_key(tmp_path: Path) -> None:
    env = _host(tmp_path)
    env["ANTHROPIC_API_KEY"] = "test-key"
    result = _run(env, tmp_path)
    assert "agent-route" in _labels(result.stdout, "FAIL"), result.stdout
    assert "shell.ANTHROPIC_API_KEY" in result.stdout, result.stdout


@skip_windows_exec_surface
def test_agent_route_names_every_token_source(tmp_path: Path) -> None:
    env = _host(tmp_path)
    _write_claude_env(tmp_path, {"ANTHROPIC_API_KEY": "test-key"})
    env["ANTHROPIC_AUTH_TOKEN"] = "test-token"
    result = _run(env, tmp_path)
    assert "agent-route" in _labels(result.stdout, "FAIL"), result.stdout
    assert "settings.env.ANTHROPIC_API_KEY" in result.stdout, result.stdout
    assert "shell.ANTHROPIC_AUTH_TOKEN" in result.stdout, result.stdout


@skip_windows_exec_surface
def test_agent_route_reads_settings_from_claude_config_dir(tmp_path: Path) -> None:
    env = _host(tmp_path)
    config_dir = tmp_path / "claude-config"
    config_dir.mkdir()
    (config_dir / "settings.json").write_text(
        json.dumps({"env": {"ANTHROPIC_BASE_URL": PROXY_URL}}), encoding="utf-8"
    )
    env["CLAUDE_CONFIG_DIR"] = str(config_dir)
    result = _run(env, tmp_path)
    assert "agent-route" in _labels(result.stdout, "FAIL"), result.stdout
    assert "settings.env.ANTHROPIC_BASE_URL" in result.stdout, result.stdout


@skip_windows_exec_surface
def test_agent_route_is_measured_for_claude_code(tmp_path: Path) -> None:
    env = _host(tmp_path)
    env["ORCA_AGENT_CLI"] = "claude-code"
    _write_claude_env(tmp_path, {"ANTHROPIC_BASE_URL": PROXY_URL})
    result = _run(env, tmp_path)
    assert "agent-route" in _labels(result.stdout, "FAIL"), result.stdout


@skip_windows_exec_surface
def test_agent_route_treats_null_overrides_as_unset(tmp_path: Path) -> None:
    env = _host(tmp_path)
    _write_claude_settings(
        tmp_path, json.dumps({"env": {"ANTHROPIC_BASE_URL": None}})
    )
    result = _run(env, tmp_path)
    assert "agent-route" in _labels(result.stdout, "PASS"), result.stdout


@pytest.mark.parametrize(
    "settings_text",
    ["{not json", '["a list"]', '{"env": ["a list"]}'],
    ids=["malformed", "top-level-list", "env-list"],
)
@skip_windows_exec_surface
def test_agent_route_fails_on_unreadable_settings_even_when_proxy_allowed(
    tmp_path: Path, settings_text: str
) -> None:
    """An unread settings file is an unmeasured route: it fails as a file
    problem, the run still reaches its summary, and the proxy allowance does
    not pass it."""

    env = _host(tmp_path)
    _write_claude_settings(tmp_path, settings_text)
    env["PREFLIGHT_ALLOW_AGENT_PROXY"] = "1"
    result = _run(env, tmp_path)
    assert "agent-route" in _labels(result.stdout, "FAIL"), result.stdout
    assert "route not measured" in result.stdout, result.stdout
    assert "settings.env." not in result.stdout, result.stdout
    assert "ESSENTIAL COMPONENTS MISSING" in result.stdout, result.stdout


@skip_windows_exec_surface
def test_agent_route_fails_without_python_and_the_run_finishes(
    tmp_path: Path,
) -> None:
    env = _host(tmp_path, sanitized_path=True)
    _write_claude_env(tmp_path, {})
    # Mirror the system directories minus python so `command -v python3` misses.
    shim = tmp_path / "no-python"
    shim.mkdir()
    for system_dir in (Path("/usr/bin"), Path("/bin")):
        for tool in system_dir.iterdir():
            if tool.name.startswith("python") or os.path.lexists(shim / tool.name):
                continue
            (shim / tool.name).symlink_to(tool)
    env["PATH"] = f"{tmp_path / 'bin'}:{shim}"
    result = _run(env, tmp_path)
    assert "python3" in _labels(result.stdout, "FAIL"), result.stdout
    assert "agent-route" in _labels(result.stdout, "FAIL"), result.stdout
    assert "python3 is missing" in result.stdout, result.stdout
    assert "ESSENTIAL COMPONENTS MISSING" in result.stdout, result.stdout


@skip_windows_exec_surface
def test_agent_route_ignores_python_stderr_on_a_clean_settings_file(
    tmp_path: Path,
) -> None:
    """A warning the interpreter prints on stderr is not an override."""

    env = _host(tmp_path)
    _write_claude_env(tmp_path, {})
    site_dir = tmp_path / "noisy-site"
    site_dir.mkdir()
    (site_dir / "sitecustomize.py").write_text(
        "import sys\nsys.stderr.write('stray interpreter warning\\n')\n",
        encoding="utf-8",
    )
    env["PYTHONPATH"] = str(site_dir)
    result = _run(env, tmp_path)
    assert "agent-route" in _labels(result.stdout, "PASS"), result.stdout
    assert "stray interpreter warning" not in result.stdout, result.stdout


@pytest.mark.parametrize("agent_cli", ["codex", ""], ids=["codex", "unset"])
@skip_windows_exec_surface
def test_agent_route_warns_unmeasured_for_other_agent_clis(
    tmp_path: Path, agent_cli: str
) -> None:
    """The label is essential, so a seat it cannot measure still says so."""

    env = _host(tmp_path)
    env["ORCA_AGENT_CLI"] = agent_cli
    (tmp_path / "bin" / "codex").chmod(0o755)
    result = _run(env, tmp_path)
    assert "agent-route" in _labels(result.stdout, "WARN"), result.stdout
    assert "route not measured" in result.stdout, result.stdout
    assert re.search(r"!! +agent-route", result.stdout), result.stdout
