"""Tests for scripts/next-version using temporary Git repositories."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest


REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT = REPO_ROOT / "scripts" / "next-version"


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


def _repository_with_origin(tmp_path: Path, *, shallow: bool = False) -> Path:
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
    _git("push", "origin", "main", cwd=seed)

    clone = tmp_path / "clone"
    clone_source = f"file://{origin}" if shallow else str(origin)
    clone_args = ["clone"]
    if not shallow:
        clone_args.append("--no-tags")
    else:
        clone_args.extend(["--depth", "1"])
    clone_args.extend([clone_source, str(clone)])
    _git(*clone_args, cwd=tmp_path)
    return clone


def _add_tags(tmp_path: Path, tags: list[str]) -> Path:
    repo = _repository_with_origin(tmp_path)
    seed = tmp_path / "seed"
    for tag in tags:
        _git("tag", tag, cwd=seed)
        _git("push", "origin", f"refs/tags/{tag}", cwd=seed)
    return repo


def _run(repo: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [str(SCRIPT)],
        cwd=repo,
        capture_output=True,
        text=True,
        check=False,
    )


def test_no_matching_tags_starts_at_zero(tmp_path: Path) -> None:
    result = _run(_repository_with_origin(tmp_path))
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.0\n"


def test_one_matching_tag_increments_patch(tmp_path: Path) -> None:
    result = _run(_add_tags(tmp_path, ["v0.5.353"]))
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.354\n"


def test_matching_tags_are_compared_numerically(tmp_path: Path) -> None:
    result = _run(_add_tags(tmp_path, ["v0.5.99", "v0.5.353"]))
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.354\n"


def test_other_major_minor_is_ignored(tmp_path: Path) -> None:
    result = _run(_add_tags(tmp_path, ["v0.4.999", "v1.5.999"]))
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.0\n"


def test_malformed_tag_is_ignored(tmp_path: Path) -> None:
    result = _run(
        _add_tags(tmp_path, ["v0.5.900-suffix", "v0.5.invalid", "0.5.999"])
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == "0.5.0\n"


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
