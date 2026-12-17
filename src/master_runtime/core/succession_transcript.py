"""Read a Claude Code predecessor's FIN from its JSONL transcript.

The screen is only one frame of a pane a person may have scrolled, so the boot also
accepts the transcript. Claude Code keeps a seat's transcripts as ``*.jsonl`` files
directly in ``<projects>/<seat path with every other character a hyphen>``.
"""

from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Mapping, Optional, Sequence, Tuple

_HOOK_FEEDBACK = "Stop hook feedback"
TAIL_BYTES = 1024 * 1024  # a real seat transcript is about 14 MB; the answer is at its end


@dataclass(frozen=True)
class TranscriptFin:
    path: str
    answer: str
    size: int
    mtime_ns: int


def workspace_dir_name(seat_path: str) -> str:
    """Claude Code names a project folder after its resolved path, every other character a hyphen."""

    return re.sub(r"[^A-Za-z0-9]", "-", os.path.realpath(seat_path))


def projects_dirs(environ: Mapping[str, str], home: str) -> Tuple[str, ...]:
    """The projects directories a seat's transcripts can be in, one per resolved path."""

    config = environ.get("CLAUDE_CONFIG_DIR", "")
    found = [os.path.join(config, "projects")] if config else []
    found.append(os.path.join(home, ".claude", "projects"))
    return tuple({os.path.realpath(path): path for path in found}.values())


def seat_dirs(seat_path: str, dirs: Sequence[str]) -> Tuple[str, ...]:
    name = workspace_dir_name(seat_path)
    return tuple(os.path.join(projects, name) for projects in dirs)


def searched_dirs(seat_path: str, dirs: Sequence[str]) -> str:
    return ", ".join(seat_dirs(seat_path, dirs)) or "none (no projects directory known)"


def _text_blocks(content: object) -> Tuple[str, bool, bool]:
    """(text, has_tool_use, has_tool_result) of one message's content."""

    if isinstance(content, str):
        return content, False, False
    parts: list[str] = []
    tool_use = tool_result = False
    for block in content if isinstance(content, list) else ():
        if not isinstance(block, Mapping):
            continue
        kind = block.get("type")
        if kind == "text":
            parts.append(str(block.get("text") or ""))
        tool_use = tool_use or kind == "tool_use"
        tool_result = tool_result or kind == "tool_result"
    return "\n".join(parts), tool_use, tool_result


def last_conversational(lines: Sequence[str]) -> Optional[Tuple[str, str]]:
    """("human"|"assistant", text) of the last human prompt or assistant message.

    Tool results, hook output, Stop hook feedback, system and attachment records, side
    chains and thinking-only records are not conversational. A user record with no text
    (an image-only prompt) is a human prompt. An assistant record that calls a tool counts
    with empty text: the answer was not final.
    """

    last: Optional[Tuple[str, str]] = None
    for raw in lines:
        try:
            record = json.loads(raw)
        except ValueError:
            continue  # a half-written last line, or the cut start of a tail
        if not isinstance(record, Mapping) or record.get("isSidechain") or record.get("isMeta"):
            continue
        message = record.get("message")
        if record.get("type") not in ("user", "assistant") or not isinstance(message, Mapping):
            continue
        text, tool_use, tool_result = _text_blocks(message.get("content"))
        if record["type"] == "assistant":
            if tool_use:
                last = ("assistant", "")
            elif text.strip():
                last = ("assistant", text)
        elif not tool_result and not text.lstrip().startswith(_HOOK_FEEDBACK):
            last = ("human", text)
    return last


def ends_with_marker(text: str, marker: str) -> bool:
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    return bool(lines) and lines[-1] == marker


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
                stat = os.stat(path)
            except OSError:
                continue  # vanished between the listing and the stat
            if name.endswith(".jsonl") and stat.st_mtime >= sent_at:
                found.append((stat.st_mtime_ns, path))
    return tuple(path for _mtime, path in sorted(set(found), reverse=True))


def find_fin(
    dirs: Sequence[str], seat_path: str, marker: str, sent_at: float
) -> Optional[TranscriptFin]:
    """The newest candidate whose last conversational record is an answer ending in ``marker``."""

    for path in candidates(dirs, seat_path, sent_at):
        fin = read_fin(path, marker)
        if fin:
            return fin
    return None


def _last_in_tail(path: str, size: int) -> Optional[Tuple[str, str]]:
    """The last conversational record from the file's tail, from the whole file when the tail has none."""

    with open(path, "rb") as handle:
        if size > TAIL_BYTES:
            handle.seek(size - TAIL_BYTES)
            handle.readline()  # the first line of a tail is cut
        lines = handle.read().decode("utf-8", errors="replace").splitlines()
    last = last_conversational(lines)
    if last is None and size > TAIL_BYTES:
        text = Path(path).read_text(encoding="utf-8", errors="replace")
        last = last_conversational(text.splitlines())
    return last


def read_fin(path: str, marker: str) -> Optional[TranscriptFin]:
    stat = os.stat(path)
    last = _last_in_tail(path, stat.st_size)
    if last is None or last[0] != "assistant" or not ends_with_marker(last[1], marker):
        return None
    return TranscriptFin(path, last[1], stat.st_size, stat.st_mtime_ns)


def still_holds(fin: TranscriptFin, marker: str) -> bool:
    return read_fin(fin.path, marker) is not None


def stamp(path: str) -> Tuple[int, int]:
    stat = os.stat(path)
    return stat.st_size, stat.st_mtime_ns
