"""role-state-inject emits role state and a charter pointer."""
from __future__ import annotations

import shlex
import subprocess
from pathlib import Path

from windows_exec_surface import skip_windows_exec_surface

HOOK = Path(__file__).resolve().parents[1] / "master-ops/scripts/hooks/role-state-inject.sh"
ROLE_STATE_OUTPUT = (
    "[role-state] Current Role: Maintenance | Role Lock: ENABLED | "
    "Rules: charter §3. "
    "Product-repo implementation goes to dispatched workers, never inline."
)


def _inject(tmp_path: Path, role_state: str) -> str:
    rs = tmp_path / "role-state.md"
    rs.write_text(role_state)
    hook = tmp_path / "hook.sh"
    hook.write_text("\n".join(
        f"RS={shlex.quote(str(rs))}" if line.startswith("RS=") else line for line in HOOK.read_text().splitlines()
    ))
    return subprocess.run(["bash", str(hook)], input="{}", capture_output=True, text=True,
                          env={"PATH": "/usr/bin:/bin", "HOME": str(tmp_path)}).stdout


@skip_windows_exec_surface
def test_role_state_output(tmp_path: Path):
    out = _inject(tmp_path, "Current Role: Maintenance\nRole Lock: ENABLED\n")
    assert out == ROLE_STATE_OUTPUT + "\n"
    assert "G0" not in out
    assert "Rules: charter §3." in out


@skip_windows_exec_surface
def test_instance_execution_rule_is_echoed(tmp_path: Path):
    out = _inject(
        tmp_path,
        "Current Role: Maintenance\nRole Lock: ENABLED\n"
        "Execution rule: classify the action first.\n",
    )
    assert out == (
        "[role-state] Current Role: Maintenance | Role Lock: ENABLED | "
        "Rules: charter §3. Execution rule: classify the action first. "
        "Product-repo implementation goes to dispatched workers, never inline.\n"
    )
