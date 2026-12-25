"""hooks/pre-push scans every pushed ref on its own range (BUG-32)."""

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

# Records its arguments and exits with the code named for that range in FAIL_RANGES
# (space separated), so a test can fail one ref's scan and pass the other.
STUB = """#!/usr/bin/env bash
echo "args=$*" >> "$STUB_LOG"
for r in $FAIL_RANGES; do
  [ "$*" = "--range $r" ] && exit 1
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
    if scanner_source is not None:
        stub = repo / "scripts" / "redaction-scan.sh"
        stub.write_text(scanner_source)
        stub.chmod(0o755)
    return repo


def set_origin_main(repo: Path, sha: str) -> None:
    git(repo, "update-ref", "refs/remotes/origin/main", sha)


def run_hook(repo: Path, lines: list[str], fail_ranges: str = ""):
    log = repo.parent / "scanner.log"
    log.write_text("")
    env = {**os.environ, "STUB_LOG": str(log), "FAIL_RANGES": fail_ranges}
    done = subprocess.run(
        ["bash", str(HOOK), "origin", "https://example.invalid/x.git"],
        cwd=repo,
        input="".join(f"{line}\n" for line in lines),
        capture_output=True,
        text=True,
        env=env,
    )
    calls = [x for x in log.read_text().splitlines() if x]
    return done, calls


def orphan_commit(repo: Path, name: str) -> str:
    git(repo, "checkout", "-q", "--orphan", "orphan")
    git(repo, "rm", "-rfq", "--ignore-unmatch", ".")
    sha = commit(repo, name, "orphan\n")
    git(repo, "checkout", "-q", "main")
    return sha


def new_ref(local_sha: str, ref: str) -> str:
    return f"{ref} {local_sha} {ref} {ZERO}"


def test_two_new_refs_each_scanned_on_its_own_range(tmp_path):
    repo = make_repo(tmp_path)
    base = commit(repo, "a.txt", "a\n")
    set_origin_main(repo, base)
    feature = commit(repo, "b.txt", "b\n")
    orphan = orphan_commit(repo, "o.txt")

    done, calls = run_hook(
        repo, [new_ref(feature, "refs/heads/feature"), new_ref(orphan, "refs/heads/orphan")]
    )

    assert done.returncode == 0, done.stderr
    assert calls == [f"args=--range {base}..{feature}", f"args=--range {base}..{orphan}"]


def test_orphan_ref_with_origin_main_scans_origin_main_to_sha(tmp_path):
    repo = make_repo(tmp_path)
    base = commit(repo, "a.txt", "a\n")
    set_origin_main(repo, base)
    orphan = orphan_commit(repo, "o.txt")

    done, calls = run_hook(repo, [new_ref(orphan, "refs/heads/orphan")])

    assert done.returncode == 0, done.stderr
    assert calls == [f"args=--range {base}..{orphan}"]


def test_no_origin_main_blocks_the_ref_and_never_scans_the_tree(tmp_path):
    repo = make_repo(tmp_path)
    commit(repo, "a.txt", "a\n")
    tip = commit(repo, "b.txt", "b\n")

    done, calls = run_hook(repo, [new_ref(tip, "refs/heads/main")])

    assert done.returncode == 1
    assert "refs/heads/main" in done.stderr
    assert "origin/main" in done.stderr
    assert calls == []


def test_base_equal_to_sha_passes_without_a_scan(tmp_path):
    repo = make_repo(tmp_path)
    tip = commit(repo, "a.txt", "a\n")
    set_origin_main(repo, tip)

    done, calls = run_hook(repo, [new_ref(tip, "refs/tags/v1")])

    assert done.returncode == 0, done.stderr
    assert calls == []


def test_existing_remote_tip_is_the_base(tmp_path):
    repo = make_repo(tmp_path)
    old = commit(repo, "a.txt", "a\n")
    new = commit(repo, "b.txt", "b\n")

    done, calls = run_hook(repo, [f"refs/heads/main {new} refs/heads/main {old}"])

    assert done.returncode == 0, done.stderr
    assert calls == [f"args=--range {old}..{new}"]


def test_scanner_failure_on_second_ref_fails_the_hook(tmp_path):
    repo = make_repo(tmp_path)
    base = commit(repo, "a.txt", "a\n")
    set_origin_main(repo, base)
    first = commit(repo, "b.txt", "b\n")
    git(repo, "checkout", "-q", "-b", "second", base)
    second = commit(repo, "c.txt", "c\n")

    done, calls = run_hook(
        repo,
        [new_ref(first, "refs/heads/first"), new_ref(second, "refs/heads/second")],
        fail_ranges=f"{base}..{second}",
    )

    assert done.returncode != 0
    assert calls == [f"args=--range {base}..{first}", f"args=--range {base}..{second}"]


@pytest.mark.parametrize(
    "lines",
    [[], [f"(delete) {ZERO} refs/heads/gone {'1' * 40}"]],
    ids=["empty-stdin", "deletion-only"],
)
def test_nothing_to_scan_falls_back_to_the_tracked_tree(tmp_path, lines):
    repo = make_repo(tmp_path)
    commit(repo, "a.txt", "a\n")

    done, calls = run_hook(repo, lines)

    assert done.returncode == 0, done.stderr
    assert calls == ["args="]


def test_real_scanner_setup_refuses_secret_ref_without_origin_main(tmp_path):
    if shutil.which("gitleaks") is None:
        pytest.skip("gitleaks is not on PATH")
    repo = make_repo(tmp_path, scanner_source=None)
    shutil.copy(SCANNER, repo / "scripts" / "redaction-scan.sh")
    shutil.copytree(REPO / "config", repo / "config")
    token = "gh" + "p_" + "aB3dE5gH7jK9mN1pQ3sT5vW7yZ9bD1fH3jK5"
    commit(repo, "keys.txt", f"token = {token}\n")
    commit(repo, "keys.txt", "token removed\n")
    tip = commit(repo, "b.txt", "b\n")
    base = commit(repo, "c.txt", "c\n")
    set_origin_main(repo, base)
    git(repo, "update-ref", "-d", "refs/remotes/origin/main")

    done, _ = run_hook(repo, [new_ref(tip, "refs/heads/main")])

    # With no origin/main the hook refuses the ref instead of passing it on the tip tree.
    assert done.returncode != 0
    assert token not in done.stdout + done.stderr


def test_real_scanner_finds_secret_in_non_tip_commit_of_orphan_ref(tmp_path):
    if shutil.which("gitleaks") is None:
        pytest.skip("gitleaks is not on PATH")
    repo = make_repo(tmp_path, scanner_source=None)
    shutil.copy(SCANNER, repo / "scripts" / "redaction-scan.sh")
    shutil.copytree(REPO / "config", repo / "config")
    base = commit(repo, "a.txt", "a\n")
    set_origin_main(repo, base)
    token = "gh" + "p_" + "aB3dE5gH7jK9mN1pQ3sT5vW7yZ9bD1fH3jK5"
    git(repo, "checkout", "-q", "--orphan", "orphan")
    git(repo, "rm", "-rfq", "--ignore-unmatch", ".")
    commit(repo, "keys.txt", f"token = {token}\n")
    tip = commit(repo, "keys.txt", "token removed\n")
    git(repo, "checkout", "-q", "main")

    done, _ = run_hook(repo, [new_ref(tip, "refs/heads/orphan")])

    assert done.returncode == 1
    assert token not in done.stdout + done.stderr
