"""hooks/pre-push hands the scanner everything a push adds to the remote it pushes to (BUG-32)."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest
from windows_exec_surface import skip_windows_exec_surface

pytestmark = skip_windows_exec_surface

REPO = Path(__file__).resolve().parents[1]
HOOK = REPO / "hooks" / "pre-push"
SCANNER = REPO / "scripts" / "redaction-scan.sh"
ZERO = "0" * 40
TOKEN = "gh" + "p_" + "aB3dE5gH7jK9mN1pQ3sT5vW7yZ9bD1fH3jK5"

# Records its arguments; exits 1 when they equal one of the space-separated
# FAIL_ARGS entries written as "--range=A..B" or "--history=SHA".
STUB = """#!/usr/bin/env bash
echo "args=$*" >> "$STUB_LOG"
for spec in $FAIL_ARGS; do
  [ "$*" = "${spec/=/ }" ] && exit 1
done
exit 0
"""


def git(repo: Path, *args: str) -> str:
    done = subprocess.run(
        ["git", "-C", str(repo), *args], capture_output=True, text=True, check=True
    )
    return done.stdout.strip()


def commit(repo: Path, name: str, text: str) -> str:
    (repo / name).write_text(text)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", f"add {name}")
    return git(repo, "rev-parse", "HEAD")


def make_repo(tmp_path: Path, scanner_source: str | None = STUB) -> Path:
    repo = tmp_path / "work"
    repo.mkdir()
    git(repo, "init", "-q", "-b", "main")
    git(repo, "config", "user.email", "t@example.invalid")
    git(repo, "config", "user.name", "t")
    (repo / "scripts").mkdir()
    # The scanner stays untracked so no checkout or commit in a test can remove or scan it.
    (repo / ".git" / "info" / "exclude").write_text("scripts/\nconfig/\n")
    if scanner_source is not None:
        stub = repo / "scripts" / "redaction-scan.sh"
        stub.write_text(scanner_source)
        stub.chmod(0o755)
    return repo


def track(repo: Path, remote: str, branch: str, sha: str) -> None:
    git(repo, "update-ref", f"refs/remotes/{remote}/{branch}", sha)


def new_ref(sha: str, ref: str) -> str:
    return f"{ref} {sha} {ref} {ZERO}"


def run_hook(repo: Path, remote: str, lines: list[str], fail_args: str = ""):
    log = repo.parent / "scanner.log"
    log.write_text("")
    env = {**os.environ, "STUB_LOG": str(log), "FAIL_ARGS": fail_args}
    done = subprocess.run(
        ["bash", str(HOOK), remote, "https://example.invalid/x.git"],
        cwd=repo,
        input="".join(f"{line}\n" for line in lines),
        capture_output=True,
        text=True,
        env=env,
    )
    calls = [x.removeprefix("args=") for x in log.read_text().splitlines() if x]
    return done, calls


def covered(repo: Path, call: str) -> set[str]:
    """Commits the scanner would walk for one recorded call."""
    flag, spec = call.split(" ", 1)
    assert flag in ("--range", "--history"), call
    return set(git(repo, "rev-list", spec).split())


def expected_new(repo: Path, sha: str, remote: str) -> set[str]:
    """What the sha adds over the remote's tracking refs; a URL push has none."""
    return set(git(repo, "rev-list", sha, "--not", f"--remotes={remote}").split())


def assert_superset(repo: Path, remote: str, shas: list[str], calls: list[str]) -> None:
    assert len(calls) == len(shas), calls
    for sha, call in zip(shas, calls):
        missing = expected_new(repo, sha, remote) - covered(repo, call)
        assert not missing, f"{call} leaves {len(missing)} new commit(s) unscanned"


def two_remote_repo(tmp_path: Path):
    repo = make_repo(tmp_path)
    root = commit(repo, "a.txt", "a\n")
    track(repo, "origin", "main", root)
    feature = commit(repo, "b.txt", "b\n")
    return repo, root, feature


def test_push_to_an_empty_second_remote_scans_everything(tmp_path):
    repo, _root, feature = two_remote_repo(tmp_path)

    done, calls = run_hook(repo, "pub", [new_ref(feature, "refs/heads/feat")])

    assert done.returncode == 0, done.stderr
    assert_superset(repo, "pub", [feature], calls)
    assert calls == [f"--history {feature}"]


def test_push_to_a_second_remote_with_its_own_main_scans_beyond_that_main(tmp_path):
    repo, root, feature = two_remote_repo(tmp_path)
    pub_main = commit(repo, "c.txt", "c\n")
    track(repo, "pub", "main", pub_main)
    feature = commit(repo, "d.txt", "d\n")

    done, calls = run_hook(repo, "pub", [new_ref(feature, "refs/heads/feat")])

    assert done.returncode == 0, done.stderr
    assert_superset(repo, "pub", [feature], calls)
    assert calls == [f"--range {pub_main}..{feature}"]
    assert root not in covered(repo, calls[0])


def test_branch_and_tag_named_origin_main_do_not_hide_commits(tmp_path):
    repo, base, feature = two_remote_repo(tmp_path)
    git(repo, "branch", "origin/main", feature)
    git(repo, "tag", "origin/main", feature)

    done, calls = run_hook(repo, "origin", [new_ref(feature, "refs/heads/feat")])

    assert done.returncode == 0, done.stderr
    assert_superset(repo, "origin", [feature], calls)
    assert calls == [f"--range {base}..{feature}"]


def test_master_default_branch_is_an_anchor(tmp_path):
    repo = make_repo(tmp_path)
    base = commit(repo, "a.txt", "a\n")
    track(repo, "origin", "master", base)
    feature = commit(repo, "b.txt", "b\n")

    done, calls = run_hook(repo, "origin", [new_ref(feature, "refs/heads/feat")])

    assert done.returncode == 0, done.stderr
    assert_superset(repo, "origin", [feature], calls)
    assert calls == [f"--range {base}..{feature}"]


def test_orphan_ref_is_scanned_whole(tmp_path):
    repo, _base, _feature = two_remote_repo(tmp_path)
    git(repo, "checkout", "-q", "--orphan", "orphan")
    git(repo, "rm", "-rfq", "--ignore-unmatch", ".")
    orphan = commit(repo, "o.txt", "o\n")

    done, calls = run_hook(repo, "origin", [new_ref(orphan, "refs/heads/orphan")])

    assert done.returncode == 0, done.stderr
    assert_superset(repo, "origin", [orphan], calls)


def test_push_by_url_scans_everything_reachable(tmp_path):
    repo, _base, feature = two_remote_repo(tmp_path)

    url = "https://example.invalid/other.git"
    done, calls = run_hook(repo, url, [new_ref(feature, "refs/heads/feat")])

    assert done.returncode == 0, done.stderr
    assert calls == [f"--history {feature}"]
    assert covered(repo, calls[0]) == set(git(repo, "rev-list", feature).split())


def test_separate_pushurl_makes_tracking_refs_untrusted(tmp_path):
    repo, _base, feature = two_remote_repo(tmp_path)
    git(repo, "config", "remote.origin.url", "https://example.invalid/fetch.git")
    git(repo, "config", "remote.origin.pushurl", "https://example.invalid/push.git")

    done, calls = run_hook(repo, "origin", [new_ref(feature, "refs/heads/feat")])

    assert done.returncode == 0, done.stderr
    assert calls == [f"--history {feature}"]


def test_scanner_rejects_history_combined_with_range(tmp_path):
    for first, second in (
        (["--range", "HEAD~1..HEAD"], ["--history", "HEAD"]),
        (["--history", "HEAD"], ["--range", "HEAD~1..HEAD"]),
    ):
        done = subprocess.run(
            ["bash", str(SCANNER), *first, *second],
            cwd=REPO,
            capture_output=True,
            text=True,
        )
        assert done.returncode == 2
        assert "cannot be combined" in done.stderr


def test_remote_tip_present_is_the_base(tmp_path):
    repo, base, feature = two_remote_repo(tmp_path)

    done, calls = run_hook(repo, "origin", [f"refs/heads/main {feature} refs/heads/main {base}"])

    assert done.returncode == 0, done.stderr
    assert calls == [f"--range {base}..{feature}"]


def test_absent_remote_tip_falls_back_to_the_tracking_refs(tmp_path):
    repo, base, feature = two_remote_repo(tmp_path)
    unfetched = "ab" * 20

    done, calls = run_hook(repo, "origin", [f"refs/heads/main {feature} refs/heads/main {unfetched}"])

    assert done.returncode == 0, done.stderr
    assert_superset(repo, "origin", [feature], calls)
    assert calls == [f"--range {base}..{feature}"]


def test_first_ref_fails_and_second_passes_fails_the_hook(tmp_path):
    repo, base, first = two_remote_repo(tmp_path)
    git(repo, "checkout", "-q", "-b", "second", base)
    second = commit(repo, "c.txt", "c\n")

    done, calls = run_hook(
        repo,
        "origin",
        [new_ref(first, "refs/heads/first"), new_ref(second, "refs/heads/second")],
        fail_args=f"--range={base}..{first}",
    )

    assert done.returncode != 0
    assert calls == [f"--range {base}..{first}", f"--range {base}..{second}"]


def test_deletion_plus_a_ref_scans_only_the_ref(tmp_path):
    repo, base, feature = two_remote_repo(tmp_path)

    done, calls = run_hook(
        repo,
        "origin",
        [f"(delete) {ZERO} refs/heads/gone {'1' * 40}", new_ref(feature, "refs/heads/feat")],
    )

    assert done.returncode == 0, done.stderr
    assert calls == [f"--range {base}..{feature}"]


def test_base_equal_to_sha_passes_without_a_scan(tmp_path):
    repo = make_repo(tmp_path)
    tip = commit(repo, "a.txt", "a\n")
    track(repo, "origin", "main", tip)

    done, calls = run_hook(repo, "origin", [new_ref(tip, "refs/tags/v1")])

    assert done.returncode == 0, done.stderr
    assert calls == []


@pytest.mark.parametrize(
    "lines",
    [[], [f"(delete) {ZERO} refs/heads/gone {'1' * 40}"]],
    ids=["empty-stdin", "deletion-only"],
)
def test_nothing_to_scan_falls_back_to_the_tracked_tree(tmp_path, lines):
    repo = make_repo(tmp_path)
    commit(repo, "a.txt", "a\n")

    done, calls = run_hook(repo, "origin", lines)

    assert done.returncode == 0, done.stderr
    assert calls == [""]


def real_scanner_repo(tmp_path: Path) -> Path:
    repo = make_repo(tmp_path, scanner_source=None)
    shutil.copy(SCANNER, repo / "scripts" / "redaction-scan.sh")
    shutil.copytree(REPO / "config", repo / "config")
    # The scanner and its config stay untracked so they cannot appear in a scanned commit.
    (repo / ".git" / "info" / "exclude").write_text("scripts/\nconfig/\n")
    return repo


def test_history_preflight_counts_the_root_commit_whatever_log_showroot_says(tmp_path):
    if shutil.which("gitleaks") is None:
        pytest.skip("gitleaks is not on PATH")
    repo = real_scanner_repo(tmp_path)
    tip = commit(repo, "big.txt", "x" * 100)
    env = {
        **os.environ,
        "REDACTION_MAX_RANGE_BYTES": "1",
        "GIT_CONFIG_COUNT": "1",
        "GIT_CONFIG_KEY_0": "log.showRoot",
        "GIT_CONFIG_VALUE_0": "false",
    }

    done = subprocess.run(
        ["bash", str(repo / "scripts" / "redaction-scan.sh"), "--history", tip],
        cwd=repo,
        capture_output=True,
        text=True,
        env=env,
    )

    assert done.returncode == 3, done.stdout + done.stderr


def test_real_scanner_finds_a_secret_only_in_the_root_commit(tmp_path):
    if shutil.which("gitleaks") is None:
        pytest.skip("gitleaks is not on PATH")
    repo = real_scanner_repo(tmp_path)
    commit(repo, "keys.txt", f"token = {TOKEN}\n")
    git(repo, "rm", "-q", "keys.txt")
    git(repo, "commit", "-q", "-m", "remove the token")
    tip = commit(repo, "b.txt", "b\n")

    done, _ = run_hook(repo, "pub", [new_ref(tip, "refs/heads/main")])

    output = done.stdout + done.stderr
    assert done.returncode == 1, output
    assert "keys.txt:1  [github-pat]" in output
    assert TOKEN not in output
