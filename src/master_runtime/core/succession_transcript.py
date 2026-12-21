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


def candidates(dirs: Sequence[str], seat_path: str, sent_at: float) -> Tuple[str, ...]:
    """Every ``*.jsonl`` directly in each seat directory changed at or after ``sent_at``, newest first."""

    found: list[Tuple[int, str]] = []
    for folder in seat_dirs(seat_path, dirs):
        try:
            names = os.listdir(folder)
        except OSError:
            continue  # this projects directory has no folder for the seat
        for name in names:
            path = os.path.join(folder, name)
            try:
                stat = _recent(path, sent_at)
            except OSError:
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


def find_fin(
    dirs: Sequence[str], seat_path: str, marker: str, sent_at: float
) -> Optional[TranscriptFin]:
    """The newest candidate whose last conversational record is an answer ending in ``marker``."""

    considered = candidates(dirs, seat_path, sent_at)
    for path in considered:
        try:
            fin = read_fin(path, marker)
        except OSError:
            continue  # unreadable or vanished: a later candidate may hold the FIN
        if fin:
            return replace(fin, considered=considered)
    return None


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
