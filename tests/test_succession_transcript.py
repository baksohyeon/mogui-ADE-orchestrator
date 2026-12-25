"""Step 5 and 6 of ``master-succeed boot`` read the FIN from the predecessor's transcript.

Every transcript here is written by hand; nothing is copied from a real session.
"""

from __future__ import annotations

import json
import os
import re
import sys
from datetime import datetime
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))

from test_succession_boot import COMPOSER, MARKER, PRED, SEAT, Host, request  # noqa: E402

from master_runtime.core import succession_boot as sb  # noqa: E402
from master_runtime.core import succession_transcript as st  # noqa: E402

SCROLLED = lambda seconds: [str(n) for n in range(30)]  # noqa: E731
RESUMED = "9f1c2d3e-resumed.jsonl"
CODEX_PROCESS = sb.ProcessInfo("ttys009", "codex", "tab-p:leaf-p")
SMALL_TAIL = 300
SHORT_FIN_TIMEOUT = 6.0


def assistant(text):
    return {"type": "assistant", "message": {"role": "assistant",
            "content": [{"type": "text", "text": text}]}}


def human(text):
    return {"type": "user", "message": {"role": "user", "content": text}}


def tool_result(text):
    return {"type": "user", "message": {"role": "user", "content": [
        {"type": "tool_result", "tool_use_id": "t1", "content": text}]}}


def hook_feedback():
    # Real feedback records carry isMeta; a fixture without it is a shape that does not occur.
    return {**human("Stop hook feedback:\n- rewrite the answer without a long dash"),
            "isMeta": True}


ANSWER_WITH_MARKER = assistant("workers: none\n" + MARKER)
OTHER_MARKER = "SUCCESSOR-FIN-beef"  # another nonce: not this run's FIN
TOOL_CALL = {"type": "assistant", "message": {"role": "assistant", "content": [
    {"type": "tool_use", "id": "t1", "name": "Tool", "input": {}}]}}
THINKING = {"type": "assistant", "message": {"role": "assistant", "content": [
    {"type": "thinking", "thinking": "x"}]}}


class Seat:
    """A projects directory with the seat's folder, and the deps that point at it."""

    def __init__(self, tmp_path, name=RESUMED):
        self.projects = tmp_path / "projects"
        self.folder = self.projects / st.workspace_dir_name(SEAT)
        self.folder.mkdir(parents=True)
        self.file = self.folder / name

    def write(self, *records, mtime=2000):
        self.file.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in records), encoding="utf-8")
        os.utime(self.file, (mtime, mtime))

    def append(self, record, mtime):
        with self.file.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(record) + "\n")
        os.utime(self.file, (mtime, mtime))

    def deps(self, host, **changes):
        base = host.deps()
        values = {**base.__dict__, "projects": (str(self.projects),),
                  "wall": lambda: 1000.0, **changes}
        return sb.BootDeps(**values)


def scrolled_host(**options):
    return Host(frames=SCROLLED, **options)


def run(host, deps, **changes):
    sb.boot(request(**changes), deps)


def refused(host, deps, code=sb.EXIT_CONSENT, **changes):
    changes = {"fin_timeout": SHORT_FIN_TIMEOUT, **changes}
    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(**changes), deps)
    assert caught.value.exit_code == code
    assert "terminal close" not in host.calls
    return str(caught.value)


def step_lines(host):
    return {e["step"]: e["measured"] for e in host.events if "step" in e}


def test_scrolled_screen_with_marker_in_transcript_is_accepted_and_closed(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(human("earlier"), ANSWER_WITH_MARKER)

    run(host, seat.deps(host))

    lines = step_lines(host)
    assert host.closed and "transcript " + RESUMED in lines[5]
    assert "quiet for 6s" in lines[6] and "transcript " + RESUMED in lines[6]
    shown = next(sb.format_event(e) for e in host.events if "answer" in e)
    assert "answer from the predecessor's transcript" in shown and MARKER in shown


def test_good_path_wall_time_with_a_fake_predecessor_that_answers_at_once(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)

    run(host, seat.deps(host))

    # The fake clock only moves when boot sleeps: the quiet window, not the read, is the wait.
    assert host.closed and host.now <= 6.0 + 2 * sb.POLL_SECONDS


def test_screen_still_decides_when_it_shows_the_marker(tmp_path):
    seat, host = Seat(tmp_path), Host()

    run(host, seat.deps(host))

    assert step_lines(host)[5].endswith("(screen)") and host.closed


def test_marker_only_in_the_request_is_refused(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(human("end with " + MARKER))

    refused(host, seat.deps(host))


def test_assistant_answer_followed_by_a_human_prompt_is_refused(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, human("one more thing"))

    refused(host, seat.deps(host))


def test_assistant_answer_followed_by_a_tool_call_is_refused(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    call = {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t1"}]}}
    seat.write(ANSWER_WITH_MARKER, call)

    refused(host, seat.deps(host))


def test_tool_results_and_system_records_do_not_replace_the_answer(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, tool_result("ok"), {"type": "system", "subtype": "hook"},
               {"type": "attachment"})

    run(host, seat.deps(host))

    assert host.closed


def test_stop_hook_feedback_then_a_rewrite_ending_with_the_marker_is_accepted(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, hook_feedback(), assistant("rewritten\n" + MARKER))

    run(host, seat.deps(host))

    assert host.closed


def test_stop_hook_feedback_then_a_rewrite_without_the_marker_is_refused(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, hook_feedback(), assistant("rewritten, no marker"))

    refused(host, seat.deps(host))


def test_transcript_named_differently_from_the_session_id_is_found(tmp_path):
    seat, host = Seat(tmp_path, name="a-new-file-after-resume.jsonl"), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)

    run(host, seat.deps(host), session_id="own-session")

    assert "a-new-file-after-resume.jsonl" in step_lines(host)[5]


def test_transcript_older_than_the_request_is_not_a_candidate(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, mtime=500)

    refused(host, seat.deps(host))


def test_transcript_growing_during_quiet_restarts_the_window(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    sleeps = []

    def sleep(seconds):
        host.now += seconds
        sleeps.append(seconds)
        if len(sleeps) == 2:
            seat.append(assistant("a late line\n" + MARKER), mtime=3000)

    run(host, seat.deps(host, sleep=sleep))

    assert host.closed and "restarts=1" in step_lines(host)[6]


def test_pane_output_during_transcript_quiet_restarts_the_window(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host(restarts=2)
    seat.write(ANSWER_WITH_MARKER)

    run(host, seat.deps(host))

    assert host.closed and "restarts=" in step_lines(host)[6]
    assert "restarts=0" not in step_lines(host)[6]


def test_no_transcript_and_a_scrolled_screen_fails_naming_the_searched_directories(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()

    message = refused(host, seat.deps(host))

    assert "no answer ending" in message and str(seat.folder) in message
    assert message.count(str(seat.folder)) == 2  # the reason and the by-hand text


def test_codex_predecessor_keeps_the_screen_path_and_says_so(tmp_path):
    seat = Seat(tmp_path)
    host = scrolled_host(process=CODEX_PROCESS)
    seat.write(ANSWER_WITH_MARKER)

    message = refused(host, seat.deps(host))

    assert "no transcript is read for a codex predecessor" in message


def test_composer_with_unsent_text_under_a_titled_rule_is_printed(tmp_path):
    titled = ' Read and follow the kickoff at "/seat/kickoff.md" ─'
    composer = ["", titled, "❯ half a sentence the owner typed", "─" * 40, "  status"]
    host = Host()
    host.screen = lambda: ["⏺ " + MARKER, ""] + composer if host.sent else composer

    run(host, Seat(tmp_path).deps(host))

    notes = [sb.format_event(e) for e in host.events if "note" in e]
    assert notes == ["predecessor composer holds unsent text: half a sentence the owner typed"]
    assert host.closed


def test_empty_composer_prints_no_note(tmp_path):
    host = Host()

    run(host, Seat(tmp_path).deps(host))

    assert not [e for e in host.events if "note" in e]


def test_wrapped_composer_text_is_joined():
    lines = COMPOSER[:2] + ["❯ first part", "  second part"] + COMPOSER[1:2]

    assert sb.composer_text(lines) == "first part second part"


def test_stop_hook_feedback_after_the_answer_means_the_predecessor_is_made_to_continue(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, hook_feedback())

    refused(host, seat.deps(host))


def test_thinking_only_record_after_the_answer_is_unfinished(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    thinking = {"type": "assistant", "message": {"content": [
        {"type": "thinking", "thinking": "one more check"}]}}
    seat.write(ANSWER_WITH_MARKER, thinking)

    refused(host, seat.deps(host))


@pytest.mark.parametrize("separator", ["\u2028", "\u2029", "\u0085"])
def test_separators_inside_a_later_user_prompt_do_not_hide_it(tmp_path, separator):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, human("hi" + separator + "there"))

    refused(host, seat.deps(host))


def test_separator_inside_a_later_tool_call_does_not_hide_it(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    call = {"type": "assistant", "message": {"content": [
        {"type": "tool_use", "id": "t1", "input": {"command": "a\u2029b"}}]}}
    seat.write(ANSWER_WITH_MARKER, call)

    refused(host, seat.deps(host))


def test_separator_inside_the_answer_does_not_fake_a_marker_line(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(assistant("still working\u2028" + MARKER))

    refused(host, seat.deps(host))


def test_half_written_last_line_is_unfinished_until_it_parses(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    with seat.file.open("a", encoding="utf-8") as handle:
        handle.write('{"type": "user", "message": {"role": "user", "content": "hal')
    os.utime(seat.file, (2000, 2000))

    refused(host, seat.deps(host))


def test_a_bad_line_in_the_middle_is_still_skipped(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(assistant("early"))
    with seat.file.open("a", encoding="utf-8") as handle:
        handle.write("not json\n" + json.dumps(ANSWER_WITH_MARKER) + "\n")
    os.utime(seat.file, (2000, 2000))

    run(host, seat.deps(host))

    assert host.closed


def test_older_unrelated_session_does_not_hide_the_predecessor_transcript(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, mtime=3000)
    other = seat.folder / "another-session.jsonl"
    other.write_text(json.dumps(assistant("unrelated work")) + "\n", encoding="utf-8")
    os.utime(other, (2000, 2000))

    run(host, seat.deps(host))

    assert host.closed and RESUMED in step_lines(host)[5]


def test_newer_session_without_the_marker_supersedes_the_predecessor_fin(tmp_path):
    seat = Seat(tmp_path)
    seat.write(ANSWER_WITH_MARKER, mtime=2000)
    other = seat.folder / "another-session.jsonl"
    other.write_text(json.dumps(assistant("unrelated work")) + "\n", encoding="utf-8")
    os.utime(other, (3000, 3000))
    args = ((str(seat.projects),), SEAT, MARKER, 0.0)

    assert st.find_fin(*args) is None
    assert st.superseded_fin(*args) == (str(seat.file), str(other))
    assert st.find_fin(*args, own_session="another-session") is not None


def test_answer_line_ending_in_a_rule_glyph_is_not_a_composer_box():
    frame = ["⏺ " + MARKER, "table ─", "❯ quoted from the answer", "more answer after the marker"]

    assert not sb._marker_is_last(frame, MARKER)
    assert sb.composer_text(frame) == ""


def test_composer_must_end_in_a_bare_rule_with_only_status_lines_after_it():
    titled = ["⏺ " + MARKER, "", ' Read the kickoff ─', "❯ typed", "─" * 30, "  status one"]

    assert sb._marker_is_last(titled, MARKER)
    assert sb.composer_text(titled) == "typed"


def test_image_only_prompt_after_the_answer_is_a_human_prompt(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    image = {"type": "user", "message": {"role": "user", "content": [
        {"type": "image", "source": {"type": "base64", "data": "AAAA"}}]}}
    seat.write(ANSWER_WITH_MARKER, image)

    refused(host, seat.deps(host))


def test_seat_path_is_normalized_like_the_predecessors_working_directory(tmp_path):
    real = tmp_path / "real"
    real.mkdir()
    link = tmp_path / "link"
    link.symlink_to(real)

    expected = st.workspace_dir_name(str(real.resolve()))
    assert st.workspace_dir_name(str(link)) == expected
    assert st.workspace_dir_name(str(link) + "/") == expected


def test_projects_directories_are_deduplicated_by_resolved_path(tmp_path):
    shared = tmp_path / "home" / ".claude" / "projects"
    shared.mkdir(parents=True)
    profile = tmp_path / "profile"
    profile.mkdir()
    (profile / "projects").symlink_to(shared)

    found = st.projects_dirs({"CLAUDE_CONFIG_DIR": str(profile)}, str(tmp_path / "home"))

    assert len(found) == 1


def test_a_tail_read_finds_the_answer_in_a_large_transcript(tmp_path, monkeypatch):
    monkeypatch.setattr(st, "TAIL_BYTES", SMALL_TAIL)
    seat, host = Seat(tmp_path), scrolled_host()
    filler = [assistant("x" * 80) for _ in range(40)]
    seat.write(*filler, ANSWER_WITH_MARKER)

    run(host, seat.deps(host))

    assert host.closed


def test_a_tail_without_a_conversational_record_falls_back_to_the_whole_file(tmp_path, monkeypatch):
    monkeypatch.setattr(st, "TAIL_BYTES", SMALL_TAIL)
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, {"type": "system", "subtype": "x", "pad": "p" * 900})

    run(host, seat.deps(host))

    assert host.closed


def test_by_hand_text_for_a_codex_predecessor_does_not_send_the_operator_to_a_transcript(tmp_path):
    seat = Seat(tmp_path)
    host = scrolled_host(process=CODEX_PROCESS)

    message = refused(host, seat.deps(host))

    by_hand = message.split("by hand:")[1]
    assert "transcript" not in by_hand and ".jsonl" not in by_hand and "screen" in by_hand


def test_an_unreadable_newer_candidate_stops_instead_of_accepting_the_older_fin(tmp_path):
    # Failing open here would accept the older FIN past a newer transcript that may be a new session.
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, mtime=2000)
    broken = seat.folder / "zz-unreadable.jsonl"
    broken.mkdir()
    os.utime(broken, (3000, 3000))

    message = refused(host, seat.deps(host))

    assert "zz-unreadable.jsonl" in message


def test_a_newer_candidate_that_vanished_is_skipped_and_the_older_fin_is_accepted(tmp_path, monkeypatch):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, mtime=2000)
    gone = seat.folder / "zz-gone.jsonl"
    write_at(gone, 3000)
    real = st.read_fin

    def read_fin(path, marker):
        if path == str(gone):
            raise FileNotFoundError(path)
        return real(path, marker)

    monkeypatch.setattr(st, "read_fin", read_fin)

    run(host, seat.deps(host))

    assert host.closed and RESUMED in step_lines(host)[5]


def test_the_rerun_advice_is_withheld_when_the_own_transcript_is_older_than_the_request(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, mtime=2000)
    write_at(seat.folder / "own-session.jsonl", 500)  # named by --session-id, written before the send
    write_at(seat.folder / "another-session.jsonl", 3000)

    message = refused(host, seat.deps(host), session_id="own-session")

    assert "a transcript named by --session-id own-session was found" in message


def test_a_block_whose_type_is_not_a_string_does_not_abort_the_boot(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    odd = {"type": "assistant", "message": {"content": [{"type": []}, {"type": {"a": 1}}]}}
    seat.write(ANSWER_WITH_MARKER, odd)

    run(host, seat.deps(host))

    assert host.closed


def test_transcript_growing_between_the_window_and_the_close_call_is_not_closed(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    real = host.orca
    lists = []

    def orca(command):
        # The third list after the window is the one right before the close call.
        if command[2] == "list" and any(e.get("step") == 6 for e in host.events):
            lists.append(command)
            if len(lists) == 3:
                seat.append(assistant("one more thing\n" + MARKER), mtime=3000)
        return real(command)

    deps = seat.deps(host, orca=orca)
    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), deps)

    assert caught.value.exit_code == sb.EXIT_CLOSE
    assert "close call was not made" in str(caught.value)
    assert "terminal close" not in host.calls


SYSTEM_RECORD = {"type": "system", "subtype": "hook"}


def test_a_damaged_line_after_the_answer_means_unfinished(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    with seat.file.open("a", encoding="utf-8") as handle:
        handle.write('{"type": "user", "message": {"con\n' + json.dumps(SYSTEM_RECORD) + "\n")
    os.utime(seat.file, (2000, 2000))

    refused(host, seat.deps(host))


def test_a_system_record_after_the_answer_is_still_accepted(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, SYSTEM_RECORD)

    run(host, seat.deps(host))

    assert host.closed


PREDECESSOR_SUBAGENT = "9f1c2d3e-resumed/subagents/agent-1.jsonl"


def write_at(path, mtime):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(assistant("working")) + "\n", encoding="utf-8")
    os.utime(path, (mtime, mtime))


def run_with_a_write_during_the_window(seat, host, relative, **changes):
    sleeps = []

    def sleep(seconds):
        host.now += seconds
        sleeps.append(seconds)
        if len(sleeps) == 2:
            write_at(seat.folder / relative, 3000)

    run(host, seat.deps(host, sleep=sleep), **changes)
    assert host.closed
    return step_lines(host)[6]


@pytest.mark.parametrize("relative", ["another-session.jsonl", PREDECESSOR_SUBAGENT])
def test_a_write_to_a_watched_transcript_restarts_the_window(tmp_path, relative):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    write_at(seat.folder / "another-session.jsonl", 1500)

    assert "restarts=1" in run_with_a_write_during_the_window(seat, host, relative)


# "unrelated.jsonl" and "created-late.jsonl" used to be rows here and closed. A transcript step 5 did
# not consider that is newer than the FIN transcript now stops step 6 (the new-session tests below).
@pytest.mark.parametrize("relative", ["unrelated/subagents/agent-1.jsonl"])
def test_an_unrelated_sessions_write_does_not_restart_the_window(tmp_path, relative):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    write_at(seat.folder / "unrelated.jsonl", 500)

    assert "restarts=0" in run_with_a_write_during_the_window(seat, host, relative)


@pytest.mark.parametrize("relative", ["own-session.jsonl", "own-session/subagents/agent-1.jsonl"])
def test_the_successors_own_files_do_not_restart_the_window(tmp_path, relative):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    write_at(seat.folder / "own-session.jsonl", 1500)

    assert "restarts=0" in run_with_a_write_during_the_window(seat, host, relative)


def test_the_stamp_excludes_nothing_without_a_session_id(tmp_path):
    seat = Seat(tmp_path)
    own = seat.folder / "own-session.jsonl"
    write_at(own, 1500)
    write_at(seat.folder / "own-session/subagents/agent-1.jsonl", 1500)

    assert len(st.quiet_stamps((str(own),), 1000.0, "")) == 2
    assert st.quiet_stamps((str(own),), 1000.0, "own-session") == ()


def test_an_unreadable_subagents_folder_stops_the_boot(tmp_path, monkeypatch):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    real = os.listdir

    def listdir(path):
        if str(path).endswith("subagents"):
            raise PermissionError("denied: " + str(path))
        return real(path)

    monkeypatch.setattr(st.os, "listdir", listdir)

    refused(host, seat.deps(host), code=sb.EXIT_QUIET)


# Step 6 deadline facts (mgm-87np.10, option B). Nothing is excused: a miss reports what the
# transcript and the pane show, and the operator decides by hand.
GOAL_FIXTURE = Path(__file__).resolve().parent / "fixtures" / "succession_goal_reprint_2026_12_23.jsonl"
GOAL_MARKER = "SUCCESSOR-FIN-b39653f2"
GOAL_NONCE = "b39653f2"
GOAL_REPRINTS = 8
GOAL_RECORDS = 151
GOAL_FIN_HOOK = "2026-12-23T08:25:05.045Z"  # the FIN's own hook record, before the first re-print turn
GOAL_END = "2026-12-23T08:26:02.351Z"  # the last turn has feedback and no marker yet: other activity
FACT_QUIET = 15.0
FACT_FIN_TIMEOUT = 6.0


def epoch(stamp):
    return datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()


GOAL_WALL0 = epoch(GOAL_END)


def goal_head_and_turns():
    """The fixture split into what is on disk at the FIN and one list per Stop hook feedback."""

    head, turns = [], []
    for line in GOAL_FIXTURE.read_text(encoding="utf-8").splitlines():
        record = json.loads(line)
        if record["type"] == "user" and record.get("isMeta"):
            turns.append([record])
        elif turns:
            turns[-1].append(record)
        else:
            head.append(record)
    return head, turns


class GoalReplay(Host):
    """The fixture's turns arrive one per poll; the fake wall clock starts at the fixture's last record."""

    def __init__(self, tmp_path, moves_pane=True, subagent=False, screen_fails=False, **options):
        super().__init__(frames=SCROLLED, **options)
        head, self.turns = goal_head_and_turns()
        self.seat, self.applied, self.moves_pane = Seat(tmp_path), 0, moves_pane
        self.subagent, self.screen_fails, self.subagent_mtime = subagent, screen_fails, None
        self.seat.write(*head, mtime=GOAL_WALL0 + 1)

    def wall(self):
        return GOAL_WALL0 + self.now

    def orca(self, command):
        if self.screen_fails and self.applied and command[2] == "read" and "--screen" in command:
            return 1, "", "read broke"
        return super().orca(command)

    def apply_due(self):
        due = int((self.now - self.sent_at) // sb.POLL_SECONDS) if self.sent else 0
        while self.applied < min(due, len(self.turns)):
            for record in self.turns[self.applied]:
                self.seat.append(record, mtime=GOAL_WALL0 + 2 + self.applied)
            self.applied += 1
            if self.moves_pane and self.last_output is not None:
                self.last_output += 1
        if self.subagent and self.sent:  # a running subagent writes at every poll
            folder = self.seat.file.with_suffix("") / "subagents"
            folder.mkdir(parents=True, exist_ok=True)
            file = folder / "agent-1.jsonl"
            with file.open("a", encoding="utf-8") as handle:
                handle.write(json.dumps({"type": "assistant"}) + "\n")
            self.subagent_mtime = self.wall()
            os.utime(file, (self.subagent_mtime, self.subagent_mtime))

    def replay_deps(self):
        def sleep(seconds):
            self.now += seconds
            self.apply_due()

        return self.seat.deps(self, wall=self.wall, sleep=sleep, nonce=lambda: GOAL_NONCE)


def miss(host, **changes):
    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(quiet=FACT_QUIET, fin_timeout=FACT_FIN_TIMEOUT, **changes), host.replay_deps())
    assert caught.value.exit_code == sb.EXIT_QUIET and "terminal close" not in host.calls
    return str(caught.value)


def test_the_fixture_is_the_anonymized_tail_of_the_real_transcript():
    lines = GOAL_FIXTURE.read_text(encoding="utf-8").splitlines()
    records = [json.loads(line) for line in lines]

    assert len(records) == GOAL_RECORDS
    kept = {"type", "subtype", "timestamp", "isMeta", "isSidechain", "attachment", "message"}
    assert all(set(record) <= kept for record in records)
    assert sum(GOAL_MARKER in line for line in lines) == GOAL_REPRINTS + 1  # the FIN and its re-prints
    assert "/Users" not in "".join(lines) and "sessionId" not in "".join(lines)


def test_the_real_shape_is_eight_reprints_and_its_open_last_turn_is_other_activity():
    facts = st.reprint_facts(str(GOAL_FIXTURE), GOAL_MARKER)

    assert facts == st.ReprintFacts(GOAL_REPRINTS, epoch(GOAL_END))


def test_without_the_open_last_turn_the_fin_hook_is_the_last_other_record(tmp_path):
    head, turns = goal_head_and_turns()
    seat = Seat(tmp_path)
    seat.write(*head, *[record for turn in turns[:-1] for record in turn])

    facts = st.reprint_facts(str(seat.file), GOAL_MARKER)

    assert facts == st.ReprintFacts(GOAL_REPRINTS, epoch(GOAL_FIN_HOOK))


@pytest.mark.parametrize("moves_pane,pane_fact", [(True, "yes"), (False, "no")])
def test_step_6_still_fails_on_the_real_shape_and_reports_facts_not_a_verdict(tmp_path, moves_pane, pane_fact):
    host = GoalReplay(tmp_path, moves_pane)

    text = miss(host)

    since = host.wall() - epoch(GOAL_END)
    written = host.wall() - (GOAL_WALL0 + 2 + len(host.turns) - 1)  # the newest mtime the replay set
    assert "never stayed quiet" in text and "boot stopped at step 6 (quiet-window)" in text
    assert "re-prints of the FIN line {0}, each print counted once, in turns with no other answer text, after its first print: {1};".format(GOAL_MARKER, GOAL_REPRINTS) in text
    assert "{0:.1f}s since the last timestamped record in the FIN transcript that is not part of a re-print".format(since) in text
    assert "{0:.1f}s since the newest write to a file boot watches (watched files: 1".format(written) in text
    assert "the pane changed in the last 15s: " + pane_fact + "\n" in text
    assert "safe" not in text.lower()
    assert "after you have checked these facts and read the pane yourself" in text
    assert "master-succeed retire" in text


def test_a_running_subagent_file_is_a_watched_write_and_never_looks_quiet(tmp_path):
    host = GoalReplay(tmp_path, subagent=True)

    text = miss(host)

    assert "0.0s since the newest write to a file boot watches (watched files: 2" in text
    assert "{0:.1f}s since the last timestamped record in the FIN transcript".format(host.wall() - epoch(GOAL_END)) in text


def test_a_failed_screen_read_is_reported_as_an_unknown_pane_not_a_change(tmp_path):
    host = GoalReplay(tmp_path, last_output=None, screen_fails=True)  # a null lastOutputAt: the screen is the pane

    text = miss(host)

    assert "the pane changed in the last 15s: " + sb.PANE_UNKNOWN in text
    assert "the pane changed in the last 15s: yes" not in text


def test_a_failing_transcript_check_is_not_reported_as_a_failed_pane_measurement(tmp_path, monkeypatch):
    host = GoalReplay(tmp_path, moves_pane=False)  # the pane reads fine and never changes

    def broken(*_args):
        raise OSError("transcript unreadable")

    monkeypatch.setattr(sb.transcript, "still_holds", broken)
    text = miss(host)  # boot still stops at step 6 with the same exit code

    assert "the last measurement failed: transcript unreadable" in text
    assert "the pane changed in the last 15s: no\n" in text
    assert sb.PANE_UNKNOWN not in text


class LateFinHost(Host):
    """The FIN reaches the transcript at the poll where the screen read starts to fail."""

    def __init__(self, seat, first_failing_read, **options):
        super().__init__(frames=SCROLLED, **options)
        self.seat, self.first_failing_read, self.screen_reads = seat, first_failing_read, 0

    def orca(self, command):
        if self.sent and command[2] == "read" and "--screen" in command:
            self.screen_reads += 1
            if self.screen_reads >= self.first_failing_read:
                self.seat.write(ANSWER_WITH_MARKER)
                return 1, "", "read broke"
        return super().orca(command)


def printed_screen_block(host):
    return next(sb.format_event(e) for e in host.events if "answer" in e)


def test_a_screen_that_failed_to_read_is_not_labelled_current(tmp_path):
    seat = Seat(tmp_path)
    host = LateFinHost(seat, first_failing_read=2)

    run(host, seat.deps(host))

    block = printed_screen_block(host)
    age = "{0:.1f}".format(sb.POLL_SECONDS)
    assert "last screen read successfully, {0}s ago, not the current frame".format(age) in block
    assert "(current frame;" not in block


def test_a_step_with_no_screen_read_says_so(tmp_path):
    seat = Seat(tmp_path)
    host = LateFinHost(seat, first_failing_read=1)

    run(host, seat.deps(host))

    assert "predecessor screen (no screen was read;" in printed_screen_block(host)


def test_a_screen_fin_deadline_miss_carries_no_transcript_facts():
    # The marker is the last line at every poll, and the line above it changes: step 6 never settles.
    host = Host(frames=lambda seconds: ["⏺ tick {0}".format(seconds), "⏺ " + MARKER])

    text = refused(host, host.deps(), code=sb.EXIT_QUIET)

    assert "boot stopped at step 6 (quiet-window)" in text and "never stayed quiet" in text
    assert "re-prints" not in text and "checked these facts" not in text


@pytest.mark.parametrize("malformed", [{"type": []}, {"type": "attachment", "attachment": {"type": []}}])
def test_a_malformed_record_makes_its_turn_other_activity_and_does_not_raise(tmp_path, malformed):
    seat = Seat(tmp_path)
    seat.write(
        stamped(ANSWER_WITH_MARKER, 0), stamped(hook_feedback(), 5), stamped(malformed, 7),
        stamped(assistant(MARKER), 8))

    facts = st.reprint_facts(str(seat.file), MARKER)

    assert facts == st.ReprintFacts(0, epoch("2026-12-23T08:00:08.000Z"))  # the whole turn is other, and so is its marker


def test_facts_that_cannot_be_read_are_said_so_and_the_step_still_fails(tmp_path, monkeypatch):
    def broken(path, marker):
        raise OSError("transcript vanished")

    monkeypatch.setattr(st, "reprint_facts", broken)

    text = miss(GoalReplay(tmp_path))

    assert sb.NOT_MEASURED + "transcript vanished" in text and "never stayed quiet" in text


def stamped(record, second):
    return {**record, "timestamp": "2026-12-23T08:00:{0:02d}.000Z".format(second)}


@pytest.mark.parametrize("other", [
    lambda: [hook_feedback(), TOOL_CALL],
    lambda: [hook_feedback(), assistant("one more line\n" + MARKER)],
    lambda: [hook_feedback(), assistant(OTHER_MARKER)],
    lambda: [human("a person typed")],
    lambda: [{"type": "queue-operation"}],
    lambda: [{"type": "attachment", "attachment": {"type": "queued_command"}}],
    lambda: [{"type": "a-kind-nobody-has-seen"}],
    lambda: [hook_feedback()],  # a turn the model has not answered yet
    lambda: [hook_feedback(), THINKING],  # still thinking: no marker printed yet
])
def test_activity_other_than_a_reprint_is_the_last_other_record(tmp_path, other):
    seat = Seat(tmp_path)
    seat.write(
        stamped(ANSWER_WITH_MARKER, 0), stamped(hook_feedback(), 5), stamped(assistant(MARKER), 5),
        *[stamped(r, 10) for r in other()])

    facts = st.reprint_facts(str(seat.file), MARKER)

    assert facts.last_other_at == epoch("2026-12-23T08:00:10.000Z")


def test_a_reprint_turn_with_thinking_and_hook_records_is_not_other_activity(tmp_path):
    seat = Seat(tmp_path)
    hook = {"type": "attachment", "attachment": {"type": "hook_success"}}
    seat.write(
        stamped(ANSWER_WITH_MARKER, 0), stamped(hook_feedback(), 5), stamped(THINKING, 6),
        stamped(assistant(MARKER), 7), stamped(hook, 8))

    facts = st.reprint_facts(str(seat.file), MARKER)

    assert facts == st.ReprintFacts(1, epoch("2026-12-23T08:00:00.000Z"))


FILLER_BYTES = int(1.4 * 1024 * 1024)
FILLER_RECORD_BYTES = 4096


def seeked_seat(tmp_path):
    """The FIN, about 1.4 MB of other records, then two re-prints: the FIN is before the 1 MiB read."""

    seat = Seat(tmp_path)
    filler = [stamped(human("x" * FILLER_RECORD_BYTES), 1)] * (FILLER_BYTES // FILLER_RECORD_BYTES)
    seat.write(
        stamped(ANSWER_WITH_MARKER, 0), *filler,
        stamped(hook_feedback(), 20), stamped(assistant(MARKER), 20),
        stamped(hook_feedback(), 30), stamped(assistant(MARKER), 30))
    assert seat.file.stat().st_size > st.TAIL_BYTES
    return seat


def test_a_fin_out_of_the_read_tail_leaves_the_count_a_lower_bound(tmp_path):
    facts = st.reprint_facts(str(seeked_seat(tmp_path).file), MARKER)

    assert facts.tail_only and facts.reprints == 1  # two re-prints exist; only one is after the first in view


def fact_text(fin):
    return sb._transcript_fact_text(epoch(EVENT_STAMP), fin, sb._read_transcript_facts(fin))


def test_the_deadline_text_says_at_least_when_the_fin_is_out_of_view(tmp_path):
    seat, host = seeked_seat(tmp_path), scrolled_host()
    fin = sb.Fin(MARKER, None, (), st.TranscriptFin(str(seat.file), "x", ()), 0.0)

    text = fact_text(fin)

    assert "after its first print: at least 1 (only the last 1 MiB" in text
    assert "after its first print: 1;" not in text and "after its first print: 2" not in text


def test_a_fin_inside_the_read_is_an_exact_count(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(stamped(ANSWER_WITH_MARKER, 0), stamped(hook_feedback(), 5), stamped(assistant(MARKER), 5))
    fin = sb.Fin(MARKER, None, (), st.TranscriptFin(str(seat.file), "x", ()), 0.0)

    text = fact_text(fin)

    assert "after its first print: 1;" in text and "at least" not in text


def test_a_transcript_without_the_marker_has_no_facts(tmp_path):
    seat = Seat(tmp_path)
    seat.write(human("earlier"), assistant("no marker here"))

    assert st.reprint_facts(str(seat.file), MARKER) is None


def sized_seat(tmp_path, size):
    """A file of exactly ``size`` bytes: the FIN first, one padded record, then two re-prints."""

    def data(pad):
        records = [
            stamped(ANSWER_WITH_MARKER, 0), stamped(human("x" * pad), 1),
            stamped(hook_feedback(), 20), stamped(assistant(MARKER), 20),
            stamped(hook_feedback(), 30), stamped(assistant(MARKER), 30)]
        return b"".join(json.dumps(r, ensure_ascii=False).encode("utf-8") + b"\n" for r in records)

    seat = Seat(tmp_path)
    content = data(size - len(data(0)))
    assert len(content) == size
    seat.file.write_bytes(content)  # binary: a text-mode write turns each newline into two bytes on Windows
    assert seat.file.stat().st_size == size  # the size is the boundary under test
    return seat


def test_a_file_of_exactly_the_tail_size_is_read_whole_and_counted_exactly(tmp_path):
    facts = st.reprint_facts(str(sized_seat(tmp_path, st.TAIL_BYTES).file), MARKER)

    assert not facts.tail_only and facts.reprints == 2


def test_a_file_one_byte_over_the_tail_size_is_a_lower_bound(tmp_path):
    facts = st.reprint_facts(str(sized_seat(tmp_path, st.TAIL_BYTES + 1).file), MARKER)

    assert facts.tail_only and facts.reprints == 1  # the FIN is the first line, and the seek drops it


def watched_fin(seat):
    return sb.Fin(MARKER, None, (), st.TranscriptFin(str(seat.file), "x", (str(seat.file),)), 0.0)


def raising(error, only_in=None):
    """A ``quiet_stamps`` that raises ``error``, only for a call made by the function ``only_in``."""

    real = st.quiet_stamps

    def quiet_stamps(*args):
        if only_in is None or sys._getframe(1).f_code.co_name == only_in:
            raise error
        return real(*args)

    return quiet_stamps


def test_a_watched_files_read_failure_is_said_so(tmp_path, monkeypatch):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    monkeypatch.setattr(st, "quiet_stamps", raising(PermissionError("denied")))

    text = sb._watched_write_text(epoch(EVENT_STAMP), sb._read_watched_stamps(request(), watched_fin(seat)))

    assert text == sb.WATCHED_NOT_MEASURED + "denied"


def test_a_watched_files_read_failure_at_the_deadline_keeps_the_step_6_failure(tmp_path, monkeypatch):
    host = GoalReplay(tmp_path)
    monkeypatch.setattr(st, "quiet_stamps", raising(PermissionError("denied"), only_in="_read_watched_stamps"))

    text = miss(host)  # asserts EXIT_QUIET and that nothing was closed

    assert "never stayed quiet" in text and sb.WATCHED_NOT_MEASURED + "denied" in text
    assert "re-prints of the FIN line" in text  # the other facts are still reported


def test_no_watched_file_showing_a_write_is_worded_as_that(tmp_path, monkeypatch):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    monkeypatch.setattr(st, "quiet_stamps", lambda *args: ())

    text = sb._watched_write_text(epoch(EVENT_STAMP), sb._read_watched_stamps(request(), watched_fin(seat)))

    assert text == "no watched file present now shows a write since the request"


def test_whatever_the_facts_code_raises_the_step_6_failure_and_its_exit_code_stay(tmp_path, monkeypatch):
    class Odd(Exception):  # no catch that names a standard exception class can match it
        pass

    def broken(*args):
        raise Odd("not an OSError")

    monkeypatch.setattr(sb, "_transcript_fact_text", broken)

    text = miss(GoalReplay(tmp_path))

    assert sb.FACTS_NOT_MEASURED + "Odd" in text and "never stayed quiet" in text
    assert "after you have checked these facts and read the pane yourself" in text


def test_a_measured_pane_change_stays_yes_after_a_later_failed_read():
    watch = sb._PaneWatch()
    readable, unreadable = (sb.MODE_VALUE, 1), (sb.MODE_SCREEN, object())
    watch.see(readable, 0.0)
    watch.see((sb.MODE_VALUE, 2), 1.0)
    watch.see(unreadable, 2.0)

    assert watch.changed(2.0, 6.0) == "yes"


def test_a_failed_read_with_no_measured_change_is_unknown_and_an_old_one_is_not():
    watch = sb._PaneWatch()
    watch.see((sb.MODE_VALUE, 1), 0.0)
    watch.see((sb.MODE_SCREEN, object()), 2.0)

    assert watch.changed(2.0, 6.0) == sb.PANE_UNKNOWN
    assert watch.changed(9.0, 6.0) == "no"


# Round 6: three facts that could mislead the operator who decides a by-hand close from them.
NEGATIVE_SECONDS = re.compile(r"-\d+\.\d+s")
LANDED = "a write landed during the measurement"
EVENT_STAMP = "2026-12-23T08:30:00.000Z"


def deadline_text(seat, host, **deps_changes):
    return sb._deadline_facts(request(), seat.deps(host, **deps_changes), watched_fin(seat), sb._PaneWatch())


def test_a_write_between_the_clock_reading_and_the_file_read_is_clamped_with_the_reason(tmp_path):
    # The clock is read first, so a write that lands after that reading is seen by the file read,
    # stamped later than the reading. Read the other way round the write would be missed and the
    # elapsed time would overstate how long the predecessor has been quiet.
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(stamped(ANSWER_WITH_MARKER, 0), mtime=epoch(EVENT_STAMP) - 100)

    def wall():  # the write lands right after this reading is taken
        seat.append({**human("typed"), "timestamp": "2026-12-23T08:30:01.000Z"}, mtime=epoch(EVENT_STAMP) + 1)
        return epoch(EVENT_STAMP)

    text = deadline_text(seat, host, wall=wall, clock=lambda: 50.0)

    assert not NEGATIVE_SECONDS.findall(text), text
    assert text.count(LANDED) == 2  # the record fact and the watched-file fact both see the later stamp


def test_a_quiet_transcript_reports_its_age_without_the_clamp_reason(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(stamped(ANSWER_WITH_MARKER, 0), mtime=epoch(EVENT_STAMP) - 100)

    text = deadline_text(seat, host, wall=lambda: epoch(EVENT_STAMP), clock=lambda: 50.0)

    assert LANDED not in text and "since the newest write to a file boot watches" in text
    assert "1800.0s since the last timestamped record" in text


def test_an_elapsed_that_would_be_negative_is_reported_as_zero_with_the_reason(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write({**ANSWER_WITH_MARKER, "timestamp": "2026-12-23T09:00:00.000Z"}, mtime=epoch(EVENT_STAMP) + 500)

    text = deadline_text(seat, host, wall=lambda: epoch(EVENT_STAMP), clock=lambda: 50.0)

    assert not NEGATIVE_SECONDS.findall(text), text
    assert text.count(LANDED) == 2  # the record fact and the watched-file fact


def test_the_reprint_total_counts_only_turns_that_qualify(tmp_path):
    seat = Seat(tmp_path)
    seat.write(
        stamped(ANSWER_WITH_MARKER, 0),
        stamped(hook_feedback(), 5), stamped(assistant("one more line\n" + MARKER), 5),  # text: other
        stamped(hook_feedback(), 10), stamped(assistant(MARKER), 10),  # qualifies
        stamped(hook_feedback(), 15), TOOL_CALL, stamped(assistant(MARKER), 15),  # a tool call: other
        stamped(hook_feedback(), 20), stamped({"type": []}, 20), stamped(assistant(MARKER), 20))  # malformed: other

    facts = st.reprint_facts(str(seat.file), MARKER)

    assert facts.reprints == 1


def seeked_with(tmp_path, *tail):
    seat = Seat(tmp_path)
    filler = [stamped(human("x" * FILLER_RECORD_BYTES), 1)] * (FILLER_BYTES // FILLER_RECORD_BYTES)
    seat.write(stamped(ANSWER_WITH_MARKER, 0), *filler, *tail)
    assert seat.file.stat().st_size > st.TAIL_BYTES
    return seat


def test_a_seeked_tail_with_a_later_non_reprint_turn_dates_it_exactly(tmp_path):
    seat = seeked_with(
        tmp_path,
        stamped(hook_feedback(), 20), stamped(assistant(MARKER), 20),
        stamped(hook_feedback(), 30), stamped(assistant(MARKER), 30),
        stamped(hook_feedback(), 40), stamped(TOOL_CALL, 40))

    facts = st.reprint_facts(str(seat.file), MARKER)

    assert facts.tail_only and facts.last_other_at == epoch("2026-12-23T08:00:40.000Z")


def test_a_seeked_tail_with_no_later_non_reprint_turn_is_not_dated(tmp_path):
    # The first marker in view may itself be a re-print, so the records before the first feedback
    # in view cannot date the last other activity.
    seat = seeked_with(
        tmp_path,
        stamped(hook_feedback(), 20), stamped(assistant(MARKER), 20),
        stamped(hook_feedback(), 30), stamped(assistant(MARKER), 30))

    facts = st.reprint_facts(str(seat.file), MARKER)
    text = deadline_text(seat, scrolled_host())

    assert facts.tail_only and facts.last_other_at is None
    assert "not measured (tail only: no timestamped record outside the re-prints, or none in view)" in text


def test_a_qualifying_turn_with_two_marker_records_counts_two_prints(tmp_path):
    # The unit is the marker record, not the turn: each print of the line counts once.
    seat = Seat(tmp_path)
    seat.write(
        stamped(ANSWER_WITH_MARKER, 0),
        stamped(hook_feedback(), 5), stamped(assistant(MARKER), 5), stamped(assistant(MARKER), 6),
        stamped(hook_feedback(), 10), stamped(assistant(MARKER), 10))

    facts = st.reprint_facts(str(seat.file), MARKER)
    text = fact_text(sb.Fin(MARKER, None, (), st.TranscriptFin(str(seat.file), "x", (str(seat.file),)), 0.0))

    assert facts.reprints == 3  # two in the first turn, one in the second; `+= 1` per turn would say 2
    assert "each print counted once, in turns with no other answer text, after its first print: 3;" in text


def write_new_session_during_step_6(seat, host, name, mtime=3000, at_sleep=2):
    """A sleep hook that writes ``name`` (another session's transcript) on its ``at_sleep``-th call."""

    sleeps = []

    def sleep(seconds):
        host.now += seconds
        sleeps.append(seconds)
        if len(sleeps) == at_sleep:
            write_at(seat.folder / name, mtime)

    return sleep


def test_a_new_session_that_appears_during_step_6_and_goes_idle_is_not_closed(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    deps = seat.deps(host, sleep=write_new_session_during_step_6(seat, host, "new.jsonl"))

    message = refused(host, deps, code=sb.EXIT_QUIET)

    assert RESUMED in message and "new.jsonl" in message
    assert "no --ack" in message and "duplicates" in message  # the mailbox warning and the recheck


def test_a_fin_with_no_new_transcript_during_step_6_still_closes(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    write_at(seat.folder / "older.jsonl", 1500)

    run(host, seat.deps(host))

    assert host.closed


def test_the_successors_own_transcript_appearing_during_step_6_still_closes(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    deps = seat.deps(host, sleep=write_new_session_during_step_6(seat, host, "own-session.jsonl"))

    run(host, deps)

    assert host.closed


def test_a_new_session_older_than_the_fin_transcript_does_not_stop_step_6(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    deps = seat.deps(host, sleep=write_new_session_during_step_6(seat, host, "old.jsonl", mtime=1500))

    run(host, deps)

    assert host.closed


def test_a_new_session_appearing_after_the_quiet_window_is_not_closed(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)
    real = host.orca
    lists = []

    def orca(command):
        if command[2] == "list" and any(e.get("step") == 6 for e in host.events):
            lists.append(command)
            if len(lists) == 3:
                write_at(seat.folder / "new.jsonl", 3000)
        return real(command)

    host.orca = orca
    with pytest.raises(sb.BootStepError) as caught:
        run(host, seat.deps(host))

    assert not host.closed
    assert caught.value.exit_code == sb.EXIT_QUIET  # the same stop as at step 6, not 47
    assert sb.CLOSE_NOT_MADE in str(caught.value) and "new.jsonl" in str(caught.value)


@pytest.mark.skipif(os.name == "nt" or (hasattr(os, "geteuid") and os.geteuid() == 0),
                    reason="needs POSIX directory modes that root ignores")
def test_a_seat_folder_that_cannot_be_listed_is_not_read_as_no_new_session(tmp_path):
    seat = Seat(tmp_path)
    seat.write(ANSWER_WITH_MARKER)
    fin = st.TranscriptFin(str(seat.file), "answer", (str(seat.file),))
    args = ((str(seat.projects),), SEAT, 1000.0, "own-session", fin)
    seat.folder.chmod(0o111)  # searchable, not listable: the FIN transcript still stats
    try:
        with pytest.raises(PermissionError):
            st.new_session(*args)
    finally:
        seat.folder.chmod(0o755)

    assert st.new_session(*args) is None
