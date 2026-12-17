"""Read a Claude Code predecessor's FIN from its JSONL transcript.

The screen is only one frame of a pane a person may have scrolled, so the boot also
accepts the transcript. ``find_transcript`` is the locator ``scripts/model-drift-audit``
already uses; it is loaded from there rather than written a second time.
"""

from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from typing import Callable, Mapping, Optional, Sequence, Tuple

from master_runtime.core.paths import repository_root

AUDIT_SCRIPT = repository_root() / "scripts" / "model-drift-audit"
_HOOK_FEEDBACK = "Stop hook feedback"

Locator = Callable[[str, str], Optional[str]]


@dataclass(frozen=True)
class TranscriptFin:
    path: str
    answer: str
    size: int
    mtime_ns: int


def workspace_dir_name(seat_path: str) -> str:
    """Claude Code names a project folder after its path, every other character a hyphen."""

    return re.sub(r"[^A-Za-z0-9]", "-", seat_path)


def projects_dirs(environ: Mapping[str, str], home: str) -> Tuple[str, ...]:
    """The projects directories a seat's transcripts can be in, without repeats."""

    config = environ.get("CLAUDE_CONFIG_DIR", "")
    found = [os.path.join(config, "projects")] if config else []
    found.append(os.path.join(home, ".claude", "projects"))
    return tuple(dict.fromkeys(found))


def default_locator() -> Locator:
    """``find_transcript`` of model-drift-audit, called as (projects_dir, workspace_dir)."""

    loader = SourceFileLoader("model_drift_audit_locator", str(AUDIT_SCRIPT))
    module = module_from_spec(spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return lambda projects, workspace: module.find_transcript(None, projects, workspace)


def searched_dirs(seat_path: str, dirs: Sequence[str]) -> str:
    name = workspace_dir_name(seat_path)
    return ", ".join(os.path.join(d, name) for d in dirs) or "none (no projects directory known)"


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
    chains and thinking-only records are not conversational. An assistant record that
    calls a tool counts with empty text: the answer was not final.
    """

    last: Optional[Tuple[str, str]] = None
    for raw in lines:
        try:
            record = json.loads(raw)
        except ValueError:
            continue  # a half-written last line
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
        elif text.strip() and not tool_result and not text.lstrip().startswith(_HOOK_FEEDBACK):
            last = ("human", text)
    return last


def ends_with_marker(text: str, marker: str) -> bool:
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    return bool(lines) and lines[-1] == marker


def find_fin(
    locate: Locator, dirs: Sequence[str], seat_path: str, marker: str, sent_at: float
) -> Optional[TranscriptFin]:
    """The newest transcript changed since ``sent_at`` whose last answer ends in ``marker``.

    ponytail: the locator returns one file per directory (the newest), so a second
    session writing in the same seat directory after the predecessor would hide it.
    """

    for projects in dirs:
        path = locate(projects, workspace_dir_name(seat_path))
        fin = read_fin(path, marker, sent_at) if path else None
        if fin:
            return fin
    return None


def read_fin(path: str, marker: str, sent_at: float) -> Optional[TranscriptFin]:
    stat = os.stat(path)
    if stat.st_mtime < sent_at:
        return None
    text = Path(path).read_text(encoding="utf-8", errors="replace")
    if marker not in text:
        return None
    last = last_conversational(text.splitlines())
    if last is None or last[0] != "assistant" or not ends_with_marker(last[1], marker):
        return None
    return TranscriptFin(path, last[1], stat.st_size, stat.st_mtime_ns)


def still_holds(fin: TranscriptFin, marker: str) -> bool:
    return read_fin(fin.path, marker, 0.0) is not None


def stamp(path: str) -> Tuple[int, int]:
    stat = os.stat(path)
    return stat.st_size, stat.st_mtime_ns
