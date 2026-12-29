from __future__ import annotations

import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

from windows_exec_surface import skip_windows_exec_surface

pytestmark = skip_windows_exec_surface


REPO_ROOT = Path(__file__).resolve().parents[1]
COMPACTION_PROBE = REPO_ROOT / "master-ops" / "scripts" / "compaction-probe.sh"


def test_compaction_probe_includes_card_recall_item(tmp_path: Path):
    if shutil.which("python3") is None:
        pytest.skip("python3 unavailable")
    env = os.environ.copy()
    env["CONTEXT_QUALITY_LOG"] = "/tmp/context-quality-test.jsonl"
    env["DISPATCH_GATE_LEDGER"] = "/tmp/dispatch-ledger-test.jsonl"
    result = subprocess.run(
        ["/bin/bash", str(COMPACTION_PROBE)],
        input='{"source":"compact","session_id":"session-card"}\n',
        capture_output=True,
        text=True,
        env=env,
    )
    assert result.returncode == 0
    output = json.loads(result.stdout)
    context = output["hookSpecificOutput"]["additionalContext"]
    assert '"cards":' in context
    assert "R5 Dispatch cards:" in context
    assert "Context-quality log path:\n/tmp/context-quality-test.jsonl" in context
    assert "Dispatch ledger path:\n/tmp/dispatch-ledger-test.jsonl" in context
