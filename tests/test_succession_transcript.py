"""Step 5 and 6 of ``master-succeed boot`` read the FIN from the predecessor's transcript.

Every transcript here is written by hand; nothing is copied from a real session.
"""

from __future__ import annotations

import json
import os
import sys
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


def test_newer_session_without_the_marker_does_not_hide_the_predecessor_transcript(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, mtime=2000)
    other = seat.folder / "another-session.jsonl"
    other.write_text(json.dumps(assistant("unrelated work")) + "\n", encoding="utf-8")
    os.utime(other, (3000, 3000))

    run(host, seat.deps(host))

    assert host.closed and RESUMED in step_lines(host)[5]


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


def test_an_unreadable_newer_candidate_does_not_hide_the_predecessor_transcript(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, mtime=2000)
    broken = seat.folder / "zz-unreadable.jsonl"
    broken.mkdir()
    os.utime(broken, (3000, 3000))

    run(host, seat.deps(host))

    assert host.closed and RESUMED in step_lines(host)[5]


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


@pytest.mark.parametrize("relative", [
    "unrelated.jsonl", "unrelated/subagents/agent-1.jsonl", "created-late.jsonl",
])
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
