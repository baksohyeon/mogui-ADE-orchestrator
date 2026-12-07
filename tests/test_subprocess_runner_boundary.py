"""Entropy check: one subprocess runner, not one reimplementation per caller.

Walks ``src/`` with ``ast`` and fails if ``subprocess.run``, ``subprocess.Popen``,
``subprocess.check_output`` or ``subprocess.call`` appears anywhere outside the
shared runner module, except for the files in ``ALLOWLIST`` below.
"""

from __future__ import annotations

import ast
from pathlib import Path
from typing import Iterator, List, Tuple

REPO_ROOT = Path(__file__).resolve().parents[1]
SRC_ROOT = REPO_ROOT / "src"
RUNNER_MODULE = "src/master_runtime/core/acceptance/process.py"
FORBIDDEN_ATTRS = frozenset({"run", "Popen", "check_output", "call"})

# relative-to-repo-root path -> the one-line reason this file keeps its own
# subprocess call instead of going through the shared runner.
ALLOWLIST = {
    "src/master_runtime/core/succession.py": (
        "_default_tty_probe classifies a tty-scoped `ps` into three outcomes "
        "(present/absent/failed) from its own rc, including a timeout that "
        "fails closed to PRESENT rather than the shared runner's rc=124; "
        "migrating it would mean widening the shared runner's return shape "
        "for this one caller, so it is left as a follow-up, not migrated "
        "this round."
    ),
}


def _forbidden_calls_in(path: Path) -> Iterator[Tuple[int, str]]:
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue
        func = node.func
        if (
            isinstance(func, ast.Attribute)
            and func.attr in FORBIDDEN_ATTRS
            and isinstance(func.value, ast.Name)
            and func.value.id == "subprocess"
        ):
            yield node.lineno, func.attr


def test_subprocess_calls_are_confined_to_the_shared_runner() -> None:
    violations: List[str] = []
    for path in sorted(SRC_ROOT.rglob("*.py")):
        relative = path.relative_to(REPO_ROOT).as_posix()
        if relative == RUNNER_MODULE or relative in ALLOWLIST:
            continue
        for lineno, attr in _forbidden_calls_in(path):
            violations.append(f"{relative}:{lineno} subprocess.{attr}(...)")

    assert violations == [], (
        "subprocess call(s) outside the shared runner "
        f"({RUNNER_MODULE}) and the allowlist:\n" + "\n".join(violations)
    )


def test_allowlist_entries_still_exist_and_still_call_subprocess() -> None:
    for relative in ALLOWLIST:
        path = REPO_ROOT / relative
        assert path.is_file(), f"allowlisted file is gone: {relative}"
        assert any(_forbidden_calls_in(path)), (
            f"{relative} no longer calls subprocess directly; "
            "drop it from ALLOWLIST"
        )
