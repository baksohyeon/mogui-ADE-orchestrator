"""hooks/pre-push hands the scanner everything a push lands on the remote (BUG-32).

The oracle is what landed: every `git push` here goes to a real bare repository,
and each commit that became reachable there was handed to the scanner, or the
push failed. Nothing in the oracle reads a local remote-tracking ref.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from dataclasses import dataclass, field
from pathlib import Path

import pytest
from windows_exec_surface import skip_windows_exec_surface

pytestmark = skip_windows_exec_surface


@pytest.fixture(autouse=True)
def _no_inherited_git_location(monkeypatch):
    """A GIT_DIR from the caller (a hook, a CI step) must not redirect the fixture's git calls."""
    for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY"):
        monkeypatch.delenv(name, raising=False)

REPO = Path(__file__).resolve().parents[1]
HOOK = REPO / "hooks" / "pre-push"
SCANNER = REPO / "scripts" / "redaction-scan.sh"
ZERO = "0" * 40
TOKEN = "gh" + "p_" + "aB3dE5gH7jK9mN1pQ3sT5vW7yZ9bD1fH3jK5"

# Records its arguments and fails when they contain FAIL_SUBSTR.
STUB = """#!/usr/bin/env bash
echo "args=$*" >> "$STUB_LOG"
if [ -n "${FAIL_SUBSTR:-}" ] && [[ "$*" == *"$FAIL_SUBSTR"* ]]; then exit "${FAIL_CODE:-1}"; fi
exit 0
"""

# Stands in for ssh: serves receive-pack, refuses upload-pack (so ls-remote fails).
SSH_REFUSING_LS_REMOTE = """#!/bin/sh
for last; do :; done
case "$last" in
  git-upload-pack*) echo "upload-pack refused" >&2; exit 1 ;;
esac
exec sh -c "$last"
"""


def git(repo: Path, *args: str, check: bool = True) -> str:
    done = subprocess.run(
        ["git", "-C", str(repo), *args], capture_output=True, text=True, check=check
    )
    return done.stdout.strip()


def commit(repo: Path, name: str, text: str) -> str:
    (repo / name).write_text(text)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", f"add {name}")
    return git(repo, "rev-parse", "HEAD")


@dataclass
class Fixture:
    repo: Path
    log: Path
    base: Path
    bares: dict[str, Path] = field(default_factory=dict)

    def add_bare(self, name: str, remote: bool = True) -> Path:
        bare = self.base / f"{name}.git"
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(bare)], check=True)
        self.bares[name] = bare
        if remote:
            git(self.repo, "remote", "add", name, str(bare))
        return bare

    def landed(self) -> dict[str, set[str]]:
        return {
            name: set(git(bare, "rev-list", "--all", check=False).split())
            for name, bare in self.bares.items()
        }

    def scanned(self) -> set[str]:
        seen: set[str] = set()
        for line in self.log.read_text().splitlines():
            flag, spec = line.removeprefix("args=").split(" ", 1)
            assert flag in ("--range", "--history"), line
            seen |= set(git(self.repo, "rev-list", spec).split())
        return seen

    def calls(self) -> list[str]:
        return [x.removeprefix("args=") for x in self.log.read_text().splitlines() if x]

    def push(self, *args: str, fail_substr: str = "", env: dict[str, str] | None = None):
        """Push for real, then check the oracle: landed commits were scanned."""
        before = self.landed()
        self.log.write_text("")
        done = subprocess.run(
            ["git", "-C", str(self.repo), "push", *args],
            capture_output=True,
            text=True,
            env={
                **os.environ,
                "STUB_LOG": str(self.log),
                "FAIL_SUBSTR": fail_substr,
                "GIT_TERMINAL_PROMPT": "0",
                # The runner's own git config (url.*.insteadOf, for one) must not change what the hook does.
                "GIT_CONFIG_GLOBAL": str(self.base / "empty-gitconfig"),
                "GIT_CONFIG_NOSYSTEM": "1",
                **(env or {}),
            },
        )
        after = self.landed()
        unscanned = {
            name: after[name] - before[name] - self.scanned() for name in self.bares
        }
        assert all(not v for v in unscanned.values()), (done.stderr, unscanned)
        return done


def make_fixture(tmp_path: Path, scanner_source: str | None = STUB, branch: str = "main") -> Fixture:
    repo = tmp_path / "work"
    repo.mkdir()
    git(repo, "init", "-q", "-b", branch)
    return install_hook(repo, tmp_path, scanner_source)


def install_hook(repo: Path, tmp_path: Path, scanner_source: str | None = STUB) -> Fixture:
    git(repo, "config", "user.email", "t@example.invalid")
    git(repo, "config", "user.name", "t")
    # The hook, the scanner and its config stay untracked so they are never scanned.
    (repo / ".git" / "info" / "exclude").write_text("scripts/\nconfig/\nhooks/\n")
    (repo / "hooks").mkdir()
    shutil.copy(HOOK, repo / "hooks" / "pre-push")
    (repo / "hooks" / "pre-push").chmod(0o755)
    git(repo, "config", "core.hooksPath", "hooks")
    (repo / "scripts").mkdir()
    if scanner_source is not None:
        stub = repo / "scripts" / "redaction-scan.sh"
        stub.write_text(scanner_source)
        stub.chmod(0o755)
    log = tmp_path / "scanner.log"
    log.write_text("")
    return Fixture(repo=repo, log=log, base=tmp_path)


def populated(tmp_path: Path, branch: str = "main") -> Fixture:
    """A work repository whose first commit already sits on `origin`."""
    fx = make_fixture(tmp_path, branch=branch)
    fx.add_bare("origin")
    commit(fx.repo, "a.txt", "a\n")
    assert fx.push("origin", branch).returncode == 0
    return fx


def feature_branch(fx: Fixture, name: str = "feat") -> str:
    git(fx.repo, "checkout", "-q", "-b", name)
    commit(fx.repo, f"{name}-1.txt", "1\n")
    return commit(fx.repo, f"{name}-2.txt", "2\n")


def run_hook(fx: Fixture, remote: str, url: str, lines: list[str], env: dict[str, str] | None = None):
    fx.log.write_text("")
    return subprocess.run(
        ["bash", str(fx.repo / "hooks" / "pre-push"), remote, url],
        cwd=fx.repo,
        input="".join(f"{x}\n" for x in lines),
        capture_output=True,
        text=True,
        env={
            **os.environ,
            "STUB_LOG": str(fx.log),
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_SSH_COMMAND": "false",
            "GIT_CONFIG_GLOBAL": str(fx.base / "empty-gitconfig"),
            "GIT_CONFIG_NOSYSTEM": "1",
            **(env or {}),
        },
    )


def test_empty_second_remote_gets_everything_scanned(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    fx.add_bare("pub")

    done = fx.push("pub", "feat")

    assert done.returncode == 0, done.stderr
    assert fx.calls() == [f"--history {tip}"]


def test_second_remote_with_its_own_main_scans_beyond_that_main(tmp_path):
    fx = populated(tmp_path)
    fx.add_bare("pub")
    assert fx.push("pub", "main").returncode == 0
    pub_main = git(fx.repo, "rev-parse", "main")
    tip = feature_branch(fx)

    done = fx.push("pub", "feat")

    assert done.returncode == 0, done.stderr
    assert fx.calls() == [f"--range {pub_main}..{tip}"]


def test_branch_and_tag_named_origin_main_do_not_hide_commits(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    git(fx.repo, "branch", "origin/main", tip)
    git(fx.repo, "tag", "origin/main", tip)

    done = fx.push("origin", "feat")

    assert done.returncode == 0, done.stderr
    assert fx.scanned() >= set(git(fx.repo, "rev-list", f"main..{tip}").split())


def test_master_default_branch(tmp_path):
    fx = populated(tmp_path, branch="master")
    tip = feature_branch(fx)

    done = fx.push("origin", "feat")

    assert done.returncode == 0, done.stderr
    assert fx.calls() == [f"--range {git(fx.repo, 'rev-parse', 'master')}..{tip}"]


def test_push_by_url_scans_everything_the_url_lacks(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    elsewhere = fx.add_bare("elsewhere", remote=False)

    done = fx.push(str(elsewhere), "feat")

    assert done.returncode == 0, done.stderr
    assert fx.calls() == [f"--history {tip}"]


def test_advertised_tip_absent_locally_is_not_known(tmp_path):
    fx = populated(tmp_path)
    other = tmp_path / "other"
    subprocess.run(
        ["git", "clone", "-q", "-b", "main", str(fx.bares["origin"]), str(other)], check=True
    )
    git(other, "config", "user.email", "o@example.invalid")
    git(other, "config", "user.name", "o")
    commit(other, "theirs.txt", "theirs\n")
    git(other, "push", "-q", "origin", "HEAD:main")
    tip = feature_branch(fx)

    done = fx.push("--force", "origin", f"{tip}:refs/heads/main")

    assert done.returncode == 0, done.stderr
    assert fx.scanned() >= set(git(fx.repo, "rev-list", tip, "--not", "main").split())


def test_deletion_plus_a_ref(tmp_path):
    fx = populated(tmp_path)
    git(fx.repo, "branch", "gone")
    assert fx.push("origin", "gone").returncode == 0
    tip = feature_branch(fx)

    done = fx.push("origin", ":refs/heads/gone", "feat")

    assert done.returncode == 0, done.stderr
    assert fx.calls() == [f"--range {git(fx.repo, 'rev-parse', 'main')}..{tip}"]


def test_first_ref_fails_and_second_passes_fails_the_push(tmp_path):
    fx = populated(tmp_path)
    first = feature_branch(fx, "first")
    git(fx.repo, "checkout", "-q", "main")
    second = feature_branch(fx, "second")

    done = fx.push("origin", "first", "second", fail_substr=first)

    assert done.returncode != 0
    assert len(fx.calls()) == 2
    assert fx.landed()["origin"].isdisjoint({first, second})


def test_base_equal_to_sha_passes_without_a_scan(tmp_path):
    fx = populated(tmp_path)
    git(fx.repo, "tag", "v1")

    done = fx.push("origin", "v1")

    assert done.returncode == 0, done.stderr
    assert fx.calls() == []


def test_stale_tracking_ref_after_a_server_side_branch_delete(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    assert fx.push("origin", "feat").returncode == 0
    git(fx.bares["origin"], "update-ref", "-d", "refs/heads/feat")
    assert git(fx.repo, "rev-parse", "refs/remotes/origin/feat") == tip

    done = fx.push("origin", "feat")

    assert done.returncode == 0, done.stderr
    assert tip in fx.scanned()


def test_set_url_to_an_empty_repository(tmp_path):
    fx = populated(tmp_path)
    fresh = fx.add_bare("fresh", remote=False)
    git(fx.repo, "remote", "set-url", "origin", str(fresh))

    done = fx.push("origin", "main")

    assert done.returncode == 0, done.stderr
    assert git(fx.repo, "rev-parse", "main") in fx.scanned()


def test_separate_pushurl(tmp_path):
    fx = populated(tmp_path)
    fresh = fx.add_bare("fresh", remote=False)
    git(fx.repo, "config", "remote.origin.pushurl", str(fresh))

    done = fx.push("origin", "main")

    assert done.returncode == 0, done.stderr
    assert git(fx.repo, "rev-parse", "main") in fx.scanned()


def test_push_instead_of_delivers_to_another_repository(tmp_path):
    fx = populated(tmp_path)
    fresh = fx.add_bare("fresh", remote=False)
    git(fx.repo, "config", f"url.{fresh}.pushInsteadOf", str(fx.bares["origin"]))

    done = fx.push("origin", "main")

    assert done.returncode == 0, done.stderr
    assert fx.landed()["fresh"]
    assert git(fx.repo, "rev-parse", "main") in fx.scanned()


PASSWORD = "hunter2"


def refusing_ssh(tmp_path: Path) -> str:
    ssh = tmp_path / "fake-ssh"
    ssh.write_text(SSH_REFUSING_LS_REMOTE)
    ssh.chmod(0o755)
    return str(ssh)


def test_no_message_carries_the_password_of_a_push_by_url(tmp_path):
    fx = populated(tmp_path)
    feature_branch(fx)
    url = f"ssh://user:{PASSWORD}@localhost{fx.bares['origin']}"

    done = fx.push(url, "feat", env={"GIT_SSH_COMMAND": refusing_ssh(tmp_path)})
    direct = run_hook(
        fx,
        f"https://user:{PASSWORD}@localhost:9/x.git",
        f"https://user:{PASSWORD}@localhost:9/x.git",
        [f"refs/heads/feat {git(fx.repo, 'rev-parse', 'feat')} refs/heads/feat {ZERO}"],
    )

    assert done.returncode != 0
    assert "cannot list the refs of" in done.stderr
    assert direct.returncode == 2
    assert "localhost" not in direct.stderr
    for text in (done.stdout, done.stderr, direct.stdout, direct.stderr):
        assert PASSWORD not in text


def test_password_after_a_helper_prefix_is_not_printed(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    destination = f"fake::http://user:{PASSWORD}@localhost:9/x.git"

    direct = run_hook(
        fx, destination, destination, [f"refs/heads/feat {tip} refs/heads/feat {ZERO}"]
    )

    assert direct.returncode == 2
    assert "localhost" not in direct.stderr
    assert PASSWORD not in direct.stdout + direct.stderr


# A remote helper for URLs like ign::TOKEN@host:path. It serves receive-pack from
# $HELPER_BARE and refuses everything else, so ls-remote fails while a push works.
HELPER = """#!/bin/sh
while read -r cmd arg; do
  case "$cmd" in
    capabilities) printf 'connect\\n\\n' ;;
    connect)
      case "$arg" in
        git-receive-pack) printf '\\n'; exec git receive-pack "$HELPER_BARE" ;;
        *) exit 1 ;;
      esac ;;
  esac
done
"""


# Stands in for ssh at a scp-style address: refuses upload-pack, serves receive-pack from $HELPER_BARE.
SSH_TO_BARE = """#!/bin/sh
for last; do :; done
case "$last" in
  git-upload-pack*) exit 1 ;;
esac
exec git receive-pack "$HELPER_BARE"
"""

CREDENTIAL_FORMS = [
    f"ign::u:{PASSWORD}@127.0.0.1:r",
    f"u:{PASSWORD}@127.0.0.1:r",
    f"ign::ign::{PASSWORD}@127.0.0.1:r",
    f"ign::ign::https://u:{PASSWORD}@127.0.0.1:1/r",
    f"ign::{PASSWORD}@127.0.0.1:repo",
]


@pytest.mark.parametrize("destination", CREDENTIAL_FORMS)
def test_no_credential_form_is_printed_by_a_real_push(tmp_path, destination):
    fx = populated(tmp_path)
    feature_branch(fx)
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    helper = bin_dir / "git-remote-ign"
    helper.write_text(HELPER)
    helper.chmod(0o755)
    ssh = bin_dir / "fake-ssh"
    ssh.write_text(SSH_TO_BARE)
    ssh.chmod(0o755)
    env = {
        "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
        "HELPER_BARE": str(fx.bares["origin"]),
        "GIT_SSH_COMMAND": str(ssh),
    }

    # Git prints its own error line (for the nested URL form it keeps the userinfo).
    # The hook's whole output is captured by a wrapper, and only that is asserted on.
    hook_out = tmp_path / "hook-output.txt"
    real = fx.repo / "hooks" / "pre-push-real"
    (fx.repo / "hooks" / "pre-push").rename(real)
    wrapper = fx.repo / "hooks" / "pre-push"
    wrapper.write_text(
        '#!/bin/bash\nbash "$(dirname "$0")/pre-push-real" "$@" >"$HOOK_OUT" 2>&1\nrc=$?\n'
        'cat "$HOOK_OUT" >&2\nexit $rc\n'
    )
    wrapper.chmod(0o755)

    done = fx.push(destination, "feat", env={**env, "HOOK_OUT": str(hook_out)})

    output = hook_out.read_text()
    assert done.returncode != 0
    assert "cannot list the refs of the remote this push goes to" in output
    assert PASSWORD not in output
    assert "127.0.0.1" not in output


def test_password_with_colons_in_the_helper_form_is_not_printed(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    destination = "ign::user:pa:ss@127.0.0.1:repo"

    direct = run_hook(
        fx, destination, destination, [f"refs/heads/feat {tip} refs/heads/feat {ZERO}"]
    )

    assert direct.returncode == 2
    assert "127.0.0.1" not in direct.stderr
    assert "pa:ss" not in direct.stdout + direct.stderr


def test_exit_3_from_a_scan_survives_a_later_non_commit_ref(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    git(fx.repo, "tag", "weird", "HEAD^{tree}")

    direct = run_hook(
        fx,
        "origin",
        str(fx.bares["origin"]),
        [
            f"refs/heads/feat {tip} refs/heads/feat {ZERO}",
            f"refs/tags/weird {git(fx.repo, 'rev-parse', 'weird')} refs/tags/weird {ZERO}",
        ],
        env={"FAIL_SUBSTR": "--", "FAIL_CODE": "3"},
    )

    assert direct.returncode == 3


def test_scp_style_user_is_not_printed_either(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)

    direct = run_hook(
        fx,
        "git@nowhere.invalid:o/r.git",
        "git@nowhere.invalid:o/r.git",
        [f"refs/heads/feat {tip} refs/heads/feat {ZERO}"],
    )

    assert direct.returncode == 2
    assert "nowhere.invalid" not in direct.stderr
    assert "git@" not in direct.stderr


MARK = "MARKTOKEN7"
# Shapes a remote name or URL can take; text after helper:: is the helper's own.
MARKED_SHAPES = [
    f"ign::{MARK}@127.0.0.1:r://x",
    f"u:{MARK}@{MARK}MORE@127.0.0.1:r",
    f"ign::me@x:{MARK}@127.0.0.1:r",
    f"ign::https://u:MA/{MARK[2:]}@127.0.0.1:1/r",
    f"https://{MARK}@127.0.0.1:1/r",
    f"/nonexistent/{MARK}/repo.git",
    f"{MARK}@h",
]


@pytest.mark.parametrize("shape", MARKED_SHAPES)
def test_hook_output_does_not_depend_on_the_remote_name_or_url_cannot_list(tmp_path, shape):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    line = f"refs/heads/feat {tip} refs/heads/feat {ZERO}"
    needle = MARK if MARK in shape else MARK[2:]

    for remote, url in ((shape, shape), ("origin", shape), (shape, "/nonexistent/place.git")):
        direct = run_hook(fx, remote, url, [line])

        assert direct.returncode == 2, (remote, url, direct.stderr)
        assert "cannot list the refs of the remote this push goes to" in direct.stderr
        assert needle not in direct.stdout + direct.stderr, (remote, url)


def test_hook_output_does_not_depend_on_the_remote_name_or_url_fetch_hint(tmp_path):
    fx = populated(tmp_path)
    git(fx.repo, "tag", "v1")
    assert fx.push("origin", "v1").returncode == 0
    advance_origin_from_another_clone(fx, tmp_path)
    tip = feature_branch(fx)
    marked_remote = f"{MARK}@h"
    git(fx.repo, "remote", "add", marked_remote, str(fx.bares["origin"]))
    marked_path = tmp_path / f"{MARK}dir.git"
    marked_path.symlink_to(fx.bares["origin"])

    direct = run_hook(
        fx,
        marked_remote,
        str(marked_path),
        [f"refs/heads/feat {tip} refs/heads/feat {ZERO}"],
        env={"FAIL_SUBSTR": "--"},
    )

    assert direct.returncode == 1
    assert "fetching from that remote" in direct.stderr
    assert MARK not in direct.stdout + direct.stderr


def advance_origin_from_another_clone(fx: Fixture, tmp_path: Path) -> None:
    other = tmp_path / "other"
    subprocess.run(
        ["git", "clone", "-q", "-b", "main", str(fx.bares["origin"]), str(other)], check=True
    )
    git(other, "config", "user.email", "o@example.invalid")
    git(other, "config", "user.name", "o")
    commit(other, "theirs.txt", "theirs\n")
    git(other, "push", "-q", "origin", "main")


def test_failed_scan_in_a_stale_clone_says_to_fetch(tmp_path):
    fx = populated(tmp_path)
    git(fx.repo, "tag", "v1")
    assert fx.push("origin", "v1").returncode == 0
    advance_origin_from_another_clone(fx, tmp_path)
    feature_branch(fx)

    done = fx.push("origin", "feat", fail_substr="--")

    assert done.returncode != 0
    assert "fetching from that remote ('git fetch <remote>')" in done.stderr
    assert "scan of refs/heads/feat covered" in done.stderr
    assert "--no-verify" not in done.stderr


def test_split_push_url_gets_no_fetch_hint(tmp_path):
    fx = populated(tmp_path)
    git(fx.repo, "tag", "v1")
    assert fx.push("origin", "v1").returncode == 0
    advance_origin_from_another_clone(fx, tmp_path)
    feature_branch(fx)
    git(fx.repo, "config", "remote.origin.pushurl", str(fx.bares["origin"]))

    done = fx.push("origin", "feat", fail_substr="--")

    assert done.returncode != 0
    assert "git fetch" not in done.stderr
    assert "fetching from that remote" not in done.stderr


def test_a_symlink_and_dotdot_destination_is_resolved_the_way_git_does(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    # alias -> ../elsewhere/child, so alias/../dest.git is elsewhere/dest.git for git
    # but a bare repository inside the clone for a logical walk of the same path.
    decoy = fx.repo / "dest.git"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(decoy)], check=True)
    fx.bares["decoy"] = decoy
    child = tmp_path / "elsewhere" / "child"
    child.mkdir(parents=True)
    real = tmp_path / "elsewhere" / "dest.git"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(real)], check=True)
    fx.bares["real"] = real
    (fx.repo / "alias").symlink_to(Path("..") / "elsewhere" / "child")
    (fx.repo / ".git" / "info" / "exclude").write_text("scripts/\nconfig/\nhooks/\nalias\ndest.git/\n")
    git(fx.repo, "push", "--no-verify", str(decoy), "main", "feat")

    done = fx.push("alias/../dest.git", "main", "feat")

    assert done.returncode == 0, done.stderr
    assert tip in fx.landed()["real"]
    assert tip in fx.scanned()


def link_layout(tmp_path: Path, fx: Fixture, with_decoy: bool) -> None:
    """../link is a symlink to a plain directory; git delivers to ../link.git beside the symlink."""
    plain = tmp_path / "elsewhere" / "plain"
    plain.mkdir(parents=True)
    (tmp_path / "link").symlink_to(Path("elsewhere") / "plain")
    real = tmp_path / "link.git"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(real)], check=True)
    fx.bares["real"] = real
    if with_decoy:
        decoy = tmp_path / "elsewhere" / "plain.git"
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(decoy)], check=True)
        fx.bares["decoy"] = decoy
        git(fx.repo, "push", "--no-verify", str(decoy), "main", "feat")


# Serves the decoy repository whatever path it is asked for.
UPLOAD_PACK_TO_DECOY = """#!/bin/sh
exec git upload-pack "$DECOY"
"""

# A remote helper whose listing is the decoy's.
HELPER_LISTING_DECOY = """#!/bin/sh
while read -r cmd arg; do
  case "$cmd" in
    capabilities) printf 'connect\\n\\n' ;;
    connect)
      case "$arg" in
        git-upload-pack) printf '\\n'; exec git upload-pack "$DECOY" ;;
        *) exit 1 ;;
      esac ;;
  esac
done
"""


def decoy_layout(tmp_path: Path, fx: Fixture):
    """Real destination ./dest.git reached through pushurl; a decoy that already holds the tips.

    The remote `foo` pushes to the string `dest.git`, so the hook sees $2 = dest.git.
    Returns the environment a push needs for the decoy to answer a listing.
    """
    tip = feature_branch(fx)
    real = fx.repo / "dest.git"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(real)], check=True)
    decoy = tmp_path / "decoy.git"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(decoy)], check=True)
    fx.bares["real"] = real
    fx.bares["decoy"] = decoy
    (fx.repo / ".git" / "info" / "exclude").write_text("scripts/\nconfig/\nhooks/\ndest.git/\n")
    git(fx.repo, "push", "--no-verify", str(decoy), "main", "feat")
    git(fx.repo, "remote", "add", "foo", str(decoy))
    git(fx.repo, "config", "remote.foo.pushurl", "dest.git")
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    program = bin_dir / "serve-decoy"
    program.write_text(UPLOAD_PACK_TO_DECOY)
    program.chmod(0o755)
    helper = bin_dir / "git-remote-ign"
    helper.write_text(HELPER_LISTING_DECOY)
    helper.chmod(0o755)
    return tip, str(program), {
        "DECOY": str(decoy),
        "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
    }


def assert_lands_scanned(fx: Fixture, tip: str, done) -> None:
    assert done.returncode == 0, done.stderr
    assert tip in fx.landed()["real"]
    assert tip in fx.scanned()


def test_legacy_remotes_file_named_like_the_destination(tmp_path):
    fx = populated(tmp_path)
    tip, _program, env = decoy_layout(tmp_path, fx)
    remotes = fx.repo / ".git" / "remotes"
    remotes.mkdir(exist_ok=True)
    (remotes / "dest.git").write_text(f"URL: {env['DECOY']}\n")

    assert_lands_scanned(fx, tip, fx.push("foo", "main", "feat", env=env))


def test_legacy_branches_file_named_like_the_destination(tmp_path):
    fx = populated(tmp_path)
    tip, _program, env = decoy_layout(tmp_path, fx)
    branches = fx.repo / ".git" / "branches"
    branches.mkdir(exist_ok=True)
    (branches / "dest.git").write_text(f"{env['DECOY']}\n")

    assert_lands_scanned(fx, tip, fx.push("foo", "main", "feat", env=env))


def test_repo_config_section_with_only_uploadpack(tmp_path):
    fx = populated(tmp_path)
    tip, program, env = decoy_layout(tmp_path, fx)
    git(fx.repo, "config", "remote.dest.git.uploadpack", program)

    assert_lands_scanned(fx, tip, fx.push("foo", "main", "feat", env=env))


def test_repo_config_section_with_only_vcs(tmp_path):
    fx = populated(tmp_path)
    tip, _program, env = decoy_layout(tmp_path, fx)
    git(fx.repo, "config", "remote.dest.git.vcs", "ign")

    assert_lands_scanned(fx, tip, fx.push("foo", "main", "feat", env=env))


def test_remote_key_only_in_global_config(tmp_path):
    fx = populated(tmp_path)
    tip, program, env = decoy_layout(tmp_path, fx)
    global_config = tmp_path / "global.cfg"
    global_config.write_text(f'[remote "dest.git"]\n\tuploadpack = {program}\n')

    assert_lands_scanned(
        fx, tip, fx.push("foo", "main", "feat", env={**env, "GIT_CONFIG_GLOBAL": str(global_config)})
    )


def test_remote_key_only_from_a_command_line_config(tmp_path):
    fx = populated(tmp_path)
    tip, program, env = decoy_layout(tmp_path, fx)
    cli = {
        "GIT_CONFIG_COUNT": "1",
        "GIT_CONFIG_KEY_0": "remote.dest.git.uploadpack",
        "GIT_CONFIG_VALUE_0": program,
    }

    assert_lands_scanned(fx, tip, fx.push("foo", "main", "feat", env={**env, **cli}))


def test_file_url_with_a_global_uploadpack_for_that_string(tmp_path):
    fx = populated(tmp_path)
    tip, program, env = decoy_layout(tmp_path, fx)
    url = f"file://{fx.bares['real']}"
    global_config = tmp_path / "global.cfg"
    global_config.write_text(f'[remote "{url}"]\n\tuploadpack = {program}\n')

    assert_lands_scanned(
        fx, tip, fx.push(url, "main", "feat", env={**env, "GIT_CONFIG_GLOBAL": str(global_config)})
    )


def test_a_remote_whose_name_only_starts_with_the_destination_does_not_skip_the_listing(tmp_path):
    fx = populated(tmp_path)
    real = fx.repo / "dest.git"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(real)], check=True)
    fx.bares["real"] = real
    (fx.repo / ".git" / "info" / "exclude").write_text("scripts/\nconfig/\nhooks/\ndest.git/\n")
    git(fx.repo, "push", "--no-verify", str(real), "main")
    main = git(fx.repo, "rev-parse", "main")
    tip = feature_branch(fx)
    git(fx.repo, "remote", "add", "dest.git.backup", str(tmp_path / "elsewhere.git"))

    done = fx.push("dest.git", "feat")

    assert done.returncode == 0, done.stderr
    assert fx.calls() == [f"--range {main}..{tip}"]


def test_an_empty_destination_still_exits_2_with_the_fixed_phrase(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)

    direct = run_hook(fx, "origin", "", [f"refs/heads/feat {tip} refs/heads/feat {ZERO}"])

    assert direct.returncode == 2
    assert "cannot list the refs of the remote this push goes to" in direct.stderr


def test_a_symlink_to_a_plain_directory_next_to_the_real_destination(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    link_layout(tmp_path, fx, with_decoy=True)

    done = fx.push("../link", "main", "feat")

    assert done.returncode == 0, done.stderr
    assert tip in fx.landed()["real"]
    assert tip in fx.scanned()


def test_a_symlink_layout_without_a_decoy_still_pushes(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    link_layout(tmp_path, fx, with_decoy=False)

    done = fx.push("../link", "main", "feat")

    assert done.returncode == 0, done.stderr
    assert tip in fx.landed()["real"]


def test_a_tilde_destination_is_expanded_by_git_not_read_as_a_directory(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    home = tmp_path / "home"
    home.mkdir()
    real = home / "m.git"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(real)], check=True)
    fx.bares["real"] = real
    decoy = fx.repo / "~" / "m.git"
    decoy.parent.mkdir()
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(decoy)], check=True)
    fx.bares["decoy"] = decoy
    (fx.repo / ".git" / "info" / "exclude").write_text("scripts/\nconfig/\nhooks/\n~/\n")
    git(fx.repo, "push", "--no-verify", str(decoy), "main", "feat")

    done = fx.push("~/m.git", "main", "feat", env={"HOME": str(home)})

    assert done.returncode == 0, done.stderr
    assert tip in fx.landed()["real"]
    assert tip in fx.scanned()


def test_a_relative_destination_with_cdpath_set_still_pushes(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    dest = fx.repo / "dest.git"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(dest)], check=True)
    fx.bares["real"] = dest
    (tmp_path / "cdp" / "dest.git").mkdir(parents=True)
    (fx.repo / ".git" / "info" / "exclude").write_text("scripts/\nconfig/\nhooks/\ndest.git/\n")

    done = fx.push("dest.git", "main", "feat", env={"CDPATH": str(tmp_path / "cdp")})

    assert done.returncode == 0, done.stderr
    assert tip in fx.landed()["real"]
    assert tip in fx.scanned()


@pytest.mark.skipif(
    getattr(os, "geteuid", lambda: 1)() == 0, reason="root can enter any directory"
)
def test_a_local_destination_that_cannot_be_listed_exits_2_with_a_fixed_message(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    locked = tmp_path / "NOENTER"
    locked.mkdir()
    locked.chmod(0o000)
    try:
        direct = run_hook(
            fx, "origin", str(locked), [f"refs/heads/feat {tip} refs/heads/feat {ZERO}"]
        )
    finally:
        locked.chmod(0o755)

    assert direct.returncode == 2
    assert "cannot list the refs of the remote this push goes to" in direct.stderr
    assert "NOENTER" not in direct.stdout + direct.stderr


def test_push_by_url_gets_no_fetch_hint(tmp_path):
    fx = populated(tmp_path)
    git(fx.repo, "tag", "v1")
    assert fx.push("origin", "v1").returncode == 0
    advance_origin_from_another_clone(fx, tmp_path)
    feature_branch(fx)

    done = fx.push(str(fx.bares["origin"]), "feat", fail_substr="--")

    assert done.returncode != 0
    assert "git fetch" not in done.stderr


def test_a_negative_fetch_refspec_excludes_a_ref_from_the_fetch_hint(tmp_path):
    fx = populated(tmp_path)
    git(fx.repo, "config", "--add", "remote.origin.fetch", "^refs/heads/z")
    other = tmp_path / "other"
    subprocess.run(
        ["git", "clone", "-q", "-b", "main", str(fx.bares["origin"]), str(other)], check=True
    )
    git(other, "config", "user.email", "o@example.invalid")
    git(other, "config", "user.name", "o")
    commit(other, "z.txt", "z\n")
    git(other, "push", "-q", "origin", "HEAD:refs/heads/z")
    feature_branch(fx)

    done = fx.push("origin", "feat", fail_substr="--")

    assert done.returncode != 0
    assert "git fetch" not in done.stderr


def test_tips_a_fetch_never_brings_do_not_trigger_the_fetch_hint(tmp_path):
    fx = populated(tmp_path)
    other = tmp_path / "other"
    subprocess.run(
        ["git", "clone", "-q", "-b", "main", str(fx.bares["origin"]), str(other)], check=True
    )
    git(other, "config", "user.email", "o@example.invalid")
    git(other, "config", "user.name", "o")
    pull_tip = commit(other, "pull.txt", "pull\n")
    git(other, "push", "-q", "origin", f"{pull_tip}:refs/pull/1/head")
    git(other, "tag", "blobtag", "HEAD:a.txt")
    git(other, "push", "-q", "origin", "blobtag")
    feature_branch(fx)
    # The blob tag's object is already here, and refs/pull/* is not fetched by default.
    assert git(fx.repo, "cat-file", "-t", git(other, "rev-parse", "blobtag")) == "blob"

    done = fx.push("origin", "feat", fail_substr="--")

    assert done.returncode != 0
    assert "git fetch" not in done.stderr


def test_failed_scan_of_only_the_new_commits_has_no_fetch_hint(tmp_path):
    fx = populated(tmp_path)
    feature_branch(fx)

    done = fx.push("origin", "feat", fail_substr="--")

    assert done.returncode != 0
    assert "git fetch" not in done.stderr
    assert "--no-verify" not in done.stderr


def count_fetches(trace: Path) -> int:
    lines = trace.read_text().splitlines() if trace.exists() else []
    return sum(1 for x in lines if '"event":"cmd_name"' in x and '"name":"fetch"' in x)


def test_partial_clone_does_not_fetch_to_check_advertised_tips(tmp_path):
    bare = tmp_path / "origin.git"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(bare)], check=True)
    git(bare, "config", "uploadpack.allowFilter", "true")
    git(bare, "config", "uploadpack.allowAnySHA1InWant", "true")
    seed = tmp_path / "seed"
    seed.mkdir()
    git(seed, "init", "-q", "-b", "main")
    git(seed, "config", "user.email", "s@example.invalid")
    git(seed, "config", "user.name", "s")
    commit(seed, "a.txt", "a\n")
    git(seed, "push", "-q", str(bare), "main")
    work = tmp_path / "work"
    subprocess.run(
        ["git", "clone", "-q", "--filter=blob:none", "-b", "main", f"file://{bare}", str(work)],
        check=True,
    )
    fx = install_hook(work, tmp_path)
    fx.bares["origin"] = bare
    advance_origin_from_another_clone(fx, tmp_path)
    feature_branch(fx)
    trace = tmp_path / "trace2.log"

    done = fx.push("origin", "feat", env={"GIT_TRACE2_EVENT": str(trace)})

    assert done.returncode == 0, done.stderr
    assert trace.exists()
    assert count_fetches(trace) == 0


def test_destination_named_like_another_remote_is_not_read_as_that_remote(tmp_path):
    fx = populated(tmp_path)
    # `git push sender` goes to the directory ./dest; the remote called "dest" has the commit.
    dest_dir = fx.repo / "dest"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(dest_dir)], check=True)
    fx.bares["dest_dir"] = dest_dir
    (fx.repo / ".git" / "info" / "exclude").write_text("scripts/\nconfig/\nhooks/\ndest/\n")
    git(fx.repo, "remote", "add", "dest", str(fx.bares["origin"]))
    git(fx.repo, "remote", "add", "sender", "dest")

    done = fx.push("sender", "main")

    assert done.returncode == 0, done.stderr
    assert fx.landed()["dest_dir"]
    assert git(fx.repo, "rev-parse", "main") in fx.scanned()


def test_url_rewrites_make_the_hook_scan_the_whole_ref(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    git(fx.repo, "config", "url.https://unused.invalid/.insteadOf", "zzz:")

    done = fx.push("origin", "feat")

    assert done.returncode == 0, done.stderr
    assert fx.calls() == [f"--history {tip}"]


@pytest.mark.parametrize("target", ["HEAD^{tree}", "HEAD:a.txt"], ids=["tree-tag", "blob-tag"])
def test_tag_of_a_non_commit_fails_closed_naming_the_ref(tmp_path, target):
    fx = populated(tmp_path)
    git(fx.repo, "tag", "weird", target)

    done = fx.push("origin", "weird")
    direct = run_hook(
        fx,
        "origin",
        str(fx.bares["origin"]),
        [f"refs/tags/weird {git(fx.repo, 'rev-parse', 'weird')} refs/tags/weird {ZERO}"],
    )

    assert done.returncode != 0
    assert "refs/tags/weird" in done.stderr
    assert direct.returncode == 2
    assert fx.calls() == []


def test_exit_2_for_a_non_commit_ref_survives_a_later_failing_scan(tmp_path):
    fx = populated(tmp_path)
    git(fx.repo, "tag", "weird", "HEAD^{tree}")
    tip = feature_branch(fx)
    url = str(fx.bares["origin"])
    env = {"FAIL_SUBSTR": "--"}

    fx.log.write_text("")
    done = subprocess.run(
        ["bash", str(fx.repo / "hooks" / "pre-push"), "origin", url],
        cwd=fx.repo,
        input=(
            f"refs/tags/weird {git(fx.repo, 'rev-parse', 'weird')} refs/tags/weird {ZERO}\n"
            f"refs/heads/feat {tip} refs/heads/feat {ZERO}\n"
        ),
        capture_output=True,
        text=True,
        env={**os.environ, "STUB_LOG": str(fx.log), "GIT_TERMINAL_PROMPT": "0", **env},
    )

    assert len(fx.calls()) == 1
    assert done.returncode == 2


def test_annotated_tag_of_a_commit_is_scanned_as_that_commit(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)
    git(fx.repo, "tag", "-a", "-m", "release", "v2", tip)

    done = fx.push("origin", "v2")

    assert done.returncode == 0, done.stderr
    assert tip in fx.scanned()


def test_ls_remote_failure_fails_closed_without_naming_a_bypass(tmp_path):
    fx = populated(tmp_path)
    tip = feature_branch(fx)

    direct = run_hook(
        fx, "origin", str(tmp_path / "missing.git"), [f"refs/heads/feat {tip} refs/heads/feat {ZERO}"]
    )

    assert direct.returncode == 2
    assert "cannot list the refs of the remote this push goes to" in direct.stderr
    assert "origin" not in direct.stderr
    assert "--no-verify" not in direct.stderr
    assert fx.calls() == []


def test_a_remote_that_refuses_ls_remote_receives_nothing(tmp_path):
    fx = populated(tmp_path)
    feature_branch(fx)
    ssh = tmp_path / "fake-ssh"
    ssh.write_text(SSH_REFUSING_LS_REMOTE)
    ssh.chmod(0o755)
    url = f"ssh://localhost{fx.bares['origin']}"
    before = fx.landed()

    done = fx.push(url, "feat", env={"GIT_SSH_COMMAND": str(ssh)})

    assert done.returncode != 0
    assert fx.landed() == before
    assert fx.calls() == []


@pytest.mark.parametrize(
    "lines",
    [[], [f"(delete) {ZERO} refs/heads/gone {'1' * 40}"]],
    ids=["empty-stdin", "deletion-only"],
)
def test_nothing_to_scan_falls_back_to_the_tracked_tree(tmp_path, lines):
    fx = populated(tmp_path)

    done = run_hook(fx, "origin", str(fx.bares["origin"]), lines)

    assert done.returncode == 0, done.stderr
    assert fx.calls() == [""]


def real_scanner_fixture(tmp_path: Path) -> Fixture:
    fx = make_fixture(tmp_path, scanner_source=None)
    shutil.copy(SCANNER, fx.repo / "scripts" / "redaction-scan.sh")
    shutil.copytree(REPO / "config", fx.repo / "config")
    return fx


def need_gitleaks() -> None:
    if shutil.which("gitleaks") is None:
        pytest.skip("gitleaks is not on PATH")


def test_real_push_of_a_secret_only_in_the_root_commit_is_blocked(tmp_path):
    need_gitleaks()
    fx = real_scanner_fixture(tmp_path)
    fx.add_bare("pub")
    commit(fx.repo, "keys.txt", f"token = {TOKEN}\n")
    git(fx.repo, "rm", "-q", "keys.txt")
    git(fx.repo, "commit", "-q", "-m", "remove the token")
    commit(fx.repo, "b.txt", "b\n")

    done = subprocess.run(
        ["git", "-C", str(fx.repo), "push", "pub", "main"], capture_output=True, text=True
    )

    output = done.stdout + done.stderr
    assert done.returncode != 0
    assert "keys.txt:1  [github-pat]" in output
    assert TOKEN not in output
    assert fx.landed()["pub"] == set()


def scan_history(tip_repo: Path, tip: str):
    return subprocess.run(
        ["bash", str(tip_repo / "scripts" / "redaction-scan.sh"), "--history", tip],
        cwd=tip_repo,
        capture_output=True,
        text=True,
    )


def test_history_finds_a_secret_introduced_only_by_a_merge_commit(tmp_path):
    need_gitleaks()
    fx = real_scanner_fixture(tmp_path)
    repo = fx.repo
    commit(repo, "a.txt", "a\n")
    git(repo, "checkout", "-q", "-b", "side")
    commit(repo, "side.txt", "side\n")
    git(repo, "checkout", "-q", "main")
    commit(repo, "main.txt", "main\n")
    git(repo, "merge", "-q", "--no-ff", "--no-commit", "side")
    (repo / "evil.txt").write_text(f"token = {TOKEN}\n")
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "merge side")
    tip = commit(repo, "later.txt", "later\n")
    git(repo, "rm", "-q", "evil.txt")
    git(repo, "commit", "-q", "-m", "drop it")

    done = scan_history(repo, tip)

    output = done.stdout + done.stderr
    assert done.returncode == 1, output
    assert "evil.txt:1" in output
    assert TOKEN not in output

    # At HEAD the file is gone from the tree, so only a scan of the history can report it.
    at_head = scan_history(repo, "HEAD")

    head_output = at_head.stdout + at_head.stderr
    assert not (repo / "evil.txt").exists()
    assert at_head.returncode == 1, head_output
    assert "evil.txt:1" in head_output
    assert TOKEN not in head_output


def test_history_finds_a_secret_only_in_a_commit_message(tmp_path):
    need_gitleaks()
    fx = real_scanner_fixture(tmp_path)
    commit(fx.repo, "a.txt", "a\n")
    (fx.repo / "b.txt").write_text("b\n")
    git(fx.repo, "add", "-A")
    git(fx.repo, "commit", "-q", "-m", f"add b, token {TOKEN}")
    tip = commit(fx.repo, "c.txt", "c\n")

    done = scan_history(fx.repo, tip)

    output = done.stdout + done.stderr
    assert done.returncode == 1, output
    assert "commit:" in output
    assert TOKEN not in output


def test_history_preflight_counts_the_root_commit_whatever_log_showroot_says(tmp_path):
    need_gitleaks()
    fx = real_scanner_fixture(tmp_path)
    tip = commit(fx.repo, "big.txt", "x" * 100)
    env = {
        **os.environ,
        "REDACTION_MAX_RANGE_BYTES": "1",
        "GIT_CONFIG_COUNT": "1",
        "GIT_CONFIG_KEY_0": "log.showRoot",
        "GIT_CONFIG_VALUE_0": "false",
    }

    done = subprocess.run(
        ["bash", str(fx.repo / "scripts" / "redaction-scan.sh"), "--history", tip],
        cwd=fx.repo,
        capture_output=True,
        text=True,
        env=env,
    )

    assert done.returncode == 3, done.stdout + done.stderr


@pytest.mark.parametrize(
    "args",
    [
        ["--range", "HEAD~1..HEAD", "--history", "HEAD"],
        ["--history", "HEAD", "--range", "HEAD~1..HEAD"],
        ["--range", "HEAD~1..HEAD", "--staged", "--history", "HEAD"],
        ["--range", "HEAD~1..HEAD", "--staged", "--range", "HEAD~2..HEAD"],
    ],
)
def test_scanner_rejects_a_second_range_option(args):
    done = subprocess.run(
        ["bash", str(SCANNER), *args], cwd=REPO, capture_output=True, text=True
    )

    assert done.returncode == 2
    assert "cannot be combined" in done.stderr


@pytest.mark.parametrize("rev", ["^HEAD", "-n1", "HEAD~1..HEAD"])
def test_scanner_rejects_a_history_revision_that_is_not_a_positive_commit(rev):
    done = subprocess.run(
        ["bash", str(SCANNER), "--history", rev], cwd=REPO, capture_output=True, text=True
    )

    assert done.returncode == 2
    assert "one revision" in done.stderr
