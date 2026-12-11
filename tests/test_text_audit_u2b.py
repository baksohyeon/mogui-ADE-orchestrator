"""Executable checks for the Python half of the 2026-12-08 text audit."""

from __future__ import annotations

import ast
import json
import re
import subprocess
import sys
from pathlib import Path

import pytest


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


def test_agent_command_prompts_do_not_put_raw_arguments_in_fences() -> None:
    # Every fence counts, tagged or not: an untagged fence is still copied into a shell.
    for path in sorted((ROOT / ".claude" / "commands").glob("*.md")):
        for info, body in _fenced_blocks(path.read_text(encoding="utf-8")):
            assert "$ARGUMENTS" not in body, (
                f"{path}: raw $ARGUMENTS appears in a fenced block ({info or 'untagged'})"
            )


def _local_import_names() -> set[str]:
    names: set[str] = set()
    # master-ops/scripts holds first-party modules (mogui_log, template_common) that
    # root scripts import through a runtime sys.path insert.
    for root in (ROOT / "src", ROOT / "scripts", ROOT / "master-ops" / "scripts"):
        for path in root.rglob("*.py"):
            relative = path.relative_to(root)
            names.add(relative.parts[0].split(".", 1)[0])
        for path in root.iterdir():
            if path.is_dir() or path.suffix == ".py":
                names.add(path.name.split(".", 1)[0])
    return names


def _python_sources(root: Path) -> list[Path]:
    """`*.py` files plus extensionless entrypoints whose shebang names python."""
    found = set(root.rglob("*.py"))
    for path in root.rglob("*"):
        if path.is_file() and not path.suffix:
            with path.open("rb") as handle:
                first = handle.readline(200)
            if first.startswith(b"#!") and b"python" in first:
                found.add(path)
    return sorted(found)


def test_runtime_imports_are_stdlib_only() -> None:
    stdlib = set(getattr(sys, "stdlib_module_names", ()))
    local = _local_import_names()
    violations: list[str] = []
    for root in (ROOT / "src", ROOT / "scripts"):
        for path in _python_sources(root):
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
    assert policy["enforcement"] == "active"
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
        "orchestration Run bound to this terminal",
        "Orca skills",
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


def _git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args],
        cwd=repo,
        check=True,
        capture_output=True,
        text=True,
    ).stdout


def _append_only_violations(repo: Path, base: str, relative: str) -> list[str]:
    """Return a message when `relative` at HEAD does not start with its text at `base`."""
    before = _git(repo, "show", f"{base}:{relative}")
    after = (repo / relative).read_text(encoding="utf-8")
    return [] if after.startswith(before) else [f"append-only evidence changed: {relative}"]


EVIDENCE_FILES = (
    "master-ops/docs/decisions/closed-decisions-and-facts.md",
    "master-ops/docs/lineage/MASTER-LINEAGE.md",
)


def test_evidence_files_are_append_only_where_a_base_exists() -> None:
    # Needs a full clone: CI checks out one commit, where there is nothing to compare
    # against, so the check is skipped there and runs for contributors and in instances.
    probe = subprocess.run(
        ["git", "merge-base", "HEAD", "origin/main"],
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    if probe.returncode != 0:
        pytest.skip("no origin/main merge-base in this checkout")
    base = probe.stdout.strip()
    for relative in EVIDENCE_FILES:
        assert _append_only_violations(ROOT, base, relative) == []


def test_append_only_rule_accepts_appends_and_rejects_edits(tmp_path: Path) -> None:
    # The rule runs against a fixture repository, not this checkout: CI checks out
    # a single commit, so a real merge-base is not available there.
    relative = "docs/log.md"
    repo = tmp_path / "fixture"
    (repo / "docs").mkdir(parents=True)
    _git(repo, "init", "-q", "-b", "main")
    (repo / relative).write_text("one\ntwo\n", encoding="utf-8")
    _git(repo, "add", relative)
    _git(repo, "commit", "-q", "-m", "base")
    base = _git(repo, "rev-parse", "HEAD").strip()

    (repo / relative).write_text("one\ntwo\nthree\n", encoding="utf-8")
    assert _append_only_violations(repo, base, relative) == []

    (repo / relative).write_text("one\nTWO\nthree\n", encoding="utf-8")
    assert _append_only_violations(repo, base, relative)

    (repo / relative).write_text("two\n", encoding="utf-8")
    assert _append_only_violations(repo, base, relative)
