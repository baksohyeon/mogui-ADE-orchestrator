"""Property tests for the step 6 quiet window of ``master-succeed boot`` (BUG-26).

BUG-26: a null ``lastOutputAt`` made step 6 raise "unreadable", so boot exited 46 after
the FIN was seen. A null is now a value: the pane part of the quiet measure is the raw
screen, and two measurements are equal only if both lastOutputAt values are null with
identical screens, or both are the same non-null value. A failed or empty screen read is
unequal to everything.

One step is the pane as the poll at that time sees it: (lastOutputAt, screen, stamp).
Polls are ``POLL_SECONDS`` apart on a fake clock, step ``i`` is poll ``i``, and the last
step repeats for ever. The FIN is seen at poll 0, so a close needs a window of
``quiet / POLL_SECONDS + 1`` equal polls. Two FIN sources run: the screen, and a
transcript (patched at the transcript module's edge) whose stamps come from the step.

P1 close implies the last window was equal; P2 an equal window before the deadline closes,
null or not; P3 null with a screen change inside the window blocks; P4 a failed or empty
read inside the window blocks; P5 a null/non-null transition inside the window blocks.
"""

from __future__ import annotations

import functools
import itertools
import os
import tempfile
from contextlib import ExitStack
from dataclasses import dataclass
from pathlib import Path
from typing import Optional
from unittest import mock

import pytest

from master_runtime.core import succession_boot as sb
from master_runtime.core import succession_transcript as tr
from property_support import check_property, enumerate_sequences, seeded_sequences
from test_succession_boot import ANSWER, COMPOSER, MARKER, WORKSPACE, Host, request

NO_FCNTL_ENV = "SUCCESSION_BOOT_TEST_NO_FCNTL"  # the same switch as test_succession_boot


@pytest.fixture(autouse=True)
def _without_fcntl_when_asked(monkeypatch):
    if os.environ.get(NO_FCNTL_ENV):
        monkeypatch.setattr(sb, "fcntl", None)

QUIET = 6.0
WINDOW = int(QUIET / sb.POLL_SECONDS) + 1
# Step 6 ends at fin_timeout + quiet after it starts, and it starts at the send (poll 0). A
# window that becomes equal late still closes on the final poll, which is at that limit.
LAST_POLL_FOR_CLOSE = int((request(quiet=QUIET).fin_timeout + QUIET) // sb.POLL_SECONDS)
NULL, VALUE_A, VALUE_B = None, 1, 2
SCREEN_A, SCREEN_B, FAILED, EMPTY = "A", "B", "failed", "empty"
# Frames that differ from A only in raw text: a trailing space, and an ANSI reset.
TRAILING, ANSI, BLANK_ROWS = "trailing", "ansi", "blank-rows"
# A with one more blank line, and a frame of spaces only (text, so not blank).
EXTRA_BLANK, SPACE_ROWS = "extra-blank", "space-rows"
RAW_ONLY = (BLANK_ROWS, SPACE_ROWS)  # shown as they are, with no prompt or composer around them
BAD_READS = (FAILED, EMPTY, BLANK_ROWS)
GOOD_SCREENS = (SCREEN_A, SCREEN_B, TRAILING, ANSI, EXTRA_BLANK)
LAST_OUTPUTS = (NULL, VALUE_A, VALUE_B)
SCREENS = (SCREEN_A, SCREEN_B, FAILED, EMPTY)
RAW_SCREENS = SCREENS + (TRAILING, ANSI, BLANK_ROWS, EXTRA_BLANK, SPACE_ROWS)
ANSWER_LINE = "⏺ answer A"
FRAMES = {
    SCREEN_A: [ANSWER_LINE] + ANSWER[1:],
    SCREEN_B: ["⏺ answer B"] + ANSWER[1:],
    TRAILING: [ANSWER_LINE + " "] + ANSWER[1:],
    ANSI: [ANSWER_LINE + "\x1b[0m"] + ANSWER[1:],
    EXTRA_BLANK: [ANSWER_LINE, ""] + ANSWER[1:],
    BLANK_ROWS: ["", ""],
    SPACE_ROWS: ["  "],
    FAILED: [],  # the read errors before these lines are used
}
TRANSCRIPT_PATH = "/t/predecessor.jsonl"
NOT_YET = ["⏺ still writing"]  # the first read in transcript mode: no marker on the screen
FIRST_STAMP, SECOND_STAMP = 1, 2
RANDOM_BASE_SEED = 20261225
RANDOM_CASES = 300
RANDOM_MAX_LEN = 9
SCREEN_ENUM_MAX_LEN = 4
TRANSCRIPT_ENUM_MAX_LEN = 4

# One step: (lastOutputAt, screen, transcript stamp).
Step = tuple[Optional[int], str, int]
FULL_DOMAIN: tuple[Step, ...] = tuple(
    (last, screen, FIRST_STAMP) for last in LAST_OUTPUTS for screen in SCREENS)
TRANSCRIPT_DOMAIN: tuple[Step, ...] = tuple(
    (last, screen, stamp)
    for last in (NULL, VALUE_A)
    for screen in SCREENS
    for stamp in (FIRST_STAMP, SECOND_STAMP))
RANDOM_DOMAIN: tuple[Step, ...] = tuple(
    (last, screen, stamp)
    for last in LAST_OUTPUTS
    for screen in RAW_SCREENS
    for stamp in (FIRST_STAMP, SECOND_STAMP))


@dataclass(frozen=True)
class Outcome:
    closed_poll: Optional[int]  # the poll at which the close call was made
    error: str


class TimelineHost(Host):
    """The fake pane of ``test_succession_boot``, driven by a list of steps."""

    def __init__(self, steps, transcript_mode):
        self.steps = steps
        self.transcript_mode = transcript_mode
        self.closed_poll = None
        self.screen_reads = 0
        super().__init__()

    @property
    def last_output(self):
        return self.step()[0]

    @last_output.setter
    def last_output(self, _value):
        return None

    def poll(self):
        return int((self.now - self.sent_at) // sb.POLL_SECONDS)

    def step(self):
        return self.steps[min(max(self.poll(), 0), len(self.steps) - 1)]

    def screen(self):
        self.screen_reads += 1 if self.sent else 0
        if self.transcript_mode and self.sent and self.screen_reads == 1:
            return ["❯ " + (self.sent or "")] + NOT_YET + COMPOSER
        if self.step()[1] == EMPTY:
            return []
        if self.step()[1] in RAW_ONLY:
            return FRAMES[self.step()[1]]
        return ["❯ " + (self.sent or "")] + FRAMES[self.step()[1]] + COMPOSER

    def orca(self, command):
        if self.sent and command[2] == "read" and "--screen" in command:
            first_of_transcript_mode = self.transcript_mode and self.screen_reads == 0
            if self.step()[1] == FAILED and not first_of_transcript_mode:
                self.screen_reads += 1
                return 1, "", "read broke"
        if command[2] == "close":
            self.closed_poll = int(self.now // sb.POLL_SECONDS)
        return super().orca(command)


NEW_SESSION_PATH = "/t/new-session.jsonl"


@functools.lru_cache(maxsize=None)
def run_boot(
    steps: tuple[Step, ...], transcript_mode: bool, new_session_at: Optional[int] = None
) -> Outcome:
    """``new_session_at``: from that poll on, a transcript the FIN search did not list, newer than
    the FIN transcript and not the successor's own, exists (transcript mode only)."""

    host = TimelineHost(steps, transcript_mode)
    deps = sb.BootDeps(**{**host.deps().__dict__, "projects": ("projects",)})
    fin = tr.TranscriptFin(TRANSCRIPT_PATH, "answer", (TRANSCRIPT_PATH,))
    with ExitStack() as patched:
        if transcript_mode:
            patched.enter_context(mock.patch.object(tr, "find_fin", lambda *a: fin))
            patched.enter_context(mock.patch.object(tr, "read_fin", lambda *a: fin))
            patched.enter_context(mock.patch.object(tr, "still_holds", lambda *a: True))
            patched.enter_context(mock.patch.object(
                tr, "quiet_stamps", lambda *a: ((TRANSCRIPT_PATH, host.step()[2], 0),)))
            patched.enter_context(mock.patch.object(
                tr, "new_session",
                lambda *a: NEW_SESSION_PATH
                if new_session_at is not None and host.poll() >= new_session_at else None))
        else:
            patched.enter_context(mock.patch.object(tr, "find_fin", lambda *a: None))
        try:
            sb.boot(request(quiet=QUIET), deps)
        except sb.BootStepError as exc:
            return Outcome(host.closed_poll, str(exc))
    return Outcome(host.closed_poll, "")


def window_of(steps: tuple[Step, ...], poll: int) -> tuple[Step, ...]:
    last = len(steps) - 1
    return tuple(steps[min(index, last)] for index in range(poll - WINDOW + 1, poll + 1))


def pane_key(step: Step):
    """The pane part of a measurement under the rule; None is unequal to everything."""

    last, screen, _stamp = step
    if last is not None:
        return ("value", last)
    return None if screen in BAD_READS else ("screen", screen)


def equal_window(window: tuple[Step, ...], transcript_mode: bool) -> bool:
    """The step 6 rule, written out independently of the implementation."""

    keys = [pane_key(step) for step in window]
    if None in keys or len(set(keys)) != 1:
        return False
    if transcript_mode:
        return len({step[2] for step in window}) == 1
    return all(step[1] in GOOD_SCREENS for step in window) and (
        len({step[1] for step in window}) == 1)


def first_expected_close(steps: tuple[Step, ...], transcript_mode: bool) -> Optional[int]:
    """The poll of the first equal window, or None when a read error ends boot before it."""

    for poll in range(WINDOW - 1, LAST_POLL_FOR_CLOSE + 1):
        before = [steps[min(i, len(steps) - 1)] for i in range(poll)]
        if not transcript_mode and any(s[0] is not None and s[1] == FAILED for s in before):
            return None  # a failed read with a value pane part still raises, as before
        if equal_window(window_of(steps, poll), transcript_mode):
            return poll
    return None


def p1(steps, transcript_mode):
    out = run_boot(steps, transcript_mode)
    if out.closed_poll is None:
        return None
    window = window_of(steps, out.closed_poll)
    if not equal_window(window, transcript_mode):
        return f"P1: closed at poll {out.closed_poll} on an unequal window {list(window)}"
    return None


def p2(steps, transcript_mode):
    out = run_boot(steps, transcript_mode)
    if "unreadable" in out.error:
        return f"P2: raised unreadable: {out.error}"
    if not transcript_mode and steps[0][1] not in GOOD_SCREENS:
        return None  # no FIN at poll 0, so the windows start later
    expected = first_expected_close(steps, transcript_mode)
    if expected is not None and out.closed_poll is None:
        return f"P2: equal window ending at poll {expected} did not close: {out.error}"
    return None


def p3(steps, transcript_mode):
    out = run_boot(steps, transcript_mode)
    if out.closed_poll is None:
        return None
    window = window_of(steps, out.closed_poll)
    if all(s[0] is None for s in window) and len({s[1] for s in window}) > 1:
        return f"P3: closed on null lastOutputAt with a changing screen {list(window)}"
    return None


def p4(steps, transcript_mode):
    out = run_boot(steps, transcript_mode)
    if out.closed_poll is None:
        return None
    for step in window_of(steps, out.closed_poll):
        judged = not transcript_mode or step[0] is None
        if judged and step[1] in BAD_READS:
            return f"P4: closed with a {step[1]} read in the window {step}"
    return None


def p5(steps, transcript_mode):
    out = run_boot(steps, transcript_mode)
    if out.closed_poll is None:
        return None
    nulls = {s[0] is None for s in window_of(steps, out.closed_poll)}
    if nulls == {True, False}:
        return f"P5: closed across a null/non-null transition at poll {out.closed_poll}"
    return None


PROPERTIES = {"P1": p1, "P2": p2, "P3": p3, "P4": p4, "P5": p5}
NEW_SESSION_POLLS = range(0, LAST_POLL_FOR_CLOSE + 2)


def new_session_property(steps, new_session_at):
    """A new session's transcript from poll ``new_session_at`` means no close at or after that poll.

    It is a separate property and not a fourth step component, because the step tuple of P1 to P5
    feeds ``equal_window``, and a new session is not part of what makes a window equal: it stops
    boot at the poll it appears, whatever the window.
    """

    out = run_boot(steps, True, new_session_at)
    if out.closed_poll is not None and out.closed_poll >= new_session_at:
        return f"closed at poll {out.closed_poll} with a new session from poll {new_session_at}"
    return None


@pytest.mark.parametrize("new_session_at", NEW_SESSION_POLLS)
def test_a_new_session_during_step_6_never_closes_at_or_after_its_poll(new_session_at):
    cases = (
        (f"enum:{s}", s) for s in enumerate_sequences(TRANSCRIPT_DOMAIN, max_len=2))
    ran = check_property(lambda steps: new_session_property(tuple(steps), new_session_at), cases)
    assert ran == sum(len(TRANSCRIPT_DOMAIN) ** n for n in range(1, 3))


def test_a_new_session_at_the_first_poll_stops_boot_and_one_after_the_close_does_not():
    steps = ((NULL, SCREEN_A, FIRST_STAMP),)
    stopped = run_boot(steps, True, 0)
    late = run_boot(steps, True, LAST_POLL_FOR_CLOSE + 1)

    assert stopped.closed_poll is None and "appeared after the FIN" in stopped.error
    assert late.closed_poll == WINDOW - 1
MODES = {"screen": False, "transcript": True}


@pytest.mark.parametrize("mode", MODES)
@pytest.mark.parametrize("name", PROPERTIES)
def test_random_sequences_hold_the_property(name, mode):
    prop = PROPERTIES[name]
    cases = seeded_sequences(
        RANDOM_DOMAIN, base_seed=RANDOM_BASE_SEED, count=RANDOM_CASES, min_len=1,
        max_len=RANDOM_MAX_LEN)
    ran = check_property(lambda steps: prop(tuple(steps), MODES[mode]), cases)
    assert ran == RANDOM_CASES, f"seeds {RANDOM_BASE_SEED}..{RANDOM_BASE_SEED + RANDOM_CASES - 1}"


@pytest.mark.parametrize("name", PROPERTIES)
def test_every_short_screen_sequence_holds_the_property(name):
    prop = PROPERTIES[name]
    cases = ((f"enum:{s}", s) for s in enumerate_sequences(FULL_DOMAIN, max_len=SCREEN_ENUM_MAX_LEN))
    ran = check_property(lambda steps: prop(tuple(steps), False), cases)
    assert ran == sum(len(FULL_DOMAIN) ** n for n in range(1, SCREEN_ENUM_MAX_LEN + 1))


@pytest.mark.parametrize("name", PROPERTIES)
def test_every_short_transcript_sequence_holds_the_property(name):
    prop = PROPERTIES[name]
    cases = (
        (f"enum:{s}", s) for s in enumerate_sequences(TRANSCRIPT_DOMAIN, max_len=TRANSCRIPT_ENUM_MAX_LEN))
    ran = check_property(lambda steps: prop(tuple(steps), True), cases)
    assert ran == sum(len(TRANSCRIPT_DOMAIN) ** n for n in range(1, TRANSCRIPT_ENUM_MAX_LEN + 1))


def test_the_generated_domain_reaches_a_close_and_a_stop():
    closing = ((NULL, SCREEN_A, FIRST_STAMP),)
    changing = ((NULL, SCREEN_A, FIRST_STAMP), (NULL, SCREEN_B, FIRST_STAMP)) * 2
    assert run_boot(closing, False).closed_poll == WINDOW - 1
    assert run_boot(closing, True).closed_poll == WINDOW - 1
    assert run_boot(changing + ((NULL, SCREEN_B, FIRST_STAMP),), False).closed_poll is not None
    assert run_boot(((NULL, FAILED, FIRST_STAMP),), False).closed_poll is None


@pytest.mark.parametrize("variant", [TRAILING, ANSI, EXTRA_BLANK])
def test_a_screen_that_differs_only_in_raw_text_is_a_change(variant):
    # Null lastOutputAt on a transcript FIN: the raw screen is the only pane part, so a
    # frame that differs from A by one space or one escape must restart the window.
    steps = tuple((NULL, screen, FIRST_STAMP) for screen in (SCREEN_A, variant) * 2)
    out = run_boot(steps, True)

    assert out.closed_poll == 2 * (WINDOW - 1), out.error
    assert p1(steps, True) is None and p3(steps, True) is None


@pytest.mark.parametrize("screen", [EMPTY, BLANK_ROWS])
def test_a_blank_screen_never_closes_on_a_null_last_output(screen):
    steps = ((NULL, screen, FIRST_STAMP),)
    out = run_boot(steps, True)

    assert out.closed_poll is None and "never stayed quiet" in out.error
    assert sb.MODE_SCREEN_LABEL + " (read failed or empty)" in out.error


def test_a_frame_of_spaces_is_text_and_closes_on_a_null_last_output():
    # Whitespace-only lines are compared exactly as read: this frame is not blank.
    steps = ((NULL, SPACE_ROWS, FIRST_STAMP),)
    out = run_boot(steps, True)

    assert out.closed_poll == WINDOW - 1, out.error


def late_window_steps(start: int) -> tuple[Step, ...]:
    """A, B, A, ... for ``start`` polls, then the last frame for ever: the window begins late."""

    frames = tuple((NULL, (SCREEN_A, SCREEN_B)[index % 2], FIRST_STAMP) for index in range(start))
    return frames


@pytest.mark.parametrize("transcript_mode", MODES.values(), ids=MODES)
def test_a_window_that_becomes_equal_late_closes_through_the_final_poll(transcript_mode):
    ran = 0
    for start in range(1, LAST_POLL_FOR_CLOSE + 4):
        steps = late_window_steps(start)
        expected = first_expected_close(steps, transcript_mode)
        out = run_boot(steps, transcript_mode)
        ran += 1
        # The window starts at poll start - 1, the first poll of the repeated last frame.
        due = start - 1 + WINDOW - 1
        assert expected == (due if due <= LAST_POLL_FOR_CLOSE else None), (start, expected)
        assert out.closed_poll == expected, (start, out.closed_poll, out.error)
    assert ran == LAST_POLL_FOR_CLOSE + 3


def test_marker_constant_is_the_one_the_screens_end_in():
    assert FRAMES[SCREEN_A][-1].endswith(MARKER)


# BUG-28: boot measured duplicates once, at step 2, so an agent that seated during the
# handshake was not seen at step 7. The timeline here is the extra agent's presence at each
# ``terminal list`` call, the last value repeating. P6 never closes with the extra agent in
# the last listing before the close call; P7 closes when no listing that matters shows it.
MEASURED_NAMES_FAULT = {"fail": "list broke", "unlisted": "is not listed", "malformed": "invalid orca JSON"}
UNMEASURED_COMMAND = (
    "`master-succeed check-duplicates --self-handle term-own --marker own-session "
    "--expect-predecessor term-pred`")
NO_ACK = "Run no `orca orchestration check --ack` here while the predecessor is alive"
EXTRA_ROW = {"handle": "term-extra", "worktreeId": WORKSPACE, "connected": True,
             "agentIdentity": "claude"}
STEP_2_LIST = 1  # step 1 lists once, step 2 is the second listing
LISTS_IN_STEP_7_BEFORE_CLOSE = 6  # seat, duplicates, predecessor, retire, measure, last gate
PRESENCE_RANDOM_CASES = 300


@dataclass(frozen=True)
class SeatOutcome:
    closed: bool
    extra_in_last_list: bool
    error: str
    exit_code: int = 0
    measured: str = ""  # the failed step's reason, as the step event prints it


class SeatHost(Host):
    """The fake pane of ``test_succession_boot`` plus an extra agent that comes and goes."""

    def __init__(self, presence, fault=None):
        self.presence = presence
        self.fault = fault  # (listing index, "fail" or "unlisted") for one terminal list
        self.lists = 0
        self.extra_in_last_list = self.extra_at_close = False
        super().__init__()

    def orca(self, command):
        if " ".join(command[1:3]) == "terminal list":
            shown = self.presence[min(self.lists, len(self.presence) - 1)]
            fault = self.fault[1] if self.fault and self.fault[0] == self.lists else None
            self.lists += 1
            self.pane_listed = fault != "unlisted"
            if fault == "fail":
                return 1, "", "list broke"
            if fault == "malformed":
                return 0, "this is not json", ""
            self.extra_in_last_list = shown
            self.extra_rows = [EXTRA_ROW] if shown else []
        elif " ".join(command[1:3]) == "terminal close":
            self.extra_at_close = self.extra_in_last_list
        return super().orca(command)


@functools.lru_cache(maxsize=None)
def run_seat(presence: tuple[bool, ...], fault=None, session_id: str = "own-session") -> SeatOutcome:
    host = SeatHost(presence, fault)
    error, code, measured = "", 0, ""
    try:
        sb.boot(request(quiet=QUIET, session_id=session_id), host.deps())
    except sb.BootStepError as exc:
        error, code = str(exc), exc.exit_code
        measured = next(e["measured"] for e in host.events if e.get("status") == "FAILED")
    return SeatOutcome(host.closed, host.extra_at_close, error, code, measured)


@functools.lru_cache(maxsize=None)
def clean_lists() -> int:
    """How many times a clean boot lists the terminals before the close call (measured lazily)."""

    host = SeatHost((False,))
    sb.boot(request(quiet=QUIET), host.deps())
    return host.calls[: host.calls.index("terminal close")].count("terminal list")


def step_7_first_list() -> int:
    return clean_lists() - LISTS_IN_STEP_7_BEFORE_CLOSE


def p6(presence, _mode=None):
    out = run_seat(tuple(presence))
    if out.closed and out.extra_in_last_list:
        return f"P6: reached the close call with an extra agent listed: {list(presence)}"
    return None


def p7(presence, _mode=None):
    presence = tuple(presence)
    out = run_seat(presence)
    at = lambda index: presence[min(index, len(presence) - 1)]  # noqa: E731
    seen_by_a_check = at(STEP_2_LIST) or any(
        at(index) for index in range(step_7_first_list(), clean_lists()))
    if not seen_by_a_check and not out.closed:
        return f"P7: false positive, no extra agent at step 2 or in step 7 but no close: {out.error}"
    return None


SEAT_PROPERTIES = {"P6": p6, "P7": p7}
BOOLS = (False, True)


@pytest.mark.parametrize("name", SEAT_PROPERTIES)
def test_random_presence_timelines_hold_the_property(name):
    cases = seeded_sequences(
        BOOLS, base_seed=RANDOM_BASE_SEED, count=PRESENCE_RANDOM_CASES, min_len=1,
        max_len=clean_lists() + 1)
    ran = check_property(SEAT_PROPERTIES[name], cases)
    assert ran == PRESENCE_RANDOM_CASES, f"seeds {RANDOM_BASE_SEED}..{RANDOM_BASE_SEED + PRESENCE_RANDOM_CASES - 1}"


@pytest.mark.parametrize("name", SEAT_PROPERTIES)
def test_every_short_presence_timeline_holds_the_property(name):
    cases = ((f"enum:{s}", s) for s in enumerate_sequences(BOOLS, max_len=clean_lists() + 1))
    ran = check_property(SEAT_PROPERTIES[name], cases)
    assert ran == sum(2 ** n for n in range(1, clean_lists() + 2))


def test_the_presence_domain_reaches_a_close_and_a_stop():
    assert run_seat((False,)).closed
    assert not run_seat((True,)).closed
    assert run_seat((False, False, True, True, True, True, True, True, False)).closed  # gone before 7


@pytest.mark.parametrize("where", ["close-recheck", "last-gate"])
def test_an_agent_that_seats_in_step_7_stops_boot_before_the_close_call(where):
    # Present from the close's own re-check on, or only at the last gate's listing.
    appears_at = step_7_first_list() + 1 if where == "close-recheck" else clean_lists() - 1
    presence = tuple(index >= appears_at for index in range(clean_lists()))
    out = run_seat(presence)

    assert not out.closed and out.exit_code == sb.EXIT_CLOSE
    assert out.measured.startswith("unexpected duplicates: term-extra")
    assert out.measured.endswith("; " + sb.CLOSE_NOT_MADE)  # the reason itself, not the by-hand text
    assert "a second agent is in the seat" in out.error and "master-succeed retire" not in out.error
    assert "Do not retire the predecessor and do not rerun boot --execute" in out.error
    assert NO_ACK in out.error
    if where == "last-gate":  # retire was called; the re-check at the close is before it
        assert "called retire with --execute" in out.error and "a gate stops it" in out.error


@pytest.mark.parametrize("fault", ["fail", "unlisted", "malformed"])
@pytest.mark.parametrize("where", ["close-recheck", "last-gate"])
def test_an_unmeasured_seat_stops_without_claiming_a_second_agent(where, fault):
    # The duplicates listing is the one after the seat listing in the close, or the last one.
    index = step_7_first_list() + 1 if where == "close-recheck" else clean_lists() - 1
    out = run_seat((False,), (index, fault))

    assert not out.closed and out.exit_code == sb.EXIT_CLOSE
    assert out.measured.endswith("; " + sb.CLOSE_NOT_MADE)
    assert MEASURED_NAMES_FAULT[fault] in out.measured
    assert "the duplicate re-check did not pass" in out.error
    assert "Retire nothing and do not rerun boot --execute" in out.error
    assert UNMEASURED_COMMAND in out.error
    assert "report its result and the reason above to the owner" in out.error
    assert NO_ACK in out.error
    assert "master-succeed retire" not in out.error
    assert "a second agent is in the seat" not in out.error


def test_the_unmeasured_seat_command_quotes_a_session_id_with_a_space():
    out = run_seat((False,), (clean_lists() - 1, "fail"), "own session")

    assert "--marker 'own session' --expect-predecessor term-pred" in out.error


# FACTS (mgm-87np.10, option B): a step 6 deadline miss on a transcript FIN reports the
# re-print count, the seconds since the last record outside a re-print, the seconds since the
# newest write to any watched file, and whether the pane changed, and nothing is excused. Real
# transcript files, a fake clock and a fake wall clock. One step is what the predecessor does
# at poll ``i + 1``; the FIN is on disk at poll 0. F1 the reported facts equal a count made
# from the steps; F2 every observable of boot (exit code, step statuses, orca commands) equals
# 43a8a63e's, whose step 6 loop is copied below.
import re  # noqa: E402
from datetime import datetime, timezone  # noqa: E402

from test_succession_transcript import (  # noqa: E402
    OTHER_MARKER, SCROLLED, THINKING, TOOL_CALL, Seat, assistant, hook_feedback, human)

FACT_QUIET, FACT_FIN_TIMEOUT = 6.0, 4.0
WALL0 = 1_800_000_000.0  # the FIN's time on the fake wall clock
NONE, TURN, BARE, PANE_ONLY = "none", "turn", "bare", "pane-only"
EXTRA, OTHER_NONCE, OTHER_TEXT, TOOL, PROMPT = "extra", "other-nonce", "other-text", "tool", "prompt"
FEEDBACK, THINKING_TURN = "feedback", "thinking-turn"  # a turn with no marker printed yet
REPRINT_STEPS = (NONE, TURN, BARE, PANE_ONLY)
OTHER_STEPS = (EXTRA, OTHER_NONCE, OTHER_TEXT, TOOL, PROMPT, FEEDBACK, THINKING_TURN)
GOAL_STATUS = {"type": "attachment", "attachment": {"type": "goal_status"}}
HOOK_SUMMARY = {"type": "system", "subtype": "stop_hook_summary"}
STEP_RECORDS = {
    FEEDBACK: (hook_feedback(),),
    THINKING_TURN: (hook_feedback(), THINKING),
    NONE: (), PANE_ONLY: (),
    TURN: (hook_feedback(), GOAL_STATUS, HOOK_SUMMARY, assistant(MARKER)),
    BARE: (hook_feedback(), assistant(MARKER)),
    EXTRA: (hook_feedback(), assistant("one more line\n" + MARKER)),
    OTHER_NONCE: (hook_feedback(), assistant(OTHER_MARKER)),
    OTHER_TEXT: (hook_feedback(), assistant("still working"), assistant(MARKER)),
    TOOL: (hook_feedback(), TOOL_CALL),
    PROMPT: (human("a person typed"),),
}
MARKER_PRINTS = {TURN: 1, BARE: 1}  # marker records inside turns that qualify as re-prints; the others are other activity
FACT_DOMAIN = REPRINT_STEPS + OTHER_STEPS
FACT_RANDOM_CASES, FACT_MAX_LEN, FACT_ENUM_MAX_LEN = 150, 6, 3


def iso(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


class FactsHost(Host):
    """The scrolled pane, a transcript that grows by step, and a wall clock that follows the fake clock."""

    def __init__(self, tmp_path, steps):
        super().__init__(frames=SCROLLED)
        self.steps, self.applied, self.log, self.seat = steps, 0, [], Seat(tmp_path)
        self.newest_mtime = WALL0  # the newest write to the only watched file
        self.seat.write({**assistant("workers: none\n" + MARKER), "timestamp": iso(WALL0)}, mtime=self.newest_mtime)

    def wall(self):
        return WALL0 + self.now

    def apply_due(self):
        due = int((self.now - self.sent_at) // sb.POLL_SECONDS) if self.sent else 0
        while self.applied < min(due, len(self.steps)):
            step = self.steps[self.applied]
            self.applied += 1
            self.log.append((step, self.wall()))
            for record in STEP_RECORDS[step]:
                self.newest_mtime = self.wall()
                self.seat.append({**record, "timestamp": iso(self.wall())}, mtime=self.newest_mtime)
            self.last_output += 0 if step == NONE else 1

    def facts_deps(self):
        def sleep(seconds):
            self.now += seconds
            self.apply_due()

        return self.seat.deps(self, wall=self.wall, sleep=sleep)


def reference_wait_quiet(request, deps, fin):
    """Step 6 of 43a8a63e (on main), copied: the unmodified loop the facts change must leave as it is."""

    handle, marker = request.predecessor_handle, fin.marker
    measure = sb._measurer(request, deps, fin)
    if fin.found is None:
        settled = lambda current: sb._marker_is_last(current[0], marker)  # noqa: E731
    else:
        settled = lambda current: tr.still_holds(fin.found, marker)  # noqa: E731
    deadline = deps.clock() + request.fin_timeout + request.quiet
    held = since = None
    restarts = 0
    while True:
        current = measure()
        if since is not None and current != held:
            since, restarts = None, restarts + 1
        if since is None and settled(current):
            held, since = current, deps.clock()
        if since is not None and deps.clock() - since >= request.quiet:
            break
        if deps.clock() >= deadline:
            raise sb.SuccessionError(
                "{0} never stayed quiet with {1} as its last answer line ({2} restarts; "
                "last measurement {3})".format(
                    "pane" if fin.found is None else "transcript or pane", marker, restarts,
                    sb._decided_by(current[1])))
        deps.sleep(min(sb.POLL_SECONDS, request.quiet))
    frame = held[0] if fin.found is None else None
    if restarts:
        found = tr.read_fin(fin.found.path, marker) if fin.found else None
        sb._emit_answer(deps, handle, fin.cursor, frame or fin.screen, found)
    sb._report_composer(deps, handle, frame)
    return (measure, held), "quiet for {0:g}s, restarts={1} ({2}; {3})".format(
        request.quiet, restarts, fin.source, sb._decided_by(held[1]))


ORIGINAL_MEASURER = sb._measurer


def excusing_measurer(request, deps, fin):
    """The mutant: a transcript that holds only re-prints after the FIN counts as unchanged."""

    real = ORIGINAL_MEASURER(request, deps, fin)

    def measure():
        stamps, pane = real()
        facts = tr.reprint_facts(fin.found.path, fin.marker)
        if facts is not None and facts.last_other_at == WALL0:
            return ("excused",), (sb.MODE_VALUE, 0)
        return stamps, pane

    return measure


def run_facts(tmp_path, steps, mutant=False, reference=False):
    host = FactsHost(tmp_path, tuple(steps))
    error, code = "", None
    with ExitStack() as patched:
        if reference:
            patched.enter_context(mock.patch.object(sb, "_wait_quiet", reference_wait_quiet))
        if mutant:
            patched.enter_context(mock.patch.object(sb, "_measurer", excusing_measurer))
        try:
            sb.boot(request(quiet=FACT_QUIET, fin_timeout=FACT_FIN_TIMEOUT), host.facts_deps())
        except sb.BootStepError as exc:
            error, code = str(exc), exc.exit_code
    return host, error, code


def observed(host, code):
    statuses = tuple((e["step"], e["status"]) for e in host.events if "step" in e)
    return code, statuses, tuple(host.commands)


def expected_facts(host):
    """The facts counted from the steps the host applied, not from the transcript reader."""

    reprints, last_counted = 0, False
    for step, _at in host.log:
        if not STEP_RECORDS[step]:
            continue  # nothing was written
        if step == PROMPT:  # a prompt joins the turn before it, which then is other activity
            reprints -= 1 if last_counted else 0
            last_counted = False
        else:
            last_counted = step in MARKER_PRINTS
            reprints += MARKER_PRINTS.get(step, 0)
    last_other = max([WALL0] + [at for step, at in host.log if step in OTHER_STEPS])
    moved = [at for step, at in host.log if step != NONE]
    changed = bool(moved) and host.wall() - max(moved) <= FACT_QUIET
    return (
        reprints, "{0:.1f}".format(host.wall() - last_other),
        "{0:.1f}".format(host.wall() - host.newest_mtime), "yes" if changed else "no")


def reported_facts(error):
    found = (
        re.search(r"after its first print: (\d+); ([\d.]+)s since the last timestamped record in the FIN transcript", error),
        re.search(r"; (-?[\d.]+)s since the newest write to a file boot watches", error),
        re.search(r"the pane changed in the last 6s: (yes|no)\n", error))
    if not all(found):
        return None
    return int(found[0].group(1)), found[0].group(2), found[1].group(1), found[2].group(1)


def f1(steps, tmp_path):
    host, error, code = run_facts(tmp_path, steps)
    if code != sb.EXIT_QUIET:
        return None  # closed, or stopped elsewhere: no deadline report to compare
    if reported_facts(error) != expected_facts(host):
        return f"F1: reported {reported_facts(error)}, counted {expected_facts(host)}: {error}"
    return None


def f2(steps, tmp_path, mutant=False):
    new = run_facts(tmp_path / "new", steps, mutant=mutant)
    old = run_facts(tmp_path / "old", steps, reference=True)
    if observed(new[0], new[2]) != observed(old[0], old[2]):
        return f"F2: outcome differs from 43a8a63e: {observed(new[0], new[2])[0]} vs {observed(old[0], old[2])[0]}"
    return None


def fact_cases():
    random_cases = seeded_sequences(
        FACT_DOMAIN, base_seed=RANDOM_BASE_SEED, count=FACT_RANDOM_CASES, min_len=1, max_len=FACT_MAX_LEN)
    enumerated = ((f"enum:{s}", s) for s in enumerate_sequences(FACT_DOMAIN, max_len=FACT_ENUM_MAX_LEN))
    return itertools.chain(random_cases, enumerated)


def per_case_dirs(tmp_path, prop):
    counter = itertools.count()
    return lambda steps: prop(tuple(steps), tmp_path / str(next(counter)))


@pytest.mark.parametrize("prop", [f1, f2], ids=["F1", "F2"])
def test_deadline_facts_match_an_independent_count_and_the_outcome_is_unchanged(prop, tmp_path):
    ran = check_property(per_case_dirs(tmp_path, prop), fact_cases())

    assert ran >= FACT_RANDOM_CASES


def test_the_generated_timelines_reach_both_a_close_and_a_deadline_miss(tmp_path):
    closes = run_facts(tmp_path / "closes", (NONE,))
    misses = run_facts(tmp_path / "misses", (TURN, TURN, TURN))

    assert closes[2] is None and misses[2] == sb.EXIT_QUIET


def test_a_mutant_that_excuses_reprints_changes_the_outcome_and_fails_the_identity_property(tmp_path):
    reprints_only = (TURN, TURN, TURN)
    kept = run_facts(tmp_path / "kept", reprints_only)
    excused = run_facts(tmp_path / "excused", reprints_only, mutant=True)

    assert kept[2] == sb.EXIT_QUIET and "terminal close" not in kept[0].calls
    assert excused[2] is None and "terminal close" in excused[0].calls
    with pytest.raises(AssertionError, match="F2: outcome differs from 43a8a63e"):
        check_property(per_case_dirs(tmp_path / "mutant", lambda s, d: f2(s, d, mutant=True)), fact_cases())


TICK = 10.0  # the fake clocks advance by this much at every read


class TickingClock:
    def __init__(self, first):
        self.next = first
        self.first = first

    def __call__(self):
        value, self.next = self.next, self.next + TICK
        return value


def test_the_deadline_facts_all_come_from_one_clock_reading(tmp_path):
    """Both clocks advance at every read. Facts read per fact would disagree with each other."""

    seat, host = Seat(tmp_path), Host(frames=SCROLLED)
    seat.write({**assistant("workers: none\n" + MARKER), "timestamp": iso(WALL0)}, mtime=WALL0 + TICK)
    clock, wall = TickingClock(500.0), TickingClock(WALL0 + 100.0)
    deps = seat.deps(host, clock=clock, wall=wall)
    fin = sb.Fin(MARKER, None, (), tr.TranscriptFin(str(seat.file), "x", (str(seat.file),)), 0.0)
    watch = sb._PaneWatch()
    watch.changed_at = clock.first - FACT_QUIET + 1.0  # a change inside the window at the first reading

    text = sb._deadline_facts(request(quiet=FACT_QUIET), deps, fin, watch)

    # The wall reading is WALL0 + 100: the record is dated at WALL0, the file was written at WALL0 + TICK.
    assert "100.0s since the last timestamped record" in text
    assert "90.0s since the newest write to a file boot watches" in text
    assert "the pane changed in the last 6s: yes" in text
    assert wall.next == WALL0 + 100.0 + TICK and clock.next == 500.0 + TICK  # each was read once


# --- BUG-27: one failed read after the retirement request must only delay the close ---------
#
# One step is the set of reads that fail at that poll: the --screen read, the terminal list,
# and (transcript FIN only) the transcript stamps, or ``still_holds`` alone. ``still_holds`` is
# read only when no window is running, so it can fail without the stamps failing. The
# predecessor has flushed and stays unchanged, so with no failure every poll is the same
# measurement and the first window closes. Polls past the sequence use ``rest``.
#
# P8 safety: a close needs a window of successful measurements with no failure in it.
# P9 liveness: failures that all end before poll T never stop a close.
# P10: a failed read that answers (the --cursor read on a screen FIN, ``read_fin`` after a
#      restart on a transcript FIN) changes neither the exit code nor the close, and prints a note.
# P11: when every read after the send fails, boot exits 45 or 46, never closes, and stops by
#      its deadlines; on a transcript FIN the report says the pane fact is unknown.

SCREEN_READ, LIST, STAMPS, HOLDS = "screen", "list", "transcript", "still_holds"
READ_KINDS = (SCREEN_READ, LIST, STAMPS, HOLDS)
NO_FAULT: frozenset = frozenset()
ALL_FAULTS = frozenset(READ_KINDS)
FAULT_TEXT = {SCREEN_READ: "screen broke", LIST: "list broke"}
STAMPS_TEXT, HOLDS_TEXT, ANSWER_TEXT = "stamps broke", "still_holds broke", "answer read broke"
NOTE_PREFIXES = ("answer not printed: ", "answer not refreshed: ")
ANSWER_FAULT_DOMAIN = (NO_FAULT, frozenset({LIST}))  # LIST after the first poll forces a restart
RESTART_PREFIX = (NO_FAULT, frozenset({LIST}))
FAULT_BASE_SEED = 20261226
FAULT_CASES = 300
FAULT_MAX_LEN = 9
FAULT_ENUM_MAX_LEN = 3
LIVE_MAX_LEN = 8  # every failure before poll 8: the window still ends before the step 6 deadline
STEP_5_LAST_POLL = int(request(quiet=QUIET).fin_timeout // sb.POLL_SECONDS)
STEP_5_SECONDS = request(quiet=QUIET).fin_timeout
STEP_6_SECONDS = STEP_5_SECONDS + QUIET  # from the start of step 6
FAULT_DOMAIN = tuple(
    frozenset(kind for kind, on in zip(READ_KINDS, bits) if on)
    for bits in itertools.product(BOOLS, repeat=len(READ_KINDS)))
SINGLE_FAULTS = (NO_FAULT,) + tuple(frozenset({kind}) for kind in READ_KINDS)
FAULT_MODES = [(name, last) for name in MODES for last in (NULL, VALUE_A)]
FAULT_IDS = [f"{name}-last={last}" for name, last in FAULT_MODES]


@dataclass(frozen=True)
class FaultOutcome:
    code: int
    error: str
    closed_poll: Optional[int]
    notes: int  # the notes a failed answer read prints
    injected_answer: int  # how many answering reads were made to fail
    stopped_at: float  # seconds after the send when boot ended


class FaultHost(Host):
    """The fake pane of ``test_succession_boot`` with failures injected after the send."""

    def __init__(self, faults, rest, last_output, transcript_mode, answer_fails):
        self.faults, self.rest = faults, rest
        self.transcript_mode = transcript_mode
        self.answer_fails = answer_fails
        self.closed_poll = None
        self.injected_answer = 0
        self.screen_attempts = 0
        super().__init__(last_output=last_output)

    def screen(self):
        if self.transcript_mode and self.screen_attempts == 1:
            return ["❯ " + (self.sent or "")] + NOT_YET + COMPOSER  # the transcript decides the FIN
        return super().screen()

    def poll(self):
        return int((self.now - self.sent_at) // sb.POLL_SECONDS)

    def fault(self):
        poll = self.poll()
        return self.faults[poll] if poll < len(self.faults) else self.rest

    def in_play(self):
        return self.sent is not None and not any(e.get("step") == 6 for e in self.events)

    def orca(self, command):
        if self.in_play():
            self.screen_attempts += "--screen" in command
            if "--cursor" in command and self.answer_fails:  # the answering read of a screen FIN
                self.injected_answer += 1
                return 1, "", ANSWER_TEXT
            kind = (
                SCREEN_READ if "--screen" in command
                else LIST if tuple(command[1:3]) == ("terminal", "list") else None)
            if kind in self.fault():
                return 1, "", FAULT_TEXT[kind]
        if command[2] == "close":
            self.closed_poll = self.poll()
        return super().orca(command)


@functools.lru_cache(maxsize=None)
def run_faults(
    faults: tuple, rest: frozenset, transcript_mode: bool, last, answer_fails: bool = False
) -> FaultOutcome:
    host = FaultHost(faults, rest, last, transcript_mode, answer_fails)
    deps = sb.BootDeps(**{**host.deps().__dict__, "projects": ("projects",)})
    fin = tr.TranscriptFin(TRANSCRIPT_PATH, "answer", (TRANSCRIPT_PATH,))

    def stamps(*_args):
        if host.in_play() and STAMPS in host.fault():
            raise OSError(STAMPS_TEXT)
        return ((TRANSCRIPT_PATH, 1, 0),)

    def holds(*_args):
        stamps()
        if host.in_play() and HOLDS in host.fault():
            raise OSError(HOLDS_TEXT)
        return True

    def read_fin(*_args):
        if host.in_play() and host.answer_fails:
            host.injected_answer += 1
            raise OSError(ANSWER_TEXT)
        return fin

    with ExitStack() as patched:
        if transcript_mode:
            patched.enter_context(mock.patch.object(tr, "find_fin", lambda *a: fin))
            patched.enter_context(mock.patch.object(tr, "read_fin", read_fin))
            patched.enter_context(mock.patch.object(tr, "still_holds", holds))
            patched.enter_context(mock.patch.object(tr, "quiet_stamps", stamps))
        else:
            patched.enter_context(mock.patch.object(tr, "find_fin", lambda *a: None))
        code, error = 0, ""
        try:
            sb.boot(request(quiet=QUIET), deps)
        except sb.BootStepError as exc:
            code, error = exc.exit_code, str(exc)
    notes = sum(
        str(e.get(sb.EVENT_NOTE, "")).startswith(NOTE_PREFIXES) for e in host.events)
    return FaultOutcome(
        code, error, host.closed_poll, notes, host.injected_answer, host.now - host.sent_at)


def fault_at(faults: tuple, rest: frozenset, poll: int) -> frozenset:
    return faults[poll] if poll < len(faults) else rest


def measurement_failed(fault: frozenset, transcript_mode: bool, last) -> bool:
    """Whether a step 6 measurement at a poll with ``fault`` raises, written out independently.

    A null lastOutputAt makes the raw screen the pane part, so a failed screen read is
    unreadable there on either FIN source; a transcript FIN reads no screen otherwise."""

    if LIST in fault:
        return True
    if transcript_mode:
        return STAMPS in fault or (SCREEN_READ in fault and last is None)
    return SCREEN_READ in fault


def fin_poll(faults: tuple, rest: frozenset, transcript_mode: bool) -> Optional[int]:
    """The poll that step 5 finds the FIN at, or None when it never does."""

    if transcript_mode:
        return 0
    for poll in range(STEP_5_LAST_POLL + 1):
        if SCREEN_READ not in fault_at(faults, rest, poll):
            return poll
    return None


def p8(faults, transcript_mode, last):
    out = run_faults(faults, NO_FAULT, transcript_mode, last)
    if out.closed_poll is None:
        return None
    start = out.closed_poll - WINDOW + 1
    if start < (fin_poll(faults, NO_FAULT, transcript_mode) or 0):
        return f"P8: closed at poll {out.closed_poll}, before {WINDOW} polls of measurements"
    for poll in range(start, out.closed_poll + 1):
        if measurement_failed(fault_at(faults, NO_FAULT, poll), transcript_mode, last):
            return f"P8: closed at poll {out.closed_poll} with a failed measurement at poll {poll}"
    if transcript_mode and HOLDS in fault_at(faults, NO_FAULT, start):
        return f"P8: the window started at poll {start}, where still_holds failed"  # read only at a start
    return None


def p9(faults, transcript_mode, last):
    if len(faults) > LIVE_MAX_LEN:
        return None
    out = run_faults(faults, NO_FAULT, transcript_mode, last)
    if out.code != 0 or out.closed_poll is None:
        return f"P9: failures before poll {len(faults)} stopped the boot: {out.code} {out.error}"
    return None


def p10(tail, transcript_mode, last):
    """The answering read fails at every call site; the sequence restarts the window first, so a
    transcript FIN reads ``read_fin`` for its answer too."""

    faults = RESTART_PREFIX + tuple(tail)
    baseline = run_faults(faults, NO_FAULT, transcript_mode, last)
    out = run_faults(faults, NO_FAULT, transcript_mode, last, answer_fails=True)
    if out.injected_answer == 0:
        return "P10: no answering read was made to fail"
    if (out.code, out.closed_poll) != (baseline.code, baseline.closed_poll):
        return (f"P10: a failed answer read changed {(baseline.code, baseline.closed_poll)} "
                f"to {(out.code, out.closed_poll)}: {out.error}")
    if out.notes != out.injected_answer or baseline.notes:
        return f"P10: {out.injected_answer} failed answer reads printed {out.notes} notes"
    return None


def blocks_window(fault: frozenset, transcript_mode: bool, last) -> bool:
    """A fault that never lets a window start: a failed measurement, or (transcript FIN) a
    failed still_holds, which is read exactly when no window is running."""

    return measurement_failed(fault, transcript_mode, last) or (transcript_mode and HOLDS in fault)


HOSTILE = {
    (mode, last): tuple(f for f in FAULT_DOMAIN if blocks_window(f, MODES[mode], last))
    for mode, last in FAULT_MODES}


def p11(faults, transcript_mode, last):
    out = run_faults(faults, ALL_FAULTS, transcript_mode, last, answer_fails=True)  # every read fails
    found_at = fin_poll(faults, ALL_FAULTS, transcript_mode)
    code = sb.EXIT_CONSENT if found_at is None else sb.EXIT_QUIET
    if out.closed_poll is not None or out.code != code:
        return f"P11: every read failed, but the boot ended {out.code} (closed at {out.closed_poll}): {out.error}"
    if not any(text in out.error for text in (*FAULT_TEXT.values(), STAMPS_TEXT, HOLDS_TEXT)):
        return f"P11: the failure text is not in the message: {out.error}"
    # Boot stops at the deadline, to the second: polls are whole multiples of POLL_SECONDS from
    # the send and both deadlines are, so no slack is needed. A failure never extends a deadline.
    limit = (STEP_5_SECONDS if found_at is None else found_at * sb.POLL_SECONDS + STEP_6_SECONDS)
    if out.stopped_at > limit:
        return f"P11: stopped at {out.stopped_at}s, after the {limit}s deadline"
    if transcript_mode and sb.PANE_UNKNOWN not in out.error:
        return f"P11: the deadline report does not call the pane fact unknown: {out.error}"
    return None


def domain_for(name: str, mode: str, last) -> tuple:
    if name == "P10":
        return ANSWER_FAULT_DOMAIN
    return HOSTILE[(mode, last)] if name == "P11" else FAULT_DOMAIN


FAULT_PROPERTIES = {"P8": p8, "P9": p9, "P10": p10, "P11": p11}


def fault_prop(name: str, mode: str, last):
    prop = FAULT_PROPERTIES[name]
    return lambda steps: prop(tuple(steps), MODES[mode], last)


@pytest.mark.parametrize("name", FAULT_PROPERTIES)
@pytest.mark.parametrize("mode,last", FAULT_MODES, ids=FAULT_IDS)
def test_random_failure_timelines_hold_the_property(name, mode, last):
    cases = seeded_sequences(
        domain_for(name, mode, last), base_seed=FAULT_BASE_SEED, count=FAULT_CASES, min_len=1,
        max_len=FAULT_MAX_LEN)
    ran = check_property(fault_prop(name, mode, last), cases)
    assert ran == FAULT_CASES, f"seeds {FAULT_BASE_SEED}..{FAULT_BASE_SEED + FAULT_CASES - 1}"


@pytest.mark.parametrize("name", FAULT_PROPERTIES)
@pytest.mark.parametrize("mode,last", FAULT_MODES, ids=FAULT_IDS)
def test_every_short_single_failure_timeline_holds_the_property(name, mode, last):
    domain = {
        "P10": ANSWER_FAULT_DOMAIN,
        "P11": tuple(f for f in SINGLE_FAULTS if f in HOSTILE[(mode, last)]),
    }.get(name, SINGLE_FAULTS)
    cases = ((f"enum:{s}", s) for s in enumerate_sequences(domain, max_len=FAULT_ENUM_MAX_LEN))
    ran = check_property(fault_prop(name, mode, last), cases)
    assert ran == sum(len(domain) ** n for n in range(1, FAULT_ENUM_MAX_LEN + 1))


@pytest.mark.parametrize("mode,last", FAULT_MODES, ids=FAULT_IDS)
def test_the_failure_domain_reaches_a_close_a_delay_and_both_stops(mode, last):
    transcript_mode = MODES[mode]
    clean = run_faults((NO_FAULT,), NO_FAULT, transcript_mode, last)
    delayed = run_faults((frozenset({LIST}), NO_FAULT), NO_FAULT, transcript_mode, last)
    broken = run_faults((ALL_FAULTS,), ALL_FAULTS, transcript_mode, last)

    assert clean.closed_poll == WINDOW - 1
    assert delayed.closed_poll == WINDOW  # the failed poll only moved the window by one poll
    assert broken.closed_poll is None
    assert broken.code == (sb.EXIT_QUIET if transcript_mode else sb.EXIT_CONSENT)


@pytest.mark.parametrize("mode,last", FAULT_MODES, ids=FAULT_IDS)
def test_the_answer_failure_reaches_every_call_site_in_each_mode(mode, last):
    # A screen FIN prints the answer at the FIN poll and again after a restart; a transcript FIN
    # reads read_fin only after a restart.
    out = run_faults(RESTART_PREFIX, NO_FAULT, MODES[mode], last, answer_fails=True)

    assert out.closed_poll is not None
    assert out.notes == out.injected_answer == (1 if MODES[mode] else 2)


@pytest.mark.parametrize("last", [NULL, VALUE_A])
def test_a_still_holds_failure_alone_never_starts_a_window(last):
    # still_holds is read only while no window runs: here it fails on the first poll only.
    only_holds = (frozenset({HOLDS}),)
    out = run_faults(only_holds, NO_FAULT, True, last)

    assert out.code == 0 and out.closed_poll == WINDOW  # the window starts one poll late


@pytest.mark.parametrize("last", [NULL, VALUE_A])
def test_a_failed_measurement_makes_the_pane_fact_unknown(last):
    out = run_faults((NO_FAULT,), frozenset({LIST}), True, last)

    assert out.code == sb.EXIT_QUIET and "the pane changed in the last 6s: " + sb.PANE_UNKNOWN in out.error


def test_a_null_last_output_deadline_names_the_last_read_error():
    # A null lastOutputAt turns a failed screen read into an unreadable pane part, not an
    # exception: the report still names the read error and calls the measurement completed.
    broken = frozenset({SCREEN_READ})
    out = run_faults((NO_FAULT,), broken, True, NULL)

    assert out.code == sb.EXIT_QUIET
    assert "last completed measurement mode=screen (read failed or empty)" in out.error
    assert "; the last measurement failed: orca terminal read failed: " + FAULT_TEXT[SCREEN_READ] in out.error
    assert "last successful" not in out.error


# --- BUG-29: one retirement request per predecessor across reruns and concurrent boots ---------
#
# One step is one boot run at the same predecessor handle: (outcome, pid offset, --new-request,
# a second boot starts while this one runs). The pane is shared by every run of a case, and it
# answers the newest marker it was asked for, so a resumed run finds the FIN of the request an
# earlier run sent. A sequence ends at its first run that closes the predecessor. A run outcome
# is where it stops: step 5 (no answer), step 6 (never quiet), a send that reaches the pane and
# then fails, or a close. Every sequence runs twice: the FIN is on the screen, or only in a
# transcript that ``find_fin`` keeps when it changed at or after the ``sent_at`` it is given, so
# a resume that used a new ``sent_at`` would not see the FIN of the request it waits for.
# Where fcntl is missing the second boot is not started: the lock is the one thing absent there.
#
# P12: without --new-request and with the handle and pid of the outstanding request, a run sends
#      nothing, and a second boot that starts during a run sends and closes nothing (exit 48).
# P13: no run closes before its own step 6 window has passed, a resumed run included.
# P14: a record whose pid differs, or --new-request, never suppresses the send.
# P15: a run that closes leaves no record and a failed run leaves one; a run that is answered
#      and quiet closes, a resumed run included.

FAIL_AT_5, FAIL_AT_6, SUCCEED, SEND_FAILS = "fail5", "fail6", "succeed", "send-fails"
OUTCOMES = (FAIL_AT_5, FAIL_AT_6, SUCCEED, SEND_FAILS)
PIDS = (0, 1)  # offset from the predecessor pid the request is for
RunStep = tuple[str, int, bool, bool]
RUN_DOMAIN: tuple[RunStep, ...] = tuple(itertools.product(OUTCOMES, PIDS, (False, True), (False, True)))
ONCE_BASE_SEED = 20261227
ONCE_CASES = 300
ONCE_MAX_LEN = 6
ONCE_ENUM_MAX_LEN = 2
BASE_PID = 4242
NEVER_QUIET = 10**6
# The same file runs against the base source, so it names what the fix adds only where it exists:
# on the base a run keeps no record, a --new-request step is a plain run, and no lock is expected,
# and a property then fails by its own assertion, not by an AttributeError or a TypeError.
HAS_RECORDS = "record_dir" in sb.BootDeps.__dataclass_fields__
HAS_NEW_REQUEST = "new_request" in sb.BootRequest.__dataclass_fields__
RECORD_SUFFIX = getattr(sb, "RECORD_SUFFIX", ".json")
EXIT_LOCKED = getattr(sb, "EXIT_LOCKED", 48)


def lock_guard_absent() -> bool:
    """True on a platform without fcntl. The base has no lock to be absent, so it is False there."""

    return getattr(sb, "fcntl", None) is None and hasattr(sb, "_predecessor_lock")


@dataclass(frozen=True)
class RunTrace:
    step: RunStep
    code: int
    sends: int  # requests this run typed into the predecessor
    closed_at: Optional[float]  # seconds into this run when the close call was made
    record_after: bool
    nested_code: Optional[int]  # exit code of the boot that started during this run
    nested_calls: int  # orca calls that second boot made


class Pane:
    """What the predecessor pane holds across the runs of one case."""

    def __init__(self):
        self.markers: list[str] = []
        self.answered_at: dict[str, float] = {}  # marker -> wall time the transcript FIN landed
        self.issued = itertools.count()
        self.last_nonce = ""

    def nonce(self) -> str:
        self.last_nonce = f"n{next(self.issued):03d}"
        return self.last_nonce


class RunHost(Host):
    def __init__(self, pane, step, transcript_mode, run_index):
        outcome, _offset, _new, concurrent = step
        self.pane, self.outcome = pane, outcome
        self.concurrent = concurrent and not lock_guard_absent()
        self.transcript_mode, self.run_index = transcript_mode, run_index
        self.run_sends = 0
        self.closed_at = None
        self.nested_code = None
        self.nested_calls = 0
        self.in_nested = False
        self.deps_for_nested = None
        self.request_for_nested = None
        super().__init__(
            restarts=NEVER_QUIET if outcome == FAIL_AT_6 else 0,
            table=tuple(sb.ProcessRow(BASE_PID + offset, 1, "claude") for offset in PIDS))
        self.sent = "an earlier request" if pane.markers else None  # a restart needs a request out

    def wall(self):
        return 100.0 * (self.run_index + 1) + self.now  # runs stay inside --resume-max-age

    def answers_now(self):
        return bool(self.pane.markers) and self.outcome != FAIL_AT_5

    def screen(self):
        lines = ["❯ " + (self.sent or "")]
        if self.transcript_mode:
            lines += NOT_YET  # the FIN is only in the transcript
        elif self.answers_now():
            lines += ["⏺ flushed", "⏺ " + sb.MARKER_PREFIX + "-" + self.pane.markers[-1], "",
                      "✻ Baked for 3s"]
        return lines + COMPOSER

    def orca(self, command):
        if self.in_nested:
            self.nested_calls += 1
        elif self.concurrent and self.nested_code is None:
            self.run_nested()  # the first call of this run: the lock is held from here on
        verb = tuple(command[1:3])
        if verb == ("terminal", "send") and not self.in_nested:
            self.run_sends += 1
            self.pane.markers.append(self.pane.last_nonce)
            self.pane.answered_at[self.pane.last_nonce] = self.wall() + 1.0
            if self.outcome == SEND_FAILS:  # the text reached the pane, the call still failed
                self.calls.append("terminal send")
                return 1, "", "send refused"
        if verb == ("terminal", "close") and not self.in_nested:
            self.closed_at = self.now
        return super().orca(command)

    def run_nested(self):
        self.in_nested = True
        try:
            sb.boot(self.request_for_nested, self.deps_for_nested)
            self.nested_code = 0
        except sb.BootStepError as exc:
            self.nested_code = exc.exit_code
        finally:
            self.in_nested = False


def run_one(pane, step, record_dir, transcript_mode, run_index) -> RunTrace:
    outcome, offset, new_request, _concurrent = step
    host = RunHost(pane, step, transcript_mode, run_index)
    deps = sb.BootDeps(**{
        **host.deps().__dict__, "orca": host.orca, "nonce": pane.nonce, "wall": host.wall,
        "projects": ("projects",) if transcript_mode else (),
        **({"record_dir": record_dir} if HAS_RECORDS else {})})
    request_fields = dict(
        quiet=QUIET, predecessor_pid=BASE_PID + offset,
        **({"new_request": new_request} if HAS_NEW_REQUEST else {}))
    host.deps_for_nested = deps
    host.request_for_nested = request(**request_fields)
    fin = tr.TranscriptFin(TRANSCRIPT_PATH, "answer", (TRANSCRIPT_PATH,))

    def find_fin(_dirs, _seat, marker, sent_at, _own_session=""):
        nonce = marker.removeprefix(sb.MARKER_PREFIX + "-")
        landed = pane.answered_at.get(nonce)
        answered = host.answers_now() and nonce == pane.markers[-1]
        return fin if answered and landed is not None and sent_at <= landed else None

    code = 0
    with ExitStack() as patched:
        if transcript_mode:
            patched.enter_context(mock.patch.object(tr, "find_fin", find_fin))
            patched.enter_context(mock.patch.object(tr, "read_fin", lambda *a: fin))
            patched.enter_context(mock.patch.object(tr, "still_holds", lambda *a: True))
            patched.enter_context(mock.patch.object(
                tr, "quiet_stamps", lambda *a: ((TRANSCRIPT_PATH, FIRST_STAMP, 0),)))
        try:
            sb.boot(request(**request_fields), deps)
        except sb.BootStepError as exc:
            code = exc.exit_code
    return RunTrace(
        step, code, host.run_sends, host.closed_at, any(record_dir.glob("*" + RECORD_SUFFIX)),
        host.nested_code, host.nested_calls)


@functools.lru_cache(maxsize=None)
def run_sequence(steps: tuple[RunStep, ...], transcript_mode: bool = False) -> tuple[RunTrace, ...]:
    pane, traces = Pane(), []
    with tempfile.TemporaryDirectory() as directory:
        for index, step in enumerate(steps):
            traces.append(run_one(pane, step, Path(directory), transcript_mode, index))
            if traces[-1].code == 0:
                break
    return tuple(traces)


def expected_resumes(traces) -> list[bool]:
    """Per run: does an outstanding request with this run's pid exist? Written out from the
    contract, not from the implementation: a run that reached step 5 leaves its request's pid."""

    held, resumes = None, []
    for trace in traces:
        outcome, offset, new_request, _concurrent = trace.step
        resumes.append(held == offset and not new_request)
        held = None if trace.code == 0 else offset
    return resumes


def p12(steps, transcript_mode):
    traces = run_sequence(tuple(steps), transcript_mode)
    for trace, resumes in zip(traces, expected_resumes(traces)):
        if resumes and trace.sends:
            return f"P12: a second request was sent by {trace.step}"
        locked = trace.nested_code == EXIT_LOCKED and not trace.nested_calls
        if not lock_guard_absent() and trace.step[3] and not locked:
            return f"P12: a boot during {trace.step} exited {trace.nested_code} after {trace.nested_calls} calls"
    return None


def p13(steps, transcript_mode):
    for trace in run_sequence(tuple(steps), transcript_mode):
        if trace.closed_at is not None and trace.closed_at < QUIET:
            return f"P13: {trace.step} closed {trace.closed_at}s into the run, inside the {QUIET}s window"
    return None


def p14(steps, transcript_mode):
    traces = run_sequence(tuple(steps), transcript_mode)
    for trace, resumes in zip(traces, expected_resumes(traces)):
        if not resumes and trace.sends != 1:
            return f"P14: {trace.step} had no matching record and sent {trace.sends} requests"
    return None


def p15(steps, transcript_mode):
    for trace in run_sequence(tuple(steps), transcript_mode):
        if trace.code == 0 and trace.record_after:
            return f"P15: {trace.step} closed and left a record"
        if trace.code != 0 and not trace.record_after:
            return f"P15: {trace.step} failed with exit {trace.code} and left no record"
        if trace.step[0] == SUCCEED and trace.code != 0:
            return f"P15: {trace.step} was answered and quiet but exited {trace.code}"
    return None


ONCE_PROPERTIES = {"P12": p12, "P13": p13, "P14": p14, "P15": p15}


@pytest.mark.parametrize("mode", MODES)
@pytest.mark.parametrize("name", ONCE_PROPERTIES)
def test_random_run_sequences_hold_the_once_property(name, mode):
    cases = seeded_sequences(
        RUN_DOMAIN, base_seed=ONCE_BASE_SEED, count=ONCE_CASES, min_len=1, max_len=ONCE_MAX_LEN)
    ran = check_property(lambda steps: ONCE_PROPERTIES[name](steps, MODES[mode]), cases)
    assert ran == ONCE_CASES, f"seeds {ONCE_BASE_SEED}..{ONCE_BASE_SEED + ONCE_CASES - 1}"


@pytest.mark.parametrize("mode", MODES)
@pytest.mark.parametrize("name", ONCE_PROPERTIES)
def test_every_short_run_sequence_holds_the_once_property(name, mode):
    cases = ((f"enum:{s}", s) for s in enumerate_sequences(RUN_DOMAIN, max_len=ONCE_ENUM_MAX_LEN))
    ran = check_property(lambda steps: ONCE_PROPERTIES[name](steps, MODES[mode]), cases)
    assert ran == sum(len(RUN_DOMAIN) ** n for n in range(1, ONCE_ENUM_MAX_LEN + 1))


@pytest.mark.parametrize("mode", MODES)
def test_the_run_domain_reaches_a_resume_a_stale_record_and_a_failed_send(mode):
    transcript_mode = MODES[mode]
    resume = run_sequence(((FAIL_AT_6, 0, False, False), (SUCCEED, 0, False, False)), transcript_mode)
    stale = run_sequence(((FAIL_AT_6, 0, False, False), (SUCCEED, 1, False, False)), transcript_mode)
    failed_send = run_sequence(((SEND_FAILS, 0, False, False), (SUCCEED, 0, False, False)), transcript_mode)

    assert [t.sends for t in resume] == [1, 0] and resume[-1].code == 0
    assert [t.sends for t in stale] == [1, 1] and stale[-1].code == 0
    assert [t.sends for t in failed_send] == [1, 0] and failed_send[-1].code == 0
    assert failed_send[0].code == sb.EXIT_CONSENT and failed_send[0].record_after


def test_the_run_domain_reaches_a_refused_second_boot():
    if lock_guard_absent():
        pytest.skip("no fcntl: the concurrency guard is absent on this platform")
    refused = run_sequence(((SUCCEED, 0, False, True),))

    assert refused[0].nested_code == EXIT_LOCKED and refused[0].nested_calls == 0
