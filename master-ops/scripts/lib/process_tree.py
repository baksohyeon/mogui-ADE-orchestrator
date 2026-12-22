"""The process table and the "own process tree" judgment, shared by master-tick and the seat-peer hook.

One definition of "this session's own tree" for the repository (card mgm-46kj). Standard library only,
so a script loads it by path without the rest of master-tick.
"""

from __future__ import annotations

import functools
import re
import subprocess
from dataclasses import dataclass
from typing import Optional, Sequence

TOOL_TIMEOUT_SECONDS = 120
AGENT_PROCESS_RE = re.compile(r"(^|/)(claude|codex|agy|grok|cursor|gemini|opencode)(\s|$)")


@dataclass(frozen=True)
class Proc:
    pid: int
    ppid: int
    tty: str
    command: str


def run(argv: Sequence[str], cwd: Optional[str] = None) -> tuple[int, str, str]:
    """Run one tool; a missing binary or a timeout is a failed call, never an exception."""
    try:
        done = subprocess.run(
            list(argv), cwd=cwd, capture_output=True, text=True, timeout=TOOL_TIMEOUT_SECONDS
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 127, "", f"{type(exc).__name__}: {exc}"
    return done.returncode, done.stdout, done.stderr.strip()


@functools.cache
def process_table() -> tuple[tuple[Proc, ...], Optional[str]]:
    code, out, err = run(["ps", "-axo", "pid=,ppid=,tty=,command="])
    if code != 0:
        return (), f"ps exited {code}: {err}"
    procs = []
    for line in out.splitlines():
        parts = line.split(None, 3)
        if len(parts) == 4 and parts[0].isdigit() and parts[1].isdigit():
            procs.append(Proc(int(parts[0]), int(parts[1]), parts[2], parts[3]))
    return tuple(procs), None


def own_session_pids(procs: Sequence[Proc], self_pid: int) -> set[int]:
    """The tick, its ancestors below init, and everything under the master process that runs it.

    The master is the nearest ancestor that looks like an agent process (else the parent). Ancestors
    above it are excluded themselves but their other children are not: a revived session started
    under the same app is exactly what this scan must find.
    """
    by_pid = {p.pid: p for p in procs}
    chain = [self_pid]
    while chain[-1] in by_pid and by_pid[chain[-1]].ppid > 1 and by_pid[chain[-1]].ppid not in chain:
        chain.append(by_pid[chain[-1]].ppid)
    ancestors = chain[1:]
    master = next((p for p in ancestors if AGENT_PROCESS_RE.search(by_pid[p].command)), ancestors[0] if ancestors else self_pid)
    under_master = {master}
    grew = True
    while grew:
        grew = False
        for p in procs:
            if p.ppid in under_master and p.pid not in under_master:
                under_master.add(p.pid)
                grew = True
    return set(chain) | under_master
