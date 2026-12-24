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
from contextlib import ExitStack
from dataclasses import dataclass
from typing import Optional
from unittest import mock

import pytest

from master_runtime.core import succession_boot as sb
from master_runtime.core import succession_transcript as tr
from property_support import check_property, enumerate_sequences, seeded_sequences
from test_succession_boot import ANSWER, COMPOSER, MARKER, WORKSPACE, Host, request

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


@functools.lru_cache(maxsize=None)
def run_boot(steps: tuple[Step, ...], transcript_mode: bool) -> Outcome:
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
