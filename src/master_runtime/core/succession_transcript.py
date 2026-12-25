"""Read a Claude Code predecessor's FIN from its JSONL transcript.

The screen is only one frame of a pane a person may have scrolled, so the boot also
accepts the transcript. Claude Code keeps a seat's transcripts as ``*.jsonl`` files
directly in ``<projects>/<seat path with every other character a hyphen>``.
"""

from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass, replace
from datetime import datetime
from pathlib import Path
from typing import Mapping, Optional, Sequence, Tuple

_HOOK_FEEDBACK = "Stop hook feedback"
TAIL_BYTES = 1024 * 1024  # a real seat transcript is about 14 MB; the answer is at its end
JSONL_SUFFIX = ".jsonl"
PROJECTS_DIR = "projects"
SUBAGENTS_DIR = "subagents"
ASSISTANT = "assistant"
HUMAN = "human"
UNFINISHED = "unfinished"


@dataclass(frozen=True)
class TranscriptFin:
    path: str
    answer: str
    considered: Tuple[str, ...] = ()  # the candidates listed by the search that found it


def workspace_dir_name(seat_path: str) -> str:
    """Claude Code names a project folder after its resolved path, every other character a hyphen."""

    return re.sub(r"[^A-Za-z0-9]", "-", os.path.realpath(seat_path))


def projects_dirs(environ: Mapping[str, str], home: str) -> Tuple[str, ...]:
    """The projects directories a seat's transcripts can be in, one per resolved path."""

    config = environ.get("CLAUDE_CONFIG_DIR", "")
    found = [os.path.join(config, PROJECTS_DIR)] if config else []
    found.append(os.path.join(home, ".claude", PROJECTS_DIR))
    return tuple({os.path.realpath(path): path for path in found}.values())


def seat_dirs(seat_path: str, dirs: Sequence[str]) -> Tuple[str, ...]:
    name = workspace_dir_name(seat_path)
    return tuple(os.path.join(projects, name) for projects in dirs)


def searched_dirs(seat_path: str, dirs: Sequence[str]) -> str:
    return ", ".join(seat_dirs(seat_path, dirs))


def _blocks(content: object) -> Tuple[str, bool, bool, bool]:
    """(text, has_tool_use, has_tool_result, has_thinking) of one message's content."""

    if isinstance(content, str):
        return content, False, False, False
    parts: list[str] = []
    kinds: set = set()
    for block in content if isinstance(content, list) else ():
        if isinstance(block, Mapping):
            if isinstance(block.get("type"), str):
                kinds.add(block["type"])
            if block.get("type") == "text":
                parts.append(str(block.get("text") or ""))
    return (
        "\n".join(parts), "tool_use" in kinds, "tool_result" in kinds,
        bool(kinds & {"thinking", "redacted_thinking"}))


def last_conversational(lines: Sequence[str]) -> Optional[Tuple[str, str]]:
    """(kind, text) of the last human prompt or assistant message, or None when there is none.

    ``lines`` come from splitting the file on ``\\n`` only: a record may hold U+2028 and the
    like raw. The kind is ``human``, ``assistant`` or ``unfinished``. It is ``unfinished``
    after the answer when a later line does not parse (half written or damaged), when
    Stop hook feedback follows (the predecessor is made to continue), when a thinking-only
    record follows, and for an assistant record that calls a tool. Tool results, hook
    output, system and attachment records and side chains are skipped. A user record with
    no text (an image-only prompt) is a human prompt. A line that does not parse is
    overruled only by a conversational record after it.
    """

    last: Optional[Tuple[str, str]] = None
    for raw in (line for line in lines if line.strip()):
        try:
            record = json.loads(raw)
        except ValueError:
            last = (UNFINISHED, "a line does not parse")
            continue
        if not isinstance(record, Mapping):
            continue
        message = record.get("message")
        if record.get("type") not in ("user", ASSISTANT) or not isinstance(message, Mapping):
            continue
        text, tool_use, tool_result, thinking = _blocks(message.get("content"))
        is_assistant = record["type"] == ASSISTANT
        # Real Stop hook feedback records carry isMeta, so this comes before the meta skip.
        if not is_assistant and text.lstrip().startswith(_HOOK_FEEDBACK):
            last = (UNFINISHED, "")
        elif record.get("isSidechain") or record.get("isMeta"):
            continue
        elif is_assistant:
            if tool_use or (thinking and not text.strip()):
                last = (UNFINISHED, "")
            elif text.strip():
                last = (ASSISTANT, text)
        elif not tool_result:
            last = (HUMAN, text)
    return last


def ends_with_marker(text: str, marker: str) -> bool:
    lines = [line.strip() for line in text.split("\n") if line.strip()]
    return bool(lines) and lines[-1] == marker


def _recent(path: str, sent_at: float) -> Optional[os.stat_result]:
    """The stat of a ``*.jsonl`` changed at or after ``sent_at``, else None."""

    if not path.endswith(JSONL_SUFFIX):
        return None
    info = os.stat(path)
    return info if info.st_mtime >= sent_at else None


def candidates(
    dirs: Sequence[str], seat_path: str, sent_at: float, strict: bool = False
) -> Tuple[str, ...]:
    """Every ``*.jsonl`` directly in each seat directory changed at or after ``sent_at``, newest first.

    By default a listing or stat that fails is skipped. With ``strict`` only a missing folder or
    file is skipped and any other OSError is raised, so a failed discovery is not read as "none".
    """

    missing = FileNotFoundError if strict else OSError
    found: list[Tuple[int, str]] = []
    for folder in seat_dirs(seat_path, dirs):
        try:
            names = os.listdir(folder)
        except missing:
            continue  # this projects directory has no folder for the seat
        for name in names:
            path = os.path.join(folder, name)
            try:
                stat = _recent(path, sent_at)
            except missing:
                continue  # vanished between the listing and the stat
            if stat:
                found.append((stat.st_mtime_ns, path))
    return tuple(path for _mtime, path in sorted(set(found), reverse=True))


def _subagent_files(transcript_path: str) -> Tuple[str, ...]:
    folder = os.path.join(transcript_path[:-len(JSONL_SUFFIX)], SUBAGENTS_DIR)
    try:
        names = os.listdir(folder)
    except (FileNotFoundError, NotADirectoryError):
        return ()
    return tuple(os.path.join(folder, name) for name in names)


def quiet_stamps(
    considered: Sequence[str], sent_at: float, own_session: str
) -> Tuple[Tuple[str, int, int], ...]:
    """(path, size, mtime_ns) of the considered transcripts and of their subagent files.

    ``considered`` is the list the FIN search read, so a session that first writes later is
    not watched; subagent folders are listed on every call. The successor's own transcript
    and its subagent files (``own_session``, from ``--session-id``) are left out. With no
    ``own_session`` nothing is left out, which can only delay the close, never advance it.
    A vanished file is left out, which changes the result; any other OSError is raised.
    """

    own = own_session + JSONL_SUFFIX if own_session else None
    found = []
    for transcript_path in considered:
        if os.path.basename(transcript_path) == own:
            continue
        for path in (transcript_path,) + _subagent_files(transcript_path):
            try:
                info = _recent(path, sent_at)
            except FileNotFoundError:
                continue
            if info:
                found.append((path, info.st_size, info.st_mtime_ns))
    return tuple(sorted(found))


def _others(considered: Sequence[str], own_session: str) -> Tuple[str, ...]:
    """``considered`` without the successor's own transcript (``own_session`` from ``--session-id``)."""

    own = own_session + JSONL_SUFFIX if own_session else None
    return tuple(path for path in considered if os.path.basename(path) != own)


def find_fin(
    dirs: Sequence[str], seat_path: str, marker: str, sent_at: float, own_session: str = ""
) -> Optional[TranscriptFin]:
    """The FIN of the newest candidate other than the successor's own, when it ends in ``marker``.

    A newer candidate that does not end in the marker means the predecessor's seat moved on
    (a ``/clear`` or a new session) after an older transcript's FIN, so that FIN no longer counts.
    A newer candidate that vanished is skipped. One that cannot be read for any other reason
    raises: the older FIN is not accepted past a transcript that may hold a newer session.
    """

    considered = candidates(dirs, seat_path, sent_at)
    for path in _others(considered, own_session):
        try:
            fin = read_fin(path, marker)
        except FileNotFoundError:
            continue  # vanished between the listing and the read: the next candidate decides
        return replace(fin, considered=considered) if fin else None
    return None


def names_candidate(dirs: Sequence[str], seat_path: str, sent_at: float, own_session: str) -> bool:
    """True when a candidate is the transcript file named by ``own_session``."""

    found = candidates(dirs, seat_path, sent_at)
    return bool(own_session) and len(_others(found, own_session)) != len(found)


def new_session(
    dirs: Sequence[str], seat_path: str, sent_at: float, own_session: str, fin: TranscriptFin
) -> Optional[str]:
    """A transcript that appeared after step 5 listed ``fin.considered``, newer than the FIN transcript.

    The successor's own transcript is left out. A vanished file is skipped; any other OSError is raised.
    """

    try:
        fin_ns = os.stat(fin.path).st_mtime_ns
    except FileNotFoundError:
        return None  # the FIN transcript vanished: still_holds reports that
    for path in _others(candidates(dirs, seat_path, sent_at, strict=True), own_session):
        if path in fin.considered:
            continue  # a write to a watched file is already a quiet_stamps change
        try:
            if os.stat(path).st_mtime_ns > fin_ns:
                return path
        except FileNotFoundError:
            continue
    return None


def superseded_fin(
    dirs: Sequence[str], seat_path: str, marker: str, sent_at: float, own_session: str = ""
) -> Optional[Tuple[str, str]]:
    """(older FIN transcript, newer transcript) when ``find_fin`` refuses a FIN because of a newer one."""

    readable = []
    for path in _others(candidates(dirs, seat_path, sent_at), own_session):
        try:
            readable.append((path, read_fin(path, marker)))
        except OSError:
            continue
    if len(readable) < 2 or readable[0][1]:
        return None
    older = next((path for path, fin in readable[1:] if fin), None)
    return (older, readable[0][0]) if older else None


def _last_in_tail(path: str, size: int) -> Optional[Tuple[str, str]]:
    """The last conversational record from the file's tail, from the whole file when the tail has none."""

    with open(path, "rb") as handle:
        if size > TAIL_BYTES:
            handle.seek(size - TAIL_BYTES)
            handle.readline()  # drop the first line: the seek usually lands inside a record
        lines = handle.read().decode("utf-8", errors="replace").split("\n")
    last = last_conversational(lines)
    if last is None and size > TAIL_BYTES:
        text = Path(path).read_text(encoding="utf-8", errors="replace")
        last = last_conversational(text.split("\n"))
    return last


def read_fin(path: str, marker: str) -> Optional[TranscriptFin]:
    stat = os.stat(path)
    last = _last_in_tail(path, stat.st_size)
    if last is None or last[0] != ASSISTANT or not ends_with_marker(last[1], marker):
        return None
    return TranscriptFin(path, last[1])


def still_holds(fin: TranscriptFin, marker: str) -> bool:
    return read_fin(fin.path, marker) is not None


# Records a Stop hook turn writes next to its feedback and its answer. A turn that holds
# anything else (a prompt, a tool call, other text, a queued command) is other activity.
_BOOKKEEPING_TYPES = frozenset({
    "api-request", "api-request-blob", "api-request-route", "api-request-shape", "ai-title",
    "atis-latch", "call-started", "cost-state", "data-flow-records", "last-prompt", "mode",
    "permission-mode", "session-owner", "tools-used"})
_TURN_ATTACHMENTS = frozenset({"deferred_tools_record", "goal_status", "hook_success"})


@dataclass(frozen=True)
class ReprintFacts:
    """What the transcript tail shows after the FIN, measured and not judged.

    ``reprints`` counts the records ending in the marker inside re-print turns after the first
    record that ends in the marker; a marker printed inside a turn that is other activity is not counted.
    ``tail_only`` is true when the file was read from a seek into it: the first marker record
    in view may then be a re-print and not the FIN, so ``reprints`` is only a lower bound.
    ``last_other_at`` is the epoch time of the newest timestamped record that is not part of
    a re-print turn, or None when no such record carries a timestamp. When ``tail_only`` it is
    dated only from turns after the first feedback in view, so it is None when there is none.
    """

    reprints: int
    last_other_at: Optional[float]
    tail_only: bool = False


def _tail_records(path: str) -> Tuple[list, bool]:
    """(records, seeked): the parsed records of the file's tail in order, None for a line that does not parse."""

    size = os.stat(path).st_size
    seeked = size > TAIL_BYTES  # one decision for the seek and for the flag
    with open(path, "rb") as handle:
        if seeked:
            handle.seek(size - TAIL_BYTES)
            handle.readline()  # the seek usually lands inside a record
        text = handle.read().decode("utf-8", errors="replace")
    found: list = []
    for raw in (line for line in text.split("\n") if line.strip()):
        try:
            record = json.loads(raw)
        except ValueError:
            found.append(None)
            continue
        found.append(record if isinstance(record, Mapping) else None)
    return found, seeked


def _text_of(record: Mapping) -> Tuple[str, bool, bool, bool]:
    message = record.get("message")
    return _blocks(message.get("content")) if isinstance(message, Mapping) else ("", False, False, False)


def _ends_in_marker(record: Optional[Mapping], marker: str) -> bool:
    if record is None or record.get("type") != ASSISTANT or record.get("isSidechain"):
        return False
    return ends_with_marker(_text_of(record)[0], marker)


def _is_feedback(record: Optional[Mapping]) -> bool:
    if record is None or record.get("type") != "user" or record.get("isSidechain"):
        return False
    return _text_of(record)[0].lstrip().startswith(_HOOK_FEEDBACK)


def _fits_reprint_turn(record: Optional[Mapping], marker: str) -> bool:
    """True for a record a re-print turn may hold besides its feedback; unknown kinds do not fit."""

    if record is None or record.get("isSidechain"):
        return False
    kind = record.get("type")
    if not isinstance(kind, str):
        return False  # a malformed record is other activity, and must not raise
    if kind in _BOOKKEEPING_TYPES or kind == "system":
        return True
    if kind == "attachment":
        attachment = record.get("attachment")
        attached = attachment.get("type") if isinstance(attachment, Mapping) else None
        return isinstance(attached, str) and attached in _TURN_ATTACHMENTS
    if kind != ASSISTANT:
        return False
    text, tool_use, tool_result, thinking = _text_of(record)
    if tool_use or tool_result:
        return False
    lines = [line.strip() for line in text.split("\n") if line.strip()]
    return lines == [marker] if lines else thinking


def _prints_marker_alone(record: Optional[Mapping], marker: str) -> bool:
    if record is None or record.get("type") != ASSISTANT or record.get("isSidechain"):
        return False
    text, tool_use, tool_result, _thinking = _text_of(record)
    lines = [line.strip() for line in text.split("\n") if line.strip()]
    return lines == [marker] and not (tool_use or tool_result)


def _epoch(record: Optional[Mapping]) -> Optional[float]:
    stamp = record.get("timestamp") if record else None
    if not isinstance(stamp, str):
        return None
    try:
        return datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def reprint_facts(path: str, marker: str) -> Optional[ReprintFacts]:
    """The re-print count and the newest non-re-print record time, or None without a FIN in the tail.

    The first record ending in ``marker`` is the FIN. A re-print turn starts at a Stop hook
    feedback record and runs to the next one; it is a re-print only when it holds a record
    that prints the marker alone and every other record in it fits (``_fits_reprint_turn``),
    so a turn the model is still working on is other activity. The FIN and what follows it
    up to the first feedback, and every turn that holds anything else, are other activity.
    When the read was seeked the FIN may be out of view, so the count is flagged
    ``tail_only``. This report feeds the operator only: no rule of the quiet window reads it.
    """

    records, seeked = _tail_records(path)
    fin = next((i for i, r in enumerate(records) if _ends_in_marker(r, marker)), None)
    if fin is None:
        return None
    prefix = records[:fin + 1]  # the FIN, and what follows it before the first feedback
    turns: list = []
    for record in records[fin + 1:]:
        if _is_feedback(record):
            turns.append([record])
        elif turns:
            turns[-1].append(record)
        else:
            prefix.append(record)
    reprints, other_turns = 0, []
    for turn in turns:
        rest = turn[1:]
        if all(_fits_reprint_turn(r, marker) for r in rest) and any(
                _prints_marker_alone(r, marker) for r in rest):
            reprints += sum(_ends_in_marker(r, marker) for r in rest)
        else:
            other_turns.extend(turn)
    # When seeked, the first marker in view may be a re-print, so the prefix cannot date other
    # activity: only the turns after it can. Records are in file order, so those are the newer ones.
    dated = other_turns if seeked else prefix + other_turns
    # Only records that carry a timestamp can date the last other activity.
    stamps = [stamp for stamp in map(_epoch, dated) if stamp is not None]
    return ReprintFacts(reprints, max(stamps) if stamps else None, seeked)
