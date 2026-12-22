#!/usr/bin/env python3
"""List the owner memories a gate-changing contract should respect (card mgm-2m2k).

usage: gate_memory_match.py <contract> <memory-dir>

Output, one line each, always exit 0 (dispatch never blocks on this):
  owner memory on this gate: memory/<name>.md: <description>[ (quoted)]
  note: <why the check was skipped>

Gate subject: a line of the contract that holds a gate word (gate, block, refuse,
stop, deny, reject) outside the front matter, the "Runtime reason:" line and the
"## Gates and egress" section, which names verification gates, not a changed one.
No gate subject: print nothing.

Match: a memory is listed when the contract names it (marked "(quoted)", first),
or shares at least MIN_SHARED content words with the gate lines. Content words are
4+ letters, lower-cased, trailing "s" dropped, and not found in more than a fifth of
the memories (so "dispatch" or "owner" never match on their own). At most MAX_LISTED.
"""
import re
import sys
from pathlib import Path

MAX_LISTED = 5
MIN_SHARED = 3
COMMON_DOC_SHARE = 0.2
MIN_DOCS_FOR_COMMON = 10
GATE_WORD = re.compile(r"(?<![\w/-])(gates?|blocks?|blocked|blocking|refus\w+|stop(?:s|ped|ping)?|den(?:y|ies|ied|ying)|gat(?:e|es|ed|ing)|reject\w*)(?![\w/-])", re.I)
SKIPPED_SECTION = re.compile(r"^##\s+Gates and egress\b", re.I)


def words(text):
    found = {w[:-1] if w.endswith("s") else w for w in re.findall(r"[a-z]{4,}", text.lower())}
    return found


def gate_paragraphs(contract_text):
    """Paragraphs holding a gate word; their words are the gate subject."""
    lines = contract_text.split("\n")
    if lines and lines[0].strip() == "---":
        end = next((i for i, l in enumerate(lines[1:], 1) if l.strip() == "---"), 0)
        lines = lines[end + 1:]
    paragraphs, current, skipping = [], [], False
    for line in lines + [""]:
        if line.startswith("## "):
            skipping = bool(SKIPPED_SECTION.match(line))
        if line.strip():
            if not skipping and not line.startswith("Runtime reason:"):
                current.append(line)
            continue
        paragraph = "\n".join(current)
        if GATE_WORD.search(paragraph):
            paragraphs.append(paragraph)
        current = []
    return paragraphs


def front_matter(text):
    fm = {}
    parts = text.split("\n---", 1)[0].split("\n")
    for line in parts[1:] if parts and parts[0].strip() == "---" else []:
        key, sep, value = line.partition(":")
        if sep:
            fm[key.strip()] = value.strip().strip('"')
    return fm


def load_memories(memory_dir):
    memories, unreadable = [], 0
    for path in sorted(Path(memory_dir).glob("*.md")):
        if path.name == "MEMORY.md":
            continue
        try:
            fm = front_matter(path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError):
            unreadable += 1
            continue
        if fm.get("status") == "superseded" or not fm.get("name"):
            continue
        memories.append((fm["name"], fm.get("description", "")))
    return memories, unreadable


def is_quoted(name, contract_text):
    return re.search(r"(?<![\w-])" + re.escape(name) + r"(?![\w-])", contract_text) is not None


def rank(memories, contract_text, subject_words):
    docs = [words(name.replace("-", " ") + " " + desc) for name, desc in memories]
    if len(docs) >= MIN_DOCS_FOR_COMMON:
        subject_words = {w for w in subject_words if sum(w in d for d in docs) <= COMMON_DOC_SHARE * len(docs)}
    scored = []
    for (name, desc), doc in zip(memories, docs):
        quoted = is_quoted(name, contract_text)
        shared = len(doc & subject_words)
        if quoted or shared >= MIN_SHARED:
            scored.append((not quoted, -shared, name, desc, quoted))
    return [(n, d, q) for _, _, n, d, q in sorted(scored)[:MAX_LISTED]]


def main(argv):
    contract_path, memory_dir = argv[1], argv[2]
    try:
        contract_text = Path(contract_path).read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as err:
        print(f"note: gate memory match skipped, contract unreadable: {err}")
        return 0
    lines = gate_paragraphs(contract_text)
    if not lines:
        return 0
    if not Path(memory_dir).is_dir():
        print("note: gate memory match skipped, no memory/ directory in this install")
        return 0
    memories, unreadable = load_memories(memory_dir)
    if unreadable:
        print(f"note: gate memory match skipped {unreadable} unreadable memory file(s)")
    for name, desc, quoted in rank(memories, contract_text, words("\n".join(lines))):
        print(f"owner memory on this gate: memory/{name}.md: {desc}" + (" (quoted)" if quoted else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
