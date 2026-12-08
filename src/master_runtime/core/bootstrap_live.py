"""Live wiring for the master bootstrap SessionStart hook.

Reuses the U1 bootstrap Role State parser and dual-instance detection to
emit a small dynamic block (~1KB) at master session boot. This module
never re-publishes memory bodies; it only audits the bd prime block.
"""

from __future__ import annotations

import os
import re
from pathlib import Path
from typing import Callable, List, Optional, Sequence, Tuple

from master_runtime.core.acceptance.process import (
    DEFAULT_PROBE_TIMEOUT_SECONDS,
    ProbeFailed,
    run_process,
)
from master_runtime.core.bootstrap import (
    _detect_dual_instances,
    _role_state_block,
)


DEFAULT_MEMORY_CAP = 15
DEFAULT_BUDGET_CHARS = 12_000
CwdProbe = Callable[[int], Optional[str]]
AncestorProbe = Callable[[], Optional[int]]
# Block is truncated, tracks first, once it exceeds this.
SELF_BLOCK_CAP = 1_000
# Workspace-neutral by default: the operations repository name differs per
# installation, so a hardcoded path would print another workspace's coordinates.
# Override with --charter-pointer (or CHARTER_POINTER env) during onboarding.
DEFAULT_CHARTER_POINTER = (
    "Operations SSOT: see the ops repository MASTER-OPERATIONS.md (Role State canon)"
)


def resolve_charter_pointer(explicit: Optional[str] = None) -> str:
    """Return the charter pointer line: explicit arg, then env, then neutral default."""

    if explicit is not None and explicit.strip():
        return explicit.strip()
    from_env = os.environ.get("CHARTER_POINTER", "")
    if from_env.strip():
        return from_env.strip()
    return DEFAULT_CHARTER_POINTER
_BLOCK_SPLIT = re.compile(r"(?m)^### ")

BdRunner = Callable[[Sequence[str]], str]
ProcessProbe = Callable[[], str]


def latest_handoff(handoff_dir: Path) -> Optional[Path]:
    """Return the lexicographically greatest ``*.md`` handoff, or None."""

    directory = Path(handoff_dir)
    try:
        candidates = [p for p in directory.glob("*.md") if p.is_file()]
    except OSError:
        return None
    if not candidates:
        return None
    return max(candidates, key=lambda p: p.name)


def _read_role_state_block(path: Path, source: str) -> Tuple[Optional[str], List[str]]:
    alerts: List[str] = []
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        alerts.append("[AUDIT-ALERT] " + source + ": read failed " + exc.__class__.__name__)
        return None, alerts

    block = _role_state_block(text)
    if block is None:
        alerts.append("[AUDIT-ALERT] " + source + ": no Role State block (" + path.name + ")")
        return None, alerts

    return block, alerts


def load_role_state(
    handoff_dir: Path,
    role_state_file: Optional[Path] = None,
) -> Tuple[Optional[str], List[str]]:
    """Load the Role State block.

    If ``role_state_file`` is provided it is tried first. On absence, read
    failure, or parse failure, an ``[AUDIT-ALERT] role-state-file: <reason>``
    line is appended and loading falls back to the latest handoff.

    Returns ``(block_text, alerts)``. On any absence or parse failure the
    block is ``None`` and a ``[AUDIT-ALERT] role-state: <reason>`` line is
    appended to ``alerts``.
    """

    alerts: List[str] = []
    if role_state_file is not None:
        explicit = Path(role_state_file)
        if not explicit.exists():
            alerts.append("[AUDIT-ALERT] role-state-file: missing (" + str(explicit) + ")")
        elif not explicit.is_file():
            alerts.append("[AUDIT-ALERT] role-state-file: not a file (" + str(explicit) + ")")
        else:
            block, file_alerts = _read_role_state_block(explicit, "role-state-file")
            if block is not None:
                return block, alerts
            alerts.extend(file_alerts)

    path = latest_handoff(handoff_dir)
    if path is None:
        alerts.append("[AUDIT-ALERT] role-state: handoff dir missing (" + str(handoff_dir) + ")")
        return None, alerts

    block, handoff_alerts = _read_role_state_block(path, "role-state")
    if block is None:
        alerts.extend(handoff_alerts)
        return None, alerts

    return block, alerts


def audit_memories(
    memories_text: str,
    cap: int = DEFAULT_MEMORY_CAP,
    budget_chars: int = DEFAULT_BUDGET_CHARS,
) -> Tuple[str, List[str]]:
    """Audit a ``bd prime --memories-only`` block by tier, cap and budget.

    Counts ``### <key>`` blocks and classifies each: ``[L0`` present => L0,
    else ``[L1`` present => L1, else untagged. Never re-emits memory bodies;
    returns a single summary line plus alert lines.
    """

    alerts: List[str] = []
    parts = _BLOCK_SPLIT.split(memories_text)
    blocks = [part for part in parts[1:] if part.strip()]
    count = len(blocks)

    l0 = 0
    l1 = 0
    untagged = 0
    for block in blocks:
        if "[L0" in block:
            l0 += 1
        elif "[L1" in block:
            l1 += 1
        else:
            untagged += 1

    block_chars = len(memories_text)
    block_kb = block_chars / 1024.0
    budget_kb = round(budget_chars / 1000.0)

    if untagged > 0:
        alerts.append("[AUDIT-ALERT] untagged memories " + str(untagged))
    if count > cap:
        alerts.append("[AUDIT-ALERT] cap exceeded: " + str(count) + " > " + str(cap))
    if block_chars > budget_chars:
        alerts.append(
            "[BUDGET-ALERT] bd-prime block "
            + str(block_chars)
            + " chars > "
            + str(budget_chars)
        )

    status = "ALERT" if alerts else "OK"
    line = (
        "[BD-PRIME-AUDIT] memories="
        + str(count)
        + " (L0="
        + str(l0)
        + ", L1="
        + str(l1)
        + ", untagged="
        + str(untagged)
        + "), block="
        + ("%.1f" % block_kb)
        + "KB — "
        + status
        + " (budget "
        + str(budget_kb)
        + "KB)"
    )
    return line, alerts


def make_bd_runner(
    bd_exe: str, timeout_seconds: int = DEFAULT_PROBE_TIMEOUT_SECONDS
) -> BdRunner:
    """Build a ``bd`` runner that raises :class:`ProbeFailed` on a non-zero
    exit, a missing binary, or a timeout, instead of reporting stdout only.
    """

    def runner(argv: Sequence[str]) -> str:
        probe_name = "bd-" + argv[1] if len(argv) > 1 else "bd"
        result = run_process(
            [bd_exe] + list(argv)[1:], cwd=".", timeout_seconds=timeout_seconds
        )
        if result.returncode != 0:
            raise ProbeFailed(probe_name, result.returncode)
        return result.stdout

    return runner


DEFAULT_BD_RUNNER: BdRunner = make_bd_runner("bd")


def collect_tracks(runner: Optional[BdRunner] = None) -> Tuple[List[str], List[str]]:
    """Collect active track title lines via ``bd list --status in_progress``.

    ``runner`` receives argv and returns stdout (injectable for tests). On
    any failure the tracks list is empty and an alert is appended.
    """

    alerts: List[str] = []
    run = runner or DEFAULT_BD_RUNNER
    try:
        output = run(("bd", "list", "--status", "in_progress"))
    except ProbeFailed as exc:
        alerts.append(exc.alert_line())
        return [], alerts
    except Exception as exc:  # noqa: BLE001 - boot survives any failure
        alerts.append("[AUDIT-ALERT] tracks: collection failed " + exc.__class__.__name__)
        return [], alerts

    tracks: List[str] = []
    for raw in output.splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith("---"):
            # bd list footer separator — tracks end here.
            break
        if line.startswith("Total:") or line.startswith("Status:"):
            continue
        tracks.append(line)
    return tracks, alerts


def compose(
    role_block: Optional[str],
    tracks: Sequence[str],
    audit_line: str,
    alerts: Sequence[str],
    dual_line: str,
    charter_pointer: str,
    tracks_failed: bool = False,
) -> str:
    """Assemble the master bootstrap block in fixed section order.

    Order: header / Role State / active tracks / Charter pointer / audit / dual /
    alerts. If the rendered block exceeds ``SELF_BLOCK_CAP`` the tracks section
    is truncated first and a ``[BUDGET-ALERT] self-block`` line is appended.
    ``tracks_failed`` prints that the probe failed instead of claiming there
    are none, when ``tracks`` is empty because collection failed rather than
    because there genuinely are no active tracks.
    """

    def render(track_list: Sequence[str], extra_alerts: Sequence[str]) -> str:
        lines = ["[MASTER-BOOTSTRAP v1]", "## Role State"]
        lines.append(role_block if role_block else "(role-state unavailable)")
        lines.append("## Active tracks")
        if track_list:
            lines.extend(track_list)
        elif tracks_failed:
            lines.append("(unavailable: bd probe failed)")
        else:
            lines.append("(none)")
        lines.append("## Charter")
        lines.append(charter_pointer)
        lines.append(audit_line)
        lines.append(dual_line)
        combined = list(alerts) + list(extra_alerts)
        if combined:
            lines.append("## Alerts")
            lines.extend(combined)
        return "\n".join(lines)

    out = render(tracks, [])
    if len(out) <= SELF_BLOCK_CAP:
        return out

    truncated = list(tracks)
    extra = ["[BUDGET-ALERT] self-block tracks truncated"]
    while truncated and len(render(truncated, extra)) > SELF_BLOCK_CAP:
        if len(truncated) > 4:
            truncated = truncated[: len(truncated) // 2]
        else:
            truncated = truncated[:-1]
    return render(truncated, extra)


def _audit_bd_prime(
    bd_runner: Optional[BdRunner],
    budget_chars: int,
) -> Tuple[str, List[str]]:
    run = bd_runner or DEFAULT_BD_RUNNER
    try:
        text = run(("bd", "prime", "--memories-only"))
    except ProbeFailed as exc:
        return (
            "[BD-PRIME-AUDIT] unavailable (rc=" + str(exc.returncode) + ")",
            [exc.alert_line()],
        )
    except Exception as exc:  # noqa: BLE001 - boot survives
        return (
            "[BD-PRIME-AUDIT] unavailable (" + exc.__class__.__name__ + ")",
            ["[AUDIT-ALERT] bd-prime: collection failed " + exc.__class__.__name__],
        )
    return audit_memories(text, budget_chars=budget_chars)


def _dual_line(
    session_id: Optional[str],
    probe: Optional[ProcessProbe],
    seat_root: Optional[Path] = None,
    cwd_probe: Optional[CwdProbe] = None,
    ancestor_probe: Optional[AncestorProbe] = None,
) -> Tuple[str, List[str]]:
    try:
        warnings = _detect_dual_instances(
            session_id,
            probe,
            seat_root=seat_root,
            cwd_probe=cwd_probe,
            ancestor_probe=ancestor_probe,
        )
    except Exception as exc:  # noqa: BLE001 - boot survives
        return (
            "[DUAL-INSTANCE] probe-failed (" + exc.__class__.__name__ + ")",
            ["[AUDIT-ALERT] dual-instance: detection failed " + exc.__class__.__name__],
        )
    if warnings:
        return "[DUAL-INSTANCE] " + ", ".join(warnings), list(warnings)
    return "[DUAL-INSTANCE] none", []


def run_live(
    handoff_dir: Path,
    role_state_file: Optional[Path] = None,
    bd_runner: Optional[BdRunner] = None,
    probe: Optional[ProcessProbe] = None,
    session_id: Optional[str] = None,
    budget_chars: int = DEFAULT_BUDGET_CHARS,
    charter_pointer: Optional[str] = None,
    seat_root: Optional[Path] = None,
    cwd_probe: Optional[CwdProbe] = None,
    ancestor_probe: Optional[AncestorProbe] = None,
) -> str:
    """Assemble the full master bootstrap block.

    Any internal exception is caught and reduced to a single
    ``[BOOTSTRAP-FALLBACK] <reason>`` line so booting never dies.
    """

    try:
        alerts: List[str] = []
        role_block, role_alerts = load_role_state(
            Path(handoff_dir),
            role_state_file=Path(role_state_file) if role_state_file is not None else None,
        )
        alerts.extend(role_alerts)
        tracks, track_alerts = collect_tracks(bd_runner)
        alerts.extend(track_alerts)
        audit_line, audit_alerts = _audit_bd_prime(bd_runner, budget_chars)
        alerts.extend(audit_alerts)
        dual_line, dual_alerts = _dual_line(
            session_id,
            probe,
            seat_root=seat_root,
            cwd_probe=cwd_probe,
            ancestor_probe=ancestor_probe,
        )
        alerts.extend(dual_alerts)
        return compose(
            role_block,
            tracks,
            audit_line,
            alerts,
            dual_line,
            resolve_charter_pointer(charter_pointer),
            tracks_failed=bool(track_alerts),
        )
    except Exception as exc:  # noqa: BLE001 - boot survives; one fallback line
        return "[BOOTSTRAP-FALLBACK] " + exc.__class__.__name__ + ": " + str(exc)
