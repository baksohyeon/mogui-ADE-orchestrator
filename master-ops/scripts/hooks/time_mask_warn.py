#!/usr/bin/env python3
"""PreToolUse(Bash|Write|Edit) hook: deny or warn on a minute-fuzzed time in newly written text.

The owner decision on 2026-12-26: a masked time in a bd write or a git commit message
denies the call (exit 2, the reason on stderr); every other surface below only warns, as
decided on 2026-12-07. Checked surfaces:
  Bash    deny: the text a command writes through `bd comments add`, `bd close
          --reason`/`-r`, `bd create` (positional title, `--title`, `--description`/`-d`),
          `bd update` (notes, append-notes, description, `-d`), `bd remember`, `bd note`
          (positional text), and `git commit` (also `git -C <dir> commit`) `-m`/`--message`
          values and `-F`/`--file` content when the file is readable and under the size cap.
          warn: `orca orchestration send`/`reply` bodies (--body, --text, and --body-file
          content when the file is readable and under the size cap). A leading
          `VAR=value` env prefix and an absolute path to the `bd`/`orca`/`git` binary are
          recognized; a command line is also split on a newline, so a later line is its
          own segment.
  Write   new content for a file under memory/ or docs/ (resolved from this hook's own
          location, not the caller's cwd, so a master-seat session covers the same
          files a worker checkout does): only lines not byte-identical to one already in
          the file are checked, so an unchanged republish is silent; a blockquote or a
          copy to a new path is a different line and still warns.
  Edit    only `new_string`, for a file under memory/ or docs/ (same root rule as Write).
          `old_string` itself is never read, but text moved or quoted from it is still
          part of `new_string`, so moving or quoting a masked time still warns.

A deny prints one `BLOCKED:` line per masked time on a deny surface (first 5, then a
count of the rest) to stderr, nothing on stdout, logs verdict `block`, and exits 2, the
shape of the other blocking hooks here; the wrapper passes exit 2 through and turns any
other status into 0. A warning prints one line per masked time (same cap) to stderr, adds
the same text to Claude's context as `hookSpecificOutput.additionalContext`, logs verdict
`warn`, and exits 0. Exit-0 stderr is not otherwise surfaced to the agent or the operator,
except through Claude Code's own debug logging; see docs/runbooks/time-mask-warn.md. Any
error fails open (exit 0); the one exception is a short diagnostic line to stderr.

The colon-form pattern (13:3x, 13:Mx) and English/Korean approximate forms are imported
from time_mask_patterns.py. The import is deferred into main()'s try so a missing or
broken pattern module fails open when it cannot load. The Korean
masked-minute form (N-si-M-bun) is built from the same minute fragment.
"""
import json
import os
import re
import shlex
import subprocess
import sys
import time

HOOKS_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HOOKS_DIR)

TIME_PATTERNS = ()
ADVICE = "write the exact minute, anchored to one named event"
CLOCK_ADVICE = "read the clock (date +%H:%M) and write the exact minute, anchored to one named event"

# Owner decision 2026-12-26: a masked time in these commands' text is denied.
BLOCKING_COMMANDS = ("bd", "git")
DENY_EXIT = 2
# git options before the subcommand that take the next token as their value.
GIT_VALUE_OPTIONS = ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env")
# git commit short options whose value is the rest of the cluster or the next token.
COMMIT_VALUE_SHORTS = "mFcCt"

# Scope root for Write/Edit: the operations repository, derived from this file's own
# location (two levels above scripts/hooks/), not the caller's cwd. A test may override
# it to an isolated scratch root; production never sets this variable.
OPS_ROOT = os.environ.get("MOGUI_TIME_MASK_OPS_ROOT") or os.path.dirname(os.path.dirname(HOOKS_DIR))
TRACKED_ROOTS = ("memory", "docs")

SEPARATORS = (";", "&&", "||", "|", "(", ")", "\n")
ENV_ASSIGNMENT_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")

# A command, or a --body-file, longer than this is not scanned (fails open, no finding):
# bounds tokenizing and read cost for one hook call.
MAX_SCAN_CHARS = 200_000
MAX_PRINTED_FINDINGS = 5

FIRE_LOG = os.environ.get("MOGUI_HOOK_FIRE_LOG") or os.path.join(
    os.path.expanduser("~"), ".mogui", "hook-fire-log.jsonl"
)


def load_time_patterns():
    """Import patterns lazily so a broken sibling module fails open, not at import time."""
    global TIME_PATTERNS
    import time_mask_patterns

    korean_re = re.compile(
        r"\d{1,2}"
        + time_mask_patterns.KO_HOUR
        + r"\s?"
        + time_mask_patterns.MASKED_MINUTE_FRAGMENT
        + time_mask_patterns.KO_MINUTE
    )
    TIME_PATTERNS = time_mask_patterns.TIME_PATTERNS + (korean_re,)


def find_time_matches(text):
    out = []
    for pattern in TIME_PATTERNS:
        out.extend(m.group(0) for m in pattern.finditer(text))
    return out


def _tokenize_segment(command):
    lexer = shlex.shlex(command, posix=True, punctuation_chars=";&|()\n")
    lexer.whitespace = " \t\r"
    lexer.whitespace_split = True
    lexer.commenters = ""
    return list(lexer)


def _segments_from_tokens(tokens):
    segments, current = [], []
    for tok in tokens:
        if tok in SEPARATORS:
            if current:
                segments.append(current)
            current = []
        else:
            current.append(tok)
    if current:
        segments.append(current)
    return segments


def _fallback_segments(command):
    """Recover independently parseable segments after one malformed shell span."""
    segments = []
    for part in re.split(r"&&|\|\||[;|()\n]", command):
        try:
            tokens = _tokenize_segment(part)
        except ValueError:
            print("time-mask-warn: skipped (ValueError)", file=sys.stderr)
            continue
        if tokens:
            segments.append(tokens)
    return segments


def segment_bash(command):
    """Split a command line into command-separated segments, each a flat token list."""
    if len(command) > MAX_SCAN_CHARS:
        return []
    try:
        return _segments_from_tokens(_tokenize_segment(command))
    except ValueError:
        return _fallback_segments(command)


def flag_values(tokens, flag):
    """Every value passed to `flag`, as `flag value` or `flag=value`."""
    values = []
    prefix = flag + "="
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        if tok == flag and i + 1 < len(tokens):
            values.append(tokens[i + 1])
            i += 2
            continue
        if tok.startswith(prefix):
            values.append(tok[len(prefix):])
        i += 1
    return values


def positional_tokens(tokens, value_flags):
    """Tokens that are neither a flag nor a value consumed by one of `value_flags`."""
    out = []
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        if tok in value_flags:
            i += 2
            continue
        if tok.startswith("-"):
            i += 1
            continue
        out.append(tok)
        i += 1
    return out


def command_name(tokens):
    """(basename of the first non-env-prefix token, its index), or (None, len(tokens))."""
    i = 0
    while i < len(tokens) and ENV_ASSIGNMENT_RE.match(tokens[i]):
        i += 1
    if i >= len(tokens):
        return None, i
    return os.path.basename(tokens[i]), i


def read_capped(path):
    """The text of `path` when it is a readable file under the scan cap, else None."""
    try:
        if not os.path.isfile(path) or os.path.getsize(path) > MAX_SCAN_CHARS:
            return None
        with open(path, encoding="utf-8", errors="ignore") as fh:
            return fh.read()
    except OSError:
        return None


def git_commit_args(args):
    """(the tokens after `commit`, the -C dirs before it, the --work-tree value or None) for `git [options] commit`, else None."""
    dirs, work_tree = [], None
    i = 0
    while i < len(args) and args[i].startswith("-"):
        if args[i].startswith("--work-tree="):
            work_tree = args[i].partition("=")[2]
        elif args[i] in GIT_VALUE_OPTIONS and i + 1 < len(args):
            if args[i] == "-C":
                dirs.append(args[i + 1])
            elif args[i] == "--work-tree":
                work_tree = args[i + 1]
            i += 1
        i += 1
    if i < len(args) and args[i] == "commit":
        return args[i + 1:], dirs, work_tree
    return None


def commit_message_sources(args):
    """(-m/--message values, -F/--file paths) of `git commit` tokens; a cluster such as -am counts.

    As git does, --no-message drops the -m values before it, and only the last -F names the message.
    """
    messages, files = [], []
    i = 0
    while i < len(args):
        tok = args[i]
        i += 1
        if tok == "--":
            break
        if tok == "--no-message":
            messages = []
            continue
        if tok.startswith("--"):
            name, eq, value = tok.partition("=")
            if name in ("--message", "--file") and (eq or i < len(args)):
                if not eq:
                    value, i = args[i], i + 1
                if name == "--message":
                    messages.append(value)
                else:
                    files = [value]
            continue
        if not tok.startswith("-"):
            continue
        cluster = tok[1:]
        for j, ch in enumerate(cluster):
            if ch in COMMIT_VALUE_SHORTS:
                value = cluster[j + 1:]
                if not value and i < len(args):
                    value, i = args[i], i + 1
                if ch == "m":
                    messages.append(value)
                elif ch == "F":
                    files = [value]
                break
    return messages, files


def git_commit_texts(args, cwd):
    """(text, surface) pairs a `git commit` message carries; -F is read relative to cwd and -C."""
    parsed = git_commit_args(args)
    if parsed is None:
        return []
    commit_args, dirs, work_tree = parsed
    messages, files = commit_message_sources(commit_args)
    texts = [(m, "git commit -m") for m in messages]
    base = os.path.join(cwd, *dirs)
    for path in files:
        if path == "-":
            continue
        # From outside the --work-tree folder, git reads a relative -F path under that folder, so both
        # places are read rather than modelling which one git picks.
        places = [os.path.join(base, path)]
        if work_tree is not None:
            places.append(os.path.join(base, work_tree, path))
        # Each place is opened as joined, so `link/../msg` follows the link as git does;
        # the resolved path only keeps one file from being read twice.
        read = set()
        for place in places:
            if os.path.realpath(place) in read:
                continue
            read.add(os.path.realpath(place))
            content = read_capped(place)
            if content is not None:
                texts.append((content, "git commit -F"))
    return texts


def texts_from_segment(tokens, cwd):
    """(text, surface) pairs a bd/orca/git invocation writes into durable or sent text."""
    texts = []
    name, idx = command_name(tokens)
    if name is None:
        return texts
    args = tokens[idx + 1:]
    if name == "bd":
        if not args:
            return texts
        sub = args[0]
        rest = args[1:]
        if sub == "comments" and len(args) >= 2 and args[1] == "add":
            pos = positional_tokens(args[2:], {"-a", "--author", "-f", "--file"})
            if len(pos) >= 2:
                texts.append((" ".join(pos[1:]), "bd comments add"))
        elif sub == "remember":
            texts.extend((t, "bd remember") for t in positional_tokens(rest, {"--key"}))
        elif sub == "close":
            texts.extend((v, "bd close --reason") for v in flag_values(rest, "--reason"))
            texts.extend((v, "bd close --reason") for v in flag_values(rest, "-r"))
        elif sub in ("create", "update"):
            texts.extend((v, f"bd {sub} --title") for v in flag_values(rest, "--title"))
            texts.extend((v, f"bd {sub} --description") for v in flag_values(rest, "--description"))
            texts.extend((v, f"bd {sub} --description") for v in flag_values(rest, "-d"))
            texts.extend((v, f"bd {sub} --notes") for v in flag_values(rest, "--notes"))
            texts.extend((v, f"bd {sub} --append-notes") for v in flag_values(rest, "--append-notes"))
            if sub == "create" and rest and not rest[0].startswith("-"):
                texts.append((rest[0], "bd create (positional title)"))
        elif sub == "note":
            pos = positional_tokens(rest, {"--file"})
            if len(pos) >= 2:
                texts.append((" ".join(pos[1:]), "bd note"))
    elif name == "orca" and len(args) >= 2 and args[0] == "orchestration" and args[1] in ("send", "reply"):
        rest = args[2:]
        label = f"orca orchestration {args[1]}"
        texts.extend((v, f"{label} --body") for v in flag_values(rest, "--body"))
        texts.extend((v, f"{label} --text") for v in flag_values(rest, "--text"))
        for path in flag_values(rest, "--body-file"):
            content = None if path == "-" else read_capped(path)
            if content is not None:
                texts.append((content, f"{label} --body-file"))
    elif name == "git":
        texts.extend(git_commit_texts(args, cwd))
    return texts


def bash_findings(command, cwd):
    """(surface, masked text, blocks) for each masked time a bd/orca/git command writes."""
    findings = []
    for tokens in segment_bash(command):
        blocks = command_name(tokens)[0] in BLOCKING_COMMANDS
        for text, surface in texts_from_segment(tokens, cwd):
            findings.extend((surface, match, blocks) for match in find_time_matches(text))
    return findings


def is_tracked_path(file_path):
    if not isinstance(file_path, str) or not file_path:
        return False
    rel = os.path.relpath(file_path, OPS_ROOT)
    if rel.startswith(".."):
        return False
    return rel.split(os.sep, 1)[0] in TRACKED_ROOTS


def write_findings(tool_input):
    file_path = tool_input.get("file_path")
    content = tool_input.get("content")
    if not is_tracked_path(file_path) or not isinstance(content, str) or len(content) > MAX_SCAN_CHARS:
        return []
    try:
        with open(file_path, encoding="utf-8") as fh:
            existing_lines = set(fh.read().splitlines())
    except FileNotFoundError:
        existing_lines = set()
    except OSError:
        return []
    new_lines = (line for line in content.splitlines() if line not in existing_lines)
    return [("Write " + file_path, match, False) for line in new_lines for match in find_time_matches(line)]


def edit_findings(tool_input):
    file_path = tool_input.get("file_path")
    new_string = tool_input.get("new_string")
    if not is_tracked_path(file_path) or not isinstance(new_string, str) or len(new_string) > MAX_SCAN_CHARS:
        return []
    return [("Edit " + file_path, match, False) for match in find_time_matches(new_string)]


def finding_lines(findings, prefix, advice):
    """One stderr line per finding (first 5), then a count of the rest."""
    lines = [
        f"[time-mask-warn] {prefix}{surface}: masked time '{text}': {advice}"
        for surface, text, _ in findings[:MAX_PRINTED_FINDINGS]
    ]
    remaining = len(findings) - len(lines)
    if remaining > 0:
        lines.append(f"[time-mask-warn] ...and {remaining} more masked time(s) not shown")
    return lines


def command_text(tool_input):
    raw = tool_input.get("command")
    if isinstance(raw, list):
        return "\n".join(str(part) for part in raw)
    if isinstance(raw, str):
        return raw
    return ""


def derive_session_kind(cwd):
    if os.environ.get("ORCA_TASK_ID") or os.environ.get("ORCA_DISPATCH_ID") or ".orca/worktrees" in cwd:
        return "worker"
    if os.path.isfile(os.path.join(cwd, "docs", "MASTER-OPERATIONS.md")):
        return "master"
    return "unknown"


def log_event(event_name, cwd, verdict, session_id="", target=""):
    try:
        cwd_str = cwd if isinstance(cwd, str) else str(cwd)
        os.makedirs(os.path.dirname(FIRE_LOG), exist_ok=True)
        row = {
            "ts": int(time.time()),
            "hook": "time-mask-warn",
            "event": event_name,
            "cwd": cwd_str,
            "runtime_hint": os.environ.get("MOGUI_RUNTIME_HINT", "unknown"),
            "session_kind": derive_session_kind(cwd_str),
            "verdict": verdict,
            "rule": "time-mask",
            "target": target[:200],
            "session_id": session_id,
        }
        with open(FIRE_LOG, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(row, ensure_ascii=False) + "\n")
        start_shadow(row)
    except Exception:  # fail open: logging must never be why this hook errors
        pass


def start_shadow(row):
    """Hand the row to scripts/lib/guard_ladder.py in a detached process, so the hook never waits for
    it or for its state lock. Same rule as hook-fire-keys.sh: a warn row, or a pass row whose
    (session, rule) is already tracked. MOGUI_GUARD_LADDER_SYNC=1 waits (tests)."""
    session_id = row["session_id"]
    if not session_id or os.environ.get("MOGUI_GUARD_LADDER_SHADOW", "1") == "0":
        return
    state = os.environ.get("MOGUI_GUARD_LADDER_STATE") or os.path.join(
        os.path.expanduser("~"), ".mogui", "guard-ladder-state.json")
    if row["verdict"] != "warn":
        if row["verdict"] != "pass":
            return
        try:
            with open(state, encoding="utf-8") as fh:
                if f"{session_id}\\u001f{row['rule']}\\u001f" not in fh.read():
                    return
        except OSError:
            return
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib", "guard_ladder.py")
    fields = [row[k] for k in ("hook", "event", "cwd", "runtime_hint", "session_kind", "verdict", "rule", "target", "session_id")]
    argv = [sys.executable, "-S", script, FIRE_LOG, state] + fields
    quiet = {"stdin": subprocess.DEVNULL, "stdout": subprocess.DEVNULL, "stderr": subprocess.DEVNULL}
    if os.environ.get("MOGUI_GUARD_LADDER_SYNC") == "1":
        subprocess.run(argv, **quiet)
    else:
        subprocess.Popen(argv, start_new_session=True, **quiet)


def main():
    event_name, cwd, verdict = "PreToolUse", os.getcwd(), "pass"
    session_id, target = "", ""
    try:
        load_time_patterns()
        payload = json.load(sys.stdin)
        if not isinstance(payload, dict):
            log_event(event_name, cwd, "skip")
            return 0
        session_id = re.sub(r"[^A-Za-z0-9_-]", "", str(payload.get("session_id") or ""))[:64]
        tool_name = payload.get("tool_name") or ""
        tool_input = payload.get("tool_input") or {}
        raw_cwd = payload.get("cwd")
        if isinstance(raw_cwd, str) and raw_cwd:
            cwd = raw_cwd
        event_name = f"PreToolUse({tool_name})"

        if tool_name == "Bash":
            findings = bash_findings(command_text(tool_input), cwd)
        elif tool_name == "Write":
            findings = write_findings(tool_input)
        elif tool_name == "Edit":
            findings = edit_findings(tool_input)
        else:
            log_event(event_name, cwd, "skip")
            return 0

        blocking = [finding for finding in findings if finding[2]]
        if blocking:
            verdict = "block"
            target = str(blocking[0][1])
            for line in finding_lines(blocking, "BLOCKED: ", CLOCK_ADVICE):
                print(line, file=sys.stderr)
            log_event(event_name, cwd, verdict, session_id, target)
            return DENY_EXIT
        if findings:
            verdict = "warn"
            target = str(findings[0][1])
            lines = finding_lines(findings, "", ADVICE)
            for line in lines:
                print(line, file=sys.stderr)
            context = " | ".join(lines)
            output = {"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": context}}
            print(json.dumps(output, ensure_ascii=False))
        log_event(event_name, cwd, verdict, session_id, target)
    except Exception as exc:  # fail open: an error must never block a call
        log_event(event_name, cwd, "skip")
        print(f"time-mask-warn: skipped ({type(exc).__name__})", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
