"""Root .gitleaksignore validation and convergence coverage."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

from test_redaction_scan_commit_messages import _git, _repo_with_commits

from windows_exec_surface import skip_windows_exec_surface

pytestmark = skip_windows_exec_surface
requires_gitleaks = pytest.mark.skipif(
    shutil.which("gitleaks") is None,
    reason="gitleaks is not installed; the scanner requires it for real runs",
)

LEAK_TOKEN = "ghp_" + "ABCDEFGHIJKLMNOPQRSTUVWX"


def _rules(tmp_path: Path, *lines: str) -> Path:
    path = tmp_path / "scratch-rules.txt"
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return path


def _scan(
    repo: Path,
    rules: Path,
    *args: str,
) -> subprocess.CompletedProcess[str]:
    env = {**os.environ}
    for key in (
        "REDACTION_EXTRA_PATTERNS",
        "REDACTION_REQUIRE_EXTRA",
        "REDACTION_PROFILE",
        "REDACTION_REPO_ROOT",
        "REDACTION_WORKSPACE_ROOT",
    ):
        env.pop(key, None)
    env.update(
        {
            "HOME": str(repo.parent / "test-home"),
            "REDACTION_EXTRA_PATTERNS": str(rules),
        }
    )
    return subprocess.run(
        ["bash", str(repo / "scripts" / "redaction-scan.sh"), *args],
        cwd=repo,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )


def _output(result: subprocess.CompletedProcess[str]) -> str:
    return result.stdout + result.stderr


def _range_token_repo(tmp_path: Path) -> tuple[Path, str]:
    repo = _repo_with_commits(tmp_path, ["base"])
    base_branch = _git(repo, "branch", "--show-current").stdout.strip()
    _git(repo, "switch", "-c", "feature")
    (repo / ".gitleaksignore").write_text(
        f"# {LEAK_TOKEN}\n", encoding="utf-8"
    )
    _git(repo, "add", ".gitleaksignore")
    _git(repo, "commit", "-q", "-m", "add range token")
    return repo, base_branch


def _range_other_file_repo(tmp_path: Path) -> tuple[Path, str]:
    repo = _repo_with_commits(tmp_path, ["base"])
    base_branch = _git(repo, "branch", "--show-current").stdout.strip()
    _git(repo, "switch", "-c", "feature")
    (repo / "other.txt").write_text(f"{LEAK_TOKEN}\n", encoding="utf-8")
    _git(repo, "add", "other.txt")
    _git(repo, "commit", "-q", "-m", "add other token")
    return repo, base_branch


def _assert_range_token_finding(
    result: subprocess.CompletedProcess[str],
    path: str,
) -> None:
    output = _output(result)
    assert result.returncode == 1, output
    assert f"{path}:1  [github_token]" in output, output
    assert output.count("[github_token]") == 1, output


@requires_gitleaks
def test_loaded_rule_id_that_contains_its_literal_converges_in_tracked_and_range(
    tmp_path: Path,
) -> None:
    repo = _repo_with_commits(tmp_path, ["base"])
    rules = _rules(tmp_path, "repo_zzcorp|literal in id|repo_zzcorp")
    (repo / "note.txt").write_text("see repo_zzcorp here\n", encoding="utf-8")
    _git(repo, "add", "note.txt")
    _git(repo, "commit", "-q", "-m", "add note")
    base = _git(repo, "rev-parse", "HEAD").stdout.strip()

    before = _scan(repo, rules)
    assert before.returncode == 1, _output(before)
    assert "note.txt:1  [repo_zzcorp]" in _output(before)

    (repo / ".gitleaksignore").write_text(
        "note.txt:repo_zzcorp:1\n", encoding="utf-8"
    )
    _git(repo, "add", ".gitleaksignore")
    _git(repo, "commit", "-q", "-m", "add note exemption")

    tracked = _scan(repo, rules)
    ranged = _scan(repo, rules, "--range", f"{base}..HEAD")
    assert tracked.returncode == 0, _output(tracked)
    assert ranged.returncode == 0, _output(ranged)


@requires_gitleaks
def test_range_keeps_historical_gitleaksignore_rows_after_a_clean_tip(
    tmp_path: Path,
) -> None:
    repo, base_branch = _range_token_repo(tmp_path)
    rules = _rules(tmp_path, "repo_zzcorp|literal in id|repo_zzcorp")
    (repo / ".gitleaksignore").write_text("# clean at the tip\n", encoding="utf-8")
    _git(repo, "add", ".gitleaksignore")
    _git(repo, "commit", "-q", "-m", "clean range tip")

    _assert_range_token_finding(
        _scan(repo, rules, "--range", f"{base_branch}..feature"),
        ".gitleaksignore",
    )


@requires_gitleaks
def test_range_scans_the_tip_blob_when_worktree_ignore_is_clean(
    tmp_path: Path,
) -> None:
    repo, base_branch = _range_token_repo(tmp_path)
    rules = _rules(tmp_path, "repo_zzcorp|literal in id|repo_zzcorp")
    (repo / ".gitleaksignore").write_text("# clean only in the worktree\n", encoding="utf-8")

    _assert_range_token_finding(
        _scan(repo, rules, "--range", f"{base_branch}..feature"),
        ".gitleaksignore",
    )


@requires_gitleaks
def test_range_scans_the_named_tip_when_a_clean_main_worktree_is_checked_out(
    tmp_path: Path,
) -> None:
    repo, base_branch = _range_token_repo(tmp_path)
    rules = _rules(tmp_path, "repo_zzcorp|literal in id|repo_zzcorp")
    _git(repo, "switch", base_branch)
    (repo / ".gitleaksignore").write_text("# clean main worktree\n", encoding="utf-8")
    _git(repo, "add", ".gitleaksignore")
    _git(repo, "commit", "-q", "-m", "clean main worktree")

    _assert_range_token_finding(
        _scan(repo, rules, "--range", f"{base_branch}~1..feature"),
        ".gitleaksignore",
    )


@requires_gitleaks
def test_range_keeps_historical_gitleaksignore_rows_when_tip_deletes_file(
    tmp_path: Path,
) -> None:
    repo, base_branch = _range_token_repo(tmp_path)
    rules = _rules(tmp_path, "repo_zzcorp|literal in id|repo_zzcorp")
    _git(repo, "rm", "-q", ".gitleaksignore")
    _git(repo, "commit", "-q", "-m", "delete range tip ignore")

    _assert_range_token_finding(
        _scan(repo, rules, "--range", f"{base_branch}..feature"),
        ".gitleaksignore",
    )


@requires_gitleaks
def test_range_tip_fingerprint_does_not_exempt_a_removed_token(
    tmp_path: Path,
) -> None:
    repo = _repo_with_commits(tmp_path, ["base"])
    base_branch = _git(repo, "branch", "--show-current").stdout.strip()
    _git(repo, "switch", "-c", "feature")
    (repo / "note.txt").write_text(f"{LEAK_TOKEN}\n", encoding="utf-8")
    _git(repo, "add", "note.txt")
    _git(repo, "commit", "-q", "-m", "add token")
    (repo / "note.txt").write_text("clean at the tip\n", encoding="utf-8")
    (repo / ".gitleaksignore").write_text(
        "note.txt:github_token:1\n", encoding="utf-8"
    )
    _git(repo, "add", "note.txt", ".gitleaksignore")
    _git(repo, "commit", "-q", "-m", "remove token and add fingerprint")
    rules = _rules(tmp_path, "repo_zzcorp|literal in id|repo_zzcorp")

    _assert_range_token_finding(
        _scan(repo, rules, "--range", f"{base_branch}..feature"),
        "note.txt",
    )


@requires_gitleaks
def test_range_ignores_an_untracked_worktree_fingerprint(
    tmp_path: Path,
) -> None:
    repo, base_branch = _range_other_file_repo(tmp_path)
    (repo / ".gitleaksignore").write_text(
        "other.txt:github_token:1\n", encoding="utf-8"
    )
    rules = _rules(tmp_path, "repo_zzcorp|literal in id|repo_zzcorp")

    _assert_range_token_finding(
        _scan(repo, rules, "--range", f"{base_branch}..feature"),
        "other.txt",
    )


@requires_gitleaks
def test_range_ignores_a_checked_out_branch_fingerprint(
    tmp_path: Path,
) -> None:
    repo = _repo_with_commits(tmp_path, ["base"])
    main_branch = _git(repo, "branch", "--show-current").stdout.strip()
    _git(repo, "switch", "-c", "other")
    (repo / "other.txt").write_text(f"{LEAK_TOKEN}\n", encoding="utf-8")
    _git(repo, "add", "other.txt")
    _git(repo, "commit", "-q", "-m", "add other token")
    _git(repo, "switch", main_branch)
    (repo / ".gitleaksignore").write_text(
        "other.txt:github_token:1\n", encoding="utf-8"
    )
    _git(repo, "add", ".gitleaksignore")
    _git(repo, "commit", "-q", "-m", "add main fingerprint")
    rules = _rules(tmp_path, "repo_zzcorp|literal in id|repo_zzcorp")

    _assert_range_token_finding(
        _scan(repo, rules, "--range", f"{main_branch}..other"),
        "other.txt",
    )


@requires_gitleaks
def test_range_keeps_a_token_in_another_file_as_a_control(
    tmp_path: Path,
) -> None:
    repo, base_branch = _range_other_file_repo(tmp_path)
    rules = _rules(tmp_path, "repo_zzcorp|literal in id|repo_zzcorp")

    _assert_range_token_finding(
        _scan(repo, rules, "--range", f"{base_branch}..feature"),
        "other.txt",
    )


@requires_gitleaks
@pytest.mark.parametrize(
    ("line", "rule_id", "label"),
    (
        (f"{LEAK_TOKEN}:repo_zzcorp:1", "github_token", "token in path"),
        (f"note.txt:{LEAK_TOKEN}:1", "gitleaksignore_unknown_rule", "token in rule id"),
        (
            f"abcdef1:{LEAK_TOKEN}:r:1",
            "gitleaksignore_unknown_rule",
            "token in commit-prefixed rule id",
        ),
        (
            f"abcdef1:{LEAK_TOKEN}:repo_zzcorp:1",
            "github_token",
            "token in commit-prefixed path",
        ),
        ("repo_zzcorp.txt:repo_zzcorp:1", "repo_zzcorp", "literal in path"),
        ("note.txt:no_such_rule:1", "gitleaksignore_unknown_rule", "unknown rule"),
    ),
)
def test_fingerprint_smuggling_shapes_are_findings(
    tmp_path: Path,
    line: str,
    rule_id: str,
    label: str,
) -> None:
    repo = _repo_with_commits(tmp_path, ["base"])
    rules = _rules(tmp_path, "repo_zzcorp|literal in id|repo_zzcorp")
    (repo / "note.txt").write_text("clean\n", encoding="utf-8")
    (repo / ".gitleaksignore").write_text(line + "\n", encoding="utf-8")
    _git(repo, "add", "note.txt", ".gitleaksignore")
    _git(repo, "commit", "-q", "-m", "add fingerprint fixture")

    result = _scan(repo, rules)
    output = _output(result)
    assert result.returncode == 1, f"{label}: {output}"
    assert f".gitleaksignore:1  [{rule_id}]" in output, output


@requires_gitleaks
def test_hex_shaped_organization_literal_in_commit_part_is_scanned(
    tmp_path: Path,
) -> None:
    repo = _repo_with_commits(tmp_path, ["base"])
    rules = _rules(tmp_path, "repo_hex|hex literal|abc1234def")
    (repo / "note.txt").write_text("clean\n", encoding="utf-8")
    (repo / ".gitleaksignore").write_text(
        "abc1234def:note.txt:repo_hex:1\n", encoding="utf-8"
    )
    _git(repo, "add", "note.txt", ".gitleaksignore")
    _git(repo, "commit", "-q", "-m", "add commit fixture")

    result = _scan(repo, rules)
    output = _output(result)
    assert result.returncode == 1, output
    assert ".gitleaksignore:1  [repo_hex]" in output, output


@requires_gitleaks
def test_comments_blanks_and_free_text_are_checked_in_tracked_and_range_modes(
    tmp_path: Path,
) -> None:
    repo = _repo_with_commits(tmp_path, ["base"])
    rules = _rules(tmp_path, "repo_zzcorp|literal in id|repo_zzcorp")
    base = _git(repo, "rev-parse", "HEAD").stdout.strip()
    (repo / ".gitleaksignore").write_text(
        "# see repo_zzcorp\n\nnote.txt:repo_zzcorp:1\nplease ignore the next file\n",
        encoding="utf-8",
    )
    _git(repo, "add", ".gitleaksignore")
    _git(repo, "commit", "-q", "-m", "add malformed ignore line")

    tracked = _scan(repo, rules)
    ranged = _scan(repo, rules, "--range", f"{base}..HEAD")
    tracked_output = _output(tracked)
    ranged_output = _output(ranged)
    assert tracked.returncode == 1, tracked_output
    assert ranged.returncode == 1, ranged_output
    assert ".gitleaksignore:1  [repo_zzcorp]" in tracked_output
    assert ".gitleaksignore:4  [gitleaksignore_format]" in tracked_output
    assert ".gitleaksignore:4  [gitleaksignore_format]" in ranged_output


@requires_gitleaks
def test_token_in_a_gitleaksignore_comment_is_scanned(tmp_path: Path) -> None:
    repo = _repo_with_commits(tmp_path, ["base"])
    rules = _rules(tmp_path, "repo_zzcorp|literal in id|repo_zzcorp")
    (repo / ".gitleaksignore").write_text(
        f"# {LEAK_TOKEN}\n", encoding="utf-8"
    )
    _git(repo, "add", ".gitleaksignore")
    _git(repo, "commit", "-q", "-m", "add comment fixture")

    result = _scan(repo, rules)
    output = _output(result)
    assert result.returncode == 1, output
    assert ".gitleaksignore:1" in output, output
