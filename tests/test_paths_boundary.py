"""Entropy check: core callers use the shared paths boundary."""

from __future__ import annotations

from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[1]
CORE_ROOT = REPO_ROOT / "src" / "master_runtime" / "core"
PATHS_MODULE = "src/master_runtime/core/paths.py"
FORBIDDEN_TOKENS = ("MOGUI_STATE_DIR", "parents[3]")


def test_state_dir_and_repo_root_resolution_are_confined_to_paths_module() -> None:
    violations: list[str] = []
    for path in sorted(CORE_ROOT.rglob("*.py")):
        relative = path.relative_to(REPO_ROOT).as_posix()
        if relative == PATHS_MODULE:
            continue
        source = path.read_text(encoding="utf-8")
        for token in FORBIDDEN_TOKENS:
            if token in source:
                violations.append(f"{relative}: contains {token}")

    assert violations == [], "path resolution escaped the shared boundary:\n" + "\n".join(
        violations
    )


def test_paths_module_owns_both_boundary_tokens() -> None:
    source = (REPO_ROOT / PATHS_MODULE).read_text(encoding="utf-8")
    for token in FORBIDDEN_TOKENS:
        assert token in source, f"shared paths module no longer owns {token}"
