#!/usr/bin/env python3
"""Print one fact line per other `claude` process whose cwd is this seat's root (card mgm-46kj).

Peers are processes whose argv[0] basename is `claude`, minus this session's own process tree,
whose cwd resolves to the seat root (CLAUDE_PROJECT_DIR, else PWD, resolved). The process table,
the agent-process pattern and the own-tree judgment come from scripts/lib/process_tree.py, which
master-tick also imports, so "own process tree" has one judgment in the repository.

Silence means "measured, no peer". When ps or lsof fails, one line says the seat was not measured.
Always exits 0; a caller reads stdout only. Test seams: MOGUI_SEAT_PEER_SELF_PID replaces this
process's pid so a fake process table can place the hook in a fake tree.
"""

from __future__ import annotations

import importlib.util
import os
import re
import sys
from pathlib import Path

TREE_PATH = Path(__file__).resolve().parent.parent / "lib" / "process_tree.py"
ARGV0_NAME = "claude"
RESUME_RE = re.compile(r"(?:^|\s)(?:--resume[= ]|-r )(?!-)(\S+)")
NOT_MEASURED = "[seat-peer] the seat was not measured ({why}); silence here is not an empty seat"


def load_tick():
    sys.dont_write_bytecode = True  # a hook must not drop a __pycache__ beside the module
    spec = importlib.util.spec_from_file_location("process_tree", TREE_PATH)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module  # @dataclass looks its module up here
    spec.loader.exec_module(module)
    return module


def is_claude(command: str) -> bool:
    words = command.split(None, 1)
    return bool(words) and os.path.basename(words[0]) == ARGV0_NAME


def cwds_of(tick, pids: list[int]) -> tuple[dict[int, str], str | None]:
    """pid -> cwd from one lsof call over only these pids. exit 1 with rows is a pid that ended between calls."""
    code, out, err = tick.run(["lsof", "-a", "-p", ",".join(map(str, pids)), "-d", "cwd", "-Fpn"])
    rows: dict[int, str] = {}
    pid = None
    for line in out.splitlines():
        if line.startswith("p") and line[1:].isdigit():
            pid = int(line[1:])
        elif line.startswith("n") and pid is not None:
            rows[pid] = line[1:]
    # ponytail: a pid lsof cannot read (other user) is dropped without a line; add a per-pid check if that ever matters
    if code > 1 or (code == 1 and not rows):
        return {}, f"lsof exited {code}: {err or 'no output'}"
    return rows, None


def starts_of(tick, pids: list[int]) -> dict[int, str]:
    code, out, _ = tick.run(["ps", "-o", "pid=,lstart=", "-p", ",".join(map(str, pids))])
    starts = {}
    for line in out.splitlines() if code == 0 else ():
        parts = line.split(None, 1)
        if len(parts) == 2 and parts[0].isdigit():
            starts[int(parts[0])] = " ".join(parts[1].split())
    return starts


def this_session_pid(procs, self_pid: int, own: set[int], tick) -> int:
    """The master process own_session_pids excludes: nearest agent ancestor, else the parent, else self."""
    by_pid = {p.pid: p for p in procs}
    chain = [self_pid]
    while chain[-1] in by_pid and by_pid[chain[-1]].ppid > 1 and by_pid[chain[-1]].ppid not in chain:
        chain.append(by_pid[chain[-1]].ppid)
    ancestors = chain[1:]
    return next((p for p in ancestors if tick.AGENT_PROCESS_RE.search(by_pid[p].command)), ancestors[0] if ancestors else self_pid)


def resume_of(command: str) -> str:
    match = RESUME_RE.search(command)
    return f"resume {match.group(1)}" if match else "no --resume"


def main() -> int:
    tick = load_tick()
    root = os.path.realpath(os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd())
    procs, err = tick.process_table()
    if err:
        print(NOT_MEASURED.format(why=err))
        return 0
    self_pid = int(os.environ.get("MOGUI_SEAT_PEER_SELF_PID") or os.getpid())
    own = tick.own_session_pids(procs, self_pid)
    candidates = [p for p in procs if p.pid not in own and is_claude(p.command)]
    if not candidates:
        return 0
    cwds, err = cwds_of(tick, [p.pid for p in candidates])
    if err:
        print(NOT_MEASURED.format(why=err))
        return 0
    peers = [p for p in candidates if p.pid in cwds and os.path.realpath(cwds[p.pid]) == root]
    if not peers:
        return 0
    me = this_session_pid(procs, self_pid, own, tick)
    starts = starts_of(tick, [me] + [p.pid for p in peers])
    for p in peers:
        print(
            f"[seat-peer] pid {p.pid} tty {p.tty} started {starts.get(p.pid, 'unknown')} "
            f"{resume_of(p.command)} at {root}; this session pid {me} started {starts.get(me, 'unknown')}"
        )
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # a hook never blocks and never goes silently quiet
        print(NOT_MEASURED.format(why=f"{type(exc).__name__}: {exc}"))
        sys.exit(0)
