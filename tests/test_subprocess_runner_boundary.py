"""Entropy check: one subprocess runner, not one reimplementation per caller.

Walks ``src/`` with ``ast`` and fails if ``subprocess.run``, ``subprocess.Popen``,
``subprocess.check_output`` or ``subprocess.call`` appears anywhere outside the
shared runner module, except for the specific functions named in ``ALLOWLIST``
below. Resolves ``import subprocess as x`` aliases and ``from subprocess import
run`` direct imports, not just the literal name ``subprocess``.
"""

from __future__ import annotations

import ast
from pathlib import Path
from typing import Dict, FrozenSet, List, Optional, Set, Tuple

REPO_ROOT = Path(__file__).resolve().parents[1]
SRC_ROOT = REPO_ROOT / "src"
RUNNER_MODULE = "src/master_runtime/core/acceptance/process.py"
FORBIDDEN_ATTRS = frozenset({"run", "Popen", "check_output", "call"})

# relative-to-repo-root path -> (the function names allowed to call subprocess
# directly, the one-line reason). A forbidden call anywhere else in the same
# file, including a new function added later, still fails the test.
ALLOWLIST: Dict[str, Tuple[FrozenSet[str], str]] = {
    "src/master_runtime/core/succession.py": (
        frozenset({"_default_tty_probe"}),
        "_default_tty_probe classifies a tty-scoped `ps` into three outcomes "
        "(present/absent/failed) from its own rc, including a timeout that "
        "fails closed to PRESENT rather than the shared runner's rc=124; "
        "migrating it would mean widening the shared runner's return shape "
        "for this one caller, so it is left as a follow-up, not migrated "
        "this round.",
    ),
}


class _SubprocessCallFinder(ast.NodeVisitor):
    """Collects forbidden subprocess calls, resolving import aliases and
    direct ``from subprocess import run``-style imports, each tagged with
    the name of its directly enclosing function (``None`` at module level).
    """

    def __init__(self) -> None:
        self.calls: List[Tuple[int, str, Optional[str]]] = []
        self._module_aliases: Set[str] = set()
        self._direct_names: Dict[str, str] = {}
        self._function_stack: List[str] = []

    def visit_Import(self, node: ast.Import) -> None:
        for alias in node.names:
            if alias.name == "subprocess":
                self._module_aliases.add(alias.asname or alias.name)
        self.generic_visit(node)

    def visit_ImportFrom(self, node: ast.ImportFrom) -> None:
        if node.module == "subprocess":
            for alias in node.names:
                if alias.name in FORBIDDEN_ATTRS:
                    self._direct_names[alias.asname or alias.name] = alias.name
        self.generic_visit(node)

    def _visit_function(self, node: ast.AST) -> None:
        self._function_stack.append(node.name)  # type: ignore[attr-defined]
        self.generic_visit(node)
        self._function_stack.pop()

    visit_FunctionDef = _visit_function
    visit_AsyncFunctionDef = _visit_function

    def visit_Call(self, node: ast.Call) -> None:
        func = node.func
        attr: Optional[str] = None
        if (
            isinstance(func, ast.Attribute)
            and func.attr in FORBIDDEN_ATTRS
            and isinstance(func.value, ast.Name)
            and func.value.id in self._module_aliases
        ):
            attr = func.attr
        elif isinstance(func, ast.Name) and func.id in self._direct_names:
            attr = self._direct_names[func.id]
        if attr is not None:
            enclosing = self._function_stack[-1] if self._function_stack else None
            self.calls.append((node.lineno, attr, enclosing))
        self.generic_visit(node)


def _forbidden_calls_in(path: Path) -> List[Tuple[int, str, Optional[str]]]:
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    finder = _SubprocessCallFinder()
    # A single top-down pass would miss a call inside a function defined
    # before the module's `import subprocess` line: the function body isn't
    # resolved until it's called, by which point the import has already run,
    # so that's legal, executable code a real single-pass walk would miss.
    # Collect every import first, then walk calls against the complete set.
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            finder.visit_Import(node)
        elif isinstance(node, ast.ImportFrom):
            finder.visit_ImportFrom(node)
    finder.visit(tree)
    return finder.calls


def test_subprocess_calls_are_confined_to_the_shared_runner() -> None:
    violations: List[str] = []
    for path in sorted(SRC_ROOT.rglob("*.py")):
        relative = path.relative_to(REPO_ROOT).as_posix()
        if relative == RUNNER_MODULE:
            continue
        allowed_functions = ALLOWLIST[relative][0] if relative in ALLOWLIST else frozenset()
        for lineno, attr, enclosing in _forbidden_calls_in(path):
            if enclosing in allowed_functions:
                continue
            violations.append(f"{relative}:{lineno} subprocess.{attr}(...)")

    assert violations == [], (
        "subprocess call(s) outside the shared runner "
        f"({RUNNER_MODULE}) and the allowlist:\n" + "\n".join(violations)
    )


def test_forbidden_calls_resolves_import_aliases(tmp_path: Path) -> None:
    source = tmp_path / "aliased.py"
    source.write_text("import subprocess as sp\ndef helper():\n    sp.run(['echo', 'hi'])\n")

    assert _forbidden_calls_in(source) == [(3, "run", "helper")]


def test_forbidden_calls_resolves_direct_imports(tmp_path: Path) -> None:
    source = tmp_path / "direct_import.py"
    source.write_text("from subprocess import run\ndef helper():\n    run(['echo', 'hi'])\n")

    assert _forbidden_calls_in(source) == [(3, "run", "helper")]


def test_forbidden_calls_found_even_when_the_import_follows_the_call_lexically(
    tmp_path: Path,
) -> None:
    # Legal, executable Python: `probe`'s body isn't resolved until it is
    # called, by which point the trailing `import subprocess` has already run.
    source = tmp_path / "late_import.py"
    source.write_text(
        "def probe():\n"
        "    subprocess.run(['ps'])\n"
        "\n"
        "import subprocess\n"
        "probe()\n"
    )

    assert _forbidden_calls_in(source) == [(2, "run", "probe")]


def test_allowlist_scoping_still_flags_a_call_outside_the_allowed_function(
    tmp_path: Path,
) -> None:
    source = tmp_path / "scoped.py"
    source.write_text(
        "import subprocess\n"
        "def _default_tty_probe():\n"
        "    subprocess.run(['ps'])\n"
        "def another_helper():\n"
        "    subprocess.run(['ps'])\n"
    )
    allowed_functions = frozenset({"_default_tty_probe"})

    flagged = [c for c in _forbidden_calls_in(source) if c[2] not in allowed_functions]

    assert flagged == [(5, "run", "another_helper")]


def test_allowlist_entries_still_exist_and_still_call_subprocess() -> None:
    for relative, (allowed_functions, _reason) in ALLOWLIST.items():
        path = REPO_ROOT / relative
        assert path.is_file(), f"allowlisted file is gone: {relative}"
        found_functions = {enclosing for _, _, enclosing in _forbidden_calls_in(path)}
        missing = allowed_functions - found_functions
        assert not missing, (
            f"{relative} no longer calls subprocess directly in {sorted(missing)}; "
            "drop it from ALLOWLIST"
        )
