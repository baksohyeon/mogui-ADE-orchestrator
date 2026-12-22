"""The process table and the "own process tree" judgment, shared by every script that imports this module.

One definition of "this session's own tree" for the repository (card mgm-46kj). Standard library only,
so a script loads it by path without loading anything else.
"""

from __future__ import annotations

import functools
import re
import subprocess
from dataclasses import dataclass
from typing import Optional, Sequence

TOOL_TIMEOUT_SECONDS = 120
NOT_RUN_CODE = 127  # what run() reports to callers that unpack an int; run_tool() keeps "never ran" apart from a real 127
INIT_PID = 1
AGENT_PROCESS_RE = re.compile(r"(^|/)(claude|codex|agy|grok|cursor|gemini|opencode)(\s|$)")


@dataclass(frozen=True)
class Proc:
    pid: int
    ppid: int
    tty: str
    command: str


def run_tool(
    argv: Sequence[str], cwd: Optional[str] = None, timeout: float = TOOL_TIMEOUT_SECONDS
) -> tuple[Optional[int], str, str]:
    """Run one tool. The exit code is None when it did not start or timed out, so a real exit 127 stays an exit code."""
    try:
        done = subprocess.run(list(argv), cwd=cwd, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return None, "", f"{type(exc).__name__}: {exc}"
    return done.returncode, done.stdout, done.stderr.strip()


def run(
    argv: Sequence[str], cwd: Optional[str] = None, timeout: float = TOOL_TIMEOUT_SECONDS
) -> tuple[int, str, str]:
    """run_tool for callers that want an int: a tool that never ran reads as NOT_RUN_CODE, never an exception."""
    code, out, err = run_tool(argv, cwd, timeout)
    return NOT_RUN_CODE if code is None else code, out, err


def failure_text(tool: str, code: Optional[int], err: str) -> str:
    """One phrase for a failed call: a tool that never ran (code None) did not exit."""
    if code is None:
        return f"{tool} did not start or timed out: {err}"
    return f"{tool} exited {code}: {err}"


@functools.cache  # functools.cache needs 3.9; the repository floor is 3.11 (docs/runbooks/python-interpreter.md)
def process_table(timeout: float = TOOL_TIMEOUT_SECONDS) -> tuple[tuple[Proc, ...], Optional[str]]:
    code, out, err = run_tool(["ps", "-axo", "pid=,ppid=,tty=,command="], timeout=timeout)
    if code != 0:
        return (), failure_text("ps", code, err)
    procs = []
    for line in out.splitlines():
        parts = line.split(None, 3)
        if len(parts) == 4 and parts[0].isdigit() and parts[1].isdigit():
            procs.append(Proc(int(parts[0]), int(parts[1]), parts[2], parts[3]))
    return tuple(procs), None


def _ancestor_chain(by_pid: dict[int, Proc], self_pid: int) -> list[int]:
    """self_pid, then each parent present in the table. Init joins only when it is itself an agent.

    A claude that is PID 1 (a container entrypoint) is the session's master; launchd or systemd as
    PID 1 belongs to no session.
    """
    chain = [self_pid]
    while chain[-1] in by_pid:
        parent = by_pid[chain[-1]].ppid
        if parent < INIT_PID or parent in chain or parent not in by_pid:
            break
        if parent == INIT_PID and not AGENT_PROCESS_RE.search(by_pid[parent].command):
            break
        chain.append(parent)
    return chain


def session_master(procs: Sequence[Proc], self_pid: int) -> int:
    """The master process of self_pid's session: the nearest agent ancestor, else the parent, else self."""
    by_pid = {p.pid: p for p in procs}
    ancestors = _ancestor_chain(by_pid, self_pid)[1:]
    return next(
        (p for p in ancestors if AGENT_PROCESS_RE.search(by_pid[p].command)),
        ancestors[0] if ancestors else self_pid,
    )


def own_session_pids(procs: Sequence[Proc], self_pid: int) -> set[int]:
    """The tick, its ancestors below init, and everything under the master process that runs it.

    Ancestors above the master are excluded themselves but their other children are not: a revived
    session started under the same app is exactly what this scan must find.
    """
    chain = _ancestor_chain({p.pid: p for p in procs}, self_pid)
    under_master = {session_master(procs, self_pid)}
    grew = True
    while grew:
        grew = False
        for p in procs:
            if p.ppid in under_master and p.pid not in under_master:
                under_master.add(p.pid)
                grew = True
    return set(chain) | under_master
