"""Shared runner for the four *-worker-pretrust script tests.

Every run gets a throwaway HOME and, for codex, a throwaway CODEX_HOME, so no
test can reach a real trust store. Each test module binds its own script with
``functools.partial(run_pretrust, "<name>")``.
"""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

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
