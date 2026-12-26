"""Property tests for succession retire and spawn cleanup (BUG-07, BUG-08, BUG-42).

Each test name carries its finding id, so `-k bug07` selects one finding.

BUG-07 (fix #534): `retire_predecessor()` matched the exact target criteria (handle,
session id, pty id) with OR, so a recycled handle closed a session whose session or pty
id differed.
BUG-08 (fix #534): (a) a close counted whenever `orca terminal close --json` exited 0,
whatever its JSON said; (b) `master-succeed retire --execute` exited 0 on REFUSED.
BUG-42 (fix #571): `_close_spawned_terminal()` returned True after a zero-exit close
without reading the JSON, so an `{"ok":false}` answer left the orphan terminal alive.

The accepted close answer is the one measured shape: exit 0, `ok` true and
`result.close.ptyKilled` true. Everything else is not a close.

The code is driven through `retire_predecessor`, `_close_spawned_terminal` and the
extensionless `scripts/master-succeed` with a fake `orca_runner` (no real Orca, no real
panes).
"""

from __future__ import annotations

import json
import random
import subprocess
from collections.abc import Sequence
from pathlib import Path

from master_runtime.core.succession import (
    SPAWN_CLOSE_ERROR,
    STATUS_REFUSED,
    SuccessionError,
    _close_spawned_terminal,
    retire_predecessor,
)
from property_support import check_property, enumerate_sequences, seeded_sequences
from windows_exec_surface import skip_windows_exec_surface

MASTER_SUCCEED = Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"
RETIRE_REFUSED_EXIT = 3

RANDOM_CASES = 150
CLI_CASES = 30
CLI_TIMEOUT_SECONDS = 60
RANDOM_MAX_LEN = 6
BUG07_BASE_SEED = 20261271
BUG08_BASE_SEED = 20261281
BUG08_CLI_BASE_SEED = 20261291
BUG42_BASE_SEED = 20261301

ACCEPTED_CLOSE = '{"ok":true,"result":{"close":{"handle":"x","ptyKilled":true}}}'

# ---------------------------------------------------------------------------
# Close answers: (exit code, body kind). Only (0, "accepted") is a confirmed close.
# ---------------------------------------------------------------------------

EXIT_CODES = (0, 1, 2)
ACCEPTED_BODIES = ("accepted", "accepted_extra_keys")
CLOSE_BODIES = {
    "accepted": ACCEPTED_CLOSE,
    # Extra keys at the top level and in `result` do not change the answer.
    "accepted_extra_keys": (
        '{"id":"req-1","ok":true,"result":{"note":"x","close":{"ptyKilled":true}},"_meta":{}}'
    ),
    "killed_false": '{"ok":true,"result":{"close":{"ptyKilled":false}}}',
    "killed_absent": '{"ok":true,"result":{"close":{}}}',
    "killed_string": '{"ok":true,"result":{"close":{"ptyKilled":"true"}}}',
    "killed_flat": '{"ok":true,"result":{"ptyKilled":true}}',
    "killed_one": '{"ok":true,"result":{"close":{"ptyKilled":1}}}',
    "no_close": '{"ok":true,"result":{}}',
    "close_string": '{"ok":true,"result":{"close":"x"}}',
    "close_array": '{"ok":true,"result":{"close":[]}}',
    "result_string": '{"ok":true,"result":"x"}',
    "result_array": '{"ok":true,"result":[]}',
    "no_result": '{"ok":true}',
    "ok_false": '{"ok":false,"error":{"code":"pty_not_killed","message":"failed"}}',
    "ok_false_killed": '{"ok":false,"result":{"close":{"ptyKilled":true}}}',
    "ok_absent": '{"result":{"close":{"ptyKilled":true}}}',
    "ok_string": '{"ok":"true","result":{"close":{"ptyKilled":true}}}',
    "ok_one": '{"ok":1,"result":{"close":{"ptyKilled":true}}}',
    "not_json": "not json",
    "empty": "",
    "array": "[]",
    "null": "null",
}
CLOSE_ANSWERS: tuple[tuple[int, str], ...] = tuple(
    (code, body) for code in EXIT_CODES for body in CLOSE_BODIES
)


def _is_accepted(answer: tuple[int, str]) -> bool:
    return answer[0] == 0 and answer[1] in ACCEPTED_BODIES


def _close_reply(answer: tuple[int, str]) -> tuple[int, str, str]:
    code, body = answer
    return code, CLOSE_BODIES[body], "" if code == 0 else "close failed"


def _is_close(cmd: Sequence[str]) -> bool:
    return tuple(cmd[:3]) == ("orca", "terminal", "close")


def _list_reply(terminals: Sequence[dict[str, object]]) -> tuple[int, str, str]:
    return 0, json.dumps({"ok": True, "result": {"terminals": list(terminals)}}), ""


def _answer_cases(base_seed: int):
    return seeded_sequences(
        CLOSE_ANSWERS, base_seed=base_seed, count=RANDOM_CASES, min_len=1, max_len=RANDOM_MAX_LEN
    )


def _answer_enum_cases():
    return ((f"enum:{seq}", seq) for seq in enumerate_sequences(CLOSE_ANSWERS, max_len=1))


# ---------------------------------------------------------------------------
# BUG-07: a retire target must satisfy every exact criterion given.
# ---------------------------------------------------------------------------

SELF_TERMINAL = {
    "handle": "term-self",
    "sessionId": "sess-self",
    "ptyId": "pty-self",
    "title": "self master",
    "connected": True,
}
POOL = 3
HANDLES = tuple(f"term-{i}" for i in range(POOL))
SESSIONS = tuple(f"sess-{i}" for i in range(POOL)) + ("",)
PTYS = tuple(f"pty-{i}" for i in range(POOL)) + ("",)
CRITERIA = (
    ("target_handle", "--target-handle", HANDLES + ("term-unlisted",)),
    ("target_session_id", "--target-session-id", SESSIONS[:POOL] + ("sess-unlisted",)),
    ("target_pty_id", "--target-pty-id", PTYS[:POOL] + ("pty-unlisted",)),
)
# One step is a listed terminal ("term", handle, session id, pty id) or one given exact
# criterion ("crit", keyword, value). Small pools make partial matches the common case,
# and a handle listed with another session or pty id is a recycled handle.
TERMINAL_STEPS = tuple(
    ("term", handle, session, pty) for handle in HANDLES for session in SESSIONS for pty in PTYS
)
CRITERION_STEPS = tuple(
    ("crit", keyword, value) for keyword, _flag, values in CRITERIA for value in values
)
BUG07_STEPS = TERMINAL_STEPS + CRITERION_STEPS
EXECUTE_STEP = ("flag", "--execute", "")


def _criterion_cases(base_seed: int, count: int, *, execute_on_even: bool = False):
    """Seeded cases that always carry one criterion, so no case is vacuous.

    With ``execute_on_even`` every even-numbered case also carries ``--execute``.
    """

    cases = seeded_sequences(
        BUG07_STEPS, base_seed=base_seed, count=count, min_len=2, max_len=12
    )
    for seed, steps in cases:
        criterion = random.Random(seed).choice(CRITERION_STEPS)
        execute = (EXECUTE_STEP,) if execute_on_even and seed % 2 == 0 else ()
        yield seed, (criterion, *execute, *steps)


def _split_world(steps: Sequence[tuple[str, ...]]):
    """Return (terminals by unique handle, given criteria by keyword) from a step list."""

    terminals: dict[str, dict[str, object]] = {}
    given: dict[str, str] = {}
    for step in steps:
        if step[0] == "term" and step[1] not in terminals:
            _kind, handle, session, pty = step
            row: dict[str, object] = {"handle": handle, "title": f"title-{handle}", "connected": True}
            if session:
                row["sessionId"] = session
            if pty:
                row["ptyId"] = pty
            terminals[handle] = row
        elif step[0] == "crit":
            given[step[1]] = step[2]
    return terminals, given


def _satisfies(row: dict[str, object], given: dict[str, str]) -> bool:
    field = {"target_handle": "handle", "target_session_id": "sessionId", "target_pty_id": "ptyId"}
    return all(row.get(field[keyword]) == value for keyword, value in given.items())


def _run_bug07(steps: Sequence[tuple[str, ...]]) -> str | None:
    terminals, given = _split_world(steps)
    if not given:
        return None
    closed: list[str] = []

    def runner(cmd: Sequence[str]) -> tuple[int, str, str]:
        if _is_close(cmd):
            closed.append(cmd[4])
            return 0, ACCEPTED_CLOSE, ""
        rows = [SELF_TERMINAL] + [row for handle, row in terminals.items() if handle not in closed]
        return _list_reply(rows)

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        orca_runner=runner,
        execute=True,
        **given,
    )
    satisfying = [handle for handle, row in terminals.items() if _satisfies(row, given)]
    stray = [handle for handle in closed if handle not in satisfying]
    if stray:
        return f"BUG07: closed {stray}, which fail a given criterion {given}; satisfying={satisfying}"
    if not satisfying and (closed or report.status != STATUS_REFUSED):
        return f"BUG07: nothing satisfies {given} but status={report.status} closed={closed}"
    if len(satisfying) == 1 and closed != satisfying:
        return f"LIVENESS: sole match {satisfying} for {given} was not closed: {closed} {report.status}"
    return None


def test_bug07_random_exact_criteria_close_only_a_terminal_that_satisfies_all() -> None:
    ran = check_property(_run_bug07, _criterion_cases(BUG07_BASE_SEED, RANDOM_CASES))
    assert ran == RANDOM_CASES, f"seeds {BUG07_BASE_SEED}..{BUG07_BASE_SEED + RANDOM_CASES - 1}"


def _sole_match_cases():
    # Two or three exact criteria, one terminal that meets all of them, and a neighbour
    # that shares the session id but differs in handle and pty id.
    for index, (handle, session, pty) in enumerate(
        (h, s, p) for h in HANDLES for s in SESSIONS[:POOL] for p in PTYS[:POOL]
    ):
        neighbour = ("term", HANDLES[(HANDLES.index(handle) + 1) % POOL], session, PTYS[(PTYS.index(pty) + 1) % POOL])
        crits = (
            (("crit", "target_handle", handle), ("crit", "target_session_id", session)),
            (("crit", "target_handle", handle), ("crit", "target_pty_id", pty)),
            (("crit", "target_session_id", session), ("crit", "target_pty_id", pty)),
            (
                ("crit", "target_handle", handle),
                ("crit", "target_session_id", session),
                ("crit", "target_pty_id", pty),
            ),
        )
        for crit in crits:
            yield f"sole:{index}:{len(crit)}", (("term", handle, session, pty), neighbour, *crit)


def test_bug07_two_or_three_exact_criteria_close_the_one_terminal_that_meets_them() -> None:
    expected = sum(1 for _ in _sole_match_cases())
    assert check_property(_run_bug07, _sole_match_cases()) == expected


def test_bug07_every_recycled_handle_with_one_other_exact_criterion_closes_nothing() -> None:
    # The audit repro, enumerated: the handle matches, the session or pty id does not.
    steps = [
        (("term", handle, session, pty), ("crit", "target_handle", handle), crit)
        for handle in HANDLES
        for session in SESSIONS[:POOL]
        for pty in PTYS[:POOL]
        for crit in (
            ("crit", "target_session_id", "sess-unlisted"),
            ("crit", "target_pty_id", "pty-unlisted"),
        )
    ]
    ran = check_property(_run_bug07, ((f"recycled:{case}", case) for case in steps))
    assert ran == len(steps)


# ---------------------------------------------------------------------------
# BUG-08 (a): a close counts only for the accepted answer.
# ---------------------------------------------------------------------------


def _run_bug08_close_answers(answers: Sequence[tuple[int, str]]) -> str | None:
    for answer in answers:
        gone = False

        def runner(cmd: Sequence[str]) -> tuple[int, str, str]:
            nonlocal gone
            if _is_close(cmd):
                gone = True
                return _close_reply(answer)
            rows = [SELF_TERMINAL] if gone else [SELF_TERMINAL, _old_terminal()]
            return _list_reply(rows)

        report = retire_predecessor(
            predecessor_selector="",
            self_handle="term-self",
            target_handle="term-old",
            orca_runner=runner,
            execute=True,
        )
        if _is_accepted(answer):
            if report.status == STATUS_REFUSED or not report.closed:
                return f"LIVENESS: accepted close {answer} gave {report.status} closed={report.closed}"
        elif report.closed or report.status != STATUS_REFUSED:
            return (
                f"BUG08: close answer {answer} reported status={report.status} "
                f"closed={report.closed}: {report.reason}"
            )
    return None


def _old_terminal() -> dict[str, object]:
    return {"handle": "term-old", "sessionId": "sess-old", "ptyId": "pty-old", "connected": True}


def test_bug08_random_close_answers_count_only_the_accepted_shape() -> None:
    ran = check_property(_run_bug08_close_answers, _answer_cases(BUG08_BASE_SEED))
    assert ran == RANDOM_CASES, f"seeds {BUG08_BASE_SEED}..{BUG08_BASE_SEED + RANDOM_CASES - 1}"


def test_bug08_every_close_answer_counts_only_the_accepted_shape() -> None:
    ran = check_property(_run_bug08_close_answers, _answer_enum_cases())
    assert ran == len(CLOSE_ANSWERS)


# ---------------------------------------------------------------------------
# BUG-08 (b): `master-succeed retire` exits 3 exactly when the status is REFUSED.
# ---------------------------------------------------------------------------

def _run_bug08_cli(steps: Sequence[tuple[str, ...]]) -> str | None:
    terminals, given = _split_world(steps)
    if not given:
        return None
    flags = {keyword: flag for keyword, flag, _values in CRITERIA}
    argv = [str(MASTER_SUCCEED), "retire", "--self-handle", "term-self", "--json"]
    for keyword, value in given.items():
        argv += [flags[keyword], value]
    if any(step[0] == "flag" for step in steps):
        argv.append("--execute")
    fixture = json.dumps({"ok": True, "result": {"terminals": [SELF_TERMINAL, *terminals.values()]}})
    result = subprocess.run(
        [*argv, "--fixture-json", fixture],
        check=False,
        capture_output=True,
        text=True,
        timeout=CLI_TIMEOUT_SECONDS,
    )
    try:
        status = json.loads(result.stdout)["status"]
    except (ValueError, KeyError, TypeError):
        return f"CRASH: rc={result.returncode} stdout={result.stdout!r} stderr={result.stderr!r}"
    _CLI_OUTCOMES.add((status, "--execute" in argv))
    if status == STATUS_REFUSED and result.returncode != RETIRE_REFUSED_EXIT:
        return f"BUG08: REFUSED retire exited {result.returncode} for {argv[2:]}"
    if status != STATUS_REFUSED and result.returncode != 0:
        return f"EXIT: status {status} exited {result.returncode} for {argv[2:]}"
    return None


# (status, executed) pairs seen by the CLI property.
_CLI_OUTCOMES: set[tuple[str, bool]] = set()


@skip_windows_exec_surface
def test_bug08_cli_retire_exits_3_exactly_when_the_status_is_refused() -> None:
    _CLI_OUTCOMES.clear()
    cases = _criterion_cases(BUG08_CLI_BASE_SEED, CLI_CASES, execute_on_even=True)
    ran = check_property(_run_bug08_cli, cases)
    assert ran == CLI_CASES, f"seeds {BUG08_CLI_BASE_SEED}..{BUG08_CLI_BASE_SEED + CLI_CASES - 1}"
    # The property was not vacuous: an executed REFUSED retire and a non-REFUSED one were seen.
    assert (STATUS_REFUSED, True) in _CLI_OUTCOMES, _CLI_OUTCOMES
    assert any(status != STATUS_REFUSED for status, _executed in _CLI_OUTCOMES), _CLI_OUTCOMES


# ---------------------------------------------------------------------------
# BUG-42: successor spawn cleanup counts a close only for the accepted answer.
# ---------------------------------------------------------------------------

SPAWN_TITLE = "Successor"
SPAWN_WORKTREE = "wt1"


def _run_bug42(answers: Sequence[tuple[int, str]]) -> str | None:
    for answer in answers:

        def runner(cmd: Sequence[str]) -> tuple[int, str, str]:
            if _is_close(cmd):
                return _close_reply(answer)
            spawned = {
                "handle": "term-new",
                "title": SPAWN_TITLE,
                "worktreeId": SPAWN_WORKTREE,
                "connected": True,
            }
            return _list_reply([spawned])

        try:
            outcome: object = _close_spawned_terminal(
                runner,
                "term-new",
                "mismatch",
                frozenset(),
                SPAWN_TITLE,
                list_worktree=SPAWN_WORKTREE,
            )
        except SuccessionError as exc:
            outcome = f"raised(exit_code={exc.exit_code})"
        expected: object = True if _is_accepted(answer) else f"raised(exit_code={SPAWN_CLOSE_ERROR})"
        if outcome != expected:
            return f"BUG42: close answer {answer} gave {outcome!r}, expected {expected!r}"
    return None


def test_bug42_random_close_answers_count_only_the_accepted_shape() -> None:
    ran = check_property(_run_bug42, _answer_cases(BUG42_BASE_SEED))
    assert ran == RANDOM_CASES, f"seeds {BUG42_BASE_SEED}..{BUG42_BASE_SEED + RANDOM_CASES - 1}"


def test_bug42_every_close_answer_counts_only_the_accepted_shape() -> None:
    ran = check_property(_run_bug42, _answer_enum_cases())
    assert ran == len(CLOSE_ANSWERS)
