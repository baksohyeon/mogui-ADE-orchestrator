"""Property tests for WorkerReaper (BUG-09 to BUG-12, fixes #533 and #538).

Each test name carries its finding id, so `-k bug09` selects one finding.

BUG-09: reap() on the worktree_selector path removed a worktree and deleted its
branch even when the branch was main or master.
BUG-10: one unrelated blocked pane on the host made `_pane_states()` return
None, which halted the reap of every settled idle worker.
BUG-11: reap(execute=True) appended event='reap' for a refused or failed
removal, which hid the still-unreaped lease from ReapObservability.
BUG-12: a later main commit that edited a file a squash-merged branch touched
made the branch read as unmerged, without the merged-PR proof being consulted.

The reaper is driven through `WorkerReaper.reap` with a fake `orca_runner`
(no real Orca, no real panes). BUG-12 runs real git in temporary repositories
and fakes only the `gh` answers.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path

import pytest

from master_runtime.core.work_ledger import ReapObservability
from master_runtime.core.worker_reap import WorkerReaper
from property_support import check_property, enumerate_sequences, seeded_sequences

PROTECTED = frozenset({"main", "master"})
RANDOM_CASES = 100
GIT_RANDOM_CASES = 30
BUG09_BASE_SEED = 20261271
BUG10_BASE_SEED = 20261281
BUG11_BASE_SEED = 20261291
BUG12_BASE_SEED = 20261301
RANDOM_MAX_LEN = 5
ENUM_MAX_LEN = 3

CLOSE_OK = '{"ok":true,"result":{"close":{"ptyKilled":true}}}'
OK = '{"ok":true}'
OK_FALSE = '{"ok":false,"error":{"message":"busy"}}'
# Sweep verdicts that make `worker-pane-sweep` exit 1 ("a pane needs a decision").
NEEDS_DECISION = frozenset({"approval", "unknown", "limit", "update", "start-screen", "shell"})
REMOTE_URL = "https://github.com/example/worker-reap.git"
GIT_COMMON_DIR = "/repo/.git"

# A worktree row in the fake host. `removal` picks how the removal steps go.
REMOVALS = ("ok", "rm_fail", "rm_ok_false", "close_fail", "dirty")


@dataclass(frozen=True)
class Wt:
    branch: str
    selector: bool
    pane: str = "idle"
    removal: str = "ok"


class _World:
    """Fake host: one dispatch row, worktree and pane per `Wt`, plus unrelated panes."""

    def __init__(self, root: Path, worktrees: Sequence[Wt], unrelated: Sequence[str] = ()) -> None:
        self.root = root
        self.worktrees = tuple(worktrees)
        self.unrelated = tuple(unrelated)
        # (worktree index or None, branch or None, command) for each removal or branch delete.
        self.removals: list[tuple[int | None, str | None, list[str]]] = []
        self.terminal_closes: list[int] = []
        for index in range(len(self.worktrees)):
            self.path(index).mkdir(parents=True, exist_ok=True)

    def path(self, index: int) -> Path:
        return self.root / f"wt{index}"

    def _index_of_path(self, text: str) -> int:
        return next(i for i in range(len(self.worktrees)) if str(self.path(i)) == text)

    def removed_indexes(self) -> set[int]:
        return {index for index, _branch, _cmd in self.removals if index is not None}

    def __call__(self, cmd: list[str]) -> tuple[int, str, str]:
        if "dispatch-show" in cmd:
            return self._dispatch(int(cmd[cmd.index("--task") + 1][1:]))
        if cmd[:4] == ["orca", "terminal", "list", "--json"]:
            return 0, json.dumps({"result": {"terminals": self._terminals()}}), ""
        if cmd[:4] == ["orca", "orchestration", "worker-list", "--limit"]:
            return 0, json.dumps({"result": {"workers": [], "page": {"hasMore": False}}}), ""
        if cmd and cmd[0].endswith("worker-pane-sweep"):
            return self._sweep(cmd)
        if cmd[:2] == ["ps", "-axo"]:
            return 0, "", ""
        if cmd[:2] == ["orca", "terminal"] and "close" in cmd:
            return self._close(cmd)
        if cmd[:3] == ["orca", "worktree", "rm"]:
            return self._orca_rm(cmd)
        if cmd and cmd[0] == "gh":
            return self._gh(cmd)
        if cmd and cmd[0] == "git":
            return self._git(cmd)
        return 0, "", ""

    def _dispatch(self, index: int) -> tuple[int, str, str]:
        wt = self.worktrees[index]
        row: dict[str, object] = {
            "dispatch_id": f"d{index}",
            "task_id": f"t{index}",
            "terminal_id": f"term-{index}",
            "status": "COMPLETED",
            "worktree_path": str(self.path(index)),
        }
        if wt.selector:
            row["worktree_selector"] = f"id:repo:wt{index}"
        return 0, json.dumps(row), ""

    def _terminals(self) -> list[dict[str, str]]:
        own = [
            {
                "handle": f"term-{i}",
                "worktreeId": f"repo:wt{i}",
                "worktreePath": str(self.path(i)),
            }
            for i in range(len(self.worktrees))
        ]
        other = [
            {
                "handle": f"term-other-{k}",
                "worktreeId": f"repo:other{k}",
                "worktreePath": str(self.root / f"other{k}"),
            }
            for k in range(len(self.unrelated))
        ]
        return own + other

    def _sweep(self, cmd: list[str]) -> tuple[int, str, str]:
        rows = [(f"term-{i}", wt.pane) for i, wt in enumerate(self.worktrees)]
        rows += [(f"term-other-{k}", state) for k, state in enumerate(self.unrelated)]
        code = 1 if any(state in NEEDS_DECISION for _handle, state in rows) else 0
        if "--json" in cmd:
            payload = {
                "exit": code,
                "panes": [{"verdict": state, "handle": handle} for handle, state in rows],
                "notes": ["a pane needs a decision"] if code else [],
            }
            return code, json.dumps(payload), ""
        # The sweep before --json existed printed one `ok <state> <handle> <title>` line per pane.
        return code, "".join(f"ok {state} {handle} worker\n" for handle, state in rows), ""

    def _close(self, cmd: list[str]) -> tuple[int, str, str]:
        if "--worktree" in cmd:
            index = self._index_of_path(str(self.path(int(cmd[cmd.index("--worktree") + 1][len("id:repo:wt"):]))))
        else:
            index = int(cmd[cmd.index("--terminal") + 1][len("term-"):])
        self.terminal_closes.append(index)
        return 0, (OK_FALSE if self.worktrees[index].removal == "close_fail" else CLOSE_OK), ""

    def _orca_rm(self, cmd: list[str]) -> tuple[int, str, str]:
        index = int(cmd[cmd.index("--worktree") + 1][len("id:repo:wt"):])
        self.removals.append((index, self.worktrees[index].branch, cmd))
        removal = self.worktrees[index].removal
        if removal == "rm_fail":
            return 1, "", "remove failed"
        return 0, (OK_FALSE if removal == "rm_ok_false" else OK), ""

    def _gh(self, cmd: list[str]) -> tuple[int, str, str]:
        branch = cmd[cmd.index("view") + 1] if cmd[1:3] == ["pr", "view"] else ""
        return 0, json.dumps({"state": "MERGED", "headRefOid": f"tip-{branch}"}), ""

    def _git(self, cmd: list[str]) -> tuple[int, str, str]:
        if any(part.startswith("--git-dir=") for part in cmd):
            return self._git_by_dir(cmd)
        index = self._index_of_path(cmd[cmd.index("-C") + 1])
        wt = self.worktrees[index]
        if "--ignored" in cmd:
            return 0, "", ""
        if "status" in cmd:
            return 0, (" M file.txt\n" if wt.removal == "dirty" else ""), ""
        if "--show-current" in cmd:
            return 0, f"{wt.branch}\n", ""
        if cmd[-1] == "HEAD":
            return 0, f"tip-{wt.branch}\n", ""
        if "--contains" in cmd:
            return 0, f"  origin/{wt.branch}\n", ""
        if "--merged" in cmd:
            return 0, f"* {wt.branch}\n", ""
        if "--git-common-dir" in cmd:
            return 0, f"{GIT_COMMON_DIR}\n", ""
        if "get-url" in cmd:
            return 0, f"{REMOTE_URL}\n", ""
        return 0, "", ""

    def _git_by_dir(self, cmd: list[str]) -> tuple[int, str, str]:
        if "worktree" in cmd and "remove" in cmd:
            index = self._index_of_path(cmd[-1])
            self.removals.append((index, self.worktrees[index].branch, cmd))
            return (1, "", "remove failed") if self.worktrees[index].removal == "rm_fail" else (0, "", "")
        if "branch" in cmd and ("-D" in cmd or "-d" in cmd):
            self.removals.append((None, cmd[-1], cmd))
            return 0, "", ""
        if "rev-parse" in cmd:
            return 0, f"tip-{cmd[-1].removeprefix('refs/heads/')}\n", ""
        return 0, "", ""


def _reaper(world: _World, root: Path, ledger: Path | None = None) -> WorkerReaper:
    return WorkerReaper(
        orca_runner=world,
        reap_ledger_path=ledger,
        dispatch_ledger_path=root / "no-dispatch-ledger.jsonl",
    )


def _cases(domain: Sequence[object], base_seed: int, count: int = RANDOM_CASES):
    return seeded_sequences(
        domain, base_seed=base_seed, count=count, min_len=1, max_len=RANDOM_MAX_LEN
    )


def _enum_cases(domain: Sequence[object], max_len: int):
    return ((f"enum:{seq}", seq) for seq in enumerate_sequences(domain, max_len=max_len))


def _enum_total(domain: Sequence[object], max_len: int) -> int:
    return sum(len(domain) ** n for n in range(1, max_len + 1))


# ---------------------------------------------------------------------------
# BUG-09: no removal or branch delete ever names a protected branch.
# ---------------------------------------------------------------------------

BUG09_BRANCHES = ("main", "master", "feature-a", "feature-b")
BUG09_OPS: tuple[tuple[str, bool], ...] = tuple(
    (branch, selector) for branch in BUG09_BRANCHES for selector in (True, False)
)
BUG09_ENUM_OPS: tuple[tuple[str, bool], ...] = tuple(
    (branch, selector) for branch in ("main", "feature-a", "master") for selector in (True, False)
)


def _run_bug09(ops: Sequence[tuple[str, bool]]) -> str | None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        world = _World(root, [Wt(branch=b, selector=s) for b, s in ops])
        reaper = _reaper(world, root)
        for index, (branch, selector) in enumerate(ops):
            record = reaper.reap(task_id=f"t{index}", execute=True)
            kind = "selector" if selector else "legacy"
            if branch in PROTECTED and "worktree_left:" not in record.actions_taken:
                return f"BUG09: {kind} reap of {branch} did not leave the worktree: {record.actions_taken}"
            if branch not in PROTECTED and index not in world.removed_indexes():
                return f"LIVENESS: {kind} reap of {branch} removed nothing: {record.actions_taken}"
        for index, branch, cmd in world.removals:
            target = branch if branch is not None else world.worktrees[index or 0].branch
            if target in PROTECTED:
                return f"BUG09: protected branch {target} named by {cmd[:3]}"
    return None


def test_bug09_random_worktree_lists_never_remove_a_protected_branch() -> None:
    ran = check_property(_run_bug09, _cases(BUG09_OPS, BUG09_BASE_SEED))
    assert ran == RANDOM_CASES, f"seeds {BUG09_BASE_SEED}..{BUG09_BASE_SEED + RANDOM_CASES - 1}"


def test_bug09_every_short_worktree_list_never_removes_a_protected_branch() -> None:
    ran = check_property(_run_bug09, _enum_cases(BUG09_ENUM_OPS, ENUM_MAX_LEN))
    assert ran == _enum_total(BUG09_ENUM_OPS, ENUM_MAX_LEN)


# ---------------------------------------------------------------------------
# BUG-10: unrelated blocked panes never decide whether an idle worker is reaped.
# ---------------------------------------------------------------------------

PANE_STATES = ("idle", "working", "approval", "unknown")
# ("own", state) is a settled selector worker whose own pane has that state;
# ("other", state) is an unrelated pane on the same host.
BUG10_OPS: tuple[tuple[str, str], ...] = tuple(
    (kind, state) for kind in ("own", "other") for state in PANE_STATES
)


def _run_bug10(ops: Sequence[tuple[str, str]]) -> str | None:
    own = [state for kind, state in ops if kind == "own"]
    if not own:
        return None
    unrelated = [state for kind, state in ops if kind == "other"]
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        world = _World(
            root, [Wt(branch=f"feature-{i}", selector=True, pane=s) for i, s in enumerate(own)], unrelated
        )
        reaper = _reaper(world, root)
        for index, state in enumerate(own):
            record = reaper.reap(task_id=f"t{index}", execute=True)
            removed = index in world.removed_indexes()
            if state == "idle" and not removed:
                return (
                    f"BUG10: idle worker {index} was not reaped with unrelated panes "
                    f"{unrelated}: {record.actions_taken}"
                )
            if state != "idle" and (removed or index in world.terminal_closes):
                return f"SAFETY: worker {index} with a {state} pane was closed or removed"
    return None


def test_bug10_random_pane_sets_reap_every_idle_worker() -> None:
    ran = check_property(_run_bug10, _cases(BUG10_OPS, BUG10_BASE_SEED))
    assert ran == RANDOM_CASES, f"seeds {BUG10_BASE_SEED}..{BUG10_BASE_SEED + RANDOM_CASES - 1}"


def test_bug10_every_short_pane_set_reaps_every_idle_worker() -> None:
    ran = check_property(_run_bug10, _enum_cases(BUG10_OPS, 3))
    assert ran == _enum_total(BUG10_OPS, 3)


# ---------------------------------------------------------------------------
# BUG-11: event='reap' is appended exactly when the worktree was removed.
# ---------------------------------------------------------------------------

BUG11_OPS: tuple[tuple[str, bool], ...] = tuple(
    (removal, selector)
    for removal in REMOVALS
    for selector in (True, False)
    # An orca `ok:false` answer exists only on the selector path; git has no such answer.
    if not (removal == "rm_ok_false" and not selector)
)


def _seed_ledger(ledger: Path, count: int) -> None:
    rows = []
    for index in range(count):
        rows.append({"event": "dispatch_submitted", "dispatch_id": f"d{index}", "task_id": f"t{index}", "status": "DISPATCHED"})
        rows.append({"event": "dispatch_completed", "dispatch_id": f"d{index}", "status": "COMPLETED"})
    ledger.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")


def _run_bug11(ops: Sequence[tuple[str, bool]]) -> str | None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        ledger = root / "work-ledger.jsonl"
        _seed_ledger(ledger, len(ops))
        world = _World(root, [Wt(branch=f"feature-{i}", selector=s, removal=r) for i, (r, s) in enumerate(ops)])
        reaper = _reaper(world, root, ledger)
        for index in range(len(ops)):
            reaper.reap(task_id=f"t{index}", execute=True)
        rows = [json.loads(line) for line in ledger.read_text(encoding="utf-8").splitlines()]
        unreaped = ReapObservability(ledger).unreaped_settled_leases()
        for index, (removal, selector) in enumerate(ops):
            reap_rows = [r for r in rows if r.get("event") == "reap" and r.get("dispatch_id") == f"d{index}"]
            wanted = 1 if removal == "ok" else 0
            kind = "selector" if selector else "legacy"
            if len(reap_rows) != wanted:
                return f"BUG11: {kind} outcome {removal} appended {len(reap_rows)} reap rows, want {wanted}"
            if (f"d{index}" in unreaped) != (removal != "ok"):
                return f"BUG11: {kind} outcome {removal} left the lease {'hidden' if removal != 'ok' else 'visible'}"
    return None


def test_bug11_random_removal_outcomes_append_reap_only_when_removed() -> None:
    ran = check_property(_run_bug11, _cases(BUG11_OPS, BUG11_BASE_SEED))
    assert ran == RANDOM_CASES, f"seeds {BUG11_BASE_SEED}..{BUG11_BASE_SEED + RANDOM_CASES - 1}"


def test_bug11_every_single_removal_outcome_appends_reap_only_when_removed() -> None:
    ran = check_property(_run_bug11, _enum_cases(BUG11_OPS, 1))
    assert ran == len(BUG11_OPS)


# ---------------------------------------------------------------------------
# BUG-12: a squash-landed branch stays merged after later main edits of its files.
# ---------------------------------------------------------------------------

BRANCH_FILES = ("a.txt", "b.txt")
BUG12_FILES = ("a.txt", "b.txt", "c.txt")
# One step is a later main commit that rewrites that file.
BUG12_OPS: tuple[str, ...] = BUG12_FILES
GIT_IDENTITY = ("-c", "user.name=property", "-c", "user.email=property@example.com", "-c", "commit.gpgsign=false")
needs_git = pytest.mark.skipif(shutil.which("git") is None, reason="git is not installed")


def _git_env() -> dict[str, str]:
    return {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}


def _git(repo: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", *GIT_IDENTITY, "-C", str(repo), *args],
        capture_output=True,
        check=True,
        text=True,
        env=_git_env(),
    )
    return result.stdout.strip()


def _squash_repo(root: Path, later_edits: Sequence[str]) -> tuple[Path, str]:
    """A repo checked out on `feat`, whose changes landed on main as one squash commit."""

    repo = root / "repo"
    repo.mkdir()
    _git(repo, "init", "-q", "-b", "main")
    for name in BUG12_FILES:
        (repo / name).write_text("base\n", encoding="utf-8")
    _git(repo, "add", ".")
    _git(repo, "commit", "-q", "-m", "base")
    _git(repo, "checkout", "-q", "-b", "feat")
    for name in BRANCH_FILES:
        (repo / name).write_text(f"feat {name}\n", encoding="utf-8")
    _git(repo, "commit", "-q", "-am", "feat")
    tip = _git(repo, "rev-parse", "HEAD")
    _git(repo, "checkout", "-q", "main")
    _git(repo, "merge", "-q", "--squash", "feat")
    _git(repo, "commit", "-q", "-m", "squash feat")
    for number, name in enumerate(later_edits):
        (repo / name).write_text(f"later {number}\n", encoding="utf-8")
        _git(repo, "commit", "-q", "-am", f"later edit {number} of {name}")
    _git(repo, "update-ref", "refs/remotes/origin/main", "main")
    _git(repo, "remote", "add", "origin", REMOTE_URL)
    _git(repo, "checkout", "-q", "feat")
    return repo, tip


class _SquashRunner:
    """Real git for git commands; fixed answers for orca and gh."""

    def __init__(self, repo: Path, tip: str) -> None:
        self.repo = repo
        self.tip = tip

    def __call__(self, cmd: list[str]) -> tuple[int, str, str]:
        if "dispatch-show" in cmd:
            row = {"dispatch_id": "d0", "task_id": "t0", "terminal_id": "term-0", "status": "COMPLETED", "worktree_path": str(self.repo)}
            return 0, json.dumps(row), ""
        if cmd[:4] == ["orca", "terminal", "list", "--json"]:
            return 0, json.dumps({"result": {"terminals": []}}), ""
        if cmd and cmd[0] == "gh" and cmd[1:3] == ["repo", "view"]:
            return 0, json.dumps({"defaultBranchRef": {"name": "main"}}), ""
        if cmd and cmd[0] == "gh" and cmd[1:3] == ["pr", "list"]:
            pr = {
                "state": "MERGED",
                "headRefOid": self.tip,
                "baseRefName": "main",
                "headRepositoryOwner": {"login": "example"},
                "headRepository": {"name": "worker-reap"},
                "isCrossRepository": False,
            }
            return 0, json.dumps([pr]), ""
        if cmd and cmd[0] == "git":
            done = subprocess.run(cmd, capture_output=True, text=True, env=_git_env())
            return done.returncode, done.stdout, done.stderr
        return 1, "", "unexpected command"


def _run_bug12(later_edits: Sequence[str]) -> str | None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        repo, tip = _squash_repo(root, later_edits)
        reaper = WorkerReaper(
            orca_runner=_SquashRunner(repo, tip),
            dispatch_ledger_path=root / "no-dispatch-ledger.jsonl",
        )
        record = reaper.reap(task_id="t0", execute=False)
        if record.measurements.get("worktree_merged") is not True:
            return f"BUG12: squash-landed branch judged unmerged after {list(later_edits)}: {record.actions_taken}"
    return None


@needs_git
def test_bug12_random_later_main_edits_keep_a_squash_landed_branch_merged() -> None:
    ran = check_property(_run_bug12, _cases(BUG12_OPS, BUG12_BASE_SEED, GIT_RANDOM_CASES))
    assert ran == GIT_RANDOM_CASES, f"seeds {BUG12_BASE_SEED}..{BUG12_BASE_SEED + GIT_RANDOM_CASES - 1}"


@needs_git
def test_bug12_every_short_run_of_later_main_edits_keeps_a_squash_landed_branch_merged() -> None:
    ran = check_property(_run_bug12, _enum_cases(BUG12_OPS, 2))
    assert ran == _enum_total(BUG12_OPS, 2)
