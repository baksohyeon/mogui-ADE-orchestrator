"""Shared runner for the four *-worker-pretrust script tests.

Every run gets a throwaway HOME and, for codex, a throwaway CODEX_HOME, so no
test can reach a real trust store. Each test module binds its own script with
``functools.partial(run_pretrust, "<name>")``.
"""

from __future__ import annotations

import atexit
import os
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

import pytest

SCRIPTS_DIR = Path(__file__).parents[1] / "scripts"

# How each script receives its trust-store location from the second argument.
# kind "env": an environment variable; kind "flag": a command-line option.
STORE_SETTINGS: dict[str, tuple[str, str]] = {
    "agy": ("env", "AGY_CONFIG_HOME"),
    "claude": ("env", "CLAUDE_CONFIG_PATH"),
    "codex": ("flag", "--accounts-dir"),
    "cursor": ("flag", "--projects-dir"),
}


def script_path(name: str) -> Path:
    return SCRIPTS_DIR / f"{name}-worker-pretrust"


def run_pretrust(
    name: str,
    worktree_path: str,
    store: Path,
    *,
    env: dict[str, str] | None = None,
    script: Path | None = None,
    extra_args: tuple[str, ...] = (),
) -> subprocess.CompletedProcess[str]:
    kind, key = STORE_SETTINGS[name]
    run_env = os.environ.copy() if env is None else env.copy()
    if run_env.get("AGY_SETTINGS_PATH") == os.environ.get("AGY_SETTINGS_PATH"):
        run_env.pop("AGY_SETTINGS_PATH", None)  # never inherit a developer's value
    if run_env.get("PATH") == os.environ.get("PATH"):
        # Resolve python3 to the running interpreter so a version-manager shim
        # cannot install into the temporary HOME.
        run_env["PATH"] = os.pathsep.join(
            [str(Path(sys.executable).parent), run_env.get("PATH", "")]
        )
    if "HOME" in run_env and run_env["HOME"] == os.environ.get("HOME"):
        run_env["HOME"] = str(store.parent / "isolated-home")
    if name == "codex" and run_env.get("CODEX_HOME") in (None, os.environ.get("CODEX_HOME")):
        run_env["CODEX_HOME"] = str(store.parent / "absent-codex-home")
    args: list[str] = []
    if kind == "env":
        run_env[key] = str(store)
    else:
        args = [key, str(store)]
    return subprocess.run(
        [str(script or script_path(name)), worktree_path, *args, *extra_args],
        capture_output=True,
        text=True,
        check=False,
        env=run_env,
    )


# The scripts trust only the top level of a git work tree, so tests that expect
# a trusted path need a real repository. These helpers build them in temp dirs.
GIT_IDENTITY = ("-c", "user.name=pretrust-test", "-c", "user.email=pretrust@example.invalid")


# Variables that make git act on a repository other than the one named by -C.
# An inherited value (for example from a git hook) must not redirect a test's
# commit or `worktree add` to the caller's repository.
GIT_LOCATION_VARIABLES = (
    "GIT_DIR",
    "GIT_WORK_TREE",
    "GIT_COMMON_DIR",
    "GIT_INDEX_FILE",
    "GIT_OBJECT_DIRECTORY",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_PREFIX",
)


def git(path: Path, *args: str) -> None:
    env = {k: v for k, v in os.environ.items() if k not in GIT_LOCATION_VARIABLES}
    subprocess.run(
        ["git", "-C", str(path), *GIT_IDENTITY, *args],
        capture_output=True,
        text=True,
        check=True,
        env=env,
    )


def git_worktree(path: Path) -> str:
    """Make ``path`` the top level of a fresh git repository and return it as text."""
    path.mkdir(parents=True, exist_ok=True)
    if not (path / ".git").exists():
        git(path, "init", "-q")
    return str(path)


def linked_worktree(repo: Path, name: str) -> str:
    """Add a linked worktree next to ``repo`` (needs one commit) and return its path."""
    git(repo, "commit", "-q", "--allow-empty", "-m", "init")
    target = repo.parent / name
    git(repo, "worktree", "add", "-q", str(target))
    return str(target)


# One shared repository for tests whose worktree path is only a trust-store key.
# Importing this module only computes the path; `shared_worktree` (autouse in
# the modules that use WORKTREE) creates the repository on the first test run.
_SHARED_ROOT = (Path(tempfile.gettempdir()) / f"pretrust-wt-{uuid.uuid4().hex}").resolve()
WORKTREE = str(_SHARED_ROOT / "worktree")


@pytest.fixture(autouse=True)
def shared_worktree() -> str:
    if not (_SHARED_ROOT / "worktree" / ".git").exists():
        atexit.register(shutil.rmtree, _SHARED_ROOT, ignore_errors=True)
        git_worktree(_SHARED_ROOT / "worktree")
    return WORKTREE
