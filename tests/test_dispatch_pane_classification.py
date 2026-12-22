"""Regression coverage for the dispatch pane delivery classifier."""

from __future__ import annotations

import re
import os
import shlex
import shutil
import subprocess
from pathlib import Path

import pytest


SCRIPT = Path(__file__).parents[1] / "master-ops" / "scripts" / "dispatch"


def _classifier() -> str:
    """Extract the side-effect-free classifier for focused shell tests."""

    source = SCRIPT.read_text(encoding="utf-8")
    assignments = "\n".join(
        line
        for line in source.splitlines()
        if re.match(
            r"^(HOOK_TRUST_MARKERS|LIMIT_MARKERS|PREPARED_PROMPT_MARKERS|"
            r"PREPARED_UNICODE_PROMPT_MARKERS|WORKING_MARKERS|PANE_TAIL_LINES|CLOUD_MEMORY_TITLE|APPROVAL_MARKERS_FILE)=",
            line,
        )
    )
    function = re.search(
        r"pane_classify_text\(\) \{.*?^\}", source, flags=re.MULTILINE | re.DOTALL
    )
    assert function, "dispatch classifier function is missing"
    dialog = re.search(
        r"pane_shows_cloud_memory_dialog\(\) \{.*?^\}",
        source,
        flags=re.MULTILINE | re.DOTALL,
    )
    assert dialog, "dispatch cloud-memory dialog helper is missing"
    delivery = re.search(
        r"delivery_result\(\) \{.*?^\}", source, flags=re.MULTILINE | re.DOTALL
    )
    assert delivery, "dispatch delivery transition function is missing"
    scripts_dir = shlex.quote(str(SCRIPT.parent))
    return (
        f"SCRIPTS_DIR={scripts_dir}\n"
        f"{assignments}\n{dialog.group(0)}\n{function.group(0)}\n{delivery.group(0)}\n"
        "if [ \"${CLASSIFY_ONLY:-1}\" = 1 ]; then pane_classify_text \"$1\"; "
        "else delivery_result \"$(pane_classify_text \"$1\")\" "
        "\"$(pane_classify_text \"$2\")\"; fi"
    )


def classify(pane: str) -> str:
    bash = shutil.which("bash")
    if bash is None:
        pytest.skip("bash is required to exercise the dispatch shell classifier")
    result = subprocess.run(
        [bash, "-c", _classifier(), "classifier", pane],
        check=True,
        capture_output=True,
        text=True,
    )
    return result.stdout.strip()


def transition(before: str, after: str) -> str:
    bash = shutil.which("bash")
    if bash is None:
        pytest.skip("bash is required to exercise the dispatch shell classifier")
    result = subprocess.run(
        [bash, "-c", _classifier(), "transition", before, after],
        check=True,
        capture_output=True,
        text=True,
        env={**os.environ, "CLASSIFY_ONLY": "0"},
    )
    return result.stdout.strip()


def test_hook_and_trust_markers_are_their_own_class() -> None:
    assert classify("Do you trust the files in this folder?") == "hook-trust"
    assert classify("I trust this folder") == "hook-trust"


def test_limit_markers_are_their_own_class() -> None:
    assert classify("You've hit your limit. Try again after 2 hours.") == "limit"
    assert classify("Rate limit reached") == "limit"


def test_working_class_detects_running_turn() -> None:
    assert classify("• Working (4s • esc to interrupt)") == "working"
    assert classify("esc:cancel") == "working"


def test_prepared_agent_prompt_is_delivery_evidence() -> None:
    assert classify("codex> ") == "prepared-prompt"
    assert classify("❯ ") == "prepared-prompt"


def test_fresh_codex_prompt_placeholder_is_delivery_evidence() -> None:
    assert (
        classify('› Ask Codex to do anything\n  GPT-6-Astra high · ~/worktree')
        == "prepared-prompt"
    )


def test_codex_pane_with_working_marker() -> None:
    pane_with_working = (
        "• Working (4s • esc to interrupt)\n"
        "› Ask Codex to do anything\n"
        "  GPT-6-Astra high · ~/worktree\n"
        "  ? for shortcuts                                   ⚠ 4 warnings · f2 to view"
    )
    assert classify(pane_with_working) == "working"


def test_codex_pane_without_working_marker() -> None:
    pane_without_working = (
        "› Ask Codex to do anything\n"
        "  GPT-6-Astra high · ~/worktree\n"
        "  ? for shortcuts                                   ⚠ 4 warnings · f2 to view"
    )
    assert classify(pane_without_working) == "prepared-prompt"


def test_bare_working_text_without_esc_marker() -> None:
    assert classify("the working directory is set") == "unknown"


def test_unclassified_pane_is_not_a_delivery_pass() -> None:
    assert classify("worker emitted 128 bytes") == "unknown"
    assert classify("ordinary output ➜") == "unknown"
    assert classify("spec mentions provider rate limit") == "unknown"
    assert classify('assert classify("Rate limit reached") == "limit"') == "unknown"
    assert classify("context window 40% used\ncodex> ") == "prepared-prompt"


def test_numbered_yes_no_prompt_is_approval() -> None:
    pane = (
        "Bash command\n"
        "  rm -rf \"$TARGET\"\n"
        "Dangerous rm operation on statically-unresolvable target\n"
        "Do you want to proceed?\n"
        "\u276f 1. Yes\n"
        "  2. No"
    )
    assert classify(pane) == "approval"


def test_y_n_prompt_is_approval() -> None:
    assert classify("Overwrite existing file? [y/N]") == "approval"
    assert classify("Continue (y/n)") == "approval"


def test_codex_hook_trust_modal_is_hook_trust_not_approval() -> None:
    modal = (
        "Hooks need review\n"
        "4 hooks are new or changed\n"
        "\u203a 1. Review hooks\n"
        "  2. Trust all and continue\n"
        "  3. Continue without trusting"
    )
    assert classify(modal) == "hook-trust"


def test_approval_after_inject_is_a_gate_regardless_of_pre_state() -> None:
    assert transition("codex> ", "Do you want to proceed?\n\u276f 1. Yes") == "approval"
    assert transition("esc:cancel", "Allow this? [y/n]") == "approval"


def test_classifier_reads_the_shared_marker_file() -> None:
    source = SCRIPT.read_text(encoding="utf-8")
    assert '"$SCRIPTS_DIR/approval-prompt-markers.txt"' in source
    assert "do you want to proceed" not in source.lower()


def test_hook_class_wins_when_multiple_gate_markers_are_visible() -> None:
    assert classify("workspace trust\nrate limit") == "hook-trust"


def test_unchanged_prompt_is_unverified_and_prompt_consumption_is_started() -> None:
    assert transition("codex> ", "codex> ") == "unknown"
    assert transition("codex> ", "working") == "agent-started"


def test_working_transitions_to_agent_started() -> None:
    assert transition("codex> ", "• Working (4s • esc to interrupt)") == "agent-started"
    assert transition("worker emitted 128 bytes", "esc:cancel") == "agent-started"
    assert transition("esc:cancel", "esc:cancel") == "unknown"


def test_post_injection_gate_transitions_are_confirmed_failures() -> None:
    assert transition("codex> ", "Do you trust the files in this folder?") == "hook-trust"
    assert transition("codex> ", "Rate limit reached") == "limit"


def test_delivery_no_longer_uses_output_clock() -> None:
    source = SCRIPT.read_text(encoding="utf-8")
    assert "pane_advanced" not in source
    assert "pane_last_output" not in source
