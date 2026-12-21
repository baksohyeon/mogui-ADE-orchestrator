"""Range-size preflight and engine-priority coverage for the redaction scan."""

from __future__ import annotations

import os
import shlex
import shutil
import subprocess
from pathlib import Path

import pytest

from test_redaction_scan_commit_messages import _git, _repo_with_commits

from windows_exec_surface import skip_windows_exec_surface

pytestmark = skip_windows_exec_surface


def _head(repo: Path) -> str:
    return _git(repo, "rev-parse", "HEAD").stdout.strip()


def _write_executable(path: Path, content: str) -> None:
    path.write_text(content, encoding="utf-8")
    path.chmod(0o755)


def _fake_engine_bin(tmp_path: Path, *, exit_code: int = 0) -> tuple[Path, Path]:
    bin_dir = tmp_path / "fake-bin"
    bin_dir.mkdir()
    engine_log = tmp_path / "engine.log"
    _write_executable(
        bin_dir / "gitleaks",
        "#!/bin/sh\n"
        "printf '%s\\n' \"$*\" >> \"$FAKE_ENGINE_LOG\"\n"
        "cat >/dev/null\n"
        "previous=\n"
        "for arg do\n"
        "  if [ \"$previous\" = \"--report-path\" ]; then\n"
        "    printf '[]' > \"$arg\"\n"
        "  fi\n"
        "  previous=\"$arg\"\n"
        f"done\nexit {exit_code}\n",
    )
    return bin_dir, engine_log


def _fake_priority_bin(
    tmp_path: Path,
    bin_dir: Path,
    *,
    platform: str = "Linux",
    available: bool = True,
    ionice_available: bool = True,
) -> Path:
    priority_log = tmp_path / "priority.log"
    _write_executable(bin_dir / "uname", f"#!/bin/sh\nprintf '{platform}\\n'\n")
    if platform == "Darwin":
        if available:
            taskpolicy = (
                "#!/bin/sh\n"
                "printf 'taskpolicy %s\\n' \"$*\" >> \"$FAKE_PRIORITY_LOG\"\n"
                "if [ \"$2\" = \"true\" ]; then exit 0; fi\n"
                "shift\n"
                "exec \"$@\"\n"
            )
        else:
            taskpolicy = (
                "#!/bin/sh\n"
                "printf 'taskpolicy %s\\n' \"$*\" >> \"$FAKE_PRIORITY_LOG\"\n"
                "exit 1\n"
            )
        _write_executable(bin_dir / "taskpolicy", taskpolicy)
    else:
        if available:
            nice = (
                "#!/bin/sh\n"
                "printf 'nice %s\\n' \"$*\" >> \"$FAKE_PRIORITY_LOG\"\n"
                "shift 2\n"
                "exec \"$@\"\n"
            )
        else:
            nice = "#!/bin/sh\nexit 1\n"
        if available and ionice_available:
            ionice = (
                "#!/bin/sh\n"
                "printf 'ionice %s\\n' \"$*\" >> \"$FAKE_PRIORITY_LOG\"\n"
                "shift\n"
                "exec \"$@\"\n"
            )
        else:
            ionice = "#!/bin/sh\nexit 1\n"
        _write_executable(bin_dir / "nice", nice)
        _write_executable(bin_dir / "ionice", ionice)
    return priority_log


def _scan(
    repo: Path,
    *args: str,
    env_extra: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    env = {**os.environ}
    env.pop("REDACTION_EXTRA_PATTERNS", None)
    env.pop("REDACTION_REQUIRE_EXTRA", None)
    env.pop("REDACTION_ALLOW_LARGE", None)
    env.pop("REDACTION_DISABLE_PRIORITY", None)
    env["HOME"] = str(repo.parent / "test-home")
    if env_extra:
        env.update(env_extra)
    return subprocess.run(
        ["bash", str(repo / "scripts" / "redaction-scan.sh"), *args],
        cwd=repo,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )


def _range_repo(tmp_path: Path) -> tuple[Path, str]:
    repo = _repo_with_commits(tmp_path, ["seed"])
    base = _head(repo)
    (repo / "payload.bin").write_bytes(b"\0" * 32)
    _git(repo, "add", "payload.bin")
    _git(repo, "commit", "-q", "-m", "add binary payload")
    return repo, base


def _merge_range_repo(tmp_path: Path) -> tuple[Path, str]:
    repo = _repo_with_commits(tmp_path, ["seed"])
    main_branch = _git(repo, "branch", "--show-current").stdout.strip()
    _git(repo, "switch", "-c", "feature")
    _git(repo, "commit", "--allow-empty", "-q", "-m", "feature change")
    _git(repo, "switch", main_branch)
    (repo / "big.bin").write_bytes(b"x" * 4096)
    _git(repo, "add", "big.bin")
    _git(repo, "commit", "-q", "-m", "add big blob")
    _git(repo, "switch", "feature")
    _git(repo, "merge", "--no-ff", "-q", main_branch, "-m", "merge main")
    return repo, main_branch


def test_oversized_range_stops_before_starting_the_engine(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "REDACTION_MAX_RANGE_BYTES": "8",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 3, output
    assert "range preflight" in output, output
    assert "files=1" in output, output
    assert "bytes=32" in output, output
    assert "--allow-large" in output, output
    assert not engine_log.exists(), output


@pytest.mark.parametrize(
    ("platform", "expected_invocation"),
    (
        ("Linux", "nice -n 19 ionice -c3 {engine} git"),
        ("Darwin", "taskpolicy -b {engine} git"),
    ),
)
def test_allow_large_runs_with_background_priority_wrapper(
    tmp_path: Path,
    platform: str,
    expected_invocation: str,
) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)
    priority_log = _fake_priority_bin(tmp_path, bin_dir, platform=platform)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        "--allow-large",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "FAKE_PRIORITY_LOG": str(priority_log),
            "REDACTION_MAX_RANGE_BYTES": "8",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 0, output
    assert "range preflight" in result.stdout, output
    assert "bytes=32" in result.stdout, output
    assert "git" in engine_log.read_text(encoding="utf-8"), output
    priority = priority_log.read_text(encoding="utf-8")
    assert expected_invocation.format(engine=bin_dir / "gitleaks") in priority, priority


def test_linux_nice_only_fallback_wraps_the_engine(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)
    priority_log = _fake_priority_bin(
        tmp_path,
        bin_dir,
        platform="Linux",
        available=True,
        ionice_available=False,
    )

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        "--allow-large",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "FAKE_PRIORITY_LOG": str(priority_log),
            "REDACTION_MAX_RANGE_BYTES": "8",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 0, output
    priority = priority_log.read_text(encoding="utf-8")
    engine = bin_dir / "gitleaks"
    assert f"nice -n 19 {engine} git" in priority, priority
    assert f"ionice -c3 {engine} git" not in priority, priority


def test_oversized_range_skips_the_informational_numstat_pass(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)
    real_git = shutil.which("git")
    assert real_git is not None
    numstat_marker = tmp_path / "numstat-called"
    (bin_dir / "git").write_text(
        "#!/bin/sh\n"
        "for arg do\n"
        "  if [ \"$arg\" = \"--numstat\" ]; then\n"
        f"    : > {shlex.quote(str(numstat_marker))}\n"
        "    exit 99\n"
        "  fi\n"
        "done\n"
        f"exec {shlex.quote(real_git)} \"$@\"\n",
        encoding="utf-8",
    )
    (bin_dir / "git").chmod(0o755)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "REDACTION_MAX_RANGE_BYTES": "8",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 3, output
    assert not numstat_marker.exists(), output


def test_batch_check_missing_blob_fails_closed(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)
    real_git = shutil.which("git")
    assert real_git is not None
    (bin_dir / "git").write_text(
        "#!/bin/sh\n"
        "if [ \"${1:-}\" = \"cat-file\" ] && [ \"${2:-}\" = \"--batch-check\" ]; then\n"
        "  cat >/dev/null\n"
        "  printf 'deadbeef missing\\n'\n"
        "  exit 0\n"
        "fi\n"
        f"exec {shlex.quote(real_git)} \"$@\"\n",
        encoding="utf-8",
    )
    (bin_dir / "git").chmod(0o755)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 2, output
    assert "could not resolve blob size" in output, output
    assert not engine_log.exists(), output


def test_batch_check_failure_fails_closed(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)
    real_git = shutil.which("git")
    assert real_git is not None
    (bin_dir / "git").write_text(
        "#!/bin/sh\n"
        "if [ \"${1:-}\" = \"cat-file\" ] && [ \"${2:-}\" = \"--batch-check\" ]; then\n"
        "  cat >/dev/null\n"
        "  printf 'batch check failed\\n' >&2\n"
        "  exit 99\n"
        "fi\n"
        f"exec {shlex.quote(real_git)} \"$@\"\n",
        encoding="utf-8",
    )
    (bin_dir / "git").chmod(0o755)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 2, output
    assert "could not inspect range blobs: batch check failed" in output, output
    assert not engine_log.exists(), output


def test_environment_allow_large_continues_the_range_scan(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "REDACTION_ALLOW_LARGE": "1",
            "REDACTION_MAX_RANGE_BYTES": "8",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 0, output
    assert "bytes=32" in result.stdout, output
    assert "range size limit bypassed by REDACTION_ALLOW_LARGE=1" in result.stderr, output
    assert "git" in engine_log.read_text(encoding="utf-8"), output


@pytest.mark.parametrize("value", ("yes", "true", "1a", " 1", "2"))
def test_invalid_environment_allow_large_fails_in_range(
    tmp_path: Path, value: str
) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "REDACTION_ALLOW_LARGE": value,
            "REDACTION_MAX_RANGE_BYTES": "8",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 2, output
    assert "REDACTION_ALLOW_LARGE" in output, output
    assert value in output, output
    assert not engine_log.exists(), output


@pytest.mark.parametrize("args", ((), ("--staged",)))
def test_environment_allow_large_is_ignored_outside_range(
    tmp_path: Path, args: tuple[str, ...]
) -> None:
    repo = _repo_with_commits(tmp_path, ["plain change"])
    bin_dir, baseline_engine_log = _fake_engine_bin(tmp_path)
    common_env = {
        "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
        "FAKE_ENGINE_LOG": str(baseline_engine_log),
    }

    baseline = _scan(repo, *args, env_extra=common_env)
    with_variable = _scan(
        repo,
        *args,
        env_extra={**common_env, "REDACTION_ALLOW_LARGE": "1"},
    )

    assert with_variable.returncode == baseline.returncode, (
        baseline.stdout
        + baseline.stderr
        + with_variable.stdout
        + with_variable.stderr
    )
    assert with_variable.stdout == baseline.stdout
    assert with_variable.stderr == baseline.stderr


def test_invalid_environment_allow_large_is_ignored_full_tree(
    tmp_path: Path,
) -> None:
    repo = _repo_with_commits(tmp_path, ["plain change"])
    bin_dir, engine_log = _fake_engine_bin(tmp_path)

    result = _scan(
        repo,
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "REDACTION_ALLOW_LARGE": "yes",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 0, output


def test_small_range_keeps_zero_file_scan_clean(tmp_path: Path) -> None:
    repo = _repo_with_commits(tmp_path, ["seed"])
    head = _head(repo)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)
    priority_log = _fake_priority_bin(tmp_path, bin_dir)

    result = _scan(
        repo,
        "--range",
        f"{head}..{head}",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "FAKE_PRIORITY_LOG": str(priority_log),
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 0, output
    assert "files=0" in result.stdout, output
    assert "binary-files=0" in result.stdout, output
    assert "bytes=0" in result.stdout, output


def test_range_without_right_endpoint_scans_to_head(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)

    result = _scan(
        repo,
        "--range",
        f"{base}..",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 0, output
    assert "range preflight" in result.stdout, output
    assert "files=1" in result.stdout, output
    assert "binary-files=1" in result.stdout, output
    assert "bytes=32" in result.stdout, output
    assert "git" in engine_log.read_text(encoding="utf-8"), output


def test_merge_first_parent_blob_is_counted_by_preflight(tmp_path: Path) -> None:
    repo, main_branch = _merge_range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)

    result = _scan(
        repo,
        "--range",
        f"{main_branch}..feature",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "REDACTION_MAX_RANGE_BYTES": "1000",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 3, output
    assert "bytes=4096" in output, output
    assert "big.bin" in output, output
    assert not engine_log.exists(), output


def test_oversized_range_names_five_largest_blob_paths(tmp_path: Path) -> None:
    repo = _repo_with_commits(tmp_path, ["seed"])
    base = _head(repo)
    sizes = (("one.bin", 50), ("two.bin", 40), ("three.bin", 30), ("four.bin", 20), ("five.bin", 10), ("six.bin", 5))
    for name, size in sizes:
        (repo / name).write_bytes(bytes([size]) * size)
    _git(repo, "add", *(name for name, _ in sizes))
    _git(repo, "commit", "-q", "-m", "add range blobs")
    bin_dir, engine_log = _fake_engine_bin(tmp_path)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "REDACTION_MAX_RANGE_BYTES": "1",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 3, output
    assert "largest blobs:" in output, output
    for name, _ in sizes[:5]:
        assert name in output, output
    assert "six.bin" not in output, output
    assert not engine_log.exists(), output


def test_allow_large_without_range_is_exit_two(tmp_path: Path) -> None:
    repo = _repo_with_commits(tmp_path, ["seed"])

    result = _scan(repo, "--allow-large")
    output = result.stdout + result.stderr

    assert result.returncode == 2, output
    assert "requires --range" in output, output


def test_darwin_priority_falls_back_when_taskpolicy_is_unavailable(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)
    priority_log = _fake_priority_bin(
        tmp_path, bin_dir, platform="Darwin", available=False
    )

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        "--allow-large",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "FAKE_PRIORITY_LOG": str(priority_log),
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 0, output
    assert "taskpolicy is unavailable" in output, output
    assert "git" in engine_log.read_text(encoding="utf-8"), output
    assert f"taskpolicy -b {bin_dir / 'gitleaks'} git" not in priority_log.read_text(
        encoding="utf-8"
    ), output


def test_gitlink_entries_are_skipped_by_range_preflight(tmp_path: Path) -> None:
    repo = _repo_with_commits(tmp_path, ["seed"])
    base = _head(repo)
    submodule = tmp_path / "submodule"
    submodule.mkdir()
    _git(submodule, "init", "-q")
    (submodule / "module.txt").write_text("module content\n", encoding="utf-8")
    _git(submodule, "add", "module.txt")
    _git(submodule, "commit", "-q", "-m", "module seed")
    _git(
        repo,
        "-c",
        "protocol.file.allow=always",
        "submodule",
        "add",
        "-q",
        str(submodule),
        "nested",
    )
    _git(repo, "add", ".gitmodules", "nested")
    _git(repo, "commit", "-q", "-m", "add module")
    bin_dir, engine_log = _fake_engine_bin(tmp_path)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 0, output
    assert "files=1" in result.stdout, output
    assert "could not resolve blob size" not in output, output


def test_gitlink_to_regular_file_counts_the_new_blob(tmp_path: Path) -> None:
    repo = _repo_with_commits(tmp_path, ["seed"])
    submodule = tmp_path / "submodule"
    submodule.mkdir()
    _git(submodule, "init", "-q")
    (submodule / "module.txt").write_text("module content\n", encoding="utf-8")
    _git(submodule, "add", "module.txt")
    _git(submodule, "commit", "-q", "-m", "module seed")
    _git(
        repo,
        "-c",
        "protocol.file.allow=always",
        "submodule",
        "add",
        "-q",
        str(submodule),
        "nested",
    )
    _git(repo, "add", ".gitmodules", "nested")
    _git(repo, "commit", "-q", "-m", "add module")
    base = _head(repo)
    _git(repo, "rm", "-q", "nested")
    (repo / "nested").write_bytes(b"x" * 32)
    _git(repo, "add", "nested")
    _git(repo, "commit", "-q", "-m", "replace module with file")
    bin_dir, engine_log = _fake_engine_bin(tmp_path)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "REDACTION_MAX_RANGE_BYTES": "8",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 3, output
    assert "files=2" in output, output
    assert "bytes=32" in output, output
    assert not engine_log.exists(), output


def test_add_then_delete_blob_counts_once_across_range(tmp_path: Path) -> None:
    repo = _repo_with_commits(tmp_path, ["seed"])
    base = _head(repo)
    (repo / "transient.bin").write_bytes(b"x" * 32)
    _git(repo, "add", "transient.bin")
    _git(repo, "commit", "-q", "-m", "add transient blob")
    _git(repo, "rm", "-q", "transient.bin")
    _git(repo, "commit", "-q", "-m", "delete transient blob")
    bin_dir, engine_log = _fake_engine_bin(tmp_path)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "REDACTION_MAX_RANGE_BYTES": "8",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 3, output
    assert "files=1" in output, output
    assert "bytes=32" in output, output
    assert not engine_log.exists(), output


def test_python_blocks_run_in_isolated_mode(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    (repo / "subprocess.py").write_text(
        'raise RuntimeError("PLANTED_SUBPROCESS_RAN")\n', encoding="utf-8"
    )
    _git(repo, "add", "subprocess.py")
    _git(repo, "commit", "-q", "-m", "add module named subprocess")
    bin_dir, engine_log = _fake_engine_bin(tmp_path)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        "--allow-large",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 0, output
    assert "PLANTED_SUBPROCESS_RAN" not in output, output


def test_range_diff_failure_is_exit_two_before_engine(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)
    real_git = shutil.which("git")
    assert real_git
    _write_executable(
        bin_dir / "git",
        "#!/bin/sh\n"
        "if [ \"$1\" = log ] && [ \"$2\" = --raw ]; then\n"
        "  printf 'synthetic diff failure\\n' >&2\n"
        "  exit 1\n"
        "fi\n"
        f"exec {real_git} \"$@\"\n",
    )

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 2, output
    assert "could not preflight range" in output, output
    assert not engine_log.exists(), output


def test_invalid_range_size_limit_is_exit_two(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "REDACTION_MAX_RANGE_BYTES": "large",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 2, output
    assert "REDACTION_MAX_RANGE_BYTES must be a non-negative integer" in output
    assert not engine_log.exists(), output


def test_engine_exit_one_is_exit_two(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path, exit_code=1)
    priority_log = _fake_priority_bin(tmp_path, bin_dir)

    result = _scan(
        repo,
        "--range",
        f"{base}..HEAD",
        "--allow-large",
        env_extra={
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "FAKE_ENGINE_LOG": str(engine_log),
            "FAKE_PRIORITY_LOG": str(priority_log),
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 2, output
    assert "engine error, not a finding" in output, output
