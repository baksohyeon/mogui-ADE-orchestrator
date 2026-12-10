from __future__ import annotations

import re
import shlex
import subprocess
import tempfile
import textwrap
from pathlib import Path

from windows_exec_surface import skip_windows_exec_surface


REPO_ROOT = Path(__file__).resolve().parents[1]
RUNBOOK = REPO_ROOT / "docs" / "internal" / "release-runbook.md"
pytestmark = skip_windows_exec_surface


def _template_extraction_awk() -> str:
    runbook = RUNBOOK.read_text(encoding="utf-8")
    match = re.search(
        r'''git show "\$\{commit\}:\$\{template_changelog\}" \| awk -v ver="\$\{version\}" '(?P<program>.*?)' > "\$\{notes_path\}"''',
        runbook,
    )
    assert match is not None, "the API notes extraction command is missing from the runbook"
    return match.group("program")


def _run_template_extraction(changelog: str, version: str) -> tuple[subprocess.CompletedProcess[str], str]:
    with tempfile.TemporaryDirectory() as temporary_directory:
        directory = Path(temporary_directory)
        (directory / "master-ops").mkdir(parents=True)
        (directory / "master-ops" / "CHANGELOG.md").write_text(changelog, encoding="utf-8")
        subprocess.run(["git", "init", "-q"], cwd=directory, check=True)
        subprocess.run(["git", "config", "user.email", "test@example.invalid"], cwd=directory, check=True)
        subprocess.run(["git", "config", "user.name", "test"], cwd=directory, check=True)
        subprocess.run(["git", "add", "."], cwd=directory, check=True)
        subprocess.run(["git", "commit", "-qm", "fixture"], cwd=directory, check=True)

        awk_program = shlex.quote(_template_extraction_awk())
        command = f'''set -o pipefail
commit="$(git rev-parse HEAD)"
template_changelog="master-ops/CHANGELOG.md"
version="{version}"
notes_path="notes.md"
git show "${{commit}}:${{template_changelog}}" | awk -v ver="${{version}}" {awk_program} > "${{notes_path}}"
'''
        result = subprocess.run(
            ["bash", "-c", command], cwd=directory, capture_output=True, text=True
        )
        notes = (directory / "notes.md").read_text(encoding="utf-8") if (directory / "notes.md").exists() else ""
        return result, notes


def _metadata_verification_awk(index: int = 0) -> str:
    runbook = RUNBOOK.read_text(encoding="utf-8")
    matches = re.findall(
        r'''awk -v ver="\$\{version\}" '\n(?P<program>.*?)\n\s*'(?=; then)''',
        runbook,
        re.DOTALL,
    )
    assert len(matches) == 2, "the two metadata verification awks must stay discoverable"
    return textwrap.dedent(matches[index]).strip()


def test_runbook_extraction_reads_large_section_to_eof_under_pipefail() -> None:
    section = "## v9.9.9\nVerified with Orca 9.9.9.\n# Notes\n"
    section += "".join(f"- item {index:05d}: {'x' * 80}\n" for index in range(900))
    assert len(section.encode("utf-8")) > 64 * 1024
    trailing_release = "## v9.9.10\nnext release\n"
    trailing_release += "".join(
        f"- trailing {index:05d}: {'y' * 80}\n" for index in range(12000)
    )

    result, notes = _run_template_extraction(section + trailing_release, "9.9.9")

    assert result.returncode == 0, result.stderr
    assert notes == section


def test_runbook_extraction_preserves_nested_headings_and_fenced_headings() -> None:
    section = (
        "## v9.9.9\n"
        "# Notes\n"
        "## Summary\n"
        "nested content\n"
        "```markdown\n"
        "## v9.9.10\n"
        "```\n"
        "after the fence\n"
    )

    fenced_before_section = "```markdown\n## v9.9.9\n```\n"
    result, notes = _run_template_extraction(
        fenced_before_section + section + "## v9.9.10\nnext release\n", "9.9.9"
    )

    assert result.returncode == 0, result.stderr
    assert notes == section


def test_runbook_extraction_missing_version_fails() -> None:
    result, notes = _run_template_extraction("## v9.9.9\nnotes\n", "9.9.8")

    assert result.returncode != 0
    assert notes == ""


def test_metadata_guard_preserves_nested_heading_before_verification() -> None:
    changelog = (
        "```markdown\n"
        "## v9.9.9\n"
        "```\n"
        "## v9.9.9\n"
        "## Summary\n"
        "nested content\n"
        "Verified with Orca 9.9.9.\n"
        "## v9.9.10\n"
    )

    result = subprocess.run(
        ["awk", "-v", "ver=9.9.9", _metadata_verification_awk()],
        input=changelog,
        capture_output=True,
        text=True,
    )

    assert result.returncode == 0, result.stderr


def test_metadata_guards_reject_fenced_verification_in_both_awks() -> None:
    changelog = (
        "## v9.9.9\n"
        "```markdown\n"
        "Verified with Orca 9.9.9.\n"
        "```\n"
        "## [9.9.10] - next\n"
        "Verified with Orca 9.9.10.\n"
    )

    for index in range(2):
        result = subprocess.run(
            ["awk", "-v", "ver=9.9.9", _metadata_verification_awk(index)],
            input=changelog,
            capture_output=True,
            text=True,
        )

        assert result.returncode != 0, f"metadata awk {index} accepted fenced verification"


def test_release_heading_awks_keep_fence_and_stop_rules_in_sync() -> None:
    runbook = RUNBOOK.read_text(encoding="utf-8")
    programs = re.findall(r"awk(?:\s+-v\s+[^']+)?\s+'([^']*)'", runbook, re.DOTALL)
    fenced_programs = [program for program in programs if "fenced=!fenced" in program]

    assert len(fenced_programs) == 10
    assert all("|| $0 ~ /^## \\[" in program for program in fenced_programs)


def test_tag_push_uses_pinned_commit() -> None:
    runbook = RUNBOOK.read_text(encoding="utf-8")
    refspecs = re.findall(r'^git push origin "([^"]+)"$', runbook, re.MULTILINE)

    assert refspecs == ["${commit}:refs/tags/v${version}"]


def test_tag_retry_recomputes_version_before_review() -> None:
    runbook = RUNBOOK.read_text(encoding="utf-8")
    section = runbook.split("If the tag push is rejected", 1)[1].split(
        "### Resume after the tag is pushed", 1
    )[0]
    assert section.index("git fetch origin main --tags") < section.index(
        'version="$(./scripts/next-version)"'
    )
    assert "stop the cut for review" in section
    assert "reuse the old number" in section


def test_release_create_keeps_notes_and_tag_guards() -> None:
    runbook = RUNBOOK.read_text(encoding="utf-8")
    command = next(
        line for line in runbook.splitlines() if line.startswith("gh release create ")
    )
    assert "--notes-file \"${notes_path}\"" in command
    assert "--verify-tag" in command
    assert "--generate-notes" in command
