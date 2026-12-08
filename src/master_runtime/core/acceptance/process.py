"""One subprocess runner shared by the proposer seam and the case evaluators."""

from __future__ import annotations

import subprocess
from dataclasses import dataclass
from typing import Callable, Dict, Mapping, Optional, Sequence, Tuple, Union
from pathlib import Path


DEFAULT_PROCESS_TIMEOUT_SECONDS = 15 * 60
# A boot or ops probe (bd, ps, lsof, orca, git) runs synchronously before a
# human can act on the session it blocks; 30s matches the bound this codebase
# already proved workable for the same class of call (dispatch_timeline.py,
# worker_reap.py), long enough for a cold fork/exec under load, short enough
# to fail within a user's patience rather than hang the acceptance-case
# default's full 15 minutes.
DEFAULT_PROBE_TIMEOUT_SECONDS = 30
NOT_FOUND_RETURNCODE = 127
TIMEOUT_RETURNCODE = 124
# Shell convention for "found the file but could not execute it" (a mode bit,
# not a missing binary); kept distinct from NOT_FOUND_RETURNCODE so a caller
# can tell the two apart the same way a shell's own $? would.
PERMISSION_DENIED_RETURNCODE = 126


@dataclass(frozen=True)
class ProcessResult:
    """Outcome of one subprocess invocation.

    ``returncode`` is a synthetic NOT_FOUND/TIMEOUT/PERMISSION_DENIED value
    when ``launched`` is False: the child never ran, so there is no real exit
    code to confuse it with. A caller that must tell a real child exit of
    124/126/127 apart from the runner's own markers checks ``launched``
    instead of matching the numeric code alone.
    """

    argv: Tuple[str, ...]
    returncode: int
    stdout: str = ""
    stderr: str = ""
    launched: bool = True

    @property
    def ok(self) -> bool:
        """Return whether the process exited cleanly."""

        return self.returncode == 0

    def tail(self) -> str:
        """Return the last non-empty output line without copying the whole buffer."""

        return _tail_line(self.stderr) or _tail_line(self.stdout)

    def to_dict(self) -> Dict[str, object]:
        """Serialize the result."""

        return {
            "argv": list(self.argv),
            "returncode": self.returncode,
            "ok": self.ok,
        }


ProcessRunner = Callable[[Sequence[str], str, int], ProcessResult]


class ProbeFailed(OSError):
    """Raised by a default boot/ops probe when its subprocess fails or times out."""

    def __init__(self, probe_name: str, returncode: int) -> None:
        super().__init__(probe_name + ": rc=" + str(returncode))
        self.probe_name = probe_name
        self.returncode = returncode

    def alert_line(self) -> str:
        """Render the exact ``[AUDIT-ALERT] <probe>: rc=<n>`` boot-alert line."""

        return "[AUDIT-ALERT] " + self.probe_name + ": rc=" + str(self.returncode)


def run_process(
    argv: Sequence[str],
    cwd: Union[str, Path],
    timeout_seconds: int = DEFAULT_PROBE_TIMEOUT_SECONDS,
    env: Optional[Mapping[str, str]] = None,
    encoding: Optional[str] = None,
) -> ProcessResult:
    """Run one command, mapping a missing binary and a timeout onto exit codes."""

    frozen_argv = tuple(argv)
    try:
        completed = subprocess.run(
            list(frozen_argv),
            cwd=str(cwd),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding=encoding,
            check=False,
            timeout=timeout_seconds,
            env=dict(env) if env is not None else None,
        )
    except FileNotFoundError as exc:
        return ProcessResult(
            argv=frozen_argv, returncode=NOT_FOUND_RETURNCODE, stderr=str(exc), launched=False
        )
    except PermissionError as exc:
        # Narrowed to the one launch failure this maps onto 126: a bare
        # `except OSError` here would also catch unrelated resource errors
        # (e.g. too many open files) and mislabel them "permission denied".
        return ProcessResult(
            argv=frozen_argv,
            returncode=PERMISSION_DENIED_RETURNCODE,
            stderr=str(exc),
            launched=False,
        )
    except subprocess.TimeoutExpired as exc:
        return ProcessResult(
            argv=frozen_argv,
            returncode=TIMEOUT_RETURNCODE,
            stderr="timed out after {0}s".format(exc.timeout),
            launched=False,
        )
    return ProcessResult(
        argv=frozen_argv,
        returncode=completed.returncode,
        stdout=completed.stdout or "",
        stderr=completed.stderr or "",
    )


def resolve_runner(runner: Optional[ProcessRunner]) -> ProcessRunner:
    """Return the injected runner or the default subprocess runner."""

    return runner or run_process


def _tail_line(text: str) -> str:
    end = len(text)
    while end > 0 and text[end - 1] in "\r\n":
        end -= 1
    if end == 0:
        return ""
    start = text.rfind("\n", 0, end) + 1
    return text[start:end].strip()
