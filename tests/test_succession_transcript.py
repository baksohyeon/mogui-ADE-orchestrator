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


def assistant(text):
    return {"type": "assistant", "message": {"role": "assistant",
            "content": [{"type": "text", "text": text}]}}


def human(text):
    return {"type": "user", "message": {"role": "user", "content": text}}


def tool_result(text):
    return {"type": "user", "message": {"role": "user", "content": [
        {"type": "tool_result", "tool_use_id": "t1", "content": text}]}}


def hook_feedback():
    return human("Stop hook feedback:\n- rewrite the answer without a long dash")


ANSWER_WITH_MARKER = assistant("workers: none\n" + MARKER)


class Seat:
    """A projects directory with the seat's folder, and the deps that point at it."""

    def __init__(self, tmp_path, name="9f1c2d3e-resumed.jsonl"):
        self.projects = tmp_path / "projects"
        self.folder = self.projects / st.workspace_dir_name(SEAT)
        self.folder.mkdir(parents=True)
        self.file = self.folder / name

    def write(self, *records, mtime=2000):
        self.file.write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")
        os.utime(self.file, (mtime, mtime))

    def append(self, record, mtime):
        with self.file.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(record) + "\n")
        os.utime(self.file, (mtime, mtime))

    def deps(self, host, **changes):
        base = host.deps()
        values = {**base.__dict__, "projects": (str(self.projects),),
                  "locate_transcript": st.default_locator(), "wall": lambda: 1000.0, **changes}
        return sb.BootDeps(**values)


def scrolled_host(**options):
    return Host(frames=SCROLLED, **options)


def run(host, deps, **changes):
    sb.boot(request(**changes), deps)


def refused(host, deps, code=sb.EXIT_CONSENT, **changes):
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
    assert host.closed and "transcript 9f1c2d3e-resumed.jsonl" in lines[5]
    assert "quiet for 6s" in lines[6] and "transcript 9f1c2d3e-resumed.jsonl" in lines[6]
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

    refused(host, seat.deps(host), fin_timeout=6.0)


def test_assistant_answer_followed_by_a_human_prompt_is_refused(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, human("one more thing"))

    refused(host, seat.deps(host), fin_timeout=6.0)


def test_assistant_answer_followed_by_a_tool_call_is_refused(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    call = {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t1"}]}}
    seat.write(ANSWER_WITH_MARKER, call)

    refused(host, seat.deps(host), fin_timeout=6.0)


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

    refused(host, seat.deps(host), fin_timeout=6.0)


def test_transcript_named_differently_from_the_session_id_is_found(tmp_path):
    seat, host = Seat(tmp_path, name="a-new-file-after-resume.jsonl"), scrolled_host()
    seat.write(ANSWER_WITH_MARKER)

    run(host, seat.deps(host), session_id="own-session")

    assert "a-new-file-after-resume.jsonl" in step_lines(host)[5]


def test_transcript_older_than_the_request_is_not_a_candidate(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, mtime=500)

    refused(host, seat.deps(host), fin_timeout=6.0)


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

    message = refused(host, seat.deps(host), fin_timeout=6.0)

    assert "no answer ending" in message and str(seat.folder) in message
    assert message.count(str(seat.folder)) == 2  # the reason and the by-hand text


def test_codex_predecessor_keeps_the_screen_path_and_says_so(tmp_path):
    seat = Seat(tmp_path)
    host = scrolled_host(process=sb.ProcessInfo("ttys009", "codex", "tab-p:leaf-p"))
    seat.write(ANSWER_WITH_MARKER)

    message = refused(host, seat.deps(host), fin_timeout=6.0)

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


def test_stop_hook_feedback_alone_after_the_answer_is_not_a_human_prompt(tmp_path):
    seat, host = Seat(tmp_path), scrolled_host()
    seat.write(ANSWER_WITH_MARKER, hook_feedback())

    run(host, seat.deps(host))

    assert host.closed
