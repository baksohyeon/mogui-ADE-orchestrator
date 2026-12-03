"""Tests for scripts/next-version using temporary Git repositories."""

from __future__ import annotations

import os
import shlex
import shutil
import subprocess
from pathlib import Path

import pytest

from windows_exec_surface import skip_windows_exec_surface


REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT = REPO_ROOT / "scripts" / "next-version"
pytestmark = skip_windows_exec_surface


def _git(*args: str, cwd: Path, check: bool = True) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(
        ["git", *args],
        cwd=cwd,
        capture_output=True,
        text=True,
        check=False,
    )
    if check:
        assert result.returncode == 0, result.stderr
    return result


def _repository_with_origin(
    tmp_path: Path,
    *,
    tags: list[str] | None = None,
    annotated_tags: list[str] | None = None,
    non_main_tags: list[str] | None = None,
    shallow: bool = False,
) -> Path:
    origin = tmp_path / "origin.git"
    _git("init", "--bare", "--initial-branch=main", str(origin), cwd=tmp_path)

    seed = tmp_path / "seed"
    _git("init", "--initial-branch=main", str(seed), cwd=tmp_path)
    _git("config", "user.email", "test@example.invalid", cwd=seed)
    _git("config", "user.name", "Test User", cwd=seed)
    (seed / "README").write_text("seed\n", encoding="utf-8")
    _git("add", "README", cwd=seed)
    _git("commit", "-m", "seed", cwd=seed)
    _git("remote", "add", "origin", str(origin), cwd=seed)

    for tag in tags or []:
        _git("tag", tag, cwd=seed)
    for tag in annotated_tags or []:
        _git("tag", "--annotate", tag, "--message", f"release {tag}", cwd=seed)
    if non_main_tags:
        _git("switch", "--create", "side", cwd=seed)
        (seed / "side").write_text("side\n", encoding="utf-8")
        _git("add", "side", cwd=seed)
        _git("commit", "--message", "side commit", cwd=seed)
        for tag in non_main_tags:
            _git("tag", tag, cwd=seed)
        _git("switch", "main", cwd=seed)

    _git("push", "origin", "main", cwd=seed)
    _git("push", "origin", "--tags", cwd=seed)

    clone = tmp_path / "clone"
    clone_source = f"file://{origin}" if shallow else str(origin)
    clone_args = ["clone"]
    if shallow:
        clone_args.extend(["--depth", "1"])
    clone_args.extend([clone_source, str(clone)])
    _git(*clone_args, cwd=tmp_path)
    return clone


def _run(
    repo: Path, *, env: dict[str, str] | None = None
) -> subprocess.CompletedProcess[str]:
    run_env = os.environ.copy()
    if env:
        run_env.update(env)
    return subprocess.run(
        [str(SCRIPT)],
        cwd=repo,
        capture_output=True,
        text=True,
        check=False,
        env=run_env,
    )


def test_no_matching_tags_starts_at_zero(tmp_path: Path) -> None:
    result = _run(_repository_with_origin(tmp_path))
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.0\n"


def test_one_matching_tag_increments_patch(tmp_path: Path) -> None:
    result = _run(_repository_with_origin(tmp_path, tags=["v0.5.353"]))
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.354\n"


def test_matching_tags_are_compared_numerically(tmp_path: Path) -> None:
    result = _run(
        _repository_with_origin(tmp_path, tags=["v0.5.99", "v0.5.353"])
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.354\n"


def test_other_major_minor_is_ignored(tmp_path: Path) -> None:
    result = _run(
        _repository_with_origin(tmp_path, tags=["v0.4.999", "v1.5.999"])
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.0\n"


def test_malformed_tag_is_ignored(tmp_path: Path) -> None:
    result = _run(
        _repository_with_origin(
            tmp_path, tags=["v0.5.900-suffix", "v0.5.invalid", "0.5.999"]
        )
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.0\n"


def test_extra_patch_component_is_ignored(tmp_path: Path) -> None:
    result = _run(_repository_with_origin(tmp_path, tags=["v0.5.353.1"]))
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.0\n"


def test_leading_zero_patch_is_ignored(tmp_path: Path) -> None:
    result = _run(_repository_with_origin(tmp_path, tags=["v0.5.007"]))
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.0\n"


def test_annotated_tag_is_counted(tmp_path: Path) -> None:
    result = _run(_repository_with_origin(tmp_path, annotated_tags=["v0.5.353"]))
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.354\n"


def test_tag_on_non_main_commit_is_counted(tmp_path: Path) -> None:
    result = _run(_repository_with_origin(tmp_path, non_main_tags=["v0.5.353"]))
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.354\n"


def test_overlong_patch_is_ignored(tmp_path: Path) -> None:
    result = _run(
        _repository_with_origin(tmp_path, tags=["v0.5.99999999999999999999"])
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.0\n"


def test_maximum_patch_exits_two(tmp_path: Path) -> None:
    result = _run(_repository_with_origin(tmp_path, tags=["v0.5.999999999"]))
    assert result.returncode == 2
    assert result.stdout == ""
    assert "highest allowed patch 999999999" in result.stderr


def test_unreachable_origin_does_not_trigger_a_fetch(tmp_path: Path) -> None:
    repo = _repository_with_origin(tmp_path, tags=["v0.5.353"])
    _git(
        "remote",
        "set-url",
        "origin",
        "ssh://127.0.0.1:9/unreachable",
        cwd=repo,
    )

    marker = tmp_path / "fetch-called"
    git_wrapper_dir = tmp_path / "bin"
    git_wrapper_dir.mkdir()
    real_git = shutil.which("git")
    assert real_git is not None
    wrapper = git_wrapper_dir / "git"
    wrapper.write_text(
        "#!/bin/sh\n"
        f"if [ \"$1\" = fetch ]; then touch {shlex.quote(str(marker))}; exit 99; fi\n"
        f"exec {shlex.quote(real_git)} \"$@\"\n",
        encoding="utf-8",
    )
    wrapper.chmod(0o755)

    result = _run(
        repo,
        env={"PATH": f"{git_wrapper_dir}{os.pathsep}{os.environ['PATH']}"},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.354\n"
    assert not marker.exists()


def test_missing_origin_main_keeps_exit_two(tmp_path: Path) -> None:
    repo = tmp_path / "repo"
    _git("init", "--initial-branch=main", str(repo), cwd=tmp_path)
    result = _run(repo)
    assert result.returncode == 2
    assert "origin/main is unavailable" in result.stderr


@pytest.mark.skipif(
    subprocess.run(["git", "--version"], capture_output=True, check=False).returncode != 0,
    reason="git is required for temporary repository tests",
)
def test_shallow_clone_keeps_exit_two(tmp_path: Path) -> None:
    result = _run(_repository_with_origin(tmp_path, shallow=True))
    assert result.returncode == 2
    assert "shallow clone detected" in result.stderr
