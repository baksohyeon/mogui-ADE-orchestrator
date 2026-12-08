"""Entropy check: core callers use the shared paths boundary."""

from __future__ import annotations

import ast
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[1]
CORE_ROOT = REPO_ROOT / "src" / "master_runtime" / "core"
PATHS_MODULE = "src/master_runtime/core/paths.py"
FORBIDDEN_TOKENS = ("MOGUI_STATE_DIR", "parents[3]")


def _docstring_nodes(tree: ast.AST) -> set[int]:
    result: set[int] = set()
    for node in ast.walk(tree):
        if not isinstance(
            node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)
        ):
            continue
        if node.body and isinstance(node.body[0], ast.Expr):
            value = node.body[0].value
            if isinstance(value, ast.Constant) and isinstance(value.value, str):
                result.add(id(value))
    return result


class _BoundaryVisitor(ast.NodeVisitor):
    def __init__(self, docstrings: set[int]) -> None:
        self.docstrings = docstrings
        self.violations: list[str] = []

    def visit_Constant(self, node: ast.Constant) -> None:
        if id(node) not in self.docstrings and node.value == "MOGUI_STATE_DIR":
            self.violations.append(f"line {node.lineno}: MOGUI_STATE_DIR")
        self.generic_visit(node)

    def visit_Subscript(self, node: ast.Subscript) -> None:
        if isinstance(node.value, ast.Attribute) and node.value.attr == "parents":
            self.violations.append(f"line {node.lineno}: parents index")
        self.generic_visit(node)

    def visit_Call(self, node: ast.Call) -> None:
        if (
            isinstance(node.func, ast.Name)
            and node.func.id == "Path"
            and any(
                isinstance(argument, ast.Name) and argument.id == "__file__"
                for argument in node.args
            )
        ):
            self.violations.append(f"line {node.lineno}: Path(__file__)")
        if (
            isinstance(node.func, ast.Attribute)
            and node.func.attr == "joinpath"
            and isinstance(node.func.value, ast.Call)
            and _is_path_home_call(node.func.value)
            and any(
                isinstance(argument, ast.Constant) and argument.value == ".mogui"
                for argument in node.args
            )
        ):
            self.violations.append(f"line {node.lineno}: Path.home joined with .mogui")
        self.generic_visit(node)

    def visit_BinOp(self, node: ast.BinOp) -> None:
        if (
            isinstance(node.op, ast.Div)
            and _contains_path_home(node)
            and _contains_mogui(node)
        ):
            self.violations.append(f"line {node.lineno}: Path.home joined with .mogui")
        self.generic_visit(node)


def _is_path_home_call(node: ast.AST) -> bool:
    return (
        isinstance(node, ast.Call)
        and isinstance(node.func, ast.Attribute)
        and node.func.attr == "home"
        and isinstance(node.func.value, ast.Name)
        and node.func.value.id == "Path"
    )


def _contains_path_home(node: ast.AST) -> bool:
    return any(_is_path_home_call(child) for child in ast.walk(node))


def _contains_mogui(node: ast.AST) -> bool:
    return any(
        isinstance(child, ast.Constant) and child.value == ".mogui"
        for child in ast.walk(node)
    )


def test_state_dir_and_repo_root_resolution_are_confined_to_paths_module() -> None:
    violations: list[str] = []
    for path in sorted(CORE_ROOT.rglob("*.py")):
        relative = path.relative_to(REPO_ROOT).as_posix()
        if relative == PATHS_MODULE:
            continue
        tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
        visitor = _BoundaryVisitor(_docstring_nodes(tree))
        visitor.visit(tree)
        violations.extend(
            f"{relative}: {violation}" for violation in visitor.violations
        )

    assert violations == [], "path resolution escaped the shared boundary:\n" + "\n".join(
        violations
    )


def test_paths_module_owns_both_boundary_tokens() -> None:
    source = (REPO_ROOT / PATHS_MODULE).read_text(encoding="utf-8")
    for token in FORBIDDEN_TOKENS:
        assert token in source, f"shared paths module no longer owns {token}"
