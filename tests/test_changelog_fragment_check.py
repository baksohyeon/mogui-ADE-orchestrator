from __future__ import annotations

import subprocess
import sys
from pathlib import Path

import pytest


REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT = REPO_ROOT / "scripts" / "changelog-fragment-check"


def _git(root: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", *args], cwd=root, check=True, capture_output=True, text=True
    )
    return result.stdout.strip()


def _seed_repo(tmp_path: Path, body: str | None = None) -> tuple[Path, str]:
    root = tmp_path / "repo"
    (root / "master-ops" / "changelog.d").mkdir(parents=True)
    (root / "master-ops" / "CHANGELOG.md").write_text("# Changelog\n", encoding="utf-8")
    if body is not None:
        (root / "master-ops" / "changelog.d" / "2026-12-07-existing.md").write_text(
            body, encoding="utf-8"
        )
    _git(root, "init", "-q")
    _git(root, "config", "user.email", "worker@example.invalid")
    _git(root, "config", "user.name", "worker")
    _git(root, "add", ".")
    _git(root, "commit", "-qm", "base")
    return root, _git(root, "rev-parse", "HEAD")


def _run(root: Path, base: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(SCRIPT), base],
        cwd=root,
        capture_output=True,
        text=True,
    )


def _add_fragment(root: Path, body: str, name: str = "2026-12-07-new-entry.md") -> None:
    (root / "master-ops" / "changelog.d" / name).write_text(body, encoding="utf-8")
    _git(root, "add", ".")
    _git(root, "commit", "-qm", "fragment")


def test_fragment_without_heading_fails(tmp_path: Path) -> None:
    root, base = _seed_repo(tmp_path)
    _add_fragment(root, "An untitled entry.\n\n- did it\n")

    result = _run(root, base)

    assert result.returncode == 1
    assert "fragment must start with a level-one heading" in result.stderr
    assert "2026-12-07-new-entry.md" in result.stderr


def test_whitespace_only_fragment_fails(tmp_path: Path) -> None:
    root, base = _seed_repo(tmp_path)
    _add_fragment(root, " \n\t\n")

    result = _run(root, base)

    assert result.returncode == 1
    assert "empty fragment" in result.stderr


def test_fragment_with_deeper_heading_fails(tmp_path: Path) -> None:
    root, base = _seed_repo(tmp_path)
    _add_fragment(root, "\n\n## Nested\n\n- did it\n")

    result = _run(root, base)

    assert result.returncode == 1
    assert "fragment must start with a level-one heading" in result.stderr


def test_fragment_with_empty_heading_fails(tmp_path: Path) -> None:
    root, base = _seed_repo(tmp_path)
    _add_fragment(root, "#   \n\n- did it\n")

    result = _run(root, base)

    assert result.returncode == 1
    assert "fragment must start with a level-one heading" in result.stderr


def test_fragment_with_hash_only_heading_fails(tmp_path: Path) -> None:
    root, base = _seed_repo(tmp_path)
    _add_fragment(root, "# #\n\n- did it\n")

    result = _run(root, base)

    assert result.returncode == 1
    assert "fragment must start with a level-one heading" in result.stderr


@pytest.mark.parametrize("heading", ["# Added", "# Changed", "# Fixed", "# Removed", "# Security"])
def test_fold_safe_headings_pass(tmp_path: Path, heading: str) -> None:
    root, base = _seed_repo(tmp_path)
    _add_fragment(root, f"\n\n{heading}\n\n- did it\n")

    result = _run(root, base)

    assert result.returncode == 0, result.stderr


def test_existing_fragment_is_not_rechecked_as_new(tmp_path: Path) -> None:
    root, base = _seed_repo(tmp_path, "An older entry without a heading.\n")

    result = _run(root, base)

    assert result.returncode == 0, result.stderr
