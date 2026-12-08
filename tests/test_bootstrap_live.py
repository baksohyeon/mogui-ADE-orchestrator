from __future__ import annotations

import importlib.util
from importlib.machinery import SourceFileLoader
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

from master_runtime.core.acceptance.process import (
    DEFAULT_PROBE_TIMEOUT_SECONDS,
    ProbeFailed,
    run_process,
)
from master_runtime.core.bootstrap_live import (
    audit_memories,
    collect_tracks,
    compose,
    latest_handoff,
    load_role_state,
    make_bd_runner,
    run_live,
)


HANDOFF = """# handoff
## Role State
```
Current Role: Reference Implementation
Role Lock: ENABLED
Frozen: all other roles
Unlock: explicit user instruction only
```
"""

ROLE_STATE_FILE = """# Role State (authoritative)

Current Role: Maintenance
Role Lock: ENABLED
Frozen: all other roles
Unlock: explicit user instruction only

- Generation: 20
- Last transition: 2026-07-28 Gen-20 succession boot
"""


class LatestHandoffTests(unittest.TestCase):
    def setUp(self) -> None:
        self._dir = Path(tempfile.mkdtemp())

    def tearDown(self) -> None:
        shutil.rmtree(self._dir, ignore_errors=True)

    def test_latest_handoff_picks_lexicographic_max(self) -> None:
        (self._dir / "2026-07-19-a.md").write_text("x", encoding="utf-8")
        (self._dir / "2026-07-20-gen6-handoff.md").write_text(HANDOFF, encoding="utf-8")
        picked = latest_handoff(self._dir)
        self.assertIsNotNone(picked)
        self.assertEqual(picked.name, "2026-07-20-gen6-handoff.md")


class LoadRoleStateTests(unittest.TestCase):
    def setUp(self) -> None:
        self._dir = Path(tempfile.mkdtemp())

    def tearDown(self) -> None:
        shutil.rmtree(self._dir, ignore_errors=True)

    def test_load_role_state_returns_block(self) -> None:
        (self._dir / "2026-07-20-gen6-handoff.md").write_text(HANDOFF, encoding="utf-8")
        block, alerts = load_role_state(self._dir)
        self.assertIsNotNone(block)
        self.assertIn("Current Role: Reference Implementation", block)
        self.assertEqual(alerts, [])

    def test_load_role_state_missing_dir_alerts(self) -> None:
        block, alerts = load_role_state(self._dir / "none")
        self.assertIsNone(block)
        self.assertTrue(any("role-state" in a for a in alerts))

    def test_load_role_state_uses_explicit_role_state_file(self) -> None:
        (self._dir / "2026-07-20-gen6-handoff.md").write_text(HANDOFF, encoding="utf-8")
        role_state_file = self._dir / "role-state.md"
        role_state_file.write_text(ROLE_STATE_FILE, encoding="utf-8")
        block, alerts = load_role_state(self._dir, role_state_file=role_state_file)
        self.assertIsNotNone(block)
        self.assertIn("Current Role: Maintenance", block)
        self.assertEqual(alerts, [])

    def test_load_role_state_missing_explicit_file_falls_back_with_alert(self) -> None:
        (self._dir / "2026-07-20-gen6-handoff.md").write_text(HANDOFF, encoding="utf-8")
        block, alerts = load_role_state(
            self._dir,
            role_state_file=self._dir / "missing-role-state.md",
        )
        self.assertIsNotNone(block)
        self.assertIn("Current Role: Reference Implementation", block)
        self.assertTrue(any("role-state-file" in a for a in alerts))

    def test_load_role_state_mangled_explicit_file_falls_back_with_alert(self) -> None:
        handoff_dir = self._dir / "handoff"
        handoff_dir.mkdir()
        (handoff_dir / "2026-07-20-gen6-handoff.md").write_text(HANDOFF, encoding="utf-8")
        runbooks = self._dir / "runbooks"
        runbooks.mkdir()
        role_state_file = runbooks / "mangled-role-state.md"
        role_state_file.write_text("# Role State (authoritative)\n\nBROKEN CONTENT\n", encoding="utf-8")
        block, alerts = load_role_state(handoff_dir, role_state_file=role_state_file)
        self.assertIsNotNone(block)
        self.assertIn("Current Role: Reference Implementation", block)
        self.assertTrue(any("role-state-file" in a for a in alerts))


MEMS = """### rule-a
content [L0] rule
### ptr-b
content [L1 pointer]
### naked-c
untagged narrative
"""


class AuditMemoriesTests(unittest.TestCase):
    def test_audit_counts_tiers_and_flags_untagged(self) -> None:
        line, alerts = audit_memories(MEMS, cap=15, budget_chars=12000)
        self.assertIn("memories=3", line)
        self.assertIn("L0=1", line)
        self.assertIn("L1=1", line)
        self.assertIn("untagged=1", line)
        self.assertTrue(any("untagged" in a for a in alerts))

    def test_audit_alerts_over_cap_and_budget(self) -> None:
        many = "\n".join("### k%d\n[L0] x" % i for i in range(16))
        line, alerts = audit_memories(many, cap=15, budget_chars=10)
        self.assertTrue(any("cap" in a for a in alerts))
        self.assertTrue(any("BUDGET-ALERT" in a for a in alerts))


class CollectTracksTests(unittest.TestCase):
    def test_collect_tracks_parses_titles(self) -> None:
        def fake(argv):
            return "◐ AL-3be ● P1 OPS-02: revive batch\n◐ AL-mpr ● P1 QA-01: wrap up\n"

        tracks, alerts = collect_tracks(fake)
        self.assertEqual(len(tracks), 2)
        self.assertEqual(alerts, [])

    def test_collect_tracks_runner_failure_alerts(self) -> None:
        def boom(argv):
            raise RuntimeError("bd missing")

        tracks, alerts = collect_tracks(boom)
        self.assertEqual(tracks, [])
        self.assertTrue(any("tracks" in a for a in alerts))

    def test_collect_tracks_excludes_bd_footer(self) -> None:
        real = (
            "◐ AL-3be ● P1 OPS-02: revive batch\n"
            "◐ AL-mpr ● P1 QA-01: wrap up\n"
            "--------------------------------------------------------------------------------\n"
            "Total: 6 issues (0 open, 6 in progress)\n"
            "Status: ○ open  ◐ in_progress  ● blocked  ✓ closed  ❄ deferred\n"
        )
        tracks, alerts = collect_tracks(lambda argv: real)
        self.assertEqual(len(tracks), 2)
        joined = "\n".join(tracks)
        self.assertNotIn("Total:", joined)
        self.assertNotIn("Status:", joined)
        self.assertFalse(any(t.startswith("---") for t in tracks))


def _run_process_as_exit_1(
    _argv, cwd, timeout_seconds: int = DEFAULT_PROBE_TIMEOUT_SECONDS
):
    """Stand-in for ``bootstrap_live.run_process``: always exits 1, via a
    ``sys.executable`` one-liner instead of the external ``false`` binary
    (which Windows CI finds only by chance on its PATH), regardless of the
    argv ``make_bd_runner`` built. ``make_bd_runner`` itself stays real, so
    its own return-code check is what the tests below exercise, not a
    reimplementation of it.
    """
    return run_process(
        [sys.executable, "-c", "raise SystemExit(1)"],
        cwd=cwd,
        timeout_seconds=timeout_seconds,
    )


class MakeBdRunnerTests(unittest.TestCase):
    """Regression coverage for the bd/ps/lsof boot-probe fix: a failure must
    raise ``ProbeFailed`` with the real rc instead of the old stdout-only
    runner reporting an empty, success-shaped result."""

    def setUp(self) -> None:
        self._dir = Path(tempfile.mkdtemp())

    def tearDown(self) -> None:
        shutil.rmtree(self._dir, ignore_errors=True)

    @patch("master_runtime.core.bootstrap_live.run_process", new=_run_process_as_exit_1)
    def test_nonzero_exit_raises_probe_failed_with_exact_rc(self) -> None:
        runner = make_bd_runner("bd")

        with self.assertRaises(ProbeFailed) as ctx:
            runner(("bd",))

        self.assertEqual(ctx.exception.probe_name, "bd")
        self.assertEqual(ctx.exception.returncode, 1)
        self.assertEqual(ctx.exception.alert_line(), "[AUDIT-ALERT] bd: rc=1")

    def test_missing_binary_raises_probe_failed_with_rc_127(self) -> None:
        runner = make_bd_runner("mogui-no-such-bd-binary")

        with self.assertRaises(ProbeFailed) as ctx:
            runner(("bd",))

        self.assertEqual(ctx.exception.returncode, 127)

    def test_timeout_raises_probe_failed_with_rc_124_within_bound(self) -> None:
        runner = make_bd_runner(sys.executable, timeout_seconds=1)
        started = time.monotonic()

        with self.assertRaises(ProbeFailed) as ctx:
            runner(("ignored", "-c", "import time; time.sleep(5)"))

        elapsed = time.monotonic() - started
        self.assertEqual(ctx.exception.returncode, 124)
        self.assertLess(elapsed, 3, "timeout(1s) plus a small margin")

    @patch("master_runtime.core.bootstrap_live.run_process", new=_run_process_as_exit_1)
    def test_collect_tracks_surfaces_exact_audit_alert_on_nonzero_exit(self) -> None:
        tracks, alerts = collect_tracks(make_bd_runner("bd"))

        self.assertEqual(tracks, [])
        self.assertEqual(alerts, ["[AUDIT-ALERT] bd-list: rc=1"])

    @patch("master_runtime.core.bootstrap_live.run_process", new=_run_process_as_exit_1)
    def test_run_live_alerts_instead_of_claiming_ok_when_bd_fails(self) -> None:
        out = run_live(
            self._dir / "none",
            bd_runner=make_bd_runner("bd"),
            probe=lambda: "",
        )

        self.assertIn("(unavailable: bd probe failed)", out)
        self.assertNotIn("(none)", out)
        self.assertIn("[AUDIT-ALERT] bd-list: rc=1", out)
        self.assertIn("[AUDIT-ALERT] bd-prime: rc=1", out)
        self.assertIn("[BD-PRIME-AUDIT] unavailable (rc=1)", out)


class ComposeTests(unittest.TestCase):
    def test_compose_orders_sections_and_caps_self_block(self) -> None:
        out = compose(
            "Current Role: X",
            ["t"] * 500,
            "[BD-PRIME-AUDIT] ...",
            [],
            "[DUAL-INSTANCE] none",
            "Charter: read Recovery Flow 0 end to end",
        )
        self.assertTrue(out.startswith("[MASTER-BOOTSTRAP v1]"))
        self.assertLessEqual(len(out), 2200)
        self.assertIn("[BUDGET-ALERT] self-block", out)


class RunLiveTests(unittest.TestCase):
    def setUp(self) -> None:
        self._dir = Path(tempfile.mkdtemp())

    def tearDown(self) -> None:
        shutil.rmtree(self._dir, ignore_errors=True)

    def test_run_live_never_raises(self) -> None:
        def boom(argv):
            raise RuntimeError("everything broken")

        out = run_live(self._dir / "none", bd_runner=boom, probe=lambda: "")
        self.assertTrue(
            "[MASTER-BOOTSTRAP v1]" in out or "[BOOTSTRAP-FALLBACK]" in out
        )

    def test_run_live_reports_seat_peer(self) -> None:
        ps_output = "40400 claude --dangerously-skip-permissions\n"

        out = run_live(
            self._dir / "none",
            bd_runner=lambda argv: "",
            probe=lambda: ps_output,
            session_id="session-abc",
            seat_root=self._dir,
            cwd_probe=lambda pid: str(self._dir),
        )

        self.assertIn("[DUAL-INSTANCE] SEAT_PEER:40400", out)


class CliTests(unittest.TestCase):
    def setUp(self) -> None:
        self._dir = Path(tempfile.mkdtemp())

    def tearDown(self) -> None:
        shutil.rmtree(self._dir, ignore_errors=True)

    def test_cli_exits_zero_with_missing_dir(self) -> None:
        script = Path(__file__).resolve().parent.parent / "scripts" / "master-bootstrap-live"
        proc = subprocess.run(
            [sys.executable, str(script), "--handoff-dir", str(self._dir / "none")],
            capture_output=True,
            text=True,
        )
        self.assertEqual(proc.returncode, 0)
        self.assertNotEqual(proc.stdout.strip(), "")

    def test_cli_compact_includes_first_injection_banner(self) -> None:
        script = Path(__file__).resolve().parent.parent / "scripts" / "master-bootstrap-live"
        (self._dir / "2026-07-20-gen6-handoff.md").write_text(HANDOFF, encoding="utf-8")
        proc = subprocess.run(
            [sys.executable, str(script), "--handoff-dir", str(self._dir)],
            input='{"source":"compact"}',
            capture_output=True,
            text=True,
        )

        self.assertEqual(proc.returncode, 0)
        self.assertTrue(proc.stdout.startswith("[E12-CRITICAL] compact first-injection warning"))
        self.assertIn("synthetic turn as unrehydrated", proc.stdout)
        self.assertIn("role-state.md", proc.stdout)


class CompactSuppressTests(unittest.TestCase):
    def test_compact_suppress_uses_heading_regex(self) -> None:
        module = _load_bootstrap_live_script()
        block = "\n".join(
            [
                "[MASTER-BOOTSTRAP v1]",
                "### role state",
                "Current Role: should be suppressed",
                "### Active Tracks",
                "AL-secret should be suppressed",
                "### Next",
                "keep me",
            ]
        )

        out = module._suppress_compact_recall_leaks(block)

        self.assertTrue(out.startswith("[E12-CRITICAL] compact first-injection warning"))
        self.assertIn("[E12] compact: tracks/role suppressed", out)
        self.assertNotIn("should be suppressed", out)
        self.assertNotIn("AL-secret", out)
        self.assertIn("keep me", out)

    def test_compact_suppress_matches_korean_heading(self) -> None:
        module = _load_bootstrap_live_script()
        block = "\n".join(
            [
                "[MASTER-BOOTSTRAP v1]",
                "## 활성 트랙",
                "AL-secret should be suppressed",
                "### Next",
                "keep me",
            ]
        )

        out = module._suppress_compact_recall_leaks(block)

        self.assertNotIn("AL-secret", out)
        self.assertIn("keep me", out)

    def test_compact_suppress_fail_open_preserves_block(self) -> None:
        module = _load_bootstrap_live_script()

        out = module._suppress_compact_recall_leaks(None)

        self.assertEqual(module._COMPACT_FIRST_INJECTION_BANNER, out)


def _load_bootstrap_live_script():
    script = Path(__file__).resolve().parent.parent / "scripts" / "master-bootstrap-live"
    loader = SourceFileLoader("master_bootstrap_live_script", str(script))
    spec = importlib.util.spec_from_loader("master_bootstrap_live_script", loader)
    assert spec is not None
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


if __name__ == "__main__":
    unittest.main()
