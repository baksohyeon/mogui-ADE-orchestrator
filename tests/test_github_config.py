"""Coherence between the GitHub-native label config and scripts/labels-create."""

from __future__ import annotations

import json
import os
import re
import subprocess
import tempfile
from pathlib import Path

from windows_exec_surface import skip_windows_exec_surface

REPO_ROOT = Path(__file__).resolve().parents[1]
GITHUB_DIR = REPO_ROOT / ".github"
GATES_YML = GITHUB_DIR / "workflows" / "gates.yml"
SHELL_JOBS = ("shell-tests", "rendered-shell-tests")

SHA_RE = re.compile(r"^[0-9a-f]{40}$")


def _labels_create_names() -> set[str]:
    text = (REPO_ROOT / "scripts" / "labels-create").read_text(encoding="utf-8")
    block = text.split("<<'LABELS'\n", 1)[1].split("\nLABELS", 1)[0]
    return {line.split("\t", 1)[0] for line in block.splitlines() if line}


def _labeler_yml_top_level_keys() -> set[str]:
    text = (GITHUB_DIR / "labeler.yml").read_text(encoding="utf-8")
    keys = set()
    for line in text.splitlines():
        if line and not line[0].isspace() and line.rstrip().endswith(":"):
            keys.add(line.rstrip()[:-1])
    return keys


def _issue_form_labels(filename: str) -> set[str]:
    text = (GITHUB_DIR / "ISSUE_TEMPLATE" / filename).read_text(encoding="utf-8")
    match = re.search(r'^labels:\s*\[(.*)\]', text, re.MULTILINE)
    assert match, f"no labels: line in {filename}"
    return {name.strip().strip('"\'') for name in match.group(1).split(",")}


def test_every_label_name_is_replayed_by_labels_create():
    expected = set()
    expected |= _labeler_yml_top_level_keys()
    expected |= _issue_form_labels("bug_report.yml")
    expected |= _issue_form_labels("feature_request.yml")
    expected |= {"os:linux", "os:macos", "os:windows"}
    expected |= {"size/xs", "size/s", "size/m", "size/l", "size/xl"}
    expected.add("locked")

    missing = expected - _labels_create_names()
    assert not missing, f"labels missing from scripts/labels-create: {sorted(missing)}"


PERMISSIONS_BLOCK_RE = re.compile(r"^[ \t]*permissions:\n((?:[ \t]+\S.*\n?)*)", re.MULTILINE)


def _write_token_workflow_names() -> set[str]:
    """Every file under .github/workflows/ with `write` inside a permissions: block."""
    names = set()
    for path in sorted((GITHUB_DIR / "workflows").glob("*.yml")):
        text = path.read_text(encoding="utf-8")
        if any("write" in block for block in PERMISSIONS_BLOCK_RE.findall(text)):
            names.add(path.name)
    return names


def test_write_token_workflows_pin_actions_to_a_commit_sha():
    names = _write_token_workflow_names()
    assert names == {"issue-os-labeler.yml", "labeler.yml", "lock.yml"}
    for name in sorted(names):
        text = (GITHUB_DIR / "workflows" / name).read_text(encoding="utf-8")
        uses_lines = [line for line in text.splitlines() if "uses:" in line]
        assert uses_lines, f"no uses: lines in {name}"
        for line in uses_lines:
            ref = line.split("uses:", 1)[1].strip().split()[0]
            sha = ref.rsplit("@", 1)[-1]
            assert SHA_RE.match(sha), f"{name}: {ref} is not pinned to a commit sha"


def test_pull_request_target_workflows_have_no_checkout():
    for name in ("labeler.yml", "issue-os-labeler.yml"):
        text = (GITHUB_DIR / "workflows" / name).read_text(encoding="utf-8")
        assert "actions/checkout" not in text


def test_gates_yml_has_top_level_permissions():
    text = GATES_YML.read_text(encoding="utf-8")
    assert re.search(r"^permissions:", text, re.MULTILINE)


def test_gates_yml_cancels_only_superseded_pull_request_runs():
    text = GATES_YML.read_text(encoding="utf-8")
    block = re.search(
        r"^concurrency:\n  group: (.+)\n  cancel-in-progress: (.+)$", text, re.MULTILINE
    )
    assert block, "no top-level concurrency block in gates.yml"
    # A push has no pull request number, so run_id gives each push to main its own group.
    assert block.group(1) == "gates-${{ github.event.pull_request.number || github.run_id }}"
    assert block.group(2) == "${{ github.event_name == 'pull_request' }}"


# The shell jobs build their runner list from the event name: macOS arm64 runner
# capacity left those legs queued and then CANCELLED with 0 steps on pull
# requests (card mgm-21pj), so a pull request runs the ubuntu leg only and a push
# to main runs both.
SHELL_MATRIX_RE = re.compile(
    r"os: \$\{\{ github\.event_name == 'push'"
    r" && fromJSON\('(?P<push>\[[^]]*\])'\)"
    r" \|\| fromJSON\('(?P<other>\[[^]]*\])'\) \}\}"
)


def _gates_job_text(job: str) -> str:
    """One job's text in gates.yml, up to the next job key at the same level."""
    text = GATES_YML.read_text(encoding="utf-8")
    match = re.search(
        rf"^  {re.escape(job)}:\n(.*?)(?=^  \S|\Z)", text, re.MULTILINE | re.DOTALL
    )
    assert match, f"no {job} job in gates.yml"
    return match.group(1)


def _shell_job_matrix_os(job: str) -> dict[str, list[str]]:
    """Runner labels a shell job's matrix builds, keyed by event name."""
    match = SHELL_MATRIX_RE.search(_gates_job_text(job))
    assert match, (
        f"{job}: no event-conditional os: matrix; a literal runner list cannot keep "
        "macOS off pull requests"
    )
    return {event: json.loads(match.group(event)) for event in ("push", "other")}


def test_shell_jobs_keep_macos_off_pull_requests():
    for job in SHELL_JOBS:
        matrix = _shell_job_matrix_os(job)
        assert matrix["other"] == ["ubuntu-latest"], (
            f"{job}: a macOS leg still runs on pull_request: {matrix['other']}"
        )
        assert matrix["push"] == ["ubuntu-latest", "macos-latest"], (
            f"{job}: a push to main must run both legs: {matrix['push']}"
        )
        # A matrix include adds runners beside the os: list, so it can bring a
        # macOS leg back to pull requests without touching the expression.
        assert "include:" not in _gates_job_text(job), (
            f"{job}: a matrix include can add a macOS leg back on pull_request"
        )


def test_shell_jobs_keep_their_names_and_matrix_runner():
    for job in SHELL_JOBS:
        text = _gates_job_text(job)
        assert re.search(r"^    runs-on: \$\{\{ matrix\.os \}\}$", text, re.MULTILINE), (
            f"{job}: runs-on no longer reads the matrix"
        )


def test_tests_job_keeps_all_three_runners():
    # `tests (macos-latest)` is a required check, so this job keeps its macOS leg.
    text = _gates_job_text("tests")
    matrix = re.search(r"os: \[([^]]+)\]", text)
    assert matrix, "no literal os: matrix in the tests job"
    assert {item.strip() for item in matrix.group(1).split(",")} == {
        "ubuntu-latest",
        "macos-latest",
        "windows-latest",
    }


def test_gitleaks_downloads_retry_transient_release_failures():
    text = GATES_YML.read_text(encoding="utf-8")
    curl_lines = [
        line.strip()
        for line in text.splitlines()
        if "curl" in line and "gitleaks/gitleaks/releases/download/" in line
    ]

    assert len(curl_lines) == 4, (
        f"expected four gitleaks release download curl lines, found {len(curl_lines)}"
    )
    for option in ("--retry 5", "--retry-all-errors", "--retry-delay 5"):
        missing = [line for line in curl_lines if option not in line]
        assert not missing, f"gitleaks downloads missing {option}: {missing}"


def test_os_labeler_gates_on_the_bug_label():
    text = (GITHUB_DIR / "workflows" / "issue-os-labeler.yml").read_text(encoding="utf-8")
    assert "contains(github.event.issue.labels.*.name, 'bug')" in text


def test_assignee_follows_the_turn_step_reconciles_from_current_state():
    text = (GITHUB_DIR / "workflows" / "labeler.yml").read_text(encoding="utf-8")

    types_match = re.search(r"pull_request_target:\n\s*types:\s*\[(.*?)\]", text)
    assert types_match, "no pull_request_target types line in labeler.yml"
    types = {t.strip() for t in types_match.group(1).split(",")}
    assert {"labeled", "unlabeled"} <= types

    assert not re.search(r"^concurrency:", text, re.MULTILINE), "workflow-level concurrency key present"

    label_job_match = re.search(r"\n  label:\n(.*?)(?=\n  \S|\Z)", text, re.DOTALL)
    assert label_job_match, "no 'label' job in labeler.yml"
    label_concurrency_match = re.search(
        r"concurrency:\n\s*group:\s*(.+)\n\s*cancel-in-progress:\s*(\S+)", label_job_match.group(1)
    )
    assert label_concurrency_match, "no concurrency block in the label job"
    assert label_concurrency_match.group(1) == "labeler-${{ github.event.pull_request.number }}"
    assert label_concurrency_match.group(2) == "true"

    job_match = re.search(r"\n  assignee:\n(.*?)(?=\n  \S|\Z)", text, re.DOTALL)
    assert job_match, "no 'assignee' job in labeler.yml"
    job_text = job_match.group(1)

    permissions_match = re.search(r"permissions:\n((?:[ \t]+\S.*\n?)*)", job_text)
    assert permissions_match, "no permissions block in the assignee job"
    permissions_text = permissions_match.group(1)
    assert "pull-requests: write" in permissions_text
    assert "issues: write" in permissions_text
    assert "contents" not in permissions_text

    concurrency_match = re.search(
        r"concurrency:\n\s*group:\s*(.+)\n\s*cancel-in-progress:\s*(\S+)", job_text
    )
    assert concurrency_match, "no concurrency block in the assignee job"
    assert concurrency_match.group(1) == "assignee-${{ github.event.pull_request.number }}"
    assert concurrency_match.group(2) == "false"

    step_match = re.search(
        r"- name: assignee follows the turn\n(.*?)(?=\n      - name:|\Z)", job_text, re.DOTALL
    )
    assert step_match, "no step named 'assignee follows the turn' in the assignee job"
    step_text = step_match.group(1)

    assert "context.payload.action" not in step_text, "assignee step still reads the event action"
    assert "context.payload.label" not in step_text, "assignee step still reads the event label"
    assert "currentPr.labels" in step_text, "assignee step does not read current labels"

    desired_match = re.search(r"const desired = (.+?);\n", step_text)
    assert desired_match, "assignee step has no 'desired' assignment"
    desired_expr = re.sub(r"\s+", " ", desired_match.group(1)).strip()
    assert desired_expr == (
        'waiting && !author.endsWith("[bot]") ? author : maintainerLogin'
    ), "assignee step's 'desired' expression changed"


@skip_windows_exec_surface
def test_labels_create_help_exits_zero_without_gh():
    with tempfile.TemporaryDirectory() as empty_dir:
        env = {**os.environ, "PATH": f"{empty_dir}{os.pathsep}{os.environ['PATH']}"}
        result = subprocess.run(
            [str(REPO_ROOT / "scripts" / "labels-create"), "--help"],
            capture_output=True,
            text=True,
            env=env,
        )
    assert result.returncode == 0
    assert result.stdout.startswith("usage:")
