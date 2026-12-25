from __future__ import annotations

import importlib.util
import errno
import json
import os
import re
import sqlite3
import stat
import threading
import time
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest import mock

import pytest

from master_runtime.core import succession_boot as sb
from master_runtime.core.acceptance.process import ProcessResult

SEAT = "/seat"
WORKSPACE = "folder:aaaa"
RUN = "run-1"
OWN = "term-own"
PRED = "term-pred"
PID = 4242
MARKER = "SUCCESSOR-FIN-c0de"
# The bottom of a real Claude Code pane, from `orca terminal read --screen` (rules shortened).
COMPOSER = [
    "",
    "─" * 40,
    "❯",
    "─" * 40,
    "  ⬆ /gsd-update │ Sonnet 5.5 │ t-succession-boot █░░░░░░░░░ 14%",
    "  ⏵⏵ bypass permissions on (shift+tab to cycle) · PR #542",
]
# A cursor read is the accumulated stream, paged by line. On a real Claude Code pane it held
# one line, the launch command, and nothing after it: the full screen adds no stream lines.
STREAM = ["➜  t-succession-boot claude --model claude-sonnet-5-5"]
# A pane that draws inline adds stacked repaint fragments (`orca terminal read --help`).
REPAINTS = ["cclclecleaclear", "⏺ SUCC⏺ SUCCESSOR-F⏺ " + MARKER]
ANSWER = ["⏺ workers: none; unfinished tracks: none", "⏺ " + MARKER]
SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "master-succeed"


class Host:
    """A fake orca, process table and clock. Each flag breaks one measurement."""

    def __init__(self, **options):
        self.answers = True
        self.marker_in_request = False
        self.run_answer = RUN
        self.owners = ["aaaa"]
        self.extra_rows = []
        self.restarts = 0
        self.process = sb.ProcessInfo("ttys009", "claude", "tab-p:leaf-p")
        self.table = (sb.ProcessRow(PID, 1, "claude"),)  # the fake process table
        self.table_reads = None  # one table per read; the last one repeats
        self.table_reads_at = []
        self.pane_listed = True
        self.process_survives = False
        self.send_fails = False
        self.last_output = 100
        self.source = "screen"
        self.repaints = []  # stream lines the pane emits after the send
        self.frames = None  # seconds after the send -> answer lines
        self.sent_at = 0.0
        for name, value in options.items():
            setattr(self, name, value)
        self.now = 0.0
        self.calls = []
        self.commands = []
        self.events = []
        self.sent = None
        self.closed = False

    def read_table(self):
        self.table_reads_at.append(len(self.calls))  # position among the orca calls
        if not self.table_reads:
            return self.table
        self.reads_taken = getattr(self, "reads_taken", 0) + 1
        return self.table_reads[min(self.reads_taken, len(self.table_reads)) - 1]

    def rows(self):
        def row(handle, pane, last_output=1):
            return {
                "handle": handle, "tabId": "tab-" + pane, "leafId": "leaf-" + pane,
                "worktreeId": WORKSPACE, "connected": True, "agentIdentity": "claude",
                "lastOutputAt": last_output,
            }

        rows = [row(OWN, "o")] + list(self.extra_rows)
        if self.pane_listed and not self.closed:
            rows.append(row(PRED, "p", self.last_output))
        return rows

    def screen(self):
        lines = ["❯ " + (self.sent or "")]
        if self.sent and self.frames:
            lines += self.frames(self.now - self.sent_at)
        elif self.sent and self.answers:
            lines += ANSWER + ["", "✻ Baked for 3s"]
        return lines + COMPOSER

    def orca(self, command):
        verb = " ".join(command[1:3])
        self.calls.append(verb)
        self.commands.append(tuple(command))
        result = {}
        if verb == "terminal list":
            if self.sent and self.restarts > 0:
                self.restarts -= 1
                self.last_output += 1
            result = {"terminals": self.rows()}
        elif verb == "orchestration run-current":
            result = {"run": {"id": self.run_answer}}
        elif verb == "terminal send":
            if self.send_fails:
                return 1, "", "send refused"
            self.sent = command[command.index("--text") + 1]
            self.sent_at = self.now
        elif verb == "terminal read":
            if "--screen" in command and "--cursor" in command:
                return 1, "", "--screen and --cursor are mutually exclusive"
            stream = STREAM + (self.repaints if self.sent else [])
            if "--cursor" in command:
                tail = stream[int(command[command.index("--cursor") + 1]):]
                source = "stream"
            else:
                tail, source = self.screen(), self.source
            end = str(len(stream))
            result = {"terminal": {
                "tail": tail, "source": source, "latestCursor": end, "nextCursor": end,
                "limited": False}}
        elif verb == "terminal close":
            self.closed = True
            result = {"close": {"ptyKilled": True}}
        return 0, json.dumps({"ok": True, "result": result}), ""

    def deps(self):
        def sleep(seconds):
            self.now += seconds

        return sb.BootDeps(
            orca=self.orca,
            process_info=lambda pid: self.process,
            process_table=self.read_table,
            registry=lambda: [{"id": i, "folderPath": SEAT} for i in self.owners],
            emit=self.events.append,
            environ={"ORCA_PANE_KEY": "tab-o:leaf-o", "ORCA_WORKSPACE_ID": WORKSPACE,
                     "ORCA_TERMINAL_HANDLE": "term-stale"},
            clock=lambda: self.now,
            sleep=sleep,
            nonce=lambda: "c0de",
            process_probe=lambda pid: "present" if self.process_survives else "absent",
            tty_probe=lambda tty: "absent",
        )


def request(**changes):
    values = dict(
        seat_path=SEAT, seat_workspace=WORKSPACE, run_id=RUN, predecessor_handle=PRED,
        predecessor_pid=PID, session_id="own-session", fin_timeout=30.0, quiet=6.0, execute=True,
    )
    return sb.BootRequest(**{**values, **changes})


def stopped(host, code, **changes):
    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(**changes), host.deps())
    assert caught.value.exit_code == code, str(caught.value)
    return str(caught.value)


def test_good_path_call_order_and_step_lines():
    host = Host()
    sb.boot(request(), host.deps())

    listed, read = "terminal list", "terminal read"
    assert host.calls == [
        listed,  # 1 own handle and seat
        listed,  # 2 duplicates
        "orchestration run-use", "orchestration run-current",  # 3
        listed,  # 4 predecessor
        read, "terminal send", read, read,  # 5 cursor, send, marker, answer
        *[listed, read] * 4,  # 6 first snapshot and three polls
        listed, listed, listed,  # 7 seat, duplicates and predecessor again
        listed,  # 7 retire resolves its target
        listed, read, listed,  # 7 last measurement, then duplicates at the last gate
        "terminal close", listed,  # 7 close, disappearance
    ]
    lines = [sb.format_event(e) for e in host.events if "step" in e]
    assert [e["step"] for e in host.events if "step" in e] == [1, 2, 3, 4, 5, 6, 7, 0]
    assert all(line.endswith("s)") for line in lines)
    printed = next(sb.format_event(e) for e in host.events if "screen" in e)
    assert "unfinished tracks: none" in printed and "(none; a full-screen pane" in printed
    assert host.closed
    targets = {(c[2], c[c.index("--terminal") + 1]) for c in host.commands if "--terminal" in c}
    assert targets == {("read", PRED), ("send", PRED), ("close", PRED)}
    run_use = next(c for c in host.commands if c[2] == "run-use")
    assert run_use[3:7] == ("--id", RUN, "--from", OWN)
    assert all(c[3:5] == ("--from", OWN) for c in host.commands if c[2] == "run-current")


def test_dry_run_changes_nothing():
    host = Host(run_answer="")
    sb.boot(request(execute=False), host.deps())

    assert not {"orchestration run-use", "terminal send", "terminal close"} & set(host.calls)
    assert [e["step"] for e in host.events if "step" in e] == [1, 2, 3, 4, 3, 5, 6, 7]


def test_request_does_not_contain_its_marker():
    text, marker = sb.retirement_request("c0de")
    assert marker == MARKER and marker not in text


BAD_CASES = {
    "seat owned by two workspaces": (dict(owners=["aaaa", "bbbb"]), sb.EXIT_SEAT, "bbbb"),
    "unexpected duplicate": (
        dict(extra_rows=[{"handle": "term-x", "worktreeId": WORKSPACE, "connected": True,
                          "agentIdentity": "claude"}]),
        sb.EXIT_DUPLICATES, "term-x"),
    "run-current answers another Run": (dict(run_answer="run-2"), sb.EXIT_RUN, "run-2"),
    "predecessor pane gone, process alive": (
        dict(pane_listed=False), sb.EXIT_DUPLICATES, "not listed"),
    "pid belongs to another process": (
        dict(process=sb.ProcessInfo("ttys009", "claude", "tab-z:leaf-z")),
        sb.EXIT_PREDECESSOR, "does not belong"),
    "pid is not an agent": (
        dict(process=sb.ProcessInfo("ttys009", "-/bin/zsh", "tab-p:leaf-p")),
        sb.EXIT_PREDECESSOR, "not an agent"),
    "pid is dead": (dict(process=None), sb.EXIT_PREDECESSOR, "not alive"),
    "send fails": (dict(send_fails=True), sb.EXIT_CONSENT, "send refused"),
    "predecessor never answers": (dict(answers=False), sb.EXIT_CONSENT, "no answer ending"),
    "output never stops": (dict(restarts=10**6), sb.EXIT_QUIET, "never stayed quiet"),
    "null lastOutputAt and a screen that never stops changing": (
        dict(last_output=None, frames=lambda seconds: [str(seconds)] + ANSWER),
        sb.EXIT_QUIET, "never stayed quiet"),
}


@pytest.mark.parametrize("name", BAD_CASES)
def test_bad_case_makes_no_close_call(name):
    options, code, text = BAD_CASES[name]
    host = Host(**options)

    message = stopped(host, code)

    assert text in message and "by hand:" in message
    assert "terminal close" not in host.calls


def test_a_step_2_duplicate_halts_and_does_not_point_at_retire():
    host = Host(extra_rows=[{"handle": "term-x", "worktreeId": WORKSPACE, "connected": True,
                             "agentIdentity": "claude"}])

    message = stopped(host, sb.EXIT_DUPLICATES)

    assert "do not go on to retire" in message and "master-succeed retire" not in message


def _deps_with(host, **changes):
    return sb.BootDeps(**{**host.deps().__dict__, **changes})


def test_own_pane_not_listed_never_falls_back_to_the_env_handle():
    host = Host(extra_rows=[{"handle": "term-stale", "worktreeId": WORKSPACE, "connected": True}])
    environ = {**host.deps().environ, "ORCA_PANE_KEY": "tab-gone:leaf-gone"}

    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), _deps_with(host, environ=environ))

    assert caught.value.exit_code == sb.EXIT_SEAT and "0 listed" in str(caught.value)
    assert "report to the owner" in str(caught.value) and host.calls == ["terminal list"]


def test_session_in_another_workspace_stops_at_step_one():
    host = Host()
    environ = {**host.deps().environ, "ORCA_WORKSPACE_ID": "folder:zzzz"}

    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), _deps_with(host, environ=environ))

    assert caught.value.exit_code == sb.EXIT_SEAT and host.calls == []


def test_predecessor_in_another_worktree_is_not_closed():
    host = Host(pane_listed=False, extra_rows=[{
        "handle": PRED, "tabId": "tab-p", "leafId": "leaf-p", "worktreeId": "folder:zzzz",
        "connected": True, "agentIdentity": "claude", "lastOutputAt": 1}])

    assert "outside" in stopped(host, sb.EXIT_PREDECESSOR)
    assert "terminal close" not in host.calls


def test_predecessor_without_a_tty_is_not_closed():
    host = Host(process=sb.ProcessInfo("??", "claude", "tab-p:leaf-p"))

    assert "no tty" in stopped(host, sb.EXIT_PREDECESSOR)
    assert "terminal close" not in host.calls


def test_failure_after_run_use_says_so():
    message = stopped(Host(run_answer="run-2"), sb.EXIT_RUN)

    assert "done so far: called run-use" in message


def test_failure_after_the_close_call_says_so():
    host = Host()
    real = host.orca

    def orca(command):
        if host.closed:
            return 1, "", "list broke"
        return real(command)

    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), _deps_with(host, orca=orca))

    assert "called retire with --execute" in str(caught.value)
    assert "three disappearances" in str(caught.value)


def test_dry_run_on_an_unbound_terminal_reports_none():
    # Measured answer of an unbound terminal: {"ok":true,"result":{"runId":null}}
    host = Host()
    real = host.orca

    def orca(command):
        if command[2] == "run-current":
            return 0, '{"ok":true,"result":{"runId":null}}', ""
        return real(command)

    sb.boot(request(execute=False), _deps_with(host, orca=orca))

    assert "run-current=none" in host.events[2]["measured"]


@pytest.mark.parametrize("changes", [
    dict(quiet=0.0), dict(fin_timeout=0.0), dict(quiet=float("nan")),
    dict(fin_timeout=float("nan")), dict(quiet=float("inf")), dict(fin_timeout=float("inf"))])
def test_windows_that_are_not_positive_and_finite_are_refused(changes):
    host = Host()
    with pytest.raises(sb.SuccessionError):
        sb.boot(request(**changes), host.deps())
    assert host.calls == []


def test_marker_only_inside_our_own_request_is_not_consent():
    # The pane echoes our request and nothing else.
    host = Host(answers=False)
    stopped(host, sb.EXIT_CONSENT)
    assert "SUCCESSOR-FIN" in host.screen()[0] and "c0de" in host.screen()[0]
    assert "terminal close" not in host.calls


def test_marker_quoted_mid_sentence_is_not_consent():
    host = Host(answers=False)
    host.screen = lambda: ["⏺ I will end with " + MARKER + " when flushed"] + COMPOSER
    stopped(host, sb.EXIT_CONSENT)
    assert "terminal close" not in host.calls


def test_output_resuming_restarts_the_quiet_window():
    steady, resumed = Host(), Host(restarts=3)
    sb.boot(request(), steady.deps())
    sb.boot(request(), resumed.deps())

    assert resumed.now >= steady.now + 4
    assert any("restarts=2" in e.get("measured", "") for e in resumed.events)


MORE = ANSWER + ["", "⏺ Stop hook asked for a rewrite. Writing the answer again."]


def test_inline_pane_repaints_are_printed_and_do_not_count_as_consent():
    host = Host(repaints=REPAINTS, frames=lambda seconds: MORE)

    stopped(host, sb.EXIT_CONSENT)

    printed = next(sb.format_event(e) for e in host.events if "screen" in e)
    assert REPAINTS[0] in printed and STREAM[0] not in printed


def test_unreadable_measure_before_the_close_call_says_it_was_not_made():
    host = Host()
    real = host.orca

    def orca(command):
        if command[2] == "read" and any(e.get("step") == 6 for e in host.events):
            return 1, "", "read broke"
        return real(command)

    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), _deps_with(host, orca=orca))

    assert "read broke; the close call was not made" in str(caught.value)
    assert "terminal close" not in host.calls


def test_marker_followed_by_more_output_then_silence_is_not_closed():
    host = Host(frames=lambda seconds: ANSWER if seconds < 2 else MORE)

    assert "last answer line" in stopped(host, sb.EXIT_QUIET)
    assert "terminal close" not in host.calls


def test_marker_again_after_more_output_closes_after_a_full_quiet_window():
    closed_at = []
    host = Host(frames=lambda s: ANSWER if s < 2 else MORE if s < 10 else MORE + ANSWER)
    real = host.orca

    def orca(command):
        if command[2] == "close":
            closed_at.append(host.now - host.sent_at)
        return real(command)

    sb.boot(request(), _deps_with(host, orca=orca))

    assert closed_at == [16.0]  # marker back at 10s, then the whole 6s window
    assert len([e for e in host.events if "screen" in e]) == 2


def test_marker_only_above_a_newer_answer_is_not_consent():
    host = Host(frames=lambda seconds: MORE)

    stopped(host, sb.EXIT_CONSENT)
    assert "terminal close" not in host.calls


def test_change_between_the_window_and_the_close_call_is_not_closed():
    host = Host()
    real = host.orca
    lists = []

    def orca(command):
        # The third list after the window is the one right before the close call.
        if command[2] == "list" and any(e.get("step") == 6 for e in host.events):
            lists.append(command)
            if len(lists) == 3:
                host.frames = lambda seconds: MORE
        return real(command)

    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), _deps_with(host, orca=orca))

    assert caught.value.exit_code == sb.EXIT_CLOSE
    assert "close call was not made" in str(caught.value)
    assert "terminal close" not in host.calls


def test_screen_that_cannot_be_rendered_is_not_consent():
    host = Host(source="screen-unavailable")

    assert "could not render" in stopped(host, sb.EXIT_CONSENT)
    assert "terminal close" not in host.calls


@pytest.mark.parametrize("options,code", [
    (dict(answers=False), sb.EXIT_CONSENT),
    (dict(restarts=10**6), sb.EXIT_QUIET)])
def test_by_hand_text_after_the_send_names_the_shared_mailbox(options, code):
    message = stopped(Host(**options), code)

    assert "already bound to Run " + RUN in message and "only one of them may drain" in message
    assert ("lastOutputAt as null" in message) == (code == sb.EXIT_QUIET)


def test_null_last_output_closes_on_an_unchanged_screen_and_names_the_mode():
    host = Host(last_output=None)

    sb.boot(request(), host.deps())

    step6 = next(e for e in host.events if e.get("step") == 6)
    assert host.closed and sb.MODE_SCREEN_LABEL + " sha256:" in step6["measured"]


def test_the_visible_mode_labels_are_pinned_as_literals():
    # The other mode tests build their expectations from the constants, so they would follow a
    # rename; the labels are printed on the step 6 line and read by people and tools.
    assert sb.MODE_SCREEN_LABEL == "mode=screen"
    assert sb.MODE_LABEL.format(sb.MODE_VALUE) == "mode=value"


def test_non_null_last_output_names_the_value_mode():
    host = Host()

    sb.boot(request(), host.deps())

    assert sb.MODE_LABEL.format(sb.MODE_VALUE) in next(e for e in host.events if e.get("step") == 6)["measured"]


def test_null_last_output_with_a_failed_screen_read_restarts_instead_of_raising():
    host = Host(last_output=None)
    real = host.orca
    state = {"reads": 0}

    def orca(command):
        in_quiet = any(e.get("step") == 5 for e in host.events)
        if in_quiet and command[2] == "read" and "--screen" in command:
            state["reads"] += 1
            if state["reads"] == 2:
                return 1, "", "read broke"
        return real(command)

    sb.boot(request(), _deps_with(host, orca=orca))

    step6 = next(e for e in host.events if e.get("step") == 6)
    assert host.closed and "restarts=1" in step6["measured"]


def test_process_alive_after_close_is_not_success():
    host = Host(process_survives=True)

    message = stopped(host, sb.EXIT_CLOSE)

    assert "still present" in message and "called retire with --execute" in message
    assert host.calls.count("terminal close") == 1


def test_predecessor_handle_equal_to_own_never_closes():
    host = Host()
    stopped(host, sb.EXIT_DUPLICATES, predecessor_handle=OWN)
    assert "terminal close" not in host.calls


def test_process_replaced_during_the_wait_is_not_closed():
    host = Host()
    seen = []

    def process_info(pid):
        seen.append(pid)
        return host.process if len(seen) == 1 else sb.ProcessInfo("ttys010", "claude", "tab-p:leaf-p")

    deps = sb.BootDeps(**{**host.deps().__dict__, "process_info": process_info})
    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), deps)

    assert caught.value.exit_code == sb.EXIT_CLOSE
    assert "terminal close" not in host.calls


def test_default_process_info_reads_the_last_pane_key(monkeypatch):
    def run(command, **_kwargs):
        out = "ttys009  claude\n" if "tty=,comm=" in command else (
            "claude ORCA_PANE_KEY=quoted:in-argv HOME=/h ORCA_PANE_KEY=tab:leaf\n")
        return ProcessResult(argv=tuple(command), returncode=0, stdout=out)

    monkeypatch.setattr(sb, "run_process", run)

    assert sb.default_process_info(PID) == sb.ProcessInfo("ttys009", "claude", "tab:leaf")


def test_default_process_info_absent_pid_is_none(monkeypatch):
    monkeypatch.setattr(
        sb, "run_process",
        lambda command, **_k: ProcessResult(argv=tuple(command), returncode=1))

    assert sb.default_process_info(PID) is None


def test_default_registry_reads_the_state_db(tmp_path, monkeypatch):
    database = tmp_path / "profile-state.db"
    with sqlite3.connect(database) as connection:
        connection.execute("create table profile_state_documents (domain text, payload text)")
        connection.execute(
            "insert into profile_state_documents values ('folderWorkspaces', ?)",
            (json.dumps([{"id": "aaaa", "folderPath": SEAT}]),))
    monkeypatch.setenv("ORCA_STATE_DB_PATH", str(database))

    assert sb.default_registry() == ({"id": "aaaa", "folderPath": SEAT},)


def test_cli_boot_exit_code_and_output(capsys, monkeypatch):
    loader = SourceFileLoader("master_succeed_boot_cli", str(SCRIPT))
    cli = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(cli)
    host = Host(run_answer="run-2")
    monkeypatch.setattr(
        cli, "default_deps",
        lambda emit: sb.BootDeps(**{**host.deps().__dict__, "emit": emit}))

    code = cli.main([
        "boot", "--seat-path", SEAT, "--seat-workspace", WORKSPACE, "--run", RUN,
        "--predecessor-handle", PRED, "--predecessor-pid", str(PID), "--session-id", "s",
        "--execute"])

    out = capsys.readouterr()
    assert code == sb.EXIT_RUN
    assert "step 3 run: FAILED" in out.out and "done so far:" in out.err


def test_cli_boot_refuses_fixture_json_before_any_call(capsys, monkeypatch):
    loader = SourceFileLoader("master_succeed_boot_cli", str(SCRIPT))
    cli = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(cli)
    host = Host()
    monkeypatch.setattr(cli, "default_deps", lambda emit: host.deps())
    argv = [
        "boot", "--seat-path", SEAT, "--seat-workspace", WORKSPACE, "--run", RUN,
        "--predecessor-handle", PRED, "--predecessor-pid", str(PID), "--session-id", "s"]

    for extra in (["--fixture-json", "{}"], ["--fixture-json="], ["--fixture-json", ""]):
        with pytest.raises(SystemExit) as caught:
            cli.main(argv + extra)
        assert caught.value.code == 2 and "--fixture-json" in capsys.readouterr().err
    assert host.calls == []


def test_own_handle_changed_during_the_wait_is_not_closed():
    host = Host()
    real = host.rows

    def rows():
        listed = real()
        if any(e.get("step") == 6 for e in host.events):
            listed[0] = {**listed[0], "handle": "term-own-2"}
        return listed

    host.rows = rows

    message = stopped(host, sb.EXIT_CLOSE)

    assert "term-own-2" in message and "close call was not made" in message
    assert "terminal close" not in host.calls


def test_registry_that_is_not_an_object_stops_step_one(tmp_path, monkeypatch):
    data = tmp_path / "orca-data.json"
    data.write_text("[]", encoding="utf-8")
    monkeypatch.setenv("ORCA_DATA_PATH", str(data))
    monkeypatch.delenv("ORCA_STATE_DB_PATH", raising=False)

    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), _deps_with(Host(), registry=sb.default_registry))

    assert caught.value.exit_code == sb.EXIT_SEAT and "not a JSON object" in str(caught.value)


# The predecessor's children as measured on a real Claude Code process (ps, 2026-12-21).
COPY_COMMAND = "cp -R /big /backup"
MCP_ONLY = (
    sb.ProcessRow(PID, 1, "claude --effort xhigh"),
    sb.ProcessRow(5001, PID, "ctx mcp serve"),
    sb.ProcessRow(5002, PID, "bearcli mcp-server"),
    sb.ProcessRow(5003, PID, "npm exec @modelcontextprotocol/server-pdf --stdio"),
    sb.ProcessRow(5004, 5003, "node mcp-pdf-server --stdio"),
    sb.ProcessRow(5005, PID, "uv run server"),
    sb.ProcessRow(5006, 5005, "python server.py"),
    sb.ProcessRow(5007, PID, "caffeinate -i -t 300"),
    sb.ProcessRow(5008, 4999, "cp -R /big /elsewhere"),  # not a descendant
)
TOOL_SHELL = "/bin/zsh -c source '/p/shell-snapshots/snapshot-1.sh' && eval '{0}'"
COPY_JOB = (
    sb.ProcessRow(6001, PID, TOOL_SHELL.format(COPY_COMMAND)),
    sb.ProcessRow(6002, 6001, COPY_COMMAND),
)
GIT_WRAPPER = sb.ProcessRow(6101, PID, '/bin/sh -c exec 3<&0; "$@" & watcher=$!; wait')
HOOK_SH = sb.ProcessRow(6102, PID, "sh -c ./statusline.sh")
MONITOR = (
    sb.ProcessRow(6201, PID, TOOL_SHELL.format("inbox-monitor --run r")),
    sb.ProcessRow(6202, 6201, "inbox-monitor --run r"),
)
ENDED_TOOL_CALL = sb.ProcessRow(6301, PID, TOOL_SHELL.format("ls"))


def test_no_children_closes():
    host = Host()

    sb.boot(request(), host.deps())

    assert host.closed


def test_mcp_only_children_close():
    host = Host(table=MCP_ONLY)

    sb.boot(request(), host.deps())

    assert host.closed


def test_a_copy_job_stops_the_close_and_is_named():
    host = Host(table=MCP_ONLY + COPY_JOB)

    message = stopped(host, sb.EXIT_CLOSE)

    assert "pid 6001" in message and "pid 6002: " + COPY_COMMAND in message
    assert "5001" not in message and "pid 5008" not in message
    assert "tool shell may be a monitor" in message and "sends no second one" in message
    assert sb.ALLOW_CHILD_JOBS_FLAG in message
    assert "terminal close" not in host.calls and not host.closed


def test_a_tool_call_seen_in_the_first_read_only_does_not_stop_the_close():
    host = Host(table_reads=(MCP_ONLY + (ENDED_TOOL_CALL,), MCP_ONLY))

    sb.boot(request(), host.deps())

    assert host.closed


def test_a_tool_shell_whose_command_changed_between_reads_is_not_a_job():
    changed = sb.ProcessRow(ENDED_TOOL_CALL.pid, PID, TOOL_SHELL.format("other"))
    host = Host(table_reads=(MCP_ONLY + (ENDED_TOOL_CALL,), MCP_ONLY + (changed,)))

    sb.boot(request(), host.deps())

    assert host.closed


def test_an_armed_monitor_stops_the_close_and_is_named():
    host = Host(table=MCP_ONLY + MONITOR)

    message = stopped(host, sb.EXIT_CLOSE)

    assert "pid 6201" in message and "pid 6202: inbox-monitor --run r" in message
    assert "tool shell may be a monitor" in message and not host.closed


def test_the_git_helper_wrapper_and_a_hook_shell_are_not_jobs():
    host = Host(table=MCP_ONLY + (GIT_WRAPPER, HOOK_SH))

    sb.boot(request(), host.deps())

    assert host.closed


def test_a_predecessor_that_is_not_claude_lists_child_shells_and_still_closes():
    host = Host(table=MCP_ONLY + COPY_JOB,
                process=sb.ProcessInfo("ttys009", "codex", "tab-p:leaf-p"))
    host.table = host.table + (sb.ProcessRow(PID, 1, "codex"),)

    sb.boot(request(), host.deps())

    printed = [sb.format_event(e) for e in host.events if sb.EVENT_NOTE in e]
    assert host.closed and any("not a Claude session" in line and "pid 6001" in line
                               for line in printed)


def test_the_retirement_request_asks_for_monitors_to_be_stopped():
    text, _marker = sb.retirement_request("c0de")

    assert "stop your own monitors and background shells" in text
    assert "restart outside your pane" in text and "name each one in your flush" in text


def test_a_table_without_the_predecessor_fails_closed():
    host = Host(table=MCP_ONLY[1:])

    message = stopped(host, sb.EXIT_CLOSE)

    assert "could not be read" in message and "terminal close" not in host.calls


def test_the_child_job_read_precedes_the_pane_measurement_and_the_duplicates_gate():
    host = Host()

    sb.boot(request(), host.deps())

    # Only the pane measurement (list, read) and the duplicates list sit between the last
    # table read and the close.
    assert host.table_reads_at[-1] == host.calls.index("terminal close") - 3


def test_allow_child_jobs_closes_and_prints_the_list():
    host = Host(table=MCP_ONLY + COPY_JOB)

    sb.boot(request(allow_child_jobs=True), host.deps())

    assert host.closed
    printed = [sb.format_event(e) for e in host.events if sb.EVENT_NOTE in e]
    assert any("pid 6002: " + COPY_COMMAND in line for line in printed)


def test_dry_run_prints_the_child_jobs_and_closes_nothing():
    host = Host(table=MCP_ONLY + COPY_JOB)

    sb.boot(request(execute=False), host.deps())

    printed = [sb.format_event(e) for e in host.events if sb.EVENT_NOTE in e]
    assert any("pid 6002: " + COPY_COMMAND in line for line in printed)
    assert not {"terminal send", "terminal close"} & set(host.calls)


def test_child_jobs_found_under_a_nested_agent():
    rows = (sb.ProcessRow(7001, PID, "claude --print"), sb.ProcessRow(7002, 7001, "make all"))

    assert [r.pid for r in sb.child_jobs(rows, PID)] == [7001, 7002]


# Each half of the tool-shell signature on its own is not enough, and neither is a shell name.
EVAL_NO_SNAPSHOT = sb.ProcessRow(6401, PID, "sh -c 'eval \"$x\"'")
SNAPSHOT_NO_EVAL = sb.ProcessRow(
    6402, PID, "/bin/zsh -c source '/p/shell-snapshots/snapshot-1.sh' && ls")
BASH_SNAPSHOT = sb.ProcessRow(
    6403, PID, "/bin/bash -c source '/p/shell-snapshots/snapshot-bash-1a2b.sh' && eval 'cp a b'")
SPACE_IN_SNAPSHOT_PATH = sb.ProcessRow(
    6404, PID,
    "/bin/zsh -c source '/p/Application Support/x/shell-snapshots/snapshot-1.sh' && eval 'cp a b'")


@pytest.mark.parametrize("row", [EVAL_NO_SNAPSHOT, SNAPSHOT_NO_EVAL], ids=["eval", "snapshot"])
def test_a_shell_with_half_the_signature_is_not_a_job(row):
    host = Host(table=MCP_ONLY + (row,))

    sb.boot(request(), host.deps())

    assert host.closed


@pytest.mark.parametrize(
    "row", [BASH_SNAPSHOT, SPACE_IN_SNAPSHOT_PATH], ids=["bash", "space-in-path"])
def test_a_tool_shell_in_bash_or_with_a_space_in_its_path_is_a_job(row):
    host = Host(table=MCP_ONLY + (row,))

    message = stopped(host, sb.EXIT_CLOSE)

    assert "pid {0}".format(row.pid) in message and not host.closed


def test_a_child_a_persisting_root_spawns_between_the_reads_is_listed():
    spawned = sb.ProcessRow(6203, 6201, "cp -R /big /backup")
    host = Host(table_reads=(MCP_ONLY + MONITOR, MCP_ONLY + MONITOR + (spawned,)))

    message = stopped(host, sb.EXIT_CLOSE)

    assert "pid 6201" in message and "pid 6203: cp -R /big /backup" in message



def test_a_failed_cursor_read_prints_a_note_and_the_boot_still_closes():
    host = Host()
    real = host.orca

    def orca(command):
        if "--cursor" in command:
            return 1, "", "orca: cursor is older than the retained output"
        return real(command)

    sb.boot(request(), _deps_with(host, orca=orca))

    assert host.closed
    assert any("answer not printed: " in str(e.get(sb.EVENT_NOTE, "")) for e in host.events)
    assert next(e for e in host.events if "answer" in e)["answer"] == ""


def test_one_unavailable_screen_after_the_send_only_delays_the_fin():
    host = Host()
    real, state = host.orca, {"left": 1}

    def orca(command):
        if state["left"] and host.sent and "--screen" in command:
            state["left"] -= 1
            return 0, json.dumps({"ok": True, "result": {"terminal": {
                "tail": ["old"], "source": "screen-unavailable", "latestCursor": "1"}}}), ""
        return real(command)

    sb.boot(request(), _deps_with(host, orca=orca))

    assert state["left"] == 0  # the unavailable screen was served
    assert host.closed
    assert next(e for e in host.events if e.get("step") == 5)["status"] == "ok"


def test_one_failed_terminal_list_in_the_quiet_window_restarts_it_and_closes():
    host = Host()
    real, state = host.orca, {"lists": 0}

    def orca(command):
        if any(e.get("step") == 5 for e in host.events) and tuple(command[1:3]) == ("terminal", "list"):
            state["lists"] += 1
            if state["lists"] == 2:  # the first listing of step 6 started the window
                return 1, "", "list broke"
        return real(command)

    sb.boot(request(), _deps_with(host, orca=orca))

    step6 = next(e for e in host.events if e.get("step") == 6)
    assert state["lists"] >= 2  # the second listing was the one that failed
    assert host.closed and "restarts=1" in step6["measured"]


TRUNCATED_JSON = '{"ok": tr'


def test_a_truncated_screen_answer_at_exit_zero_is_one_failed_read():
    host = Host()
    real, state = host.orca, {"left": 1}

    def orca(command):
        if state["left"] and host.sent and "--screen" in command:
            state["left"] -= 1
            return 0, TRUNCATED_JSON, ""  # json.loads raises ValueError
        return real(command)

    sb.boot(request(), _deps_with(host, orca=orca))

    assert state["left"] == 0 and host.closed


def test_a_truncated_terminal_list_in_the_quiet_window_is_one_failed_read():
    host = Host()
    real, state = host.orca, {"lists": 0}

    def orca(command):
        if any(e.get("step") == 5 for e in host.events) and tuple(command[1:3]) == ("terminal", "list"):
            state["lists"] += 1
            if state["lists"] == 2:
                return 0, TRUNCATED_JSON, ""
        return real(command)

    sb.boot(request(), _deps_with(host, orca=orca))

    step6 = next(e for e in host.events if e.get("step") == 6)
    assert state["lists"] >= 2 and host.closed
    assert "restarts=1" in step6["measured"]  # the failed listing dropped the running window


def test_a_step_5_read_that_recovered_is_not_reported_as_the_last_failure():
    host = Host(answers=False)  # the FIN never comes, so step 5 misses its deadline
    real, state = host.orca, {"left": 1}

    def orca(command):
        if state["left"] and host.sent and "--screen" in command:
            state["left"] -= 1
            return 1, "", "read broke once"
        return real(command)

    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), _deps_with(host, orca=orca))

    assert caught.value.exit_code == sb.EXIT_CONSENT and state["left"] == 0
    assert "the last screen read failed" not in str(caught.value)


def test_a_step_6_measurement_that_recovered_is_not_reported_as_the_last_failure():
    host = Host(restarts=10**6)  # the pane keeps changing, so step 6 misses its deadline
    real, state = host.orca, {"lists": 0}

    def orca(command):
        if any(e.get("step") == 5 for e in host.events) and tuple(command[1:3]) == ("terminal", "list"):
            state["lists"] += 1
            if state["lists"] == 1:
                return 1, "", "list broke once"
        return real(command)

    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), _deps_with(host, orca=orca))

    assert caught.value.exit_code == sb.EXIT_QUIET and state["lists"] > 1
    assert "the last measurement failed" not in str(caught.value)
    assert "last completed measurement" in str(caught.value)


def test_a_step_6_deadline_with_no_completed_measurement_says_so():
    host = Host()
    real = host.orca

    def orca(command):
        if any(e.get("step") == 5 for e in host.events) and tuple(command[1:3]) == ("terminal", "list"):
            return 1, "", "list broke"
        return real(command)

    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), _deps_with(host, orca=orca))

    assert caught.value.exit_code == sb.EXIT_QUIET
    assert "(0 restarts; no measurement completed)" in str(caught.value)


# --- BUG-29: one retirement request per predecessor across reruns and concurrent boots -------


EPOCH = 1_700_000_000.0  # a wall time whose local ISO form prints on every platform (Windows has no negative ones)
NO_FCNTL_ENV = "SUCCESSION_BOOT_TEST_NO_FCNTL"  # set it to run these files as on a platform without fcntl


@pytest.fixture(autouse=True)
def _without_fcntl_when_asked(monkeypatch):
    if os.environ.get(NO_FCNTL_ENV):
        monkeypatch.setattr(sb, "fcntl", None)


def needs_lock():
    """Skip a lock assertion where fcntl is missing: the guard is absent there, the record is not."""

    if getattr(sb, "fcntl", "not imported") is None:  # the base has no such name: run, and fail on the bug
        pytest.skip("no fcntl: the concurrency guard is absent on this platform")


def _records(host, tmp_path, **changes):
    """Deps with a record directory. The base has no such seam, so the same cases run there too."""

    if "record_dir" in sb.BootDeps.__dataclass_fields__:
        changes = {"record_dir": tmp_path / "records", **changes}
    return _deps_with(host, **changes)


def _leftover_temps(record_dir):
    return [p for p in record_dir.iterdir() if p.suffix == sb.TEMP_SUFFIX]


def _nonces(*values):
    queue = iter(values)
    return lambda: next(queue)


def _sends(host):
    return [c for c in host.commands if tuple(c[1:3]) == ("terminal", "send")]


def _closes(host):
    return [c for c in host.commands if tuple(c[1:3]) == ("terminal", "close")]


def _record_files(tmp_path):
    return sorted((tmp_path / "records").glob("*" + sb.RECORD_SUFFIX))


def test_retry_after_a_step_6_failure_resumes_the_request_and_closes_once(tmp_path):
    host = Host(restarts=10**6)
    deps = _records(host, tmp_path, nonce=_nonces("c0de", "beef"))
    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), deps)
    assert caught.value.exit_code == sb.EXIT_QUIET
    host.restarts = 0

    try:
        sb.boot(request(), deps)
        rerun_code = 0
    except sb.BootStepError as exc:
        rerun_code = exc.exit_code

    assert len(_sends(host)) == 1 and len(_closes(host)) == 1  # the base typed a second request
    assert rerun_code == 0
    assert any("no request was sent this run" in str(e.get(sb.EVENT_NOTE, "")) and MARKER in str(
        e.get(sb.EVENT_NOTE, "")) for e in host.events)
    assert _record_files(tmp_path) == []


def test_two_boots_at_once_send_one_request_and_one_close(tmp_path):
    needs_lock()
    host = Host()
    deps = _records(host, tmp_path)
    first_sent, second_done = threading.Event(), threading.Event()
    real, first_thread = host.orca, []
    codes = {}

    def orca(command):
        if tuple(command[1:3]) == ("terminal", "send") and threading.current_thread() is first_thread[0]:
            first_sent.set()
            assert second_done.wait(30)
        return real(command)

    def run(name):
        try:
            sb.boot(request(), _deps_with(host, **{**deps.__dict__, "orca": orca}))
            codes[name] = 0
        except sb.BootStepError as exc:
            codes[name] = exc.exit_code
        if name == "second":
            second_done.set()

    first = threading.Thread(target=run, args=("first",))
    first_thread.append(first)

    def run_second():
        assert first_sent.wait(30)
        run("second")

    second = threading.Thread(target=run_second)
    first.start()
    second.start()
    first.join(60)
    second.join(60)

    assert len(_sends(host)) == 1 and len(_closes(host)) == 1
    assert codes == {"first": 0, "second": sb.EXIT_LOCKED}


def test_a_boot_that_cannot_take_the_lock_sends_nothing_and_names_the_file(tmp_path):
    needs_lock()
    host = Host()
    deps = _records(host, tmp_path)
    holder = sb._predecessor_lock(request(), deps)
    holder.__enter__()
    try:
        message = stopped_with(host, deps, sb.EXIT_LOCKED)
    finally:
        holder.__exit__(None, None, None)

    assert host.commands == []
    assert sb.LOCK_SUFFIX in message and "sent and closed nothing" in message


def stopped_with(host, deps, code, **changes):
    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(**changes), deps)
    assert caught.value.exit_code == code, str(caught.value)
    return str(caught.value)


def test_the_record_is_written_before_the_send_and_a_failed_send_keeps_it(tmp_path):
    host = Host(send_fails=True)
    deps = _records(host, tmp_path)
    seen = {}
    real = host.orca

    def orca(command):
        if tuple(command[1:3]) == ("terminal", "send"):
            seen["files"] = _record_files(tmp_path)
        return real(command)

    stopped_with(host, _deps_with(host, **{**deps.__dict__, "orca": orca}), sb.EXIT_CONSENT)

    assert len(seen["files"]) == 1
    assert json.loads(seen["files"][0].read_text())["marker"] == MARKER
    assert len(_record_files(tmp_path)) == 1


def test_a_resume_waits_a_fresh_quiet_window_before_the_close(tmp_path):
    host = Host(restarts=10**6)
    deps = _records(host, tmp_path)
    stopped_with(host, deps, sb.EXIT_QUIET)
    host.restarts = 0
    began = host.now
    real = host.orca
    closed_at = []

    def orca(command):
        if tuple(command[1:3]) == ("terminal", "close"):
            closed_at.append(host.now)
        return real(command)

    sb.boot(request(), _deps_with(host, **{**deps.__dict__, "orca": orca}))

    assert closed_at and closed_at[0] - began >= request().quiet


@pytest.mark.parametrize("record", [
    {"handle": "term-other", "pid": PID},
    {"handle": PRED, "pid": PID + 1}])
def test_a_record_for_another_handle_or_pid_is_stale_and_a_new_request_is_sent(tmp_path, record):
    host = Host()
    deps = _records(host, tmp_path)
    path = sb._record_path(request(), deps)
    path.parent.mkdir(parents=True)
    path.write_text(json.dumps({"marker": "SUCCESSOR-FIN-old0", "sent_at": time.time() - 10.0, "cursor": "0", **record}))

    sb.boot(request(), deps)

    assert len(_sends(host)) == 1 and host.closed
    assert any("replaced a stale request record" in str(e.get(sb.EVENT_NOTE, "")) for e in host.events)


def test_a_resume_reuses_the_recorded_send_time(tmp_path):
    # The FIN reached a transcript at wall time 150, after the first send at 100; a fresh sent_at
    # (200 or later) would hide it, as transcript.find_fin keeps only files changed at or after it.
    host = Host(answers=False)
    wall = iter([100.0, 200.0, 200.0, 200.0])
    fin = sb.transcript.TranscriptFin("/t/p.jsonl", "answer", ("/t/p.jsonl",))
    seen = []

    def find_fin(dirs, seat, marker, sent_at, own_session=""):
        seen.append((marker, sent_at))
        return fin if sent_at <= 150.0 and marker == MARKER else None

    deps = _records(host, tmp_path, wall=lambda: next(wall), projects=("p",))
    with mock.patch.object(sb.transcript, "find_fin", find_fin), \
            mock.patch.object(sb.transcript, "read_fin", lambda *a: fin), \
            mock.patch.object(sb.transcript, "still_holds", lambda *a: True), \
            mock.patch.object(sb.transcript, "quiet_stamps", lambda *a: (("/t/p.jsonl", 1, 1),)):
        # first run: the FIN is not found yet, so step 5 times out
        with mock.patch.object(sb.transcript, "find_fin", lambda *a: None):
            stopped_with(host, deps, sb.EXIT_CONSENT, fin_timeout=2.0, quiet=2.0)
        record = json.loads(_record_files(tmp_path)[0].read_text())
        sb.boot(request(quiet=2.0), deps)

    assert record["sent_at"] == 100.0
    assert seen and all(sent_at == 100.0 for _marker, sent_at in seen)
    assert host.closed and len(_sends(host)) == 1


def test_new_request_replaces_a_matching_record(tmp_path):
    host = Host(restarts=10**6)
    deps = _records(host, tmp_path, nonce=_nonces("c0de", "beef"))
    stopped_with(host, deps, sb.EXIT_QUIET)
    host.restarts = 0

    with pytest.raises(sb.BootStepError):  # the pane answers the first marker, not the new one
        sb.boot(request(new_request=True), deps)

    assert len(_sends(host)) == 2
    assert json.loads(_record_files(tmp_path)[0].read_text())["marker"] == "SUCCESSOR-FIN-beef"
    assert any("--new-request" in str(e.get(sb.EVENT_NOTE, "")) for e in host.events)


def test_an_unreadable_record_stops_step_5_and_names_the_flag(tmp_path):
    host = Host()
    deps = _records(host, tmp_path)
    path = sb._record_path(request(), deps)
    path.parent.mkdir(parents=True)
    path.write_text("{not json")

    message = stopped_with(host, deps, sb.EXIT_CONSENT)

    assert "--new-request" in message and _sends(host) == []


def test_without_fcntl_the_record_works_and_boot_says_the_guard_is_absent(tmp_path, monkeypatch):
    monkeypatch.setattr(sb, "fcntl", None)
    host = Host()

    sb.boot(request(), _records(host, tmp_path))

    assert host.closed
    notes = [str(e.get(sb.EVENT_NOTE, "")) for e in host.events]
    assert sum("no file locking on this platform" in n for n in notes) == 1


def test_a_dry_run_takes_no_lock_and_writes_no_record(tmp_path):
    host = Host()

    sb.boot(request(execute=False), _records(host, tmp_path))

    assert not (tmp_path / "records").exists()


def test_the_cli_passes_new_request_to_boot(monkeypatch):
    loader = SourceFileLoader("master_succeed_boot_cli", str(SCRIPT))
    cli = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(cli)
    seen = []
    monkeypatch.setattr(cli, "boot", lambda req, deps: seen.append(req))
    monkeypatch.setattr(cli, "default_deps", lambda emit: None)
    base = ["boot", "--seat-path", SEAT, "--seat-workspace", WORKSPACE, "--run", RUN,
            "--predecessor-handle", PRED, "--predecessor-pid", str(PID), "--session-id", "s"]

    assert cli.main(base) == 0 and cli.main(base + ["--new-request"]) == 0

    assert [r.new_request for r in seen] == [False, True]


# --- BUG-29 round 2 ---------------------------------------------------------------------------


def _refused_second_boot(deps):
    """Start a second boot now: it must exit 48 and make no orca call."""

    def orca(command):
        raise AssertionError("the second boot made an orca call: {0}".format(command))

    with pytest.raises(sb.BootStepError) as caught:
        sb.boot(request(), sb.BootDeps(**{**deps.__dict__, "orca": orca}))
    assert caught.value.exit_code == sb.EXIT_LOCKED, str(caught.value)


def _boot_with_second_boot_at(host, deps, should_start):
    """Run boot; ``should_start(host, command)`` says when to start the second one."""

    real, started = host.orca, []

    def orca(command):
        if not started and should_start(host, command):
            started.append(command)
            _refused_second_boot(deps)
        return real(command)

    sb.boot(request(), _deps_with(host, **{**deps.__dict__, "orca": orca}))
    assert started, "the second boot was never started"


def test_the_lock_is_held_at_the_close_call(tmp_path):
    needs_lock()
    host = Host()
    deps = _records(host, tmp_path)

    _boot_with_second_boot_at(host, deps, lambda h, command: tuple(command[1:3]) == ("terminal", "close"))

    assert host.closed and len(_sends(host)) == 1


def test_the_lock_is_held_at_the_last_step_7_gate(tmp_path):
    needs_lock()
    probe = Host()
    sb.boot(request(), _records(probe, tmp_path / "probe"))
    last_gate = probe.calls.index("terminal close") - 1  # the call just before the close
    host = Host()
    deps = _records(host, tmp_path)

    _boot_with_second_boot_at(host, deps, lambda h, command: len(h.calls) == last_gate)

    assert host.closed and len(_sends(host)) == 1


def _write_record_file(request_, deps, **fields):
    path = sb._record_path(request_, deps)
    path.parent.mkdir(parents=True, exist_ok=True)
    values = {"marker": MARKER, "sent_at": time.time() - 10.0, "cursor": "0", "handle": PRED,
              "pid": PID, **fields}
    path.write_text(json.dumps(values))
    return path


UNREADABLE_RECORDS = [
    b"{not json", b"[]", json.dumps({"marker": MARKER}).encode(),
    b"\xff\xfe\x00",  # not UTF-8: read_text raises UnicodeDecodeError, a ValueError
    json.dumps({"marker": "an unrelated pane line", "sent_at": 1.0, "cursor": "0",
                "handle": PRED, "pid": PID}).encode(),  # not a marker boot generates
    json.dumps({"marker": MARKER, "sent_at": 1.0, "handle": PRED, "pid": PID}).encode(),  # no cursor
    b'{"marker": "SUCCESSOR-FIN-c0de", "sent_at": 1' + b"0" * 309 + b', "cursor": "0", '
    b'"handle": "term-pred", "pid": 4242}',  # an int too large for a float: OverflowError
    json.dumps({"marker": MARKER, "sent_at": None, "handle": PRED, "pid": PID}).encode(),
    json.dumps({"marker": MARKER, "sent_at": "100", "handle": PRED, "pid": PID}).encode(),
    json.dumps({"marker": MARKER, "sent_at": 1.0, "handle": PRED, "pid": "4242"}).encode(),
    json.dumps({"marker": 7, "sent_at": 1.0, "handle": PRED, "pid": PID}).encode(),
    json.dumps({"marker": MARKER, "sent_at": True, "handle": PRED, "pid": PID}).encode(),
]


@pytest.mark.parametrize("content", UNREADABLE_RECORDS)
def test_an_unreadable_or_mistyped_record_stops_step_5_without_the_flag(tmp_path, content):
    host = Host()
    deps = _records(host, tmp_path)
    path = _write_record_file(request(), deps)
    path.write_bytes(content)

    message = stopped_with(host, deps, sb.EXIT_CONSENT)

    assert "--new-request" in message and "unreadable" in message
    assert _sends(host) == [] and path.read_bytes() == content


@pytest.mark.parametrize("content", UNREADABLE_RECORDS)
def test_new_request_replaces_an_unreadable_or_mistyped_record_and_sends(tmp_path, content):
    host = Host()
    deps = _records(host, tmp_path)
    _write_record_file(request(), deps).write_bytes(content)

    sb.boot(request(new_request=True), deps)

    assert len(_sends(host)) == 1 and host.closed
    assert any("replacing the unreadable request record" in str(e.get(sb.EVENT_NOTE, ""))
               for e in host.events)


def test_a_resume_reads_the_answer_from_the_recorded_cursor(tmp_path):
    host = Host(repaints=["inline repaint"])
    host.sent = "an earlier request"
    deps = _records(host, tmp_path)
    _write_record_file(request(), deps, cursor="0")

    sb.boot(request(), deps)

    cursors = [c[c.index("--cursor") + 1] for c in host.commands if "--cursor" in c]
    assert cursors and cursors[0] == "0"
    assert STREAM[0] in next(e for e in host.events if "answer" in e)["answer"]
    assert len(_sends(host)) == 0 and host.closed


def test_a_failure_before_the_send_does_not_say_a_request_was_sent(tmp_path):
    host = Host()
    real = host.orca

    def orca(command):
        if tuple(command[1:3]) == ("terminal", "read") and "--screen" not in command:
            return 1, "", "cursor read refused"
        return real(command)

    message = stopped_with(
        host, _records(host, tmp_path, orca=orca), sb.EXIT_CONSENT)

    assert "nothing was sent" in message and "a rerun of boot --execute sends the request" in message
    assert "waits for it" not in message and "sent (or tried to send)" not in message
    assert _sends(host) == []


def test_a_record_that_cannot_be_written_stops_before_the_send(tmp_path, monkeypatch):
    host = Host()
    deps = _records(host, tmp_path)

    def broken(*_args):
        raise OSError(errno.EROFS, "read-only file system")

    monkeypatch.setattr(sb.os, "replace", broken)
    message = stopped_with(host, deps, sb.EXIT_CONSENT)

    assert "cannot write the request record" in message and "nothing was sent" in message
    assert _sends(host) == []
    assert _leftover_temps(tmp_path / "records") == []


def test_a_failed_send_says_it_was_sent_or_tried(tmp_path):
    host = Host(send_fails=True)

    message = stopped_with(host, _records(host, tmp_path), sb.EXIT_CONSENT)

    assert "sent (or tried to send) the CLOSE_WAIT request" in message
    assert "The request was sent (or boot tried to send it)" in message


def test_the_step_3_text_sends_the_operator_to_a_rerun_not_a_second_fin(tmp_path):
    host = Host(run_answer="run-2")

    message = stopped_with(host, _records(host, tmp_path), sb.EXIT_RUN)

    assert "rerun boot --execute, which resumes a request an earlier run recorded" in message
    assert "type no FIN request" in message and "follow the card's handshake" not in message


def test_a_dry_run_says_it_would_resume_and_changes_nothing(tmp_path):
    host = Host()
    deps = _records(host, tmp_path, wall=lambda: EPOCH)
    path = _write_record_file(request(), deps, sent_at=EPOCH - 33.0)
    before = path.read_text()

    sb.boot(request(execute=False), deps)

    text = next(e["measured"] for e in host.events if e.get("step") == 5)
    assert "would resume the outstanding request" in text and MARKER in text
    assert "(33s ago)" in text and "sent (or tried to send)" in text
    assert "send nothing" in text and "would send to" not in text
    assert path.read_text() == before and not list(path.parent.glob("*" + sb.LOCK_SUFFIX))


@pytest.mark.parametrize("fields,words", [
    ({"pid": PID + 1}, "stale request record"),
    ({}, "replace the outstanding request")])
def test_a_dry_run_names_a_stale_record_and_the_new_request_flag(tmp_path, fields, words):
    host = Host()
    deps = _records(host, tmp_path)
    _write_record_file(request(), deps, **fields)

    sb.boot(request(execute=False, new_request=not fields), deps)

    text = next(e["measured"] for e in host.events if e.get("step") == 5)
    assert words in text and "would send to" in text


@pytest.mark.parametrize("content", UNREADABLE_RECORDS)
def test_a_dry_run_names_an_unreadable_record(tmp_path, content):
    host = Host()
    deps = _records(host, tmp_path)
    path = _write_record_file(request(), deps)
    path.write_bytes(content)

    sb.boot(request(execute=False), deps)

    text = next(e["measured"] for e in host.events if e.get("step") == 5)
    assert "is unreadable" in text and "--new-request" in text
    assert path.read_bytes() == content


def _cursor_read_refused(host):
    real = host.orca

    def orca(command):
        if tuple(command[1:3]) == ("terminal", "read") and "--screen" not in command:
            return 1, "", "cursor read refused"
        return real(command)

    return orca


def test_a_failure_before_the_send_that_replaces_a_matching_record_says_a_plain_rerun_resumes(tmp_path):
    host = Host()
    deps = _records(host, tmp_path, orca=_cursor_read_refused(host))
    _write_record_file(request(), deps)

    message = stopped_with(host, deps, sb.EXIT_CONSENT, new_request=True)

    assert "a plain rerun of boot --execute resumes the old request" in message
    assert "--new-request` replaces it" in message
    assert "a rerun of boot --execute sends the request" not in message
    assert _sends(host) == []


def test_a_failure_before_the_send_over_a_stale_record_says_a_rerun_sends(tmp_path):
    host = Host()
    deps = _records(host, tmp_path, orca=_cursor_read_refused(host))
    _write_record_file(request(), deps, pid=PID + 1)

    message = stopped_with(host, deps, sb.EXIT_CONSENT)

    assert "a rerun of boot --execute sends the request" in message
    assert "resumes the old request" not in message


def test_a_failure_before_the_send_with_an_unreadable_record_says_a_plain_rerun_stops(tmp_path):
    host = Host()
    deps = _records(host, tmp_path, orca=_cursor_read_refused(host))
    _write_record_file(request(), deps).write_bytes(b"\xff\xfe\x00")

    message = stopped_with(host, deps, sb.EXIT_CONSENT, new_request=True)

    assert "a plain rerun of boot --execute stops at step 5" in message
    assert "sends the request" not in message


def test_a_lock_directory_that_cannot_be_created_is_exit_48_with_its_own_message(tmp_path):
    host = Host()
    blocker = tmp_path / "afile"
    blocker.write_text("x")

    message = stopped_with(host, _records(host, tmp_path, record_dir=blocker / "records"), sb.EXIT_LOCKED)

    assert "cannot create or secure the record directory" in message and "another boot holds" not in message
    assert host.commands == []


def test_a_lock_file_that_cannot_be_opened_is_exit_48_with_its_own_message(tmp_path):
    host = Host()
    deps = _records(host, tmp_path)
    sb._lock_path(request(), deps).mkdir(parents=True)  # a directory where the lock file belongs

    message = stopped_with(host, deps, sb.EXIT_LOCKED)

    assert "cannot open the lock file" in message and "another boot holds" not in message
    assert host.commands == []


def test_a_flock_error_other_than_contention_is_exit_48_with_its_own_message(tmp_path, monkeypatch):
    class BrokenFcntl:
        LOCK_EX, LOCK_NB = 2, 4

        @staticmethod
        def flock(_fd, _operation):
            raise OSError(errno.ENOLCK, "no locks available")

    monkeypatch.setattr(sb, "fcntl", BrokenFcntl)
    host = Host()

    message = stopped_with(host, _records(host, tmp_path), sb.EXIT_LOCKED)

    assert "cannot lock the file" in message and "another boot holds" not in message
    assert host.commands == []


def test_contention_names_the_lock_file_and_says_what_is_true_when_the_first_boot_succeeds(tmp_path):
    needs_lock()
    host = Host()
    deps = _records(host, tmp_path)
    with sb._predecessor_lock(request(), deps):
        message = stopped_with(host, deps, sb.EXIT_LOCKED)

    assert str(sb._lock_path(request(), deps)) in message
    assert "nothing is left to do" in message and "wait for it to finish" not in message.lower()


def test_a_bad_state_directory_stops_execute_cleanly_before_any_orca_call(tmp_path, monkeypatch):
    monkeypatch.setenv("MOGUI_STATE_DIR", "relative/not-absolute")
    host = Host()
    defaults = sb.default_deps(host.events.append)
    deps = _deps_with(host, record_dir=defaults.record_dir, record_dir_error=defaults.record_dir_error)

    message = stopped_with(host, deps, sb.EXIT_LOCKED)

    assert "MOGUI_STATE_DIR" in message and "Traceback" not in message
    assert host.commands == []


def test_a_bad_state_directory_only_notes_on_a_dry_run(tmp_path, monkeypatch):
    monkeypatch.setenv("MOGUI_STATE_DIR", "relative/not-absolute")
    host = Host()
    defaults = sb.default_deps(host.events.append)
    deps = _deps_with(host, record_dir=defaults.record_dir, record_dir_error=defaults.record_dir_error)

    sb.boot(request(execute=False), deps)

    assert any("request record not read" in str(e.get(sb.EVENT_NOTE, "")) for e in host.events)
    assert any(e.get("step") == 5 and "would send to" in e["measured"] for e in host.events)


def test_the_cli_exits_48_with_a_message_on_a_bad_state_directory(capsys, monkeypatch):
    loader = SourceFileLoader("master_succeed_boot_cli", str(SCRIPT))
    cli = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(cli)
    monkeypatch.setenv("MOGUI_STATE_DIR", "relative/not-absolute")
    host = Host()
    real_default = cli.default_deps
    monkeypatch.setattr(cli, "default_deps", lambda emit: sb.BootDeps(**{
        **host.deps().__dict__, "emit": emit, **{
            k: getattr(real_default(emit), k) for k in ("record_dir", "record_dir_error")}}))

    code = cli.main([
        "boot", "--seat-path", SEAT, "--seat-workspace", WORKSPACE, "--run", RUN,
        "--predecessor-handle", PRED, "--predecessor-pid", str(PID), "--session-id", "s", "--execute"])

    out = capsys.readouterr()
    assert code == sb.EXIT_LOCKED and "MOGUI_STATE_DIR" in out.err and "Traceback" not in out.err


def test_a_record_with_an_explicit_null_cursor_is_readable(tmp_path):
    host = Host()
    host.sent = "an earlier request"  # the pane holds the request the record names
    deps = _records(host, tmp_path)
    _write_record_file(request(), deps, cursor=None)

    sb.boot(request(), deps)

    assert _sends(host) == [] and host.closed


def test_each_record_write_uses_its_own_temporary_file_and_syncs_it(tmp_path, monkeypatch):
    host = Host()
    deps = _records(host, tmp_path)
    records = tmp_path / "records"
    records.mkdir()
    events, replaced = [], []
    real_fsync, real_replace = os.fsync, os.replace

    def fsync(fd):
        kind = "directory" if stat.S_ISDIR(os.fstat(fd).st_mode) else "file"
        events.append(("fsync", kind))
        return real_fsync(fd)

    def replace(source, target):
        events.append(("replace", None))
        replaced.append(source)
        return real_replace(source, target)

    monkeypatch.setattr(sb.os, "fsync", fsync)
    monkeypatch.setattr(sb.os, "replace", replace)

    for sent_at in (1.0, 2.0):
        sb._write_record(request(), deps, {"marker": MARKER, "sent_at": sent_at, "cursor": "0",
                                           "handle": PRED, "pid": PID})

    # Per write: the file is synced before the rename and the directory sync is attempted after
    # it (a platform that cannot open a directory skips that sync).
    one_write = [("fsync", "file"), ("replace", None)]
    if os.name != "nt":
        one_write.append(("fsync", "directory"))
    assert events == one_write * 2
    assert len(set(map(str, replaced))) == 2
    assert _leftover_temps(records) == []


# --- BUG-29 PR #564 round 2: the age of a resumed request, the texts and the hardening --------


def _jsonl(role, text):
    return json.dumps({"type": role, "message": {"role": role, "content": [
        {"type": "text", "text": text}]}}) + "\n"


def _stale_fin_case(tmp_path, first_run_age, new_text=None, new_name="new.jsonl", **second_run):
    """The reviewer's case: run 1 sends and exits 45, the FIN lands late in old.jsonl, later work
    goes into new.jsonl of the same seat (a /clear), and run 2 comes ``first_run_age`` seconds
    after the send. Returns (second host, exit code or 0)."""

    projects = tmp_path / "projects"
    folder = projects / sb.transcript.workspace_dir_name(SEAT)
    folder.mkdir(parents=True)
    now = time.time()
    clock = {"base": now - first_run_age}

    def deps_for(host):
        return _records(host, tmp_path, projects=(str(projects),),
                        wall=lambda: clock["base"] + host.now)

    first = Host(answers=False)
    stopped_with(first, deps_for(first), sb.EXIT_CONSENT, session_id="succ")
    old, new = folder / "old.jsonl", folder / new_name
    old.write_text(_jsonl("user", "fin request") + _jsonl("assistant", "flushed\n" + MARKER))
    os.utime(old, (now - first_run_age / 2, now - first_run_age / 2))
    new.write_text(new_text or _jsonl("user", "new task from the owner")
                   + _jsonl("assistant", "Shall I push?"))
    os.utime(new, (now - 5, now - 5))
    clock["base"] = now
    second = Host(answers=False)
    try:
        sb.boot(request(session_id="succ", **second_run), deps_for(second))
        return second, 0
    except sb.BootStepError as exc:
        return second, exc.exit_code


def _fresh_seat_case(tmp_path, layout):
    """One fresh boot over transcripts written before it: ``layout`` is (name, text, seconds old)
    triples. Returns (host, exit code or 0, message)."""

    projects = tmp_path / "projects"
    folder = projects / sb.transcript.workspace_dir_name(SEAT)
    folder.mkdir(parents=True)
    now = time.time()
    for name, text, age in layout:
        path = folder / name
        path.write_text(text)
        os.utime(path, (now - age, now - age))
    host = Host(answers=False)
    deps = _records(host, tmp_path, projects=(str(projects),), wall=lambda: now - 100 + host.now)
    try:
        sb.boot(request(session_id="succ"), deps)
        return host, 0, ""
    except sb.BootStepError as exc:
        return host, exc.exit_code, str(exc)


_FIN_TEXT = _jsonl("user", "fin request") + _jsonl("assistant", "flushed\n" + MARKER)
_OTHER_TEXT = _jsonl("user", "new task") + _jsonl("assistant", "Shall I push?")


def test_a_fresh_boot_stops_when_a_newer_transcript_does_not_end_in_the_marker(tmp_path):
    host, code, message = _fresh_seat_case(
        tmp_path, [("old.jsonl", _FIN_TEXT, 50), ("new.jsonl", _OTHER_TEXT, 5)])

    assert code == sb.EXIT_CONSENT and not host.closed
    assert "old.jsonl" in message and "new.jsonl" in message
    assert "new session after its FIN" in message and "by hand" in message
    assert ("If new.jsonl is this session's own transcript, rerun boot --execute with "
            "--session-id new, which is its file name without .jsonl") in message
    assert "Rerun boot --execute first" not in message
    assert "Rerun boot --execute only in the --session-id case above; otherwise close by hand" in message
    assert "check-duplicates" in message
    assert "run no `orca orchestration check --ack` here" in message
    assert "that rerun resumes this request only within --resume-max-age" in message
    assert "is not this session's own transcript" not in message


def test_a_named_session_transcript_among_the_candidates_means_the_newer_file_is_not_this_sessions(tmp_path):
    host, code, message = _fresh_seat_case(tmp_path, [
        ("old.jsonl", _FIN_TEXT, 50), ("succ.jsonl", _OTHER_TEXT, 20), ("new.jsonl", _OTHER_TEXT, 5)])

    assert code == sb.EXIT_CONSENT and not host.closed
    assert ("new.jsonl is not this session's own transcript (a transcript named by --session-id "
            "succ was found), so check the pane and retire it by hand") in message
    assert "rerun boot --execute with --session-id" not in message
    assert "Rerun boot --execute only" not in message and "Rerun boot --execute first" not in message
    assert "run no `orca orchestration check --ack` here" in message and "check-duplicates" in message


def test_a_wrong_session_id_makes_the_live_own_transcript_stop_boot_and_the_text_names_the_fix(tmp_path):
    host, code, message = _fresh_seat_case(
        tmp_path, [("old.jsonl", _FIN_TEXT, 50), ("live-own.jsonl", _OTHER_TEXT, 5)])
    assert code == sb.EXIT_CONSENT and not host.closed

    projects = tmp_path / "projects"
    rerun = Host(answers=False)
    deps = _records(rerun, tmp_path, projects=(str(projects),), wall=lambda: time.time() + rerun.now)
    sb.boot(request(session_id="live-own"), deps)

    assert "--session-id live-own," in message and rerun.closed


def test_a_fresh_boot_closes_when_the_newest_transcript_holds_the_fin(tmp_path):
    host, code, _ = _fresh_seat_case(
        tmp_path, [("unrelated.jsonl", _OTHER_TEXT, 50), ("fin.jsonl", _FIN_TEXT, 5)])

    assert code == 0 and host.closed


def test_a_fresh_boot_ignores_the_successors_own_transcript_when_it_is_newest(tmp_path):
    host, code, _ = _fresh_seat_case(
        tmp_path, [("old.jsonl", _FIN_TEXT, 50), ("succ.jsonl", _OTHER_TEXT, 5)])

    assert code == 0 and host.closed


def test_a_resume_stops_when_a_newer_transcript_does_not_end_in_the_marker(tmp_path):
    second, code = _stale_fin_case(tmp_path, first_run_age=600)

    assert code == sb.EXIT_CONSENT and _sends(second) == [] and _closes(second) == []


def test_a_resume_ignores_the_successors_own_transcript_when_it_is_newest(tmp_path):
    second, code = _stale_fin_case(tmp_path, first_run_age=600, new_name="succ.jsonl")

    assert code == 0 and second.closed


def test_a_resume_long_after_the_send_does_not_close_a_predecessor_that_moved_on(tmp_path):
    second, code = _stale_fin_case(tmp_path, first_run_age=36000)

    assert (_sends(second), _closes(second)) == ([], [])  # the base of this round closed here
    assert code == sb.EXIT_CONSENT


def test_the_refusal_names_the_age_the_flag_and_nothing_is_waited_for(tmp_path):
    projects_free = Host()
    deps = _records(projects_free, tmp_path, wall=lambda: EPOCH + projects_free.now)
    _write_record_file(request(), deps, sent_at=EPOCH - 36000.0)

    message = stopped_with(projects_free, deps, sb.EXIT_CONSENT)

    assert "36000s ago" in message and "--resume-max-age 1800s" in message
    assert "--new-request" in message and re.search(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d", message)
    assert projects_free.now == 0.0  # no poll, no wait
    assert _sends(projects_free) == [] and not projects_free.closed


def test_a_resume_within_the_age_closes_through_a_fin_transcript_that_is_the_newest(tmp_path):
    second, code = _stale_fin_case(tmp_path, first_run_age=600, new_text=_FIN_TEXT)

    assert code == 0 and second.closed and _sends(second) == []


def test_resume_max_age_is_the_bound_and_a_record_from_the_future_is_refused(tmp_path):
    host = Host()
    host.sent = "an earlier request"
    deps = _records(host, tmp_path, wall=lambda: EPOCH + host.now)
    _write_record_file(request(), deps, sent_at=EPOCH - 100.0)  # 100s ago

    assert "--resume-max-age 50s" in stopped_with(host, deps, sb.EXIT_CONSENT, resume_max_age=50.0)
    sb.boot(request(resume_max_age=100.0), deps)  # exactly at the bound: resumes
    assert host.closed

    future = Host()
    future.sent = "an earlier request"
    deps = _records(future, tmp_path / "future", wall=lambda: EPOCH + future.now)
    _write_record_file(request(), deps, sent_at=EPOCH + 3600.0)
    assert "in the future" in stopped_with(future, deps, sb.EXIT_CONSENT)


def test_new_request_ignores_the_age(tmp_path):
    host = Host()
    deps = _records(host, tmp_path, wall=lambda: EPOCH + host.now)
    _write_record_file(request(), deps, sent_at=EPOCH - 36000.0)

    sb.boot(request(new_request=True), deps)

    assert len(_sends(host)) == 1 and host.closed


def test_a_dry_run_says_execute_would_stop_on_an_old_record(tmp_path):
    host = Host()
    deps = _records(host, tmp_path, wall=lambda: EPOCH)
    _write_record_file(request(), deps, sent_at=EPOCH - 36000.0)

    sb.boot(request(execute=False), deps)

    text = next(e["measured"] for e in host.events if e.get("step") == 5)
    assert "--execute would stop at step 5" in text and "--new-request" in text


def test_a_resume_note_says_sent_or_tried_names_the_flag_and_prints_iso_and_age(tmp_path):
    host = Host()
    host.sent = "an earlier request"
    deps = _records(host, tmp_path)
    _write_record_file(request(), deps)

    sb.boot(request(), deps)

    notes = [str(e.get(sb.EVENT_NOTE, "")) for e in host.events]
    note = next(n for n in notes if "no request was sent this run" in n)
    assert "recorded as sent (or tried to send)" in note and "--new-request" in note
    assert re.search(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d \(\d+s ago\)", note)
    assert "wall time" not in note


@pytest.mark.parametrize("value", ["0", "-5", "nan", "inf"])
def test_resume_max_age_must_be_positive_and_finite(value):
    with pytest.raises(sb.SuccessionError) as caught:
        sb.boot(request(resume_max_age=float(value)), Host().deps())
    assert sb.RESUME_MAX_AGE_FLAG in str(caught.value)


def test_the_cli_passes_resume_max_age_to_boot_with_a_default_of_1800(monkeypatch):
    loader = SourceFileLoader("master_succeed_boot_cli", str(SCRIPT))
    cli = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(cli)
    seen = []
    monkeypatch.setattr(cli, "boot", lambda req, deps: seen.append(req))
    monkeypatch.setattr(cli, "default_deps", lambda emit: None)
    base = ["boot", "--seat-path", SEAT, "--seat-workspace", WORKSPACE, "--run", RUN,
            "--predecessor-handle", PRED, "--predecessor-pid", str(PID), "--session-id", "s"]

    assert cli.main(base) == 0 and cli.main(base + [sb.RESUME_MAX_AGE_FLAG, "60"]) == 0

    assert [r.resume_max_age for r in seen] == [1800.0, 60.0]


NOT_WINDOWS = pytest.mark.skipif(os.name == "nt", reason="Windows has no group and other mode bits")


@NOT_WINDOWS
def test_the_record_directory_is_created_private_whatever_the_umask(tmp_path):
    host = Host()
    deps = _records(host, tmp_path)
    previous = os.umask(0)
    try:
        sb.boot(request(), deps)
    finally:
        os.umask(previous)

    assert (deps.record_dir.stat().st_mode & 0o777) == sb.RECORD_DIR_MODE


@pytest.mark.skipif(not hasattr(os, "O_NOFOLLOW"), reason="the platform has no O_NOFOLLOW")
def test_a_lock_file_that_is_a_symlink_is_refused_not_followed(tmp_path):
    host = Host()
    deps = _records(host, tmp_path)
    deps.record_dir.mkdir(parents=True)
    target = tmp_path / "elsewhere"
    target.write_text("")
    sb._lock_path(request(), deps).symlink_to(target)

    message = stopped_with(host, deps, sb.EXIT_LOCKED)

    assert "cannot open the lock file" in message and host.commands == []


# --- PR #564 round 2 review: the record directory, deep JSON, the directory sync, the texts ---

NO_DIRECTORY_FSYNC = pytest.mark.skipif(
    os.name == "nt", reason="a directory cannot be opened for fsync there: the sync is best effort")


def test_a_future_dated_record_prints_in_seconds_not_a_negative_age(tmp_path):
    host = Host()
    deps = _records(host, tmp_path, wall=lambda: EPOCH)
    _write_record_file(request(), deps, sent_at=EPOCH + 3600.0)

    message = stopped_with(host, deps, sb.EXIT_CONSENT)

    assert "(in 3600s)" in message and "in the future" in message
    assert "-3600s" not in message and "3600s ago" not in message


@NOT_WINDOWS
def test_an_existing_record_directory_with_loose_bits_is_tightened(tmp_path):
    host = Host()
    deps = _records(host, tmp_path)
    deps.record_dir.mkdir(parents=True)
    deps.record_dir.chmod(0o755)

    sb.boot(request(), deps)

    assert (deps.record_dir.stat().st_mode & 0o777) == sb.RECORD_DIR_MODE


@NOT_WINDOWS
def test_a_record_directory_owned_by_another_user_is_refused(tmp_path, monkeypatch):
    host = Host()
    deps = _records(host, tmp_path)
    deps.record_dir.mkdir(parents=True)
    monkeypatch.setattr(sb.os, "geteuid", lambda: os.stat(deps.record_dir).st_uid + 1)

    message = stopped_with(host, deps, sb.EXIT_LOCKED)

    assert "owned by another user" in message and host.commands == []


def test_a_record_directory_that_is_a_symlink_is_refused(tmp_path):
    host = Host()
    deps = _records(host, tmp_path)
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    deps.record_dir.parent.mkdir(parents=True, exist_ok=True)
    try:
        deps.record_dir.symlink_to(elsewhere, target_is_directory=True)
    except (OSError, NotImplementedError):
        pytest.skip("the platform cannot make a symlink here")

    message = stopped_with(host, deps, sb.EXIT_LOCKED)

    assert "not a directory" in message and host.commands == []


def test_json_nested_deeper_than_the_parser_is_an_unreadable_record_not_a_crash(tmp_path):
    deep = b"[" * 200000 + b"0" + b"]" * 200000
    host = Host()
    deps = _records(host, tmp_path)
    path = _write_record_file(request(), deps)
    path.write_bytes(deep)

    assert "unreadable" in stopped_with(host, deps, sb.EXIT_CONSENT)
    sb.boot(request(new_request=True), deps)
    assert len(_sends(host)) == 1 and host.closed


DIRECTORY_SYNC_ERRORS = [errno.EINVAL, getattr(errno, "ENOTSUP", errno.EINVAL),
                         getattr(errno, "EOPNOTSUPP", errno.EINVAL), errno.EIO]


def _directory_fsync_fails(monkeypatch, error):
    """Make ``os.fsync`` raise ``error`` for every directory descriptor opened read-only."""

    real_fsync, real_open, real_close, directory_fds = os.fsync, os.open, os.close, set()

    def open_directory(path, flags, *args, **kwargs):
        fd = real_open(path, flags, *args, **kwargs)
        if flags == os.O_RDONLY and os.path.isdir(path):
            directory_fds.add(fd)
        return fd

    def close(fd):  # a closed descriptor number is reused by the next file
        directory_fds.discard(fd)
        return real_close(fd)

    def fsync(fd):
        if fd in directory_fds:
            raise OSError(error, os.strerror(error))
        return real_fsync(fd)

    monkeypatch.setattr(sb.os, "open", open_directory)
    monkeypatch.setattr(sb.os, "close", close)
    monkeypatch.setattr(sb.os, "fsync", fsync)


@NO_DIRECTORY_FSYNC
@pytest.mark.parametrize("error", DIRECTORY_SYNC_ERRORS)
def test_a_failed_directory_sync_is_a_note_and_the_request_is_sent_once(tmp_path, monkeypatch, error):
    host = Host(restarts=10**6)
    deps = _records(host, tmp_path, nonce=_nonces("c0de", "beef"))
    _directory_fsync_fails(monkeypatch, error)

    stopped_with(host, deps, sb.EXIT_QUIET)  # the request went out, step 6 never got quiet
    assert len(_sends(host)) == 1 and len(_record_files(tmp_path)) == 1
    notes = [str(e.get(sb.EVENT_NOTE, "")) for e in host.events]
    assert any("directory sync skipped for" in n and str(deps.record_dir) in n
               and os.strerror(error) in n for n in notes)

    host.restarts = 0
    sb.boot(request(), deps)  # the record is real: a rerun resumes it and sends nothing

    assert len(_sends(host)) == 1 and host.closed and _record_files(tmp_path) == []


@NO_DIRECTORY_FSYNC
def test_new_request_still_sends_when_the_directory_sync_fails(tmp_path, monkeypatch):
    host = Host(restarts=10**6)
    deps = _records(host, tmp_path, nonce=_nonces("c0de", "beef"))
    _directory_fsync_fails(monkeypatch, errno.EINVAL)
    stopped_with(host, deps, sb.EXIT_QUIET)
    host.restarts = 0

    with pytest.raises(sb.BootStepError):  # the pane answers the first marker, not the new one
        sb.boot(request(new_request=True), deps)

    assert len(_sends(host)) == 2
    assert json.loads(_record_files(tmp_path)[0].read_text())["marker"] == "SUCCESSOR-FIN-beef"


def test_a_failure_before_the_send_over_an_aged_record_says_a_plain_rerun_stops(tmp_path):
    host = Host()
    deps = _records(host, tmp_path, orca=_cursor_read_refused(host),
                    wall=lambda: EPOCH + host.now)
    _write_record_file(request(), deps, sent_at=EPOCH - 36000.0)

    message = stopped_with(host, deps, sb.EXIT_CONSENT, new_request=True)

    assert "outside --resume-max-age" in message and "a plain rerun of boot --execute stops" in message
    assert "resumes the old request" not in message
    assert sb._NO_ACK in message


def test_a_failure_before_the_send_over_an_unreadable_record_keeps_the_no_ack_warning(tmp_path):
    host = Host()
    deps = _records(host, tmp_path, orca=_cursor_read_refused(host))
    _write_record_file(request(), deps).write_text("{not json")

    message = stopped_with(host, deps, sb.EXIT_CONSENT, new_request=True)

    assert "unreadable request record is still in place" in message
    assert sb._NO_ACK in message


@NO_DIRECTORY_FSYNC
def test_a_newly_created_record_directory_is_synced_in_its_parent_before_the_send(tmp_path, monkeypatch):
    host = Host()
    deps = _records(host, tmp_path)
    synced = []
    monkeypatch.setattr(sb, "_sync_directory", lambda directory, _deps, _outcome: synced.append(directory))

    sb.boot(request(), deps)
    first = list(synced)
    synced.clear()
    sb.boot(request(), _records(Host(), tmp_path))  # the directory exists now

    assert deps.record_dir.parent in first
    assert deps.record_dir.parent not in synced


def test_the_aged_stop_keeps_the_no_ack_warning_and_says_nothing_was_sent(tmp_path):
    host = Host()
    deps = _records(host, tmp_path, wall=lambda: EPOCH + host.now)
    _write_record_file(request(), deps, sent_at=EPOCH - 36000.0)

    message = stopped_with(host, deps, sb.EXIT_CONSENT)

    assert "run no `orca orchestration check --ack` here" in message
    assert "Boot sent nothing this run" in message and "--new-request" in message
    assert "an earlier request" not in message


@pytest.mark.parametrize("name,text", [
    ("after_send", sb.BY_HAND[5]), ("step_3", sb.BY_HAND[3]),
    ("step_7", sb.BY_HAND[7])])
def test_the_resume_texts_say_how_long_a_rerun_resumes(name, text):
    assert "younger than --resume-max-age" in text and "--new-request" in text


def test_the_lock_contention_text_says_how_long_a_rerun_resumes(tmp_path):
    needs_lock()
    host = Host()
    deps = _records(host, tmp_path)
    with sb._predecessor_lock(request(), deps):
        contention = stopped_with(host, deps, sb.EXIT_LOCKED)

    assert "younger than --resume-max-age" in contention


class CursorReadFails(Host):
    def orca(self, command):
        if "--cursor" in command:
            return 1, "", "cursor refused"
        return super().orca(command)


def test_a_failed_cursor_read_says_the_stream_was_not_read_and_the_close_still_happens():
    host = CursorReadFails()

    sb.boot(request(), host.deps())

    printed = next(sb.format_event(e) for e in host.events if "screen" in e)
    assert "answer not printed: " in "".join(str(e.get(sb.EVENT_NOTE, "")) for e in host.events)
    assert "(not read: the cursor read failed" in printed
    assert "a full-screen pane adds no stream lines" not in printed
    assert host.closed


def test_the_child_jobs_text_says_how_long_a_rerun_resumes():
    jobs = stopped(Host(table=MCP_ONLY + COPY_JOB), sb.EXIT_CLOSE)

    assert "younger than --resume-max-age" in jobs


# --- mgm-87np.9.1 and mgm-ktlj: every by-hand retire re-checks duplicates first ---

RETIRE_LINE = "master-succeed retire --self-handle " + OWN + " --target-handle " + PRED
RECHECK_COMMAND = ("master-succeed check-duplicates --self-handle {0} --marker own-session "
                   "--expect-predecessor {1}".format(OWN, PRED))


def _assert_rechecks_before_retire(message):
    assert RECHECK_COMMAND in message and RETIRE_LINE in message
    assert message.index(RECHECK_COMMAND) < message.index(RETIRE_LINE)
    assert "{recheck}" not in message
    assert "prints an empty `duplicates` list" in message
    assert "exit code" not in message and "exits 0" not in message
    assert message.count("FIN line is the last line of its latest answer") == 1
    assert "<own>" not in message


@pytest.mark.parametrize("number", [5, 6, 7])
def test_each_step_text_that_offers_a_retire_names_the_duplicate_check_first(number):
    message = sb._failure_text(request(), Host().deps(), number, "step", "reason", [], False,
                               own=OWN)

    _assert_rechecks_before_retire(message)
    assert message.index("Rerun boot --execute first") < message.index(RETIRE_LINE)


def test_the_too_old_record_text_names_the_duplicate_check_before_the_retire(tmp_path):
    host = Host()
    deps = _records(host, tmp_path, wall=lambda: EPOCH + host.now)
    _write_record_file(request(), deps, sent_at=EPOCH - 36000.0)

    message = stopped_with(host, deps, sb.EXIT_CONSENT)

    _assert_rechecks_before_retire(message)
    assert "run no `orca orchestration check --ack` here" in message


def test_the_unreadable_record_text_names_the_duplicate_check_before_the_retire(tmp_path):
    host = Host()
    deps = _records(host, tmp_path)
    _write_record_file(request(), deps).write_text("{not json")

    message = stopped_with(host, deps, sb.EXIT_CONSENT)

    _assert_rechecks_before_retire(message)
    assert sb._NO_ACK in message


def test_the_check_command_quotes_this_runs_values():
    message = sb._duplicate_check_command(request(session_id="a b"), "own's")

    assert "'a b'" in message and "'own'\"'\"'s'" in message


MAILBOX_SENTENCE = ("this terminal is already bound to Run {0} and the predecessor is still "
                    "alive".format(RUN))


def test_the_mailbox_paragraph_is_printed_after_a_send_and_for_a_too_old_record(tmp_path):
    after_send = sb._failure_text(request(), Host().deps(), 5, "step", "reason", [], False, own=OWN)
    host = Host()
    deps = _records(host, tmp_path, wall=lambda: EPOCH + host.now)
    _write_record_file(request(), deps, sent_at=EPOCH - 36000.0)

    too_old = stopped_with(host, deps, sb.EXIT_CONSENT)

    assert MAILBOX_SENTENCE in after_send and MAILBOX_SENTENCE in too_old
    no_ack = "run no `orca orchestration check --ack` here"
    assert no_ack in after_send and no_ack in too_old


def test_the_step_3_text_carries_the_real_own_handle_in_both_from_flags():
    message = sb._failure_text(request(), Host().deps(), 3, "step", "reason", [], False, own=OWN)

    assert "run-current --from {0}`".format(OWN) in message
    assert "--id {0} --from {1}`".format(RUN, OWN) in message
    assert "<own>" not in message


def test_the_reprinted_screen_after_a_restart_is_the_one_step_6_held(tmp_path):
    from test_succession_transcript import (  # the transcript fixtures live next to their tests
        ANSWER_WITH_MARKER, SCROLLED, Seat, assistant)

    seat, host = Seat(tmp_path), Host(frames=SCROLLED, last_output=None)  # null lastOutputAt: the screen is the pane
    seat.write(ANSWER_WITH_MARKER)
    sleeps = []

    def sleep(seconds):
        host.now += seconds
        sleeps.append(seconds)
        if len(sleeps) == 2:
            seat.append(assistant("a late line\n" + MARKER), mtime=3000)

    sb.boot(request(), seat.deps(host, sleep=sleep))

    blocks = [sb.format_event(e) for e in host.events if "answer" in e]
    step_6 = next(e["measured"] for e in host.events if e.get("step") == 6)
    assert "restarts=1" in step_6 and len(blocks) == 2
    assert "predecessor screen (current frame;" in blocks[-1]


def test_the_retire_line_prints_the_own_handle_the_check_above_it_carries():
    message = sb._failure_text(request(), Host().deps(), 5, "step", "reason", [], False, own=OWN)

    assert RETIRE_LINE in message and "--self-handle " + OWN + " --marker" in message
    assert "<own>" not in message


def test_an_own_handle_that_spells_the_placeholder_stays_as_measured_in_the_check():
    message = sb._failure_text(request(), Host().deps(), 5, "step", "reason", [], False, own="a<own>b")

    assert "check-duplicates --self-handle 'a<own>b' --marker" in message
    assert "retire --self-handle 'a<own>b' --target-handle" in message


def test_the_retire_line_keeps_the_placeholder_before_step_1_measured_the_own_handle():
    message = sb._failure_text(request(), Host().deps(), 5, "step", "reason", [], False)

    assert "master-succeed retire --self-handle <own> --target-handle " + PRED in message


def test_a_handle_that_changed_during_the_wait_names_the_new_handle_in_the_check(monkeypatch):
    real = sb._measure_seat
    calls = []

    def seat(request_, deps):
        calls.append(1)
        return real(request_, deps) if len(calls) == 1 else ("term-new", "measured")

    monkeypatch.setattr(sb, "_measure_seat", seat)

    message = stopped(Host(), sb.EXIT_CLOSE)

    by_hand = message.split("by hand: ", 1)[1]
    assert "own handle is now term-new, step 1 measured " + OWN in message
    assert "--self-handle term-new --marker own-session" in by_hand
    assert OWN not in by_hand and RETIRE_LINE not in by_hand
    assert "Rerun boot --execute" in by_hand and sb._NO_ACK in by_hand
    assert "younger than --resume-max-age" in by_hand and "--new-request" in by_hand


def test_a_failed_new_request_write_with_a_young_record_says_how_long_a_rerun_resumes(
        tmp_path, monkeypatch):
    host = Host()
    deps = _records(host, tmp_path)
    _write_record_file(request(), deps)

    def broken(*_args):
        raise OSError(errno.EROFS, "read-only file system")

    monkeypatch.setattr(sb.os, "replace", broken)
    message = stopped_with(host, deps, sb.EXIT_CONSENT, new_request=True)

    assert "old request record is still in place" in message
    assert "younger than --resume-max-age" in message and sb._NO_ACK in message


def test_a_failed_write_with_no_record_does_not_warn_on_ack(tmp_path, monkeypatch):
    host = Host()
    deps = _records(host, tmp_path)

    def broken(*_args):
        raise OSError(errno.EROFS, "read-only file system")

    monkeypatch.setattr(sb.os, "replace", broken)
    message = stopped_with(host, deps, sb.EXIT_CONSENT)

    assert "nothing was sent" in message and sb._NO_ACK not in message


@NO_DIRECTORY_FSYNC
def test_each_directory_sync_note_says_what_may_not_survive(tmp_path, monkeypatch):
    host = Host()
    deps = _records(host, tmp_path)
    _directory_fsync_fails(monkeypatch, errno.EINVAL)

    sb.boot(request(), deps)

    notes = [str(e.get(sb.EVENT_NOTE, "")) for e in host.events]
    parent = [n for n in notes if "directory sync skipped for {0}:".format(deps.record_dir.parent) in n]
    assert parent
    assert any("the new record directory may not survive a crash" in n for n in parent)
    assert not any("request record is written" in n for n in parent)
    assert any("the request record is written but may not survive a crash" in n
               for n in notes if "skipped for {0}:".format(deps.record_dir) in n)
