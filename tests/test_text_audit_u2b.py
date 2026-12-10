"""Executable checks for the Python half of the 2026-12-08 text audit."""

from __future__ import annotations

import ast
import json
import re
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def _fenced_blocks(text: str) -> list[tuple[str, str]]:
    blocks: list[tuple[str, str]] = []
    marker: str | None = None
    info = ""
    body: list[str] = []
    for line in text.splitlines():
        if marker is None:
            match = re.match(r"^ {0,3}(`{3,}|~{3,})(.*)$", line)
            if match:
                marker, info = match.groups()
                body = []
            continue
        if re.match(
            rf"^ {{0,3}}{re.escape(marker[0])}{{{len(marker)},}}[ \t]*$", line
        ):
            blocks.append((info.strip().lower(), "\n".join(body)))
            marker = None
            info = ""
            body = []
        else:
            body.append(line)
    assert marker is None, "unterminated fenced block"
    return blocks


def test_source_todos_have_issue_references() -> None:
    violations: list[str] = []
    for root in (ROOT / "src", ROOT / "scripts"):
        for path in sorted(root.rglob("*")):
            if not path.is_file() or path.suffix not in {".py", ".sh"}:
                continue
            for line_number, line in enumerate(
                path.read_text(encoding="utf-8").splitlines(), start=1
            ):
                if re.search(r"\b(?:TODO|FIXME)\b", line) and not re.search(
                    r"#\d+", line
                ):
                    violations.append(f"{path.relative_to(ROOT)}:{line_number}")
    assert not violations, "TODO/FIXME without issue references: " + ", ".join(
        violations
    )


def test_agent_command_prompts_do_not_put_raw_arguments_in_shell_fences() -> None:
    for path in sorted((ROOT / ".claude" / "commands").glob("*.md")):
        for info, body in _fenced_blocks(path.read_text(encoding="utf-8")):
            if info.split()[0:1] in (["bash"], ["sh"], ["shell"]):
                assert "$ARGUMENTS" not in body, (
                    f"{path}: raw $ARGUMENTS appears in a shell command fence"
                )


def _local_import_names() -> set[str]:
    names: set[str] = set()
    for root in (ROOT / "src", ROOT / "scripts"):
        for path in root.rglob("*.py"):
            relative = path.relative_to(root)
            names.add(relative.parts[0].split(".", 1)[0])
        for path in root.iterdir():
            if path.is_dir() or path.suffix == ".py":
                names.add(path.name.split(".", 1)[0])
    return names


def test_runtime_imports_are_stdlib_only() -> None:
    stdlib = set(getattr(sys, "stdlib_module_names", ()))
    local = _local_import_names()
    violations: list[str] = []
    for root in (ROOT / "src", ROOT / "scripts"):
        for path in sorted(root.rglob("*.py")):
            tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
            for node in ast.walk(tree):
                imported: list[str] = []
                if isinstance(node, ast.Import):
                    imported = [alias.name.split(".", 1)[0] for alias in node.names]
                elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                    imported = [node.module.split(".", 1)[0]]
                for top in imported:
                    if top not in stdlib and top not in local:
                        violations.append(f"{path.relative_to(ROOT)}: {top}")
    assert not violations, "runtime imports outside stdlib or first-party: " + ", ".join(
        violations
    )


def test_readme_ci_prerequisites_match_workflow() -> None:
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    workflow = (ROOT / ".github" / "workflows" / "gates.yml").read_text(
        encoding="utf-8"
    )
    prerequisite = next(
        line for line in readme.splitlines() if line.startswith("Prerequisites:")
    )
    matrix = re.search(r"os: \[([^]]+)\]", workflow)
    assert matrix is not None
    workflow_os = {item.strip() for item in matrix.group(1).split(",")}
    assert workflow_os == {"ubuntu-latest", "macos-latest", "windows-latest"}
    tests_job = workflow.split("\n  tests:\n", 1)[1].split("\n  shell-tests:", 1)[0]
    assert 'python-version: "3.13.17"' in tests_job
    assert "ubuntu-latest" in prerequisite
    assert "macos-latest" in prerequisite
    assert "windows-latest" in prerequisite
    assert "3.13.17" in prerequisite


def test_documented_github_policy_matches_labeler_workflow() -> None:
    docs = (ROOT / "docs" / "public" / "getting-started.md").read_text(
        encoding="utf-8"
    )
    match = re.search(r"```json\n(?P<body>\{.*?\n\})\n```", docs, re.DOTALL)
    assert match is not None
    policy = json.loads(match.group("body"))
    assert policy["conditions"]["workflow_path"]["include"] == [
        ".github/workflows/labeler.yml"
    ]
    assert policy["conditions"]["workflow_path"]["exclude"] == []
    assert policy["rules"] == [
        {
            "type": "restrict_action_events",
            "parameters": {"allowed_events": ["pull_request_target"]},
        }
    ]
    workflow = (ROOT / ".github" / "workflows" / "labeler.yml").read_text(
        encoding="utf-8"
    )
    assert re.search(
        r"pull_request_target:\n\s+types:\s*\[opened, synchronize, reopened, labeled, unlabeled\]",
        workflow,
    )


def test_preflight_dependency_text_names_checks_the_script_emits() -> None:
    onboarding = (ROOT / "master-ops" / "onboarding" / "01-preflight.md").read_text(
        encoding="utf-8"
    )
    script = (ROOT / "scripts" / "onboarding-preflight.sh").read_text(
        encoding="utf-8"
    )
    dependency_line = next(
        line for line in onboarding.splitlines() if line.startswith("**Why/caution:**")
    )
    for phrase in (
        "Orca",
        "its skills",
        "Beads",
        "Python",
        "agent CLI",
        "worker runtime",
        "Git",
        "GitHub CLI (`gh`)",
        "organization rules file",
    ):
        assert phrase in dependency_line
    for token in (
        '"orca"',
        '"orchestration"',
        '"skills"',
        '"agent-cli"',
        '"worker-runtime"',
        '"bd"',
        '"python3"',
        '"redaction-extra"',
        "for repo_tool in git gh",
    ):
        assert token in script, f"preflight script no longer emits check {token}"
    essential_block = script.split("ESSENTIAL_LABELS=(", 1)[1].split(")", 1)[0]
    for label in ("bd", "python3", "redaction-extra"):
        assert re.search(rf"\b{re.escape(label)}\b", essential_block)


def test_template_version_is_one_nonempty_line() -> None:
    lines = (ROOT / "master-ops" / "TEMPLATE-VERSION").read_text(
        encoding="utf-8"
    ).splitlines()
    assert len(lines) == 1 and lines[0].strip()


def test_instance_evidence_is_append_only_against_origin_main() -> None:
    base = subprocess.run(
        ["git", "merge-base", "HEAD", "origin/main"],
        cwd=ROOT,
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()
    for relative in (
        "master-ops/docs/decisions/closed-decisions-and-facts.md",
        "master-ops/docs/lineage/MASTER-LINEAGE.md",
    ):
        before = subprocess.run(
            ["git", "show", f"{base}:{relative}"],
            cwd=ROOT,
            check=True,
            capture_output=True,
            text=True,
        ).stdout
        after = (ROOT / relative).read_text(encoding="utf-8")
        assert after.startswith(before), f"append-only evidence changed: {relative}"
