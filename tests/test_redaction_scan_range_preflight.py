"""Range-size preflight and engine-priority coverage for the redaction scan."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

from test_redaction_scan_commit_messages import _git, _repo_with_commits

from windows_exec_surface import skip_windows_exec_surface

pytestmark = skip_windows_exec_surface


def _head(repo: Path) -> str:
    return _git(repo, "rev-parse", "HEAD").stdout.strip()


def _write_executable(path: Path, content: str) -> None:
    path.write_text(content, encoding="utf-8")
    path.chmod(0o755)


def _fake_engine_bin(tmp_path: Path) -> tuple[Path, Path]:
    bin_dir = tmp_path / "fake-bin"
    bin_dir.mkdir()
    engine_log = tmp_path / "engine.log"
    _write_executable(
        bin_dir / "gitleaks",
        "#!/bin/sh\n"
        "printf '%s\\n' \"$*\" >> \"$FAKE_ENGINE_LOG\"\n"
        "previous=\n"
        "for arg do\n"
        "  if [ \"$previous\" = \"--report-path\" ]; then\n"
        "    printf '[]' > \"$arg\"\n"
        "  fi\n"
        "  previous=\"$arg\"\n"
        "done\n",
    )
    return bin_dir, engine_log


def _fake_priority_bin(tmp_path: Path, bin_dir: Path) -> Path:
    priority_log = tmp_path / "priority.log"
    _write_executable(bin_dir / "uname", "#!/bin/sh\nprintf 'Linux\\n'\n")
    _write_executable(
        bin_dir / "nice",
        "#!/bin/sh\n"
        "printf 'nice %s\\n' \"$*\" >> \"$FAKE_PRIORITY_LOG\"\n"
        "shift 2\n"
        "exec \"$@\"\n",
    )
    _write_executable(
        bin_dir / "ionice",
        "#!/bin/sh\n"
        "printf 'ionice %s\\n' \"$*\" >> \"$FAKE_PRIORITY_LOG\"\n"
        "shift\n"
        "exec \"$@\"\n",
    )
    return priority_log


def _scan(
    repo: Path,
    *args: str,
    env_extra: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    env = {**os.environ}
    env.pop("REDACTION_EXTRA_PATTERNS", None)
    env.pop("REDACTION_REQUIRE_EXTRA", None)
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
    assert "binary-files=1" in output, output
    assert "bytes=32" in output, output
    assert "--allow-large" in output, output
    assert not engine_log.exists(), output


def test_allow_large_runs_with_background_priority_wrapper(tmp_path: Path) -> None:
    repo, base = _range_repo(tmp_path)
    bin_dir, engine_log = _fake_engine_bin(tmp_path)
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
            "REDACTION_MAX_RANGE_BYTES": "8",
        },
    )
    output = result.stdout + result.stderr

    assert result.returncode == 0, output
    assert "range preflight" in result.stdout, output
    assert "bytes=32" in result.stdout, output
    assert "git" in engine_log.read_text(encoding="utf-8"), output
    priority = priority_log.read_text(encoding="utf-8")
    assert "nice" in priority, priority
    assert "ionice" in priority, priority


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
