#!/usr/bin/env python3
"""Print one fact line per other `claude` process whose cwd is this seat's root (card mgm-46kj).

Peers are processes whose command starts with a path ending in `claude` (ps cannot delimit argv[0]; see
CLAUDE_COMMAND_RE), minus this session's own process tree,
whose cwd resolves to the seat root (CLAUDE_PROJECT_DIR, else PWD, resolved). The process table,
the agent-process pattern and the own-tree judgment come from scripts/lib/process_tree.py, so every
script that imports it shares one "own process tree" judgment.

Silence means "measured, no peer". When ps or lsof fails or stalls, one line says the seat was not
measured. Each tool call is bounded by CALL_TIMEOUT_SECONDS so that the worst case (three calls)
prints that line well inside the 30 s after which Claude Code cancels a UserPromptSubmit hook and
drops its output. Always exits 0; a caller reads stdout only. Test seams: MOGUI_SEAT_PEER_SELF_PID
replaces this process's pid so a fake process table can place the hook in a fake tree;
MOGUI_SEAT_PEER_PROC replaces the /proc root.
"""

from __future__ import annotations

import importlib.util
import os
import re
import sys
from pathlib import Path

TREE_PATH = Path(__file__).resolve().parent.parent / "lib" / "process_tree.py"
CALL_TIMEOUT_SECONDS = 5
PROC_ROOT = os.environ.get("MOGUI_SEAT_PEER_PROC") or "/proc"
# argv[0] may hold spaces (a profile HOME under "Application Support"), so match the whole command, not a first word.
#   - the command is cut at its first " -" (the first option), so a later argument never decides;
#   - a path with spaces must be absolute and must not hold " /" (that starts another argument), so
#     `python3 ./claude --help` and `/usr/bin/python3 /opt/claude` are not claude.
# ponytail: ps cannot tell us where argv[0] ends, so an argv[0] directory that itself holds " -" reads as not
# claude, and an absolute program whose first argument ends in /claude (`/usr/bin/vim docs/claude`) reads as claude.
CLAUDE_COMMAND_RE = re.compile(r"^(?:/(?:(?! /).)*/|\S*/)?claude(?:\s|$)")
FIRST_OPTION = " -"
PROMPT_FLAGS = ("-p", "--print")  # text after these is claude's prompt, not its flags
RESUME_FLAGS = ("--resume", "-r")
NOT_MEASURED = "[seat-peer] the seat was not measured ({why}); silence here is not an empty seat"


def load_tick():
    sys.dont_write_bytecode = True  # a hook must not drop a __pycache__ beside the module
    spec = importlib.util.spec_from_file_location("process_tree", TREE_PATH)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module  # @dataclass looks its module up here
    spec.loader.exec_module(module)
    return module


def argv0_match(command: str) -> re.Match[str] | None:
    """Match claude as argv[0] only; offsets in the match are offsets in `command` (the head is its prefix)."""
    return CLAUDE_COMMAND_RE.match(command.split(FIRST_OPTION, 1)[0])


def is_claude(command: str) -> bool:
    return argv0_match(command) is not None


def proc_cwds(pids: list[int]) -> dict[int, str] | None:
    """pid -> cwd read from /proc, or None when this machine has no /proc. A pid that ended or is not ours is dropped."""
    if not os.path.isdir(PROC_ROOT):
        return None
    rows: dict[int, str] = {}
    for pid in pids:
        try:
            rows[pid] = os.readlink(os.path.join(PROC_ROOT, str(pid), "cwd"))
        except OSError:
            continue  # ponytail: same drop as an lsof row for another user's pid
    return rows


def cwds_of(tick, pids: list[int]) -> tuple[dict[int, str], str | None]:
    """pid -> cwd: /proc when it read at least one, else one lsof call over only these pids (exit 1 with rows is a pid that ended).

    A /proc where every read failed (hidepid, a container) is not a measurement; an empty map would read as "no peer".
    """
    from_proc = proc_cwds(pids)
    if from_proc:
        return from_proc, None
    code, out, err = tick.run_tool(
        ["lsof", "-a", "-p", ",".join(map(str, pids)), "-d", "cwd", "-Fpn"], timeout=CALL_TIMEOUT_SECONDS
    )
    rows: dict[int, str] = {}
    pid = None
    for line in out.splitlines():
        if line.startswith("p") and line[1:].isdigit():
            pid = int(line[1:])
        elif line.startswith("n") and pid is not None:
            rows[pid] = line[1:]
    # ponytail: a pid lsof cannot read (other user) is dropped without a line; add a per-pid check if that ever matters
    if code is None or code > 1 or (code == 1 and not rows):
        return {}, tick.failure_text("lsof", code, err or "no output")
    return rows, None


def starts_of(tick, pids: list[int]) -> dict[int, str]:
    code, out, _ = tick.run_tool(["ps", "-o", "pid=,lstart=", "-p", ",".join(map(str, pids))], timeout=CALL_TIMEOUT_SECONDS)
    starts = {}
    for line in out.splitlines() if code == 0 else ():
        parts = line.split(None, 1)
        if len(parts) == 2 and parts[0].isdigit():
            starts[int(parts[0])] = " ".join(parts[1].split())
    return starts


def resume_of(command: str) -> str:
    """What `ps` shows about --resume: an id, the flag without one, none, or nothing to read.

    Only tokens before claude's prompt flag (-p, --print) are claude's own flags; after it a `-r` is
    the prompt's text (`claude -p grep -r foo`). ponytail: `claude -p --resume <id> "q"` reads as
    "no --resume before -p"; a real flag parser would need claude's whole option table.
    """
    head = argv0_match(command)
    args = command[head.end() :].split() if head else []
    if not args:
        return "no arguments shown by ps"
    for index, token in enumerate(args):
        if token in PROMPT_FLAGS:
            return "no --resume before -p"
        flag, equals, inline = token.partition("=")
        if flag not in RESUME_FLAGS:
            continue
        following = args[index + 1] if index + 1 < len(args) else ""
        value = inline if equals else following
        return f"resume {value}" if value and not value.startswith("-") else "--resume (no id)"
    return "no --resume"


def main() -> int:
    tick = load_tick()
    root = os.path.realpath(os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd())
    procs, err = tick.process_table(CALL_TIMEOUT_SECONDS)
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
    me = tick.session_master(procs, self_pid)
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
