"""``master-succeed boot``: the successor's handshake with its predecessor, in one command.

The first step that fails or cannot be measured raises ``BootStepError`` with its
own exit code. Nothing is closed after a failed step.
"""

from __future__ import annotations

import errno
import hashlib
import json
import stat
from datetime import datetime
import math
import os
import re
import secrets
import shlex
import sqlite3
import tempfile
import time
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Iterator, Mapping, Optional, Sequence, Tuple

from master_runtime.core import succession_transcript as transcript
from master_runtime.core.acceptance.process import run_process
from master_runtime.core.paths import StateDirectoryError, state_dir
from master_runtime.core.succession import (
    PROBE_PRESENT,
    STATUS_CLOSED,
    OrcaRunner,
    ProbeResult,
    SuccessionError,
    _default_orca_runner,
    _default_process_probe,
    _default_tty_probe,
    _paths_match,
    _terminal_items,
    _worktrees_match,
    detect_duplicate_instances,
    retire_predecessor,
)

try:
    import fcntl
except ImportError:  # pragma: no cover - Windows: the request record works, the lock does not
    fcntl = None

EXIT_SEAT = 41
EXIT_DUPLICATES = 42
EXIT_RUN = 43
EXIT_PREDECESSOR = 44
EXIT_CONSENT = 45
EXIT_QUIET = 46
EXIT_CLOSE = 47
EXIT_LOCKED = 48  # another boot holds this predecessor's lock; this one sent and closed nothing

# Process names accepted as a live agent. An agent that runs under `node` is
# refused, which fails closed: close that pane by hand.
AGENT_COMMANDS = frozenset({"claude", "codex", "grok", "cursor-agent", "agy", "opencode", "openclaude"})

# A Claude Code process tree (measured 2026-12-21): the agent's direct children are its MCP
# servers (ctx, bearcli, npm and uv launchers with their node and python grandchildren,
# cua-driver, ...), helpers such as caffeinate, and shells. Two kinds of shell are not jobs: the
# git helper wrapper (`/bin/sh -c exec 3<&0; "$@" & ...`) and hook or statusline `sh -c`
# children belong to the agent. A Bash tool call is the other kind: a shell that sources a file
# under shell-snapshots/ and evals the command, and it stays alive while the command runs, so
# a background job or an armed monitor shows up as one. For a Claude predecessor a job root is
# such a tool shell, or another agent, and its whole subtree is named; every other direct
# child, with its subtree, belongs to the agent and is left out. Any other predecessor is not
# measured this way: every direct shell child is only listed as a note and never stops the
# close. A job that detached from the agent (its own session, parent pid 1) is not a
# descendant and is not seen here.
SHELL_COMMANDS = frozenset({"sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh"})
TOOL_SHELL_SNAPSHOT = "shell-snapshots/"
TOOL_SHELL_EVAL = "eval"
MARKER_PREFIX = "SUCCESSOR-FIN"
NEW_REQUEST_FLAG = "--new-request"
RESUME_MAX_AGE_FLAG = "--resume-max-age"
# A value to tune, not a measured one: a resume longer after the send than this is refused,
# because the pane may have moved to a new session (/clear, /resume) since the request.
DEFAULT_RESUME_MAX_AGE_SECONDS = 1800.0
CLOCK_SLACK_SECONDS = 60.0  # a send time this far ahead of the wall clock is not a past send
RECORD_DIR_NAME = "succession-boot"
RECORD_DIR_MODE = 0o700
RECORD_FILE_MODE = 0o600
PRIVATE_DIR_FORBIDDEN_BITS = 0o077  # group and other permissions
LOCK_SUFFIX = ".lock"
RECORD_SUFFIX = ".json"
TEMP_SUFFIX = ".tmp"
NO_FOLLOW = getattr(os, "O_NOFOLLOW", 0)  # a lock file that is a symlink is refused where known
HANDLE_NAME_CHARS = 40
HANDLE_HASH_CHARS = 12
POLL_SECONDS = 2.0
MODE_VALUE = "value"
MODE_SCREEN = "screen"
MODE_LABEL = "mode={0}"
MODE_SCREEN_LABEL = MODE_LABEL.format(MODE_SCREEN)
HASH_CHARS = 8
EXIT_GRACE_SECONDS = 5.0
# A job root counts only when two reads of the process table this far apart both hold it, with
# the same pid and command: a hook or statusline shell lives for less than this.
CHILD_JOB_RECHECK_SECONDS = 1.0
ALLOW_CHILD_JOBS_FLAG = "--allow-child-jobs"
READ_LIMIT = 1000
MAX_STATUS_LINES = 4
RULE_GLYPH = "─"
PROMPT_GLYPH = "❯"
EVENT_NOTE = "note"
EVENT_FROM_TRANSCRIPT = "from_transcript"
NO_TRANSCRIPT_TEXT = "no transcript is read for a {0} predecessor"
MAX_READ_PAGES = 50
_READ_FAILURES = (SuccessionError, OSError, ValueError)  # ValueError: truncated orca JSON
NO_MEASUREMENT = "no measurement completed"
PS_TIMEOUT_SECONDS = 5
_PANE_GLYPHS = re.compile(r"^[\s⏺●•]+")
_TURN_SUMMARY = re.compile(r"^✻ \w+ for (\d+[hms] ?)+(·.*)?$")

CLOSE_NOT_MADE = "the close call was not made"
NOT_MADE_FORMAT = "{0}; " + CLOSE_NOT_MADE

_HALT = (
    "stop here: report to the owner and wait. The succession boot card halts the boot "
    "on a seat or duplicate failure; do not go on to retire"
)
_NO_ACK = "Run no `orca orchestration check --ack` here while the predecessor is alive"
_DUPLICATE_AT_CLOSE = (
    "stop here: a second agent is in the seat. Do not retire the predecessor and do not rerun "
    "boot --execute; report to the owner and wait. " + _NO_ACK
)
_SEAT_UNMEASURED_AT_CLOSE = (
    "stop here: the duplicate re-check did not pass, and the reason above says why. Retire "
    "nothing and do not rerun boot --execute. Measure the seat by hand with `{command}`, "
    "then report its result and the reason above to the owner and wait. " + _NO_ACK
)
_READ_PANE = "orca terminal read --terminal {handle} --screen"
OWN_PLACEHOLDER = "<own>"  # printed until step 1 has measured the own handle
_RETIRE_BY_HAND = (
    "master-succeed retire --self-handle " + OWN_PLACEHOLDER + " --target-handle {handle} --target-pid {pid} "
    "--target-tty <tty>")
_WHILE_YOUNG = (
    "while the request is younger than " + RESUME_MAX_AGE_FLAG + " (after that a rerun stops at "
    "step 5 and names " + NEW_REQUEST_FLAG + ")")
_SEAT_CHANGED_AT_CLOSE = (
    "stop here: this terminal's handle changed while boot waited, so a check that names the "
    "old handle cannot be run. Retire nothing by hand yet. Rerun boot --execute, which "
    "measures the seat again and resumes the recorded request " + _WHILE_YOUNG + ", or "
    "measure the seat now with `{command}` and report its output to the owner and wait. "
    + _NO_ACK)
# One slot for this run's duplicate check: `_failure_text` fills it, because the own handle is
# measured at step 1 and a text raised deeper down does not carry it.
_RECHECK_SLOT = "{recheck}"
_RETIRE_AFTER_RECHECK = (
    "close by hand only after `" + _RECHECK_SLOT + "` prints an empty `duplicates` list (a second "
    "agent may have seated since boot looked). Close only when the predecessor's FIN line is the last line of its latest answer and the "
    "pane is quiet, with `" + _RETIRE_BY_HAND + "` (dry run first, then --execute)")
_MAILBOX = (
    "this terminal is already bound to Run {run} and the predecessor is still alive, so both "
    "reach the same mailbox and only one of them may drain it. The succession boot card gives "
    "the drain to this successor and has the predecessor send no --ack; until the pane shows "
    "it took the request, run no `orca orchestration check --ack` here.")
_AFTER_SEND = (
    _MAILBOX + " Read the pane with `" + _READ_PANE + "`{hint}. The request was sent (or boot "
    "tried to send it). Rerun boot --execute first: it re-checks duplicates and sends no "
    "second request, but waits for it with the marker and send time boot kept " + _WHILE_YOUNG
    + ", and `" + NEW_REQUEST_FLAG + "` sends a fresh one. Or " + _RETIRE_AFTER_RECHECK
)
_BEFORE_SEND = (
    "nothing was sent to {handle} by this run (the failure came before the send), so a rerun "
    "of boot --execute sends the request. If an earlier run may have sent one, read the pane "
    "first with `" + _READ_PANE + "`"
)
_BEFORE_SEND_OLD_RECORD = (
    "nothing was sent to {handle} by this run (the failure came before the send), and the "
    "old request record is still in place: a plain rerun of boot --execute resumes the old "
    "request " + _WHILE_YOUNG + ", and a rerun with `" + NEW_REQUEST_FLAG + "` replaces it "
    "with a new one. Read the pane first with `" + _READ_PANE + "`. " + _NO_ACK
)
_BEFORE_SEND_AGED_RECORD = (
    "nothing was sent to {handle} by this run (the failure came before the send), and the "
    "old request record is still in place, but it is outside " + RESUME_MAX_AGE_FLAG + ": a "
    "plain rerun of boot --execute stops at step 5, and a rerun with `" + NEW_REQUEST_FLAG
    + "` replaces it with a new request. Read the pane first with `" + _READ_PANE + "`. "
    + _NO_ACK
)
_BEFORE_SEND_UNREADABLE_RECORD = (
    "nothing was sent to {handle} by this run (the failure came before the send), and the "
    "unreadable request record is still in place: a plain rerun of boot --execute stops at "
    "step 5, and a rerun with `" + NEW_REQUEST_FLAG + "` replaces it with a new request. Read "
    "the pane first with `" + _READ_PANE + "`. " + _NO_ACK
)
_REQUEST_TOO_OLD = (
    _MAILBOX + " Boot sent nothing this run. Read the pane with `" + _READ_PANE + "` to see "
    "whether the recorded request was answered. Rerun with `" + NEW_REQUEST_FLAG + "` first, "
    "which re-checks duplicates, to replace the record and send a new request (the earlier "
    "one may still be answered). Or " + _RETIRE_AFTER_RECHECK
)
_RECORD_NOT_TRUSTED = (
    "read the pane with `" + _READ_PANE + "` to see whether a "
    "request is outstanding. Boot sent nothing. Rerun with `" + NEW_REQUEST_FLAG + "` first, "
    "which re-checks duplicates, to replace the record and send a new request (an earlier one "
    "may still be answered). Or " + _RETIRE_AFTER_RECHECK + ". " + _NO_ACK
)
BY_HAND = {
    1: _HALT,
    2: _HALT,
    3: "read `orca orchestration run-current --from " + OWN_PLACEHOLDER + "`, bind with `orca "
       "orchestration run-use --id {run} --from " + OWN_PLACEHOLDER + "`, then rerun boot --execute, which resumes a request an "
       "earlier run recorded and sends no second one " + _WHILE_YOUNG + "; type no FIN request "
       "into the predecessor by hand",
    4: "measure the predecessor again (`ps -o pid,tty,comm -p {pid}`, `orca terminal list`); "
       "send nothing and close nothing until handle {handle} and pid {pid} are one live agent",
    5: _AFTER_SEND,
    6: _AFTER_SEND + ". Many panes answer lastOutputAt as null; boot then judges quiet by the "
       "raw screen instead. By hand: two --screen reads at least {quiet:g}s apart that are "
       "identical",
    7: "if the reason says " + CLOSE_NOT_MADE + ": " + _AFTER_SEND + ". Otherwise measure "
       "the three disappearances: handle {handle} in `orca terminal list`, `ps -p {pid}`, "
       "`ps -t <tty>`; anything still present goes to the owner",
}


@dataclass(frozen=True)
class BootRequest:
    seat_path: str
    seat_workspace: str
    run_id: str
    predecessor_handle: str
    predecessor_pid: int
    session_id: str
    fin_timeout: float = 180.0
    quiet: float = 15.0
    execute: bool = False
    allow_child_jobs: bool = False
    new_request: bool = False  # send a new request even when a matching record exists
    resume_max_age: float = DEFAULT_RESUME_MAX_AGE_SECONDS  # seconds after the send


@dataclass(frozen=True)
class Fin:
    """The FIN as it was found, and which source decided."""

    marker: str
    cursor: object
    screen: Tuple[str, ...]
    found: Optional[transcript.TranscriptFin] = None  # None: the screen decided
    sent_at: float = 0.0  # when the request was sent; bounds the transcripts watched
    screen_at: Optional[float] = None  # clock of the read behind ``screen``; None: no read succeeded

    @property
    def source(self) -> str:
        return "screen" if self.found is None else "transcript " + os.path.basename(self.found.path)


@dataclass(frozen=True)
class ProcessInfo:
    tty: str
    command: str
    pane_key: str


@dataclass(frozen=True)
class ProcessRow:
    pid: int
    ppid: int
    command: str


@dataclass(frozen=True)
class BootDeps:
    """Every outside effect of ``boot``, so tests can stand in for the host."""

    orca: OrcaRunner
    process_info: Callable[[int], Optional[ProcessInfo]]
    process_table: Callable[[], Sequence[ProcessRow]]
    registry: Callable[[], Sequence[Mapping[str, object]]]
    emit: Callable[[Mapping[str, object]], None]
    environ: Mapping[str, str]
    clock: Callable[[], float] = time.monotonic
    sleep: Callable[[float], None] = time.sleep
    nonce: Callable[[], str] = lambda: secrets.token_hex(4)
    process_probe: Callable[[int], ProbeResult] = _default_process_probe
    tty_probe: Callable[[str], ProbeResult] = _default_tty_probe
    # Where a Claude predecessor's transcripts can be; empty means the screen only.
    projects: Sequence[str] = ()
    wall: Callable[[], float] = time.time
    # Where the per-predecessor lock and request record live. None: no lock and no record.
    record_dir: Optional[Path] = None
    # Why record_dir is None when the state directory is unusable; --execute stops on it.
    record_dir_error: str = ""


class BootStepError(SuccessionError):
    pass


class ByHandError(SuccessionError):
    """A step 7 stop whose ``by_hand`` text replaces the step's own by-hand text."""

    def __init__(self, reason: str, by_hand: str):
        super().__init__(reason)
        self.by_hand = by_hand


class QuietMissError(SuccessionError):
    """Step 6 reached its deadline; ``by_hand_note`` adds to the step's own by-hand text."""

    def __init__(self, reason: str, by_hand_note: str):
        super().__init__(reason)
        self.by_hand_note = by_hand_note


class NewSessionError(QuietMissError):
    """A transcript that is not the successor's own appeared after step 5 accepted a FIN."""


class DuplicatesFoundError(SuccessionError):
    """The seat was measured and holds an agent that is neither this one nor the predecessor."""


class ChildJobsError(ByHandError):
    """Closing would kill jobs the predecessor started; ``by_hand`` says what to do."""


def retirement_request(nonce: str) -> Tuple[str, str]:
    """Return (request text, marker). The marker is not verbatim in the text."""

    text = (
        "Retirement handshake (FIN) from your successor. Enter CLOSE_WAIT now: "
        "(1) no new dispatches; "
        "(2) no --ack on the peer mailbox; "
        "(3) send nothing further to orchestration; "
        "(4) commit uncommitted state, or report its path and content when you cannot; "
        "(5) list the live workers you own and every unfinished track by name; "
        "(6) stop your own monitors and background shells, restart outside your pane any job "
        "that must outlive it, and name each one in your flush, because closing your pane kills "
        "what is still running under it; "
        "(7) when flushed, end with one line made of the word {0}, a hyphen, and the "
        "code {1}, with nothing else on that line and nothing after it."
    ).format(MARKER_PREFIX, nonce)
    return text, "{0}-{1}".format(MARKER_PREFIX, nonce)


def boot(request: BootRequest, deps: BootDeps) -> None:
    """Run the seven steps. Raises ``BootStepError`` at the first that fails.

    ``--execute`` holds one lock per predecessor handle for the whole run, so a second boot at
    the same predecessor sends and closes nothing; see ``_predecessor_lock``.
    """

    with _predecessor_lock(request, deps):
        _boot_steps(request, deps)


def _boot_steps(request: BootRequest, deps: BootDeps) -> None:
    # nan and inf compare so that a window never ends or a time limit never comes.
    if not all(math.isfinite(v) and v > 0 for v in (
            request.quiet, request.fin_timeout, request.resume_max_age)):
        raise SuccessionError(
            "--quiet, --fin-timeout and {0} must be positive finite numbers".format(RESUME_MAX_AGE_FLAG))
    done: list[str] = []
    seat: list[str] = []  # the own handle, once step 1 measured it
    started = deps.clock()
    target: Optional[ProcessInfo] = None

    def step(number: int, name: str, code: int, action: Callable):
        began = deps.clock()
        try:
            value, measured = action()
        except (SuccessionError, OSError, ValueError) as exc:
            elapsed = deps.clock() - began
            _emit(deps, number, name, "FAILED", str(exc), elapsed)
            reads = target is not None and _reads_transcript(deps, target)
            by_hand = exc.by_hand if isinstance(exc, ByHandError) else None
            note = exc.by_hand_note if isinstance(exc, QuietMissError) else ""
            # A new session seen at the last gate is the same stop as at step 6.
            exit_code = EXIT_QUIET if isinstance(exc, NewSessionError) else code
            raise BootStepError(
                _failure_text(request, deps, number, name, str(exc), done, reads, by_hand, note, *seat),
                exit_code) from exc
        _emit(deps, number, name, "ok", measured, deps.clock() - began)
        return value

    own = step(1, "own-handle-and-seat", EXIT_SEAT, lambda: _measure_seat(request, deps))
    seat.append(own)
    step(2, "duplicates", EXIT_DUPLICATES, lambda: _check_duplicates(request, deps, own))
    step(3, "run", EXIT_RUN, lambda: _bind_run(request, deps, own, done))
    target = step(4, "predecessor", EXIT_PREDECESSOR, lambda: _measure_predecessor(request, deps))
    if not request.execute:
        _emit_plan(request, deps)
        _note_child_jobs(request, deps, target)
        return
    fin = step(
        5, "retirement-request", EXIT_CONSENT, lambda: _ask_to_retire(request, deps, done, target))
    quiet = step(6, "quiet-window", EXIT_QUIET, lambda: _wait_quiet(request, deps, fin))
    step(7, "close", EXIT_CLOSE, lambda: _close(request, deps, own, target, quiet, done, fin))
    _remove_record(request, deps)
    _emit(deps, 0, "boot", "ok", "predecessor closed", deps.clock() - started)


def _record_stem(handle: str) -> str:
    safe = re.sub(r"[^A-Za-z0-9_.-]", "_", handle)[:HANDLE_NAME_CHARS]
    digest = hashlib.sha256(handle.encode("utf-8", "surrogatepass")).hexdigest()[:HANDLE_HASH_CHARS]
    return "{0}-{1}".format(safe, digest)


def _lock_path(request: BootRequest, deps: BootDeps) -> Path:
    return deps.record_dir / (_record_stem(request.predecessor_handle) + LOCK_SUFFIX)


def _record_path(request: BootRequest, deps: BootDeps) -> Path:
    return deps.record_dir / (_record_stem(request.predecessor_handle) + RECORD_SUFFIX)


@contextmanager
def _predecessor_lock(request: BootRequest, deps: BootDeps) -> Iterator[None]:
    """A non-blocking ``flock`` on one file per predecessor handle, held for the whole run.

    ``flock``, not ``lockf``: two boots in one process (threads, as the BUG-29 repro runs them)
    hold different open file descriptions, which ``flock`` keeps apart and POSIX record locks do
    not. The lock file is never replaced or removed, so every boot locks the same inode; the
    request record is a sibling file that is replaced atomically. Without ``fcntl`` (the Windows
    runner) the record still works and the concurrency guard is absent: boot says so once.
    """

    if not request.execute:
        yield
        return
    if deps.record_dir is None:
        if deps.record_dir_error:
            raise BootStepError(
                "{0}; nothing was sent or closed".format(deps.record_dir_error), EXIT_LOCKED)
        yield
        return
    path = _lock_path(request, deps)
    try:
        created = not deps.record_dir.exists()
        deps.record_dir.mkdir(mode=RECORD_DIR_MODE, parents=True, exist_ok=True)
        _require_private_directory(deps.record_dir)
        if created:
            # the new entry should outlive a crash too
            _sync_directory(deps.record_dir.parent, deps, _PARENT_SYNC_OUTCOME)
    except OSError as exc:
        raise BootStepError(
            "cannot create or secure the record directory {0}: {1}; nothing was sent or "
            "closed".format(deps.record_dir, exc), EXIT_LOCKED) from exc
    try:
        fd = os.open(path, os.O_RDWR | os.O_CREAT | NO_FOLLOW, RECORD_FILE_MODE)
    except OSError as exc:
        raise BootStepError(
            "cannot open the lock file {0}: {1}; nothing was sent or closed".format(path, exc),
            EXIT_LOCKED) from exc
    try:
        if fcntl is None:
            deps.emit({EVENT_NOTE: "no file locking on this platform: two boots at the same "
                                   "predecessor are not kept apart, only the request record is kept"})
        else:
            _take_lock(request, fd, path)
        yield
    finally:
        os.close(fd)  # closing the descriptor releases the flock


def _require_private_directory(directory: Path) -> None:
    """The record directory is a real directory owned by this user and closed to group and others.

    ``mkdir`` applies its mode only to a directory it creates, so a directory left by an earlier
    version or made by someone else is checked here: another owner is refused, loose bits are
    tightened. Windows has no such bits, and the checks that need them are skipped there.
    """

    status = directory.lstat()  # a symlink is not followed
    if not stat.S_ISDIR(status.st_mode):
        raise OSError(errno.ENOTDIR, "it is not a directory (a symlink is not followed)")
    if os.name == "nt":
        return
    if status.st_uid != os.geteuid():
        raise OSError(errno.EPERM, "it is owned by another user")
    if status.st_mode & PRIVATE_DIR_FORBIDDEN_BITS:
        directory.chmod(RECORD_DIR_MODE)


def _take_lock(request: BootRequest, fd: int, path: Path) -> None:
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError as exc:
        raise BootStepError(
            "another boot holds the lock file {0} for predecessor {1}; this boot sent and "
            "closed nothing. If that boot closes the predecessor, nothing is left to do; if it "
            "stops, rerun boot --execute, which resumes the request it recorded {2}".format(
                path, request.predecessor_handle, _WHILE_YOUNG),
            EXIT_LOCKED) from exc
    except OSError as exc:
        raise BootStepError(
            "cannot lock the file {0}: {1}; nothing was sent or closed".format(path, exc),
            EXIT_LOCKED) from exc


def _record_problem(record: object) -> str:
    """Why a parsed record cannot be trusted, or "" when every field has its type."""

    if not isinstance(record, Mapping):
        return "it is not a JSON object"
    wrong = [
        name for name, ok in (
            ("marker", _is_marker(record.get("marker"))),
            ("sent_at", _is_finite_number(record.get("sent_at"))),
            ("handle", isinstance(record.get("handle"), str)),
            ("pid", isinstance(record.get("pid"), int) and not isinstance(record.get("pid"), bool)),
            ("cursor", "cursor" in record),  # an explicit null is what the writer stores
        ) if not ok]
    return "field {0} is missing or has the wrong type".format(", ".join(wrong)) if wrong else ""


def _is_marker(value: object) -> bool:
    """A marker boot could have generated: only such a line is trusted as the FIN."""

    return isinstance(value, str) and re.fullmatch(MARKER_PREFIX + r"-[0-9A-Za-z]+", value) is not None


def _is_finite_number(value: object) -> bool:
    if not isinstance(value, (int, float)) or isinstance(value, bool):
        return False
    try:
        return math.isfinite(value)
    except OverflowError:  # an int too large for a float
        return False


def _read_record(request: BootRequest, deps: BootDeps) -> Tuple[Optional[Mapping[str, object]], str]:
    """(record, "") for a usable record, (None, "") for none, (None, problem) for one that cannot
    be read or parsed or has a missing or wrongly typed field. Reads only."""

    if deps.record_dir is None:
        return None, ""
    try:
        text = _record_path(request, deps).read_text(encoding="utf-8")
    except FileNotFoundError:
        return None, ""
    except (OSError, ValueError) as exc:  # ValueError: UnicodeDecodeError, bytes that are not UTF-8
        return None, "cannot read it: {0}".format(exc)
    try:
        record = json.loads(text)
    except (ValueError, RecursionError) as exc:  # RecursionError: JSON nested deeper than the parser
        return None, "it is not valid JSON: {0}".format(exc)
    problem = _record_problem(record)
    return (None, problem) if problem else (record, "")


def _load_record(request: BootRequest, deps: BootDeps) -> Optional[Mapping[str, object]]:
    record, problem = _read_record(request, deps)
    if not problem:
        return record
    path = _record_path(request, deps)
    if request.new_request:
        deps.emit({EVENT_NOTE: "{0}: replacing the unreadable request record {1} ({2})".format(
            NEW_REQUEST_FLAG, path, problem)})
        return None
    raise ByHandError(
        "the request record {0} is unreadable ({1}), so boot cannot tell whether a request is "
        "outstanding; rerun with {2} to replace it".format(path, problem, NEW_REQUEST_FLAG),
        _RECORD_NOT_TRUSTED.format(
            handle=request.predecessor_handle, pid=request.predecessor_pid,
            recheck=_RECHECK_SLOT))


def _write_record(request: BootRequest, deps: BootDeps, record: Mapping[str, object]) -> None:
    if deps.record_dir is None:
        return
    path = _record_path(request, deps)
    temporary = None
    try:
        # A temporary file of its own per call, so two writers never share one (no fcntl).
        handle, temporary = tempfile.mkstemp(dir=deps.record_dir, prefix=path.stem + ".", suffix=TEMP_SUFFIX)
        with os.fdopen(handle, "w", encoding="utf-8") as stream:
            stream.write(json.dumps(record, sort_keys=True))
            stream.flush()
            os.fsync(stream.fileno())  # the marker must outlive a crash that follows the send
        os.replace(temporary, path)
        temporary = None
        _sync_directory(deps.record_dir, deps, _RECORD_SYNC_OUTCOME)
    except OSError as exc:
        raise SuccessionError(
            "cannot write the request record {0}: {1}; nothing was sent".format(path, exc)) from exc
    finally:
        if temporary is not None:
            try:
                os.unlink(temporary)
            except OSError:
                pass


_RECORD_SYNC_OUTCOME = "the request record is written but may not survive a crash"
_PARENT_SYNC_OUTCOME = "the new record directory may not survive a crash"


def _sync_directory(directory: Path, deps: BootDeps, outcome: str) -> None:
    """Make a rename or a new directory entry durable, as far as the platform and file system allow.

    Best effort, with a note on a failed sync and never a stop: this runs after the record was
    renamed into place, and a stop then would leave a record for a request that was never sent
    (a rerun would resume it and wait for a marker nobody got, and ``--new-request`` would
    fail at the same sync). Some file systems refuse ``fsync`` on a directory (EINVAL, ENOTSUP,
    EOPNOTSUPP); another error, such as EIO, is no safer to stop on once the rename happened.
    The record file itself is synced before the rename, and that failure does stop boot.
    A platform that cannot open a directory (Windows) skips the sync silently.
    """

    try:
        descriptor = os.open(directory, os.O_RDONLY)
    except OSError:
        return
    try:
        os.fsync(descriptor)
    except OSError as exc:
        deps.emit({EVENT_NOTE: "directory sync skipped for {0}: {1}; {2}".format(
            directory, exc, outcome)})
    finally:
        os.close(descriptor)


def _remove_record(request: BootRequest, deps: BootDeps) -> None:
    """Called after step 7 measured the close; a failed run never gets here."""

    if deps.record_dir is None:
        return
    try:
        _record_path(request, deps).unlink()
    except FileNotFoundError:
        pass
    except OSError as exc:
        deps.emit({EVENT_NOTE: "request record not removed: {0}".format(exc)})


def _emit(deps: BootDeps, number: int, name: str, status: str, measured: str, elapsed: float) -> None:
    deps.emit(
        {"step": number, "name": name, "status": status, "measured": measured,
         "seconds": round(elapsed, 1)}
    )


def _plan_request(request: BootRequest, deps: BootDeps) -> str:
    """What step 5 would do. A dry run only reads the record: no lock, no write."""

    handle = request.predecessor_handle
    text, _marker = retirement_request("<code>")
    would_send = "would send to {0}: {1}".format(handle, text)
    if deps.record_dir is None and deps.record_dir_error:
        deps.emit({EVENT_NOTE: "request record not read: " + deps.record_dir_error})
    record, problem = _read_record(request, deps)
    if problem:
        return ("the request record {0} is unreadable ({1}): --execute stops at step 5 unless "
                "{2} is given, which replaces it and sends a new request".format(
                    _record_path(request, deps), problem, NEW_REQUEST_FLAG))
    if record is None:
        return would_send
    held = "marker {0}, recorded as sent (or tried to send) at {1}".format(
        record["marker"], _sent_text(float(record["sent_at"]), deps.wall()))
    if record["handle"] != handle or record["pid"] != request.predecessor_pid:
        return "a stale request record exists (handle {0}, pid {1}), so it {2}".format(
            record["handle"], record["pid"], would_send)
    if request.new_request:
        return "with {0} it would replace the outstanding request ({1}) and {2}".format(
            NEW_REQUEST_FLAG, held, would_send)
    too_old = _age_problem(request, deps, record)
    if too_old:
        return "--execute would stop at step 5: " + too_old
    return "would resume the outstanding request ({0}) and send nothing".format(held)


def _emit_plan(request: BootRequest, deps: BootDeps) -> None:
    plan = (
        (3, "run", "would run run-use --id " + request.run_id + " and read run-current back"),
        (5, "retirement-request", _plan_request(request, deps)),
        (6, "quiet-window", "would require the marker as the last answer line (screen, or a "
                            "Claude predecessor's transcript) and {0:g}s without a change in the "
                            "watched transcripts or in the pane's lastOutputAt, and, when "
                            "lastOutputAt is null or the FIN is on the screen, without a "
                            "change in the raw screen".format(request.quiet)),
        (7, "close", "would stop if pid {1} has child jobs (unless {2}), else "
                     "close {0} and measure pane, pid {1}, tty".format(
            request.predecessor_handle, request.predecessor_pid, ALLOW_CHILD_JOBS_FLAG)),
    )
    for number, name, measured in plan:
        _emit(deps, number, name, "dry-run", measured, 0.0)


def _failure_text(
    request: BootRequest, deps: BootDeps, number: int, name: str, reason: str,
    done: Sequence[str], reads_transcript: bool, by_hand_text: Optional[str] = None,
    by_hand_note: str = "", own: Optional[str] = None,
) -> str:
    hint = (
        "; a scrolled screen can hide the FIN, so also read the predecessor's transcript (the "
        "*{0} files changed after the request, directories searched: {1})".format(
            transcript.JSONL_SUFFIX, transcript.searched_dirs(request.seat_path, deps.projects))
        if reads_transcript
        else "; this predecessor is not a Claude Code session, judge its FIN from the screen only"
    )
    by_hand = by_hand_text or BY_HAND[number].format(
        handle=request.predecessor_handle, pid=request.predecessor_pid, run=request.run_id,
        quiet=request.quiet, hint=hint, recheck=_RECHECK_SLOT)
    if own:  # before the check command is inserted, so a measured handle is never rewritten
        by_hand = by_hand.replace(OWN_PLACEHOLDER, shlex.quote(own))
    by_hand = by_hand.replace(_RECHECK_SLOT, _duplicate_check_command(request, own or OWN_PLACEHOLDER))
    if by_hand_note:
        by_hand += ". " + by_hand_note
    return "boot stopped at step {0} ({1}): {2}\ndone so far: {3}\nby hand: {4}".format(
        number, name, reason, "; ".join(done) or "nothing changed", by_hand
    )


def _orca_result(deps: BootDeps, *args: str) -> Mapping[str, object]:
    code, stdout, stderr = deps.orca(("orca",) + args + ("--json",))
    label = "orca " + " ".join(args[:2])
    if code != 0:
        raise SuccessionError("{0} failed: {1}".format(label, stderr.strip() or stdout.strip()))
    payload = json.loads(stdout)
    if not isinstance(payload, Mapping) or payload.get("ok") is not True:
        raise SuccessionError(label + " did not answer ok")
    result = payload.get("result")
    return result if isinstance(result, Mapping) else {}


def _rows(deps: BootDeps) -> Tuple[Mapping[str, object], ...]:
    code, stdout, stderr = deps.orca(("orca", "terminal", "list", "--json"))
    if code != 0:
        raise SuccessionError("orca terminal list failed: " + (stderr.strip() or stdout.strip()))
    return _terminal_items(stdout)


def _row(rows: Sequence[Mapping[str, object]], handle: str) -> Mapping[str, object]:
    matches = [row for row in rows if row.get("handle") == handle]
    if len(matches) != 1:
        raise SuccessionError("handle {0} is listed {1} times".format(handle, len(matches)))
    return matches[0]


def _pane_key(row: Mapping[str, object]) -> str:
    if not row.get("tabId") or not row.get("leafId"):
        return ""
    return "{0}:{1}".format(row["tabId"], row["leafId"])


def _measure_seat(request: BootRequest, deps: BootDeps):
    pane_key = deps.environ.get("ORCA_PANE_KEY", "")
    workspace = deps.environ.get("ORCA_WORKSPACE_ID", "")
    if not pane_key or not workspace:
        raise SuccessionError("ORCA_PANE_KEY or ORCA_WORKSPACE_ID is unset")
    if not _worktrees_match(workspace, request.seat_workspace):
        raise SuccessionError(
            "this session is in {0}, not {1}".format(workspace, request.seat_workspace))
    mine = [row for row in _rows(deps) if _pane_key(row) == pane_key]
    if len(mine) != 1:
        raise SuccessionError("{0} listed terminals carry this pane key".format(len(mine)))
    if not mine[0].get("handle") or not mine[0].get("connected"):
        raise SuccessionError("own terminal row has no handle or is not connected")
    if not _worktrees_match(str(mine[0].get("worktreeId") or ""), request.seat_workspace):
        raise SuccessionError("own terminal is listed outside " + request.seat_workspace)
    _require_sole_owner(request, deps)
    handle = str(mine[0]["handle"])
    return handle, "handle={0}, sole owner of {1} is {2}".format(
        handle, request.seat_path, request.seat_workspace)


def _require_sole_owner(request: BootRequest, deps: BootDeps) -> None:
    owners = [
        "folder:" + str(entry.get("id"))
        for entry in deps.registry()
        if not entry.get("isArchived")
        and _paths_match(str(entry.get("folderPath") or ""), request.seat_path)
    ]
    wanted = request.seat_workspace.removeprefix("id:")
    if owners != [wanted]:
        raise SuccessionError(
            "seat path {0} is owned by {1}, expected only {2}".format(
                request.seat_path, owners or "no live workspace", wanted))


def _check_duplicates(request: BootRequest, deps: BootDeps, own: str):
    result = detect_duplicate_instances(
        request.session_id, own, deps.orca, expect_predecessor=request.predecessor_handle)
    if result.duplicates:
        found = ", ".join(
            "{0} ({1})".format(match.session.handle, match.reason) for match in result.duplicates)
        raise DuplicatesFoundError("unexpected duplicates: " + found)
    if result.expected_predecessor is None:
        raise SuccessionError("predecessor {0} is not listed".format(request.predecessor_handle))
    return None, "duplicates=0, expected_predecessor=" + request.predecessor_handle


def _current_run(deps: BootDeps, own: str) -> str:
    result = _orca_result(deps, "orchestration", "run-current", "--from", own)
    run = result.get("run")
    if isinstance(run, Mapping) and run.get("id"):
        return str(run["id"])
    return str(result.get("runId") or "")


def _bind_run(request: BootRequest, deps: BootDeps, own: str, done: list):
    if not request.execute:
        return None, "run-current={0} (not rebound)".format(_current_run(deps, own) or "none")
    done.append("called run-use to bind this terminal to Run " + request.run_id)
    _orca_result(deps, "orchestration", "run-use", "--id", request.run_id, "--from", own)
    current = _current_run(deps, own)
    if current != request.run_id:
        raise SuccessionError(
            "run-current answers {0}, expected {1}".format(current or "none", request.run_id))
    return None, "run-current=" + current


def _measure_predecessor(request: BootRequest, deps: BootDeps):
    handle = request.predecessor_handle
    row = _row(_rows(deps), handle)
    if not row.get("connected"):
        raise SuccessionError("predecessor terminal is not connected")
    if not _worktrees_match(str(row.get("worktreeId") or ""), request.seat_workspace):
        raise SuccessionError("predecessor is outside " + request.seat_workspace)
    pid = request.predecessor_pid
    info = deps.process_info(pid)
    if info is None:
        raise SuccessionError("pid {0} is not alive".format(pid))
    if os.path.basename(info.command) not in AGENT_COMMANDS:
        raise SuccessionError("pid {0} is {1!r}, not an agent".format(pid, info.command))
    if not info.pane_key or info.pane_key != _pane_key(row):
        raise SuccessionError("pid {0} does not belong to the pane of {1}".format(pid, handle))
    if not info.tty or info.tty.startswith("?"):
        raise SuccessionError("pid {0} has no tty".format(pid))
    return info, "handle={0}, pid={1} ({2}), tty={3}".format(
        handle, pid, os.path.basename(info.command), info.tty)


def _read(deps: BootDeps, handle: str, *extra: str) -> Mapping[str, object]:
    terminal = _orca_result(deps, "terminal", "read", "--terminal", handle, *extra).get("terminal")
    if not isinstance(terminal, Mapping) or not isinstance(terminal.get("tail"), list):
        raise SuccessionError("terminal read returned no pane lines")
    return terminal


def _screen(deps: BootDeps, handle: str) -> Tuple[str, ...]:
    terminal = _read(deps, handle, "--screen")
    # "screen-unavailable" returns accumulated output, where an old marker can sit last.
    if terminal.get("source") != "screen":
        raise SuccessionError("terminal read could not render the screen")
    return tuple(str(line) for line in terminal["tail"])


def _output_since(deps: BootDeps, handle: str, cursor: object) -> str:
    """Everything the pane emitted after ``cursor``, or "" when it has no cursor."""

    lines: list[str] = []
    for _page in range(MAX_READ_PAGES):
        if cursor is None:
            break
        terminal = _read(deps, handle, "--cursor", str(cursor), "--limit", str(READ_LIMIT))
        lines.extend(str(line) for line in terminal["tail"])
        following = terminal.get("nextCursor")
        if not terminal.get("limited") or following in (None, cursor, terminal.get("latestCursor")):
            break
        cursor = following
    return "\n".join(lines)


def _is_bare_rule(line: str) -> bool:
    text = line.strip()
    return bool(text) and set(text) == {RULE_GLYPH}


def _is_rule(line: str) -> bool:
    """A bare rule, or one that carries a title and ends in a rule glyph."""

    text = line.strip()
    return bool(text) and (_is_bare_rule(text) or text.endswith(RULE_GLYPH))


def _composer_start(lines: Sequence[str]) -> Optional[int]:
    """Index of the prompt line of the composer box that closes the frame, else None.

    The box is a rule (bare, or titled and ending in a rule glyph), the prompt line, its
    wrapped lines (indented), then a bare rule, and nothing after that but at most
    ``MAX_STATUS_LINES`` status lines. Any other frame has no composer, so an answer line
    that happens to end in a rule glyph is never taken for one.
    """

    bottom = None
    for index in range(len(lines) - 1, max(len(lines) - 2 - MAX_STATUS_LINES, -1), -1):
        if _is_bare_rule(lines[index]):
            bottom = index
            break
        if lines[index].startswith(PROMPT_GLYPH) or _is_rule(lines[index]):
            return None
    if bottom is None:
        return None
    prompt = bottom - 1
    while prompt >= 0 and not lines[prompt].startswith(PROMPT_GLYPH):
        if lines[prompt] and not lines[prompt].startswith(" "):
            return None
        prompt -= 1
    if prompt < 1 or not _is_rule(lines[prompt - 1]):
        return None
    return prompt


def composer_text(lines: Sequence[str]) -> str:
    """What is typed after the prompt glyph, wrapped lines joined, up to the bottom rule."""

    start = _composer_start(lines)
    if start is None:
        return ""
    parts = [lines[start][1:].strip()]
    for line in lines[start + 1:]:
        if _is_rule(line):
            break
        parts.append(line.strip())
    return " ".join(part for part in parts if part)


def _marker_is_last(lines: Sequence[str], marker: str) -> bool:
    """True when the marker is the last answer line on the screen.

    Only blank lines, a finished-turn summary and the composer box (a rule line,
    the prompt, and what is under it) may follow. Anything else counts as more
    answer, so a pane drawn in another way is never closed.
    """

    composer = _composer_start(lines)
    end = len(lines) if composer is None else composer - 1
    for line in reversed(lines[:end]):
        if line.strip() and not _TURN_SUMMARY.match(line.strip()):
            return _PANE_GLYPHS.sub("", line).rstrip() == marker
    return False


def _emit_answer(
    deps: BootDeps, handle: str, cursor: object, screen: Sequence[str],
    found: Optional[transcript.TranscriptFin] = None,
    screen_age: Optional[float] = 0.0,
) -> None:
    """Print the answer. Best-effort: a failed read prints a note and an empty answer, and
    never changes whether the FIN was found, the exit code, or whether the close happens.

    ``screen_age`` is the seconds since ``screen`` was read: 0.0 for a frame read now, None
    when no screen was read at all."""

    answer = found.answer if found else ""
    stream_failed = False
    if not found:
        try:
            answer = _output_since(deps, handle, cursor)
        except _READ_FAILURES as exc:
            stream_failed = True
            deps.emit({EVENT_NOTE: "answer not printed: " + str(exc)})
    deps.emit({
        "answer": answer,
        "screen": "\n".join(screen),
        "screen_age": screen_age,
        "stream_failed": stream_failed,
        EVENT_FROM_TRANSCRIPT: found is not None,
    })


def _screen_age(deps: BootDeps, read_at: Optional[float], current: bool) -> Optional[float]:
    """Seconds since the screen was read: 0.0 when it is the latest read, None when none succeeded."""

    if read_at is None:
        return None
    return 0.0 if current else max(deps.clock() - read_at, 0.0)


def _reads_transcript(deps: BootDeps, target: ProcessInfo) -> bool:
    """Only a Claude Code predecessor writes the JSONL transcript this reads."""

    return os.path.basename(target.command) == "claude" and bool(deps.projects)


SUPERSEDED_TEXT = (
    "; the transcript {older} ends in the marker, but the newer transcript {newer} does not, so "
    "the predecessor pane may have started a new session after its FIN and is not safe to close "
    "on that FIN. ")
# Said only when no candidate is named by the configured --session-id: the newer file may be the
# successor's own transcript, and --session-id was wrong.
_SUPERSEDED_ADVICE = (
    "If {newer_name} is this session's own transcript, rerun boot --execute with "
    "--session-id {stem}, which is its file name without " + transcript.JSONL_SUFFIX + "; that rerun "
    "resumes this request only within " + RESUME_MAX_AGE_FLAG + " (after that it stops at the "
    "old-record text and names " + NEW_REQUEST_FLAG + "). "
    "Otherwise a rerun stops here again while that file stays the newest")
# A transcript named by the configured --session-id exists, so the newer file is not this session's.
_SUPERSEDED_NOT_OWN = (
    "{newer_name} is not this session's own transcript (a transcript named by --session-id "
    "{session} was found), so check the pane and retire it by hand; a rerun stops here again "
    "while that file stays the newest")
# The by-hand text for this stop: a rerun helps only in the --session-id case said above.
_SUPERSEDED_BY_HAND = (
    _MAILBOX + " Read the pane with `" + _READ_PANE + "`. Rerun boot --execute only in the "
    "--session-id case above; otherwise " + _RETIRE_AFTER_RECHECK)
_SUPERSEDED_BY_HAND_NOT_OWN = (
    _MAILBOX + " Read the pane with `" + _READ_PANE + "`. Check the pane, then "
    + _RETIRE_AFTER_RECHECK)


def _superseded(
    request: BootRequest, deps: BootDeps, sent_at: float, marker: str
) -> Optional[Tuple[str, str]]:
    try:
        return transcript.superseded_fin(
            deps.projects, request.seat_path, marker, sent_at, request.session_id)
    except OSError:
        return None


def _superseded_text(found: Tuple[str, str], own_found: bool, session_id: str) -> str:
    newer_name = os.path.basename(found[1])
    head = SUPERSEDED_TEXT.format(older=found[0], newer=found[1])
    if own_found:
        return head + _SUPERSEDED_NOT_OWN.format(newer_name=newer_name, session=session_id)
    return head + _SUPERSEDED_ADVICE.format(
        newer_name=newer_name, stem=newer_name[:-len(transcript.JSONL_SUFFIX)])


def _no_answer_text(request: BootRequest, deps: BootDeps, target: ProcessInfo, marker: str) -> str:
    head = "no answer ending in the line {0} within {1:g}s".format(marker, request.fin_timeout)
    if not _reads_transcript(deps, target):
        return "{0} (screen only: {1})".format(
            head, NO_TRANSCRIPT_TEXT.format(os.path.basename(target.command)))
    return "{0} (screen, or a transcript changed since the request; searched: {1})".format(
        head, transcript.searched_dirs(request.seat_path, deps.projects))


def _outstanding_request(request: BootRequest, deps: BootDeps) -> Optional[Mapping[str, object]]:
    """The record to resume, or None to send a new request (a stale or overridden record is said so)."""

    record = _load_record(request, deps)
    if record is None:
        return None
    if record["handle"] != request.predecessor_handle or record["pid"] != request.predecessor_pid:
        deps.emit({EVENT_NOTE: "replaced a stale request record: it was for handle {0}, pid {1}; "
                               "this boot measured handle {2}, pid {3}".format(
            record["handle"], record["pid"], request.predecessor_handle, request.predecessor_pid)})
        return None
    if request.new_request:
        deps.emit({EVENT_NOTE: "{0}: replacing the outstanding request, marker {1}".format(
            NEW_REQUEST_FLAG, record["marker"])})
        return None
    too_old = _age_problem(request, deps, record)
    if too_old:
        raise ByHandError(too_old, _REQUEST_TOO_OLD.format(
            run=request.run_id, handle=request.predecessor_handle, pid=request.predecessor_pid,
            recheck=_RECHECK_SLOT))
    return record


def _sent_text(sent_at: float, now: float) -> str:
    """A send time for a person: local ISO time and the age in seconds."""

    try:
        when = datetime.fromtimestamp(sent_at).astimezone().isoformat(timespec="seconds")
    except (OverflowError, OSError, ValueError):
        when = "an unprintable time"
    age = now - sent_at
    return "{0} ({1})".format(
        when, "{0:.0f}s ago".format(age) if age >= 0 else "in {0:.0f}s".format(-age))


def _age_problem(request: BootRequest, deps: BootDeps, record: Mapping[str, object]) -> str:
    """Why a matching record must not be resumed, or "". The record only says a request was
    sent; the FIN it waits for may belong to an earlier session of the pane if too much time
    passed (/clear or /resume start a new transcript with the same pid)."""

    now = deps.wall()
    age = now - float(record["sent_at"])
    if -CLOCK_SLACK_SECONDS <= age <= request.resume_max_age:
        return ""
    why = ("is dated in the future" if age < 0
           else "is older than {0} {1:g}s".format(RESUME_MAX_AGE_FLAG, request.resume_max_age))
    return ("the request recorded as sent (or tried to send) at {0}, marker {1}, {2}; its FIN "
            "may belong to an earlier session of the predecessor, so boot waits for nothing. "
            "Rerun with {3} to send a new request".format(
                _sent_text(float(record["sent_at"]), now), record["marker"], why, NEW_REQUEST_FLAG))


def _before_send_text(request: BootRequest, deps: BootDeps) -> str:
    """The by-hand text for a failure before the send: says what a plain rerun will do now."""

    if deps.record_dir is None or not _record_path(request, deps).exists():
        return _BEFORE_SEND
    record, problem = _read_record(request, deps)
    if problem or record is None:
        return _BEFORE_SEND_UNREADABLE_RECORD
    matches = (record["handle"] == request.predecessor_handle
               and record["pid"] == request.predecessor_pid)
    if not matches:
        return _BEFORE_SEND  # a record for another handle or pid is replaced anyway
    return _BEFORE_SEND_AGED_RECORD if _age_problem(request, deps, record) else _BEFORE_SEND_OLD_RECORD


def _ask_to_retire(request: BootRequest, deps: BootDeps, done: list, target: ProcessInfo):
    handle = request.predecessor_handle
    record = _outstanding_request(request, deps)
    if record is not None:
        marker, sent_at, cursor = str(record["marker"]), float(record["sent_at"]), record.get("cursor")
        done.append("sent no request this run: waits for the CLOSE_WAIT request recorded as sent "
                    "(or tried to send) to {0}, marker {1}".format(handle, marker))
        deps.emit({EVENT_NOTE: "no request was sent this run: waiting for the request recorded as "
                               "sent (or tried to send) at {0}, marker {1}; {2} sends a new "
                               "one".format(_sent_text(sent_at, deps.wall()), marker, NEW_REQUEST_FLAG)})
    else:
        text, marker = retirement_request(deps.nonce())
        try:
            cursor = _read(deps, handle).get("latestCursor")
            sent_at = deps.wall()
            # Recorded before the call: a failed send may still have reached the pane.
            _write_record(request, deps, {
                "marker": marker, "sent_at": sent_at, "cursor": cursor, "handle": handle,
                "pid": request.predecessor_pid})
        except _READ_FAILURES as exc:
            raise ByHandError(
                str(exc), _before_send_text(request, deps).format(handle=handle)) from exc
        done.append("sent (or tried to send) the CLOSE_WAIT request to {0}, marker {1}".format(
            handle, marker))
        _orca_result(deps, "terminal", "send", "--terminal", handle, "--text", text, "--enter")
    deadline = deps.clock() + request.fin_timeout
    reads = _reads_transcript(deps, target)

    def decide(frame: Optional[Tuple[str, ...]], shown: Tuple[str, ...]) -> Optional[Fin]:
        if frame is not None and _marker_is_last(frame, marker):
            return Fin(marker, cursor, frame)
        found = (
            transcript.find_fin(
                deps.projects, request.seat_path, marker, sent_at, request.session_id)
            if reads else None)
        return Fin(marker, cursor, shown, found, sent_at, shown_at) if found else None

    shown: Tuple[str, ...] = ()  # the last screen that was read successfully
    shown_at: Optional[float] = None
    while True:
        # A failed read only means the FIN is not on the screen at this poll.
        try:
            frame: Optional[Tuple[str, ...]] = _screen(deps, handle)
            shown, failure, shown_at = frame, None, deps.clock()
        except _READ_FAILURES as exc:
            frame, failure = None, exc
        fin = decide(frame, shown)
        if fin is not None or deps.clock() >= deadline:
            break
        deps.sleep(POLL_SECONDS)
    _emit_answer(
        deps, handle, cursor, shown, fin.found if fin else None,
        _screen_age(deps, shown_at, current=failure is None))
    if fin is None:
        text = _no_answer_text(request, deps, target, marker)
        if failure is not None:
            text = "{0}; the last screen read failed: {1}".format(text, failure)
        newer = _superseded(request, deps, sent_at, marker) if reads else None
        if newer is None:
            raise SuccessionError(text)
        # Age bound 0.0: the own transcript counts however long ago it last changed.
        own_found = transcript.names_candidate(
            deps.projects, request.seat_path, 0.0, request.session_id)
        by_hand = _SUPERSEDED_BY_HAND_NOT_OWN if own_found else _SUPERSEDED_BY_HAND
        raise ByHandError(
            text + _superseded_text(newer, own_found, request.session_id),
            by_hand.format(run=request.run_id, handle=handle, pid=request.predecessor_pid,
                           recheck=_RECHECK_SLOT))
    source = fin.source if reads else "screen; " + NO_TRANSCRIPT_TEXT.format(
        os.path.basename(target.command))
    return fin, "marker {0} seen ({1})".format(marker, source)


def _pane_state(
    deps: BootDeps, handle: str, judge_screen: bool = True
) -> Tuple[Tuple[str, ...], tuple]:
    """(screen, pane part of the quiet measure) for one measurement.

    A non-null lastOutputAt is the pane part, and the screen is read only when
    ``judge_screen``. A null one is a value too, and the raw screen text, exactly as read,
    stands in for it. A failed or empty screen read (no line holds any text) then carries a
    fresh object, which is unequal to every other measurement. A line of spaces is text and
    is compared as read.
    """

    last_output = _row(_rows(deps), handle).get("lastOutputAt")
    if last_output is not None:
        frame = _screen(deps, handle) if judge_screen else ()
        return frame, (MODE_VALUE, last_output)
    try:
        frame = _screen(deps, handle)
    except _READ_FAILURES as exc:
        return (), (MODE_SCREEN, _Unreadable(str(exc)))
    if not any(frame):
        return frame, (MODE_SCREEN, _Unreadable("the screen read was empty"))
    return frame, (MODE_SCREEN, frame)


class _Unreadable:
    """The pane part of a failed or empty screen read. It compares by identity, so it equals
    no other measurement, and it keeps the reason for the deadline report."""

    def __init__(self, reason: str) -> None:
        self.reason = reason

    def __str__(self) -> str:
        return self.reason


def _decided_by(pane: tuple) -> str:
    """Which mode decided a quiet measurement, for the boot output."""

    if pane[0] == MODE_VALUE:
        return MODE_LABEL.format(MODE_VALUE)
    if not isinstance(pane[1], tuple):
        return MODE_SCREEN_LABEL + " (read failed or empty)"
    return MODE_SCREEN_LABEL + " sha256:" + hashlib.sha256(
        "\n".join(pane[1]).encode("utf-8", "surrogatepass")).hexdigest()[:HASH_CHARS]


def _measurer(request: BootRequest, deps: BootDeps, fin: Fin) -> Callable[[], tuple]:
    """What must stay unchanged: the screen, or the watched transcripts' sizes and mtimes.

    Either way the second part is the pane part: lastOutputAt, or the raw screen when it is null.
    """

    handle = request.predecessor_handle

    if fin.found is None:
        return lambda: _pane_state(deps, handle)
    considered = fin.found.considered

    def measure() -> tuple:
        stamps = transcript.quiet_stamps(considered, fin.sent_at, request.session_id)
        return stamps, _pane_state(deps, handle, judge_screen=False)[1]

    return measure


NEW_SESSION_NOTE = (
    "the predecessor pane may have started a new session after its FIN, so boot closed nothing "
    "and treats the by-hand close above as yours to decide after you read the pane")


def _check_new_session(
    request: BootRequest, deps: BootDeps, fin: Fin, before_close: bool = False
) -> None:
    """Stop when a transcript that is not the successor's own appeared after step 5 accepted the FIN.

    ``before_close`` is the last gate, where the reason also says the close call was not made.
    """

    if fin.found is None:
        return
    newer = transcript.new_session(
        deps.projects, request.seat_path, fin.sent_at, request.session_id, fin.found)
    if newer is not None:
        reason = (
            "the transcript {0} appeared after the FIN was accepted from {1} and is newer, and it "
            "is not the successor's own (--session-id {2!r})".format(
                newer, fin.found.path, request.session_id))
        raise NewSessionError(
            NOT_MADE_FORMAT.format(reason) if before_close else reason, NEW_SESSION_NOTE)


def _report_composer(deps: BootDeps, handle: str, screen: Optional[Sequence[str]]) -> None:
    """Print unsent composer text. It never blocks or delays the close."""

    try:
        frame = screen if screen is not None else _screen(deps, handle)
    except _READ_FAILURES:
        return
    text = composer_text(frame)
    if text:
        deps.emit({EVENT_NOTE: "predecessor composer holds unsent text: " + text})


RETIRE_BY_HAND_NOTE = (
    "boot excuses nothing and has closed nothing; it treats none of these facts as a reason "
    "to close. If you close by hand with the retire command above, do it after you have "
    "checked these facts and read the pane yourself"
)


MIB = 1024 * 1024
NS_PER_SECOND = 1e9
NOT_MEASURED = "re-print facts not measured: "
WATCHED_NOT_MEASURED = "watched files not measured: "
FACTS_NOT_MEASURED = "facts at the deadline not measured: "
LANDED = "a write landed during the measurement"
PANE_UNKNOWN = "unknown (a pane measurement failed or was empty)"


def _pane_unreadable(pane: tuple) -> bool:
    """True for the pane part of a failed or empty screen read, which equals nothing."""

    return pane[0] == MODE_SCREEN and not isinstance(pane[1], tuple)


class _PaneWatch:
    """What the deadline report says about the pane. No quiet-window rule reads it."""

    def __init__(self) -> None:
        self.readable = self.changed_at = self.unreadable_at = None

    def see(self, pane: tuple, now: float) -> None:
        if _pane_unreadable(pane):
            self.unreadable_at = now
            return
        if self.readable is not None and pane != self.readable:
            self.changed_at = now
        self.readable = pane

    def failed(self, now: float) -> None:
        """A measurement that raised is an unreadable pane at ``now``."""

        self.unreadable_at = now

    def changed(self, now: float, quiet: float) -> str:
        """yes when a change was measured in the last ``quiet`` seconds, else unknown when a read
        failed in them, else no. A change that was measured stays a fact after a later failed read."""

        if self.changed_at is not None and now - self.changed_at <= quiet:
            return "yes"
        if self.unreadable_at is not None and now - self.unreadable_at <= quiet:
            return PANE_UNKNOWN
        return "no"


def _read_transcript_facts(fin: Fin):
    """The re-print facts read from the FIN transcript, or the not-measured text."""

    try:
        facts = transcript.reprint_facts(fin.found.path, fin.marker)
    except (OSError, ValueError) as exc:
        return NOT_MEASURED + str(exc)
    return facts if facts is not None else NOT_MEASURED + "no record in the transcript tail ends in the marker"


def _read_watched_stamps(request: BootRequest, fin: Fin):
    """The stamps of every file step 6 watches, or the not-measured text."""

    try:
        return transcript.quiet_stamps(fin.found.considered, fin.sent_at, request.session_id)
    except (OSError, ValueError) as exc:
        return WATCHED_NOT_MEASURED + str(exc)


def _since(wall: float, then: float, what: str) -> str:
    """``wall - then`` as seconds, never negative: a stamp after the clock reading means a write
    landed between that reading and the file read, and is said so."""

    gap = wall - then
    if gap >= 0:
        return "{0:.1f}s since {1}".format(gap, what)
    return "0.0s since {0} ({1})".format(what, LANDED)


def _transcript_fact_text(wall: float, fin: Fin, facts) -> str:
    if isinstance(facts, str):
        return facts
    count = "{0}".format(facts.reprints) if not facts.tail_only else (
        "at least {0} (only the last {1} MiB of the FIN transcript was read, so the FIN may be "
        "out of view)".format(facts.reprints, transcript.TAIL_BYTES // MIB))
    what = "the last timestamped record in the FIN transcript that is not part of a re-print"
    if facts.last_other_at is not None:
        since = _since(wall, facts.last_other_at, what)
    elif facts.tail_only:
        since = "how long since " + what + " is not measured (tail only: no timestamped record outside the re-prints, or none in view)"
    else:
        since = "no timestamp on any record in the FIN transcript outside the re-prints"
    return ("re-prints of the FIN line {0}, each print counted once, in turns with no other answer text, "
            "after its first print: {1}; {2}").format(
        fin.marker, count, since)


def _watched_write_text(wall: float, stamps) -> str:
    """Seconds since the newest write to any file step 6 watches, subagent files included."""

    if isinstance(stamps, str):
        return stamps
    if not stamps:
        return "no watched file present now shows a write since the request"
    newest = max(mtime_ns for _path, _size, mtime_ns in stamps) / NS_PER_SECOND
    return "{0} (watched files: {1}, the FIN transcript, other candidate transcripts and subagent files)".format(
        _since(wall, newest, "the newest write to a file boot watches"), len(stamps))


def _deadline_facts(request: BootRequest, deps: BootDeps, fin: Fin, watch: _PaneWatch) -> str:
    """The deadline facts, measured and not judged. Reading them never changes the outcome.

    The clocks are read once, before the files, so every "seconds since" and the pane window
    share one instant. A write after that reading is seen by the file read and is clamped to
    0.0s with its reason, and one after the file read is not seen at all: an elapsed time can
    only understate how long the predecessor has been quiet as of that clock reading, never
    overstate it. One broad
    catch: whatever the facts code raises, the step 6 failure and its exit code stay, and the
    report names the exception class.
    """

    try:
        now, wall = deps.clock(), deps.wall()
        transcript_facts = _read_transcript_facts(fin)
        watched = _read_watched_stamps(request, fin)
        return "facts at the deadline, not judged: {0}; {1}; the pane changed in the last {2:g}s: {3}".format(
            _transcript_fact_text(wall, fin, transcript_facts), _watched_write_text(wall, watched),
            request.quiet, watch.changed(now, request.quiet))
    except Exception as exc:  # noqa: BLE001 the report must never replace the step 6 failure
        return FACTS_NOT_MEASURED + type(exc).__name__


def _wait_quiet(request: BootRequest, deps: BootDeps, fin: Fin):
    """Return (measure, state) of the state that stayed unchanged for ``quiet`` seconds.

    On a screen FIN the marker must stay last on the screen. On a transcript FIN the
    transcript must still end in the marker, and ``transcript.quiet_stamps`` and the pane's
    lastOutputAt must not change; on a transcript FIN the screen may be scrolled and is not
    judged while lastOutputAt has a value. On a screen FIN the screen is always judged. When
    lastOutputAt is null the raw screen is the pane part and is judged on either FIN source: a
    change, or a failed or empty read, restarts the window.
    """

    handle, marker = request.predecessor_handle, fin.marker
    measure = _measurer(request, deps, fin)
    if fin.found is None:
        settled = lambda current: _marker_is_last(current[0], marker)  # noqa: E731
    else:
        settled = lambda current: transcript.still_holds(fin.found, marker)  # noqa: E731
    # A change drops the window until the marker is last again; one limit bounds it all.
    deadline = deps.clock() + request.fin_timeout + request.quiet
    held = since = last_pane = failure = None
    restarts = 0
    watch = _PaneWatch()  # only the deadline report reads it
    while True:
        # A measurement that raises is never "unchanged": it drops a running window and can
        # neither start one nor satisfy ``settled``. It can only delay the close. (An unreadable
        # pane on a transcript FIN with a null lastOutputAt does not raise; it equals nothing.)
        measured = False
        try:
            current = measure()
            measured = True
            if fin.found is not None:
                _check_new_session(request, deps, fin)
            last_pane = current[1]
            failure = last_pane[1] if _pane_unreadable(last_pane) else None  # completed, but read nothing
            watch.see(current[1], deps.clock())
            if since is not None and current != held:
                since, restarts = None, restarts + 1
            if since is None and settled(current):
                held, since = current, deps.clock()
        except NewSessionError:
            raise
        except _READ_FAILURES as exc:
            failure = exc
            if not measured:  # a settled() failure says nothing about the pane
                watch.failed(deps.clock())
            if since is not None:
                since, restarts = None, restarts + 1
        if since is not None and deps.clock() - since >= request.quiet:
            break
        if deps.clock() >= deadline:
            reason = (
                "{0} never stayed quiet with {1} as its last answer line ({2} restarts; "
                "{3})".format(
                    "pane" if fin.found is None else "transcript or pane", marker, restarts,
                    NO_MEASUREMENT if last_pane is None
                    else "last completed measurement " + _decided_by(last_pane)))
            if failure is not None:
                reason += "; the last measurement failed: {0}".format(failure)
            if fin.found is None:
                raise SuccessionError(reason)
            raise QuietMissError(
                reason + "; " + _deadline_facts(request, deps, fin, watch), RETIRE_BY_HAND_NOTE)
        deps.sleep(min(POLL_SECONDS, request.quiet))
    frame = held[0] if fin.found is None else None
    if restarts:
        found = _latest_fin(deps, fin, marker)
        # The screen step 6 held, when its pane part is the raw screen (a null lastOutputAt),
        # is newer than the one step 5 kept.
        held_screen = (
            held[1][1] if held[1][0] == MODE_SCREEN and not _pane_unreadable(held[1]) else ())
        shown = frame or held_screen
        _emit_answer(
            deps, handle, fin.cursor, shown or fin.screen, found,
            _screen_age(deps, deps.clock() if shown else fin.screen_at, current=bool(shown)))
    _report_composer(deps, handle, frame)
    return (measure, held), "quiet for {0:g}s, restarts={1} ({2}; {3})".format(
        request.quiet, restarts, fin.source, _decided_by(held[1]))


def _latest_fin(deps: BootDeps, fin: Fin, marker: str) -> Optional[transcript.TranscriptFin]:
    """The FIN transcript read again for the answer, or the FIN found at step 5 when that read fails."""

    if fin.found is None:
        return None
    try:
        return transcript.read_fin(fin.found.path, marker)
    except _READ_FAILURES as exc:
        deps.emit({EVENT_NOTE: "answer not refreshed: " + str(exc)})
        return fin.found


def _after_grace(probe: Callable, deps: BootDeps) -> Callable:
    """A process exits shortly after its pane closes; give it that long."""

    def wait(target):
        deadline = deps.clock() + EXIT_GRACE_SECONDS
        result = probe(target)
        while result == PROBE_PRESENT and deps.clock() < deadline:
            deps.sleep(0.5)
            result = probe(target)
        return result

    return wait


def _command_name(row: ProcessRow) -> str:
    words = row.command.split(None, 1)
    return os.path.basename(words[0].lstrip("-")) if words else ""


def _is_tool_shell(row: ProcessRow) -> bool:
    """A Bash tool call: a shell that sources a shell snapshot and evals the command."""

    return (
        _command_name(row) in SHELL_COMMANDS
        and TOOL_SHELL_SNAPSHOT in row.command
        and TOOL_SHELL_EVAL in row.command
    )


def _is_job_root(row: ProcessRow, claude: bool) -> bool:
    if _command_name(row) in AGENT_COMMANDS:
        return True
    return _is_tool_shell(row) if claude else _command_name(row) in SHELL_COMMANDS


def job_roots(
    table: Sequence[ProcessRow], agent_pid: int, claude: bool = True,
) -> Tuple[ProcessRow, ...]:
    """Direct children of the agent that start a job; see SHELL_COMMANDS."""

    return tuple(
        row for row in table if row.ppid == agent_pid and _is_job_root(row, claude))


def with_subtrees(
    table: Sequence[ProcessRow], roots: Sequence[ProcessRow],
) -> Tuple[ProcessRow, ...]:
    """The roots and every descendant of them in ``table``, sorted by pid."""

    children: dict = {}
    for row in table:
        children.setdefault(row.ppid, []).append(row)
    jobs: list = []
    seen: set = set()
    pending = list(roots)
    while pending:
        row = pending.pop(0)
        if row.pid in seen:
            continue
        seen.add(row.pid)
        jobs.append(row)
        pending.extend(children.get(row.pid, ()))
    return tuple(sorted(jobs, key=lambda row: row.pid))


def child_jobs(
    table: Sequence[ProcessRow], agent_pid: int, claude: bool = True,
) -> Tuple[ProcessRow, ...]:
    """Descendants of the agent that closing its pane would kill; see SHELL_COMMANDS."""

    return with_subtrees(table, job_roots(table, agent_pid, claude))


def _is_claude(target: ProcessInfo) -> bool:
    return os.path.basename(target.command) == "claude"


def _read_table(request: BootRequest, deps: BootDeps) -> Sequence[ProcessRow]:
    table = deps.process_table()
    if not any(row.pid == request.predecessor_pid for row in table):
        raise SuccessionError(
            NOT_MADE_FORMAT.format(
                "the process table could not be read: it does not include predecessor pid "
                "{0}".format(request.predecessor_pid)))
    return table


def measure_child_jobs(
    request: BootRequest, deps: BootDeps, target: ProcessInfo,
) -> Tuple[ProcessRow, ...]:
    """Roots present in two reads (same pid and command), with their subtrees from the second."""

    claude = _is_claude(target)
    first = job_roots(_read_table(request, deps), request.predecessor_pid, claude)
    if not first:
        return ()
    deps.sleep(CHILD_JOB_RECHECK_SECONDS)
    second = _read_table(request, deps)
    held = {(row.pid, row.command) for row in first}
    persisting = [
        row for row in job_roots(second, request.predecessor_pid, claude)
        if (row.pid, row.command) in held]
    return with_subtrees(second, persisting)


def _listing(jobs: Sequence[ProcessRow]) -> str:
    return "; ".join("pid {0}: {1}".format(job.pid, job.command) for job in jobs)


def _note_child_jobs(request: BootRequest, deps: BootDeps, target: ProcessInfo) -> None:
    """Dry run: print what a close would find; nothing is closed either way."""

    try:
        jobs = measure_child_jobs(request, deps, target)
    except SuccessionError as exc:
        deps.emit({EVENT_NOTE: "child jobs could not be measured: {0}".format(exc)})
        return
    deps.emit({EVENT_NOTE: "child jobs of pid {0}: {1}".format(
        request.predecessor_pid, _listing(jobs) or "none")})


def _check_child_jobs(request: BootRequest, deps: BootDeps, target: ProcessInfo) -> None:
    jobs = measure_child_jobs(request, deps, target)
    if not jobs:
        return
    listing = _listing(jobs)
    if not _is_claude(target):
        deps.emit({EVENT_NOTE: "pid {0} is not a Claude session, so its child shells are "
                               "listed and not checked: {1}".format(request.predecessor_pid, listing)})
        return
    if request.allow_child_jobs:
        deps.emit({EVENT_NOTE: "{0}: closing kills these child jobs of pid {1}: {2}".format(
            ALLOW_CHILD_JOBS_FLAG, request.predecessor_pid, listing)})
        return
    raise ChildJobsError(
        NOT_MADE_FORMAT.format(
            "predecessor pid {0} has child jobs that closing its pane would kill: {1}".format(
                request.predecessor_pid, listing)),
        "a listed tool shell may be a monitor the predecessor armed. A running process "
        "cannot be moved out of the pane: have the predecessor stop each one, or finish the "
        "job, or restart it outside the pane (its own terminal, or `nohup` from one that "
        "stays open), then run boot again, which waits for the request already sent and sends no "
        "second one {1}; to close anyway, run boot again with {0}".format(
            ALLOW_CHILD_JOBS_FLAG, _WHILE_YOUNG),
    )


def _duplicate_check_command(request: BootRequest, own: str) -> str:
    """The by-hand duplicate check with this run's values, for every text that offers a retire."""

    return " ".join(shlex.quote(part) for part in (
        "master-succeed", "check-duplicates", "--self-handle", own,
        "--marker", request.session_id, "--expect-predecessor", request.predecessor_handle))


def _recheck_duplicates(request: BootRequest, deps: BootDeps, own: str) -> None:
    """Step 2's measure again, so an agent that seated during the handshake is seen."""

    try:
        _check_duplicates(request, deps, own)
    except DuplicatesFoundError as exc:
        raise ByHandError(NOT_MADE_FORMAT.format(exc), _DUPLICATE_AT_CLOSE) from exc
    except _READ_FAILURES as exc:
        unmeasured = _SEAT_UNMEASURED_AT_CLOSE.format(
            command=_duplicate_check_command(request, own))
        raise ByHandError(NOT_MADE_FORMAT.format(exc), unmeasured) from exc


def _close(
    request: BootRequest, deps: BootDeps, own: str, target: ProcessInfo,
    quiet: Tuple[Callable[[], tuple], tuple], done: list, fin: Fin,
):
    measure, held = quiet
    # The wait was long: the pid and both handles are measured again.
    again, _measured = _measure_seat(request, deps)
    if again != own:
        raise ByHandError(
            NOT_MADE_FORMAT.format("own handle is now {0}, step 1 measured {1}".format(again, own)),
            _SEAT_CHANGED_AT_CLOSE.format(command=_duplicate_check_command(request, again)))
    _recheck_duplicates(request, deps, own)
    current, _measured = _measure_predecessor(request, deps)
    if current != target:
        raise SuccessionError("predecessor process changed since step 4")
    done.append("called retire with --execute on {0} (a gate stops it before the close call "
                "when the reason says so)".format(request.predecessor_handle))

    def orca(command: Sequence[str]):
        # Measured after retire has resolved its target, with nothing left but the close.
        if tuple(command[1:3]) == ("terminal", "close"):
            # The last gate before the close call. A listing and then the close are two calls,
            # so a window of one call remains; nothing is checked after this gate.
            _check_child_jobs(request, deps, target)
            try:
                if measure() != held:
                    raise SuccessionError("the pane or transcript changed after the quiet window")
            except _READ_FAILURES as exc:
                raise SuccessionError(NOT_MADE_FORMAT.format(exc)) from exc
            try:
                _check_new_session(request, deps, fin, before_close=True)
            except NewSessionError:
                raise
            except _READ_FAILURES as exc:
                raise SuccessionError(NOT_MADE_FORMAT.format(exc)) from exc
            _recheck_duplicates(request, deps, own)
        return deps.orca(command)

    report = retire_predecessor(
        predecessor_selector="",
        self_handle=own,
        target_handle=request.predecessor_handle,
        target_pid=request.predecessor_pid,
        target_tty=target.tty,
        orca_runner=orca,
        execute=True,
        process_probe=_after_grace(deps.process_probe, deps),
        tty_probe=_after_grace(deps.tty_probe, deps),
    )
    if report.status != STATUS_CLOSED:
        raise SuccessionError("retire answered {0}: {1}".format(report.status, report.reason))
    measured = ", ".join("{0}={1}".format(k, v) for k, v in report.disappearances.items())
    return None, measured


def default_process_info(pid: int) -> Optional[ProcessInfo]:
    """Read one pid from the process table; only its pane key leaves the environment."""

    def ps(*args: str) -> str:
        done = run_process(
            ("ps",) + args + ("-p", str(pid)), cwd=".",
            timeout_seconds=PS_TIMEOUT_SECONDS, encoding="utf-8",
        )
        if done.returncode not in (0, 1) or done.stderr.strip():
            raise SuccessionError("ps could not read pid {0}".format(pid))
        return done.stdout.strip()

    if pid <= 0:
        raise SuccessionError("predecessor pid must be positive")
    fields = ps("-o", "tty=,comm=").split(None, 1)
    if len(fields) != 2:
        return None
    # The environment follows argv, so the last occurrence is the real variable.
    keys = re.findall(r"(?:^|\s)ORCA_PANE_KEY=(\S+)", ps("eww", "-o", "command="))
    return ProcessInfo(fields[0], fields[1], keys[-1] if keys else "")


def default_process_table() -> Sequence[ProcessRow]:
    done = run_process(
        ("ps", "-axo", "pid=,ppid=,command="), cwd=".",
        timeout_seconds=PS_TIMEOUT_SECONDS, encoding="utf-8",
    )
    if done.returncode != 0:
        raise SuccessionError("ps could not read the process table")
    rows = []
    for line in done.stdout.splitlines():
        fields = line.split(None, 2)
        if len(fields) == 3 and fields[0].isdigit() and fields[1].isdigit():
            rows.append(ProcessRow(int(fields[0]), int(fields[1]), fields[2]))
    return tuple(rows)


def default_registry() -> Sequence[Mapping[str, object]]:
    """Orca's folder workspace registry, read-only (the json file is the old store)."""

    data_path = Path(os.environ.get("ORCA_DATA_PATH") or (
        Path.home() / "Library/Application Support/orca/profiles/local-default/orca-data.json"))
    db_path = Path(os.environ.get("ORCA_STATE_DB_PATH") or data_path.with_name("profile-state.db"))
    if db_path.exists():
        try:
            connection = sqlite3.connect(db_path.absolute().as_uri() + "?mode=ro", uri=True, timeout=2)
            try:
                row = connection.execute(
                    "select payload from profile_state_documents where domain = 'folderWorkspaces'"
                ).fetchone()
            finally:
                connection.close()
        except sqlite3.Error as exc:
            raise SuccessionError("profile-state.db unreadable: " + str(exc)) from exc
        entries = json.loads(row[0]) if row else None
    else:
        data = json.loads(data_path.read_text(encoding="utf-8"))
        if not isinstance(data, Mapping):
            raise SuccessionError("folder workspace registry is not a JSON object")
        entries = data.get("folderWorkspaces")
    if not isinstance(entries, list):
        raise SuccessionError("folder workspace registry is missing")
    return tuple(entry for entry in entries if isinstance(entry, Mapping))


def default_deps(emit: Callable[[Mapping[str, object]], None]) -> BootDeps:
    record_dir, record_dir_error = None, ""
    try:
        record_dir = state_dir(os.environ) / RECORD_DIR_NAME
    except StateDirectoryError as exc:
        record_dir_error = str(exc)
    return BootDeps(
        orca=_default_orca_runner,
        process_info=default_process_info,
        process_table=default_process_table,
        registry=default_registry,
        emit=emit,
        environ=os.environ,
        projects=transcript.projects_dirs(os.environ, str(Path.home())),
        record_dir=record_dir,
        record_dir_error=record_dir_error,
    )


def _screen_label(age: Optional[float]) -> str:
    if age is None:
        return "no screen was read"
    if age == 0.0:
        return "current frame"
    return "last screen read successfully, {0:.1f}s ago, not the current frame".format(age)


def _no_stream_text(event: Mapping[str, object]) -> str:
    if event.get("stream_failed"):
        return "(not read: the cursor read failed, see the note above)"
    return "(none; a full-screen pane adds no stream lines)"


def format_event(event: Mapping[str, object]) -> str:
    """One human line per step; the predecessor's pane is printed as it was read."""

    if EVENT_NOTE in event:
        return str(event[EVENT_NOTE])
    if "answer" in event:
        label = (
            "answer from the predecessor's transcript" if event.get(EVENT_FROM_TRANSCRIPT)
            else "output since the request (stream, may hold repaint fragments)")
        return (
            "--- predecessor screen ({3}; a long answer is cut at the top) ---\n{0}\n"
            "--- {1} ---\n{2}\n"
            "--- end ---").format(
                event["screen"], label, event["answer"] or _no_stream_text(event),
                _screen_label(event.get("screen_age", 0.0)))
    return "step {step} {name}: {status} {measured} ({seconds}s)".format(**event)
