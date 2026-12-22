#!/usr/bin/env python3
"""PreToolUse(Bash|Write|Edit) hook: warn on a minute-fuzzed time in newly written text.

The owner decision on 2026-12-07 is warn-only: a masked time in newly written text is
reported and logged; the write is never blocked. Checked surfaces:
  Bash    the text a command writes through `bd comments add`, `bd close --reason`/`-r`,
          `bd create` (positional title, `--title`, `--description`/`-d`), `bd update`
          (notes, append-notes, description, `-d`), `bd remember`, and
          `orca orchestration send`/`reply` bodies (--body, --text, and --body-file
          content when the file is readable and under the size cap). A leading
          `VAR=value` env prefix and an absolute path to the `bd`/`orca` binary are both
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

A finding prints one line per masked time (first 5, then a count of the rest) to
stderr, adds the same text to Claude's context as `hookSpecificOutput.additionalContext`,
and logs one event line to the shared hook fire log. Exit-0 stderr is not otherwise
surfaced to the agent or the operator, except through Claude Code's own debug logging;
see docs/runbooks/time-mask-warn.md. No `permissionDecision` is ever set: the call always
proceeds. Any error fails open (exit 0); the one exception is a short diagnostic line to
stderr, not stdout.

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


def texts_from_segment(tokens):
    """(text, surface) pairs a bd/orca invocation writes into durable or sent text."""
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
    elif name == "orca" and len(args) >= 2 and args[0] == "orchestration" and args[1] in ("send", "reply"):
        rest = args[2:]
        label = f"orca orchestration {args[1]}"
        texts.extend((v, f"{label} --body") for v in flag_values(rest, "--body"))
        texts.extend((v, f"{label} --text") for v in flag_values(rest, "--text"))
        for path in flag_values(rest, "--body-file"):
            if path == "-" or not os.path.isfile(path):
                continue
            try:
                if os.path.getsize(path) > MAX_SCAN_CHARS:
                    continue
                with open(path, encoding="utf-8", errors="ignore") as fh:
                    texts.append((fh.read(), f"{label} --body-file"))
            except OSError:
                pass
    return texts


def bash_findings(command):
    findings = []
    for tokens in segment_bash(command):
        for text, surface in texts_from_segment(tokens):
            findings.extend((surface, match) for match in find_time_matches(text))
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
    return [("Write " + file_path, match) for line in new_lines for match in find_time_matches(line)]


def edit_findings(tool_input):
    file_path = tool_input.get("file_path")
    new_string = tool_input.get("new_string")
    if not is_tracked_path(file_path) or not isinstance(new_string, str) or len(new_string) > MAX_SCAN_CHARS:
        return []
    return [("Edit " + file_path, match) for match in find_time_matches(new_string)]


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
            findings = bash_findings(command_text(tool_input))
        elif tool_name == "Write":
            findings = write_findings(tool_input)
        elif tool_name == "Edit":
            findings = edit_findings(tool_input)
        else:
            log_event(event_name, cwd, "skip")
            return 0

        if findings:
            verdict = "warn"
            target = str(findings[0][1])
            lines = [
                f"[time-mask-warn] {surface}: masked time '{text}': {ADVICE}"
                for surface, text in findings[:MAX_PRINTED_FINDINGS]
            ]
            remaining = len(findings) - len(lines)
            if remaining > 0:
                lines.append(f"[time-mask-warn] ...and {remaining} more masked time(s) not shown")
            for line in lines:
                print(line, file=sys.stderr)
            context = " | ".join(lines)
            output = {"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": context}}
            print(json.dumps(output, ensure_ascii=False))
        log_event(event_name, cwd, verdict, session_id, target)
    except Exception as exc:  # fail open: a warn hook must never block a call
        log_event(event_name, cwd, "skip")
        print(f"time-mask-warn: skipped ({type(exc).__name__})", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
