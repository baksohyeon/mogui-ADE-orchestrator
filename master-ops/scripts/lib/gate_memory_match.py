#!/usr/bin/env python3
"""List the owner memories a gate-changing contract should respect (card mgm-2m2k).

usage: gate_memory_match.py <contract> <memory-dir>

Output, one line each; exit 0 unless the matcher itself crashes (exit 1, which
dispatch reports as a note and carries on):
  owner memory on this gate: <memory-dir>/<file stem>.md: <description>[ (quoted)]
  ... and N more
  note: <why the check was skipped or partial>

Gate subject: a paragraph of the contract (lines up to the next blank line) that holds
a gate word (gate, block, refuse, stop, deny, reject) outside the front matter, the
"Runtime reason:" line and the "## Gates and egress" section, which names
verification gates, not a changed one. No gate subject: print nothing.

Match: a memory is listed when the contract names it (marked "(quoted)", listed
first), or shares at least MIN_SHARED content words with the gate paragraphs.
Content words are 4+ letters, lower-cased, trailing "s" dropped, and not in
STOPWORDS (function words, whatever the number of memories). At most MAX_LISTED are
listed; when more match, one "... and N more" line says how many were left out.
"""
import re
import sys
from pathlib import Path

MAX_LISTED = 5
MIN_SHARED = 6
STOPWORDS = frozenset("""
about after again also been before being both cannot could does done each else even ever
from have into just like made make many more most much must never only other over same
shall should some such than that their them then there these they this those very were
what when where which while will with without would your
""".split())
GATE_WORD = re.compile(r"(?<![\w/-])(gates?|blocks?|blocked|blocking|refus\w+|stop(?:s|ped|ping)?|den(?:y|ies|ied|ying)|gat(?:e|es|ed|ing)|reject\w*)(?![\w/-])", re.I)
SKIPPED_SECTION = re.compile(r"^##\s+Gates and egress\b", re.I)
KEY_LINE = re.compile(r"^([A-Za-z_][\w-]*):(.*)$")
# header: | or >, an indentation digit and a chomping sign in either order, an optional " # comment"
BLOCK_SCALAR = re.compile(r"[|>](?:[1-9][+-]?|[+-][1-9]?)?(?:\s+#.*)?")


def words(text):
    found = {(w, w[:-1] if w.endswith("s") else w) for w in re.findall(r"[a-z]{4,}", text.lower())}
    return {stem for raw, stem in found if raw not in STOPWORDS and stem not in STOPWORDS}  # "others" is "other"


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


def unquote(value):
    if len(value) >= 2 and value[0] == value[-1] == "'":
        return value[1:-1].replace("''", "'")
    if len(value) >= 2 and value[0] == value[-1] == '"':
        return value[1:-1].replace('\\"', '"')
    return value


def is_indented(line):
    return bool(line.strip()) and line[0] in " \t"


def continuation(lines, i, end):
    """The indented lines of a value that start at lines[i], stripped, and the index after
    them. A blank line ends the value: nothing after it is front matter."""
    parts = []
    while i < end and is_indented(lines[i]):
        parts.append(lines[i].strip())
        i += 1
    return parts, i


def front_matter(text):
    """Key/value pairs between an opening '---' line and the first complete '---' line
    after it, or None when either is missing. Keys count only before the first blank line,
    so a body under a blank line is never read as a key; a file whose closing '---' is
    missing and that has no blank line before a later '---' rule reads the lines between as
    front matter. The first value of a key wins."""
    lines = text.split("\n")
    if lines[0].rstrip() != "---":
        return None
    end = next((i for i, line in enumerate(lines[1:], 1) if line.rstrip() == "---"), None)
    if end is None:
        return None
    fm, i = {}, 1
    while i < end and lines[i].strip():
        match = KEY_LINE.match(lines[i])
        i += 1
        if not match:
            continue
        key, value = match.group(1), match.group(2).strip()
        parts, i = continuation(lines, i, end)  # indented lines belong to the value, joined by spaces
        if not BLOCK_SCALAR.fullmatch(value):
            parts = [value, *parts]
        if key not in fm:
            fm[key] = unquote(" ".join(p for p in parts if p))
    return fm


def load_memories(memory_dir):
    """(stem, description) of each active memory, then the counts of memory files seen,
    unreadable, not regular (FIFO, socket, directory, symlink: never opened), and read but
    without a name in a closed front matter."""
    memories, unreadable, irregular, unusable = [], 0, 0, 0
    for path in sorted(Path(memory_dir).iterdir()):  # iterdir raises on an unlistable dir; glob would not
        if path.suffix != ".md" or path.name == "MEMORY.md":
            continue
        if path.is_symlink() or not path.is_file():  # stat only: a FIFO would block, a link could leave memory/
            irregular += 1
            continue
        try:
            fm = front_matter(path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError):
            unreadable += 1
            continue
        if not fm or not fm.get("name", "").strip():
            unusable += 1
            continue
        if fm.get("status") != "superseded":
            memories.append((path.stem, fm.get("description", "")))
    return memories, unreadable, irregular, unusable


def is_quoted(name, contract_text):
    return re.search(r"(?<![\w-])" + re.escape(name) + r"(?![\w-])", contract_text) is not None


def rank(memories, contract_text, subject_words):
    scored = []
    for name, desc in memories:
        quoted = is_quoted(name, contract_text)
        shared = len(words(name.replace("-", " ") + " " + desc) & subject_words)
        if quoted or shared >= MIN_SHARED:
            scored.append((not quoted, -shared, name, desc, quoted))
    return [(n, d, q) for _, _, n, d, q in sorted(scored)]


def main(argv):
    contract_path, memory_dir = argv[1], argv[2]
    try:
        contract_text = Path(contract_path).read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as err:
        print(f"note: gate memory match skipped, contract unreadable: {err}")
        return 0
    paragraphs = gate_paragraphs(contract_text)
    if not paragraphs:
        return 0
    if not Path(memory_dir).is_dir():
        print("note: gate memory match skipped, no memory/ directory in this install")
        return 0
    try:
        memories, unreadable, irregular, unusable = load_memories(memory_dir)
    except OSError as err:
        print(f"note: gate memory match skipped, memory/ cannot be listed: {err}")
        return 0
    if unreadable:
        print(f"note: gate memory match skipped {unreadable} unreadable memory file(s)")
    if irregular:
        print(f"note: gate memory match skipped {irregular} non-regular entry(ies) named *.md in memory/")
    if unusable:
        print(f"note: gate memory match skipped {unusable} memory file(s) without a name in a closed front matter")
    ranked = rank(memories, contract_text, words("\n".join(paragraphs)))
    for name, desc, quoted in ranked[:MAX_LISTED]:
        print(f"owner memory on this gate: {Path(memory_dir) / (name + '.md')}: {desc}" + (" (quoted)" if quoted else ""))
    if len(ranked) > MAX_LISTED:
        print(f"... and {len(ranked) - MAX_LISTED} more")
    return 0


if __name__ == "__main__":
    sys.stdout.reconfigure(errors="replace")  # a real description is not always ASCII
    sys.exit(main(sys.argv))
