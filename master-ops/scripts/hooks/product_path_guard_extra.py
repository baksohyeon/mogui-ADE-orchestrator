#!/usr/bin/env python3
"""Conservative, refuse-only checks which sit beside the main path guard.

This module deliberately has no admission path.  It either identifies one of
the narrowly scoped hazards covered by the second-pass contract or prints
ABSTAIN so the main parser remains the source of an ALLOW decision.
"""

import json
import os
import re
import shlex
import signal
import subprocess
import sys
import time


BUDGET_SECONDS = 0.7
_started = time.monotonic()
_budget_candidate = False
_classification_complete = False


def _budget_verdict():
    if not _classification_complete or _budget_candidate:
        return "DENY extra pass exceeded its time budget"
    return "ABSTAIN"


def _budget_timeout(_signum, _frame):
    print(_budget_verdict())
    raise SystemExit(0)


if all(hasattr(signal, name) for name in ("SIGALRM", "ITIMER_REAL", "setitimer")):
    signal.signal(signal.SIGALRM, _budget_timeout)
    signal.setitimer(signal.ITIMER_REAL, BUDGET_SECONDS)


def check_budget():
    if time.monotonic() - _started >= BUDGET_SECONDS:
        print(_budget_verdict())
        raise SystemExit(0)


def deny(reason):
    print("DENY " + reason)
    raise SystemExit(0)


def safe_realpath(value):
    return os.path.realpath(os.path.expanduser(value))


try:
    payload = json.load(sys.stdin)
    tool = payload.get("tool_input", {})
    command = tool.get("command", "")
    cwd = safe_realpath(tool.get("working_directory") or payload.get("cwd") or os.getcwd())
    roots = [safe_realpath(line) for line in os.environ.get("PRODUCT_ROOTS", "").splitlines() if line.strip()]
except Exception:
    deny("extra pass could not read hook input")


WORKER_MODE = os.environ.get("WORKER_MODE") == "1"
SKIP_CD = os.environ.get("MOGUI_EXTRA_SKIP_CD") == "1"
WRITABLE_DEVICES = {safe_realpath(path) for path in ("/dev/null", "/dev/stdout", "/dev/stderr", "/dev/tty")}


def under(path, root):
    return path == root or path.startswith(root + os.sep)


def guarded(path):
    resolved = safe_realpath(path)
    if WORKER_MODE:
        if resolved in WRITABLE_DEVICES:
            return False
        return not any(under(resolved, root) for root in roots)
    return any(under(resolved, root) for root in roots)


def resolve_path(value, base):
    value = value.strip()
    if not value:
        return safe_realpath(base)
    value = unquote_word(value)
    if value.startswith("/"):
        return safe_realpath(value)
    return safe_realpath(os.path.join(base, value))


def root_spellings():
    spellings = set(roots)
    for root in roots:
        if root.startswith("/private/"):
            folded = root[len("/private"):]
            if safe_realpath(folded) == root:
                spellings.add(folded)
    return spellings


def contains_root_spelling(text):
    # Plain substring on purpose: any text around the root may come from an
    # unresolved expansion ("$p" before it, a suffix after it), so no boundary
    # is safe to assume. The folded /private spelling is gated in root_spellings.
    return any(root and root in text for root in root_spellings())


def unquote_word(value):
    try:
        parts = shlex.split(value, posix=True)
    except ValueError:
        return value.strip("\"'")
    return parts[0] if len(parts) == 1 else value.strip("\"'")


def scan_words(text):
    """Split one shell segment while retaining expansions as one word."""
    words = []
    current = []
    single = False
    double = False
    escaped = False
    substitution_depth = 0
    index = 0

    def flush():
        if current:
            words.append("".join(current))
            current.clear()

    while index < len(text):
        check_budget()
        char = text[index]
        if escaped:
            current.append("\\" + char)
            escaped = False
            index += 1
            continue
        if char == "\\" and not single:
            escaped = True
            index += 1
            continue
        if char == "'" and not double:
            single = not single
            current.append(char)
            index += 1
            continue
        if char == '"' and not single:
            double = not double
            current.append(char)
            index += 1
            continue
        if not single and char == "$" and index + 1 < len(text) and text[index + 1] == "(":
            substitution_depth += 1
            current.extend(("$", "("))
            index += 2
            continue
        if not single and substitution_depth and char == "(":
            substitution_depth += 1
            current.append(char)
            index += 1
            continue
        if not single and substitution_depth and char == ")":
            substitution_depth -= 1
            current.append(char)
            index += 1
            continue
        if not single and not double and not substitution_depth:
            if char.isspace():
                flush()
                index += 1
                continue
            if char in ";|&><()":
                flush()
                if char in "|&" and index + 1 < len(text) and text[index + 1] == char:
                    words.append(char * 2)
                    index += 2
                elif char == ">" and index + 1 < len(text) and text[index + 1] in ">|&":
                    words.append(char + text[index + 1])
                    index += 2
                elif char == "&" and index + 1 < len(text) and text[index + 1] == ">":
                    words.append("&>")
                    index += 2
                else:
                    words.append(char)
                    index += 1
                continue
        current.append(char)
        index += 1
    if escaped:
        current.append("\\")
    flush()
    return words


def split_segments(text):
    """Return command segments and their source offsets."""
    segments = []
    start = 0
    single = False
    double = False
    escaped = False
    substitution_depth = 0
    index = 0
    while index < len(text):
        check_budget()
        char = text[index]
        if escaped:
            escaped = False
            index += 1
            continue
        if char == "\\" and not single:
            escaped = True
            index += 1
            continue
        if char == "'" and not double:
            single = not single
            index += 1
            continue
        if char == '"' and not single:
            double = not double
            index += 1
            continue
        if not single and char == "$" and index + 1 < len(text) and text[index + 1] == "(":
            substitution_depth += 1
            index += 2
            continue
        if not single and substitution_depth:
            if char == "(":
                substitution_depth += 1
            elif char == ")":
                substitution_depth -= 1
            index += 1
            continue
        if not single and not double and char in ";\n|&":
            end = index
            if text[start:end].strip():
                segments.append((text[start:end], start, end))
            if char in "|&" and index + 1 < len(text) and text[index + 1] == char:
                index += 2
            else:
                index += 1
            start = index
            continue
        index += 1
    if text[start:].strip():
        segments.append((text[start:], start, len(text)))
    return segments


def dynamic_spans(text):
    """Find active shell expansion markers, excluding quoted literals."""
    spans = []
    single = False
    double = False
    escaped = False
    index = 0
    while index < len(text):
        check_budget()
        char = text[index]
        if escaped:
            escaped = False
            index += 1
            continue
        if char == "\\" and not single:
            escaped = True
            index += 1
            continue
        if char == "'" and not double:
            single = not single
            index += 1
            continue
        if char == '"' and not single:
            double = not double
            index += 1
            continue
        if not single and char == "$":
            if index + 1 < len(text) and text[index + 1] in "({":
                spans.append((index, index + 2))
            elif index + 1 < len(text) and (text[index + 1].isalnum() or text[index + 1] in "_?!@#$*-" ):
                spans.append((index, index + 2))
            elif index + 1 == len(text):
                spans.append((index, index + 1))
        elif not single and char == "`":
            spans.append((index, index + 1))
        index += 1
    return spans


def has_dynamic(text):
    return bool(dynamic_spans(text))


ASSIGNMENT_RE = re.compile(r"(?<![A-Za-z0-9_])([A-Za-z_][A-Za-z0-9_]*)=(\"[^\"]*\"|'[^']*'|[^\s;&|()]+)")
SIMPLE_VARIABLE_RE = re.compile(r"\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))")


def literal_assignments(text, variables):
    for match in ASSIGNMENT_RE.finditer(text):
        check_budget()
        name, value = match.groups()
        if has_dynamic(value):
            variables.pop(name, None)
            continue
        variables[name] = unquote_word(value)


def resolve_known_expansion(value, variables):
    """Resolve only plain variables with literal, known bindings."""
    if not has_dynamic(value):
        return unquote_word(value)
    if "`" in value or "$((" in value or "$ (" in value:
        return None

    def replace_simple(match):
        name = match.group(1) or match.group(2)
        if name not in variables:
            raise KeyError(name)
        return variables[name]

    if re.search(r"\$\{[^}]*[:+?%#!=]", value):
        return None
    try:
        resolved = SIMPLE_VARIABLE_RE.sub(replace_simple, value)
    except KeyError:
        return None
    if has_dynamic(resolved):
        return None
    return unquote_word(resolved)


def static_word_touches_guarded(word, base, variables):
    resolved = resolve_known_expansion(word, variables)
    if resolved is None:
        return None
    return guarded(resolve_path(resolved, base))


def dynamic_word_is_unsafe(word, base, variables):
    if not has_dynamic(word):
        return False
    resolved = resolve_known_expansion(word, variables)
    if resolved is None:
        if WORKER_MODE:
            return True
        if contains_root_spelling(word):
            return True
        for match in SIMPLE_VARIABLE_RE.finditer(word):
            name = match.group(1) or match.group(2)
            known = variables.get(name)
            if known is not None and guarded(resolve_path(known, base)):
                return True
        return False
    return guarded(resolve_path(resolved, base))


def redirection_targets(segment):
    words = scan_words(segment)
    targets = []
    for index, word in enumerate(words):
        check_budget()
        if word not in {">", ">>", "&>", ">|", "2>", "2>>", "2>&", "&>>"}:
            continue
        if index + 1 < len(words):
            targets.append(words[index + 1])
    return targets


WRITE_COMMANDS = {
    "cp", "mv", "rm", "rmdir", "mkdir", "install", "ln", "touch", "truncate", "tee", "dd",
    "chmod", "chown", "chgrp", "curl", "wget", "rsync", "patch", "npm", "pnpm", "yarn", "pip",
    "make", "cmake", "tar", "unzip", "zip", "split", "csplit", "mktemp", "mkfifo", "mknod", "shred",
    "base64", "gzip", "gunzip", "openssl", "ssh-keygen", "script", "sudoedit", "doas",
    "sed", "ditto", "find",
}
GIT_WRITE_COMMANDS = {
    "add", "apply", "am", "branch", "checkout", "cherry-pick", "clean", "clone", "commit", "config",
    "fetch", "gc", "init", "merge", "mv", "pull", "push", "rebase", "reset", "restore", "revert",
    "rm", "stash", "switch", "tag", "update-ref", "worktree",
}
SHELL_OPERATORS = {";", "&&", "||", "|", "&", "(", ")"}
WRAPPERS = {"env", "nice", "nohup", "time", "command", "builtin", "exec", "xargs", "timeout", "stdbuf", "ionice", "chrt", "taskset", "sudo", "doas"}


def command_index(words):
    index = 0
    while index < len(words):
        word = words[index]
        if word in SHELL_OPERATORS:
            index += 1
            continue
        if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*=.+", word):
            index += 1
            continue
        if word.startswith("-"):
            index += 1
            continue
        return index
    return None


def _wrapper_inner_index(words, index):
    name = os.path.basename(unquote_word(words[index]))
    if name not in WRAPPERS or name in {"sudo", "doas"}:
        return index
    cursor = index + 1
    if name == "env":
        while cursor < len(words):
            value = unquote_word(words[cursor])
            if value == "--":
                cursor += 1
                break
            if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*=.*", value) or value.startswith("-"):
                cursor += 1
                continue
            break
        return cursor
    if name == "timeout":
        while cursor < len(words) and unquote_word(words[cursor]).startswith("-"):
            cursor += 2 if unquote_word(words[cursor]) in {"-k", "--kill-after"} else 1
        if cursor < len(words):
            cursor += 1
        return cursor
    if name == "stdbuf":
        while cursor < len(words) and unquote_word(words[cursor]).startswith("-"):
            cursor += 1
        return cursor
    if name in {"chrt", "taskset", "ionice"}:
        while cursor < len(words) and unquote_word(words[cursor]).startswith("-"):
            cursor += 2 if unquote_word(words[cursor]) in {"-p", "-a", "-c", "-n", "-m"} else 1
        while cursor < len(words) and re.fullmatch(r"[0-9]+", unquote_word(words[cursor])):
            cursor += 1
        return cursor
    if name == "xargs":
        while cursor < len(words) and unquote_word(words[cursor]).startswith("-"):
            cursor += 2 if unquote_word(words[cursor]) in {"-I", "-L", "-n", "-P", "-s"} else 1
        return cursor
    while cursor < len(words):
        value = unquote_word(words[cursor])
        if value in SHELL_OPERATORS:
            return cursor
        if value.startswith("-"):
            cursor += 1
            continue
        return cursor
    return cursor


def command_name(words):
    index = command_index(words)
    if index is None:
        return None, None
    index = _wrapper_inner_index(words, index)
    if index >= len(words):
        return None, None
    return os.path.basename(unquote_word(words[index])), index


def git_subcommand(words, index):
    value_options = {"-C", "--git-dir", "--work-tree", "-c", "--config-env", "--output"}
    skip_value = False
    for word in words[index + 1:]:
        value = unquote_word(word)
        if value in SHELL_OPERATORS:
            break
        if skip_value:
            skip_value = False
            continue
        if value in value_options:
            skip_value = True
            continue
        if any(value.startswith(option + "=") for option in value_options if option.startswith("--")):
            continue
        if value.startswith("-"):
            continue
        return value
    return None


def write_target_words(name, words, index):
    args = words[index + 1:]
    args = [word for word in args if word not in SHELL_OPERATORS]
    if name in {"cp", "mv", "ln"}:
        for position, word in enumerate(args):
            if word in {"-t", "--target-directory"} and position + 1 < len(args):
                return [args[position + 1]]
            if word.startswith("--target-directory="):
                return [word.split("=", 1)[1]]
        positional = [word for word in args if not word.startswith("-")]
        return positional[-1:] if positional else []
    if name == "install":
        for position, word in enumerate(args):
            if word in {"-t", "--target-directory"} and position + 1 < len(args):
                return [args[position + 1]]
            if word.startswith("--target-directory="):
                return [word.split("=", 1)[1]]
        positional = [word for word in args if not word.startswith("-")]
        return positional[-1:] if positional else []
    if name == "dd":
        return [word.split("=", 1)[1] for word in args if word.startswith("of=")]
    if name in {"curl", "wget"}:
        targets = []
        for position, word in enumerate(args):
            if word in {"-o", "--output", "-O", "-P", "--directory-prefix"} and position + 1 < len(args):
                targets.append(args[position + 1])
            elif any(word.startswith(flag + "=") for flag in ("--output", "--directory-prefix")):
                targets.append(word.split("=", 1)[1])
        return targets
    if name == "tar":
        targets = []
        for position, word in enumerate(args):
            if word in {"-C", "--directory", "-f", "--file"} and position + 1 < len(args):
                targets.append(args[position + 1])
            elif word.startswith(("--directory=", "--file=")):
                targets.append(word.split("=", 1)[1])
        return targets
    if name == "git":
        targets = []
        for position, word in enumerate(args):
            if word in {"-C", "--git-dir", "--work-tree", "--output"} and position + 1 < len(args):
                targets.append(args[position + 1])
            elif word.startswith(("--git-dir=", "--work-tree=", "--output=")):
                targets.append(word.split("=", 1)[1])
        return targets
    if name == "sed":
        if not any(unquote_word(word).startswith("-i") for word in args):
            return []
        positional = [word for word in args if not unquote_word(word).startswith("-")]
        return positional[-1:] if positional else []
    if name == "ditto":
        positional = [word for word in args if not unquote_word(word).startswith("-")]
        return positional[-1:] if positional else []
    if name == "find":
        return [word for word in args if not unquote_word(word).startswith("-")]
    return [word for word in args if not word.startswith("-")]


def command_args(words, index):
    return [unquote_word(word) for word in words[index + 1:] if word not in SHELL_OPERATORS]


def _sudo_inner_index(words, index):
    cursor = index + 1
    value_options = {"-u", "-g", "-h", "-p", "-C", "-R", "-D", "--user", "--group", "--host", "--prompt", "--chdir"}
    while cursor < len(words):
        value = unquote_word(words[cursor])
        if value in SHELL_OPERATORS:
            return cursor
        if value in value_options:
            cursor += 2
            continue
        if any(value.startswith(option + "=") for option in {"--user", "--group", "--host", "--prompt", "--chdir"}):
            cursor += 1
            continue
        if value.startswith("-"):
            cursor += 1
            continue
        return cursor
    return cursor


def command_is_read_only(name, words, index):
    args = command_args(words, index)
    if name == "unzip":
        return any(arg in {"-l", "-t", "-Z", "-v", "--list", "--test"} for arg in args)
    if name == "base64":
        return not any(arg == "-o" or arg == "--output" or arg.startswith("--output=") for arg in args)
    if name == "openssl":
        return not any(arg == "-out" or arg.startswith("-out=") for arg in args)
    if name in {"gzip", "gunzip"}:
        return "-c" in args or "--stdout" in args
    if name == "make":
        return any(arg in {"-n", "--just-print", "--dry-run", "--recon"} for arg in args)
    if name == "pip":
        return any(arg in {"show", "list", "freeze", "check", "--version"} for arg in args)
    if name == "sed":
        return not any(arg.startswith("-i") for arg in args)
    if name == "find":
        return not any(arg in {"-delete", "-exec", "-execdir", "-fls", "-fprint", "-fprint0", "-fprintf", "-ok", "-okdir"} for arg in args)
    return False


def segment_is_write_capable(words, name, index):
    if name in {"sudo", "doas"}:
        inner_index = _sudo_inner_index(words, index)
        if inner_index < len(words):
            inner_name = os.path.basename(unquote_word(words[inner_index]))
            return segment_is_write_capable(words, inner_name, inner_index)
        return False
    if name in WRITE_COMMANDS and not command_is_read_only(name, words, index):
        return True
    if name == "git":
        return git_subcommand(words, index) in GIT_WRITE_COMMANDS
    return False


def check_write_expansions(segment, variables):
    words = scan_words(segment)
    name, index = command_name(words)
    for word in redirection_targets(segment):
        if dynamic_word_is_unsafe(word, cwd, variables):
            deny("unresolved expansion in shell redirection")
    if name is None or not segment_is_write_capable(words, name, index):
        return
    candidates = write_target_words(name, words, index)
    if name in {"sudo", "doas"}:
        inner_index = _sudo_inner_index(words, index)
        if inner_index < len(words):
            name = os.path.basename(unquote_word(words[inner_index]))
            index = inner_index
            candidates = write_target_words(name, words, index)
    for assignment in ASSIGNMENT_RE.finditer(segment):
        if name == "git" and assignment.group(1).startswith("GIT_"):
            candidates.append(assignment.group(2))
    for word in candidates:
        if dynamic_word_is_unsafe(word, cwd, variables):
            deny(f"unresolved expansion in write operand for {name}")


def command_mentions_guarded_path(text, base, variables):
    if not WORKER_MODE and contains_root_spelling(text):
        return True
    for word in scan_words(text):
        if word in SHELL_OPERATORS or word.startswith("-"):
            continue
        nested_words = [word]
        try:
            nested_words = shlex.split(word, posix=True) or [word]
        except ValueError:
            pass
        if len(nested_words) > 1:
            if any(command_mentions_guarded_path(nested, base, variables) for nested in nested_words):
                return True
        if has_dynamic(word):
            resolved = resolve_known_expansion(word, variables)
            if resolved is None:
                return True
            word = resolved
        if guarded(resolve_path(word, base)):
            return True
    return False


def is_sudo_word(word):
    value = unquote_word(word)
    return os.path.basename(value) == "sudo" and (value == "sudo" or value.endswith("/sudo"))


def check_sudo(segment, variables):
    words = scan_words(segment)
    for index, word in enumerate(words):
        if not is_sudo_word(word):
            continue
        shell_option = False
        chdir_option = False
        cursor = index + 1
        while cursor < len(words) and words[cursor] not in SHELL_OPERATORS:
            option = unquote_word(words[cursor])
            if option in {"-s", "--shell", "-i", "--login"} or option.startswith("--shell=") or option.startswith("--login="):
                shell_option = True
            if option == "-D" or option == "--chdir" or option.startswith("-D") or option.startswith("--chdir="):
                chdir_option = True
            if option in {"-D", "--chdir", "-u", "--user", "-g", "--group", "-h", "--host", "-p", "--prompt"}:
                cursor += 2
                continue
            if option.startswith("--chdir="):
                cursor += 1
                continue
            if option.startswith("-") and not option.startswith("--"):
                if "s" in option[1:] or "i" in option[1:]:
                    shell_option = True
                cursor += 1
                continue
            if option.startswith("-"):
                cursor += 1
                continue
            break
        if shell_option or chdir_option:
            if command_mentions_guarded_path(segment, cwd, variables) or any(has_dynamic(word) for word in words[index + 1:]):
                deny("sudo shell or chdir option has a guarded or unresolved word")


def main_result(command_text, working_directory):
    check_budget()
    parser = os.path.join(os.path.dirname(__file__), "product_path_guard.py")
    env = os.environ.copy()
    payload = json.dumps({"tool_input": {"command": command_text, "working_directory": working_directory}}).encode()
    interpreter = env.get("MOGUI_PYTHON") or sys.executable
    try:
        completed = subprocess.run(
            [interpreter, "-I", parser],
            input=payload,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=env,
            timeout=max(0.05, BUDGET_SECONDS - (time.monotonic() - _started)),
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    output = completed.stdout.decode("utf-8", "replace").splitlines()
    if completed.returncode != 0 or not output:
        return None
    return output[0]


def cd_target(value, base):
    value = unquote_word(value).strip()
    if not value:
        value = os.environ.get("HOME", base)
    lexical = os.path.abspath(value if value.startswith("/") else os.path.join(base, value))
    current = os.path.sep if lexical.startswith(os.path.sep) else os.curdir
    for component in lexical.split(os.path.sep):
        if not component:
            continue
        current = os.path.join(current, component)
        if not os.path.lexists(current) or not os.path.isdir(current):
            return lexical, False
        if not os.access(current, os.X_OK):
            return lexical, False
    resolved = safe_realpath(lexical)
    return resolved, os.path.isdir(resolved) and os.access(resolved, os.X_OK)


SEPARATORS = ("&&", "||", "|&", ";", "\n", "|", "&")


def separator_after(text, index):
    return next((operator for operator in SEPARATORS if text.startswith(operator, index)), None)


def separator_before(text, index):
    before = text[:index].rstrip(" \t")
    if before.endswith("\n"):
        before = before.rstrip(" \t\n")
        return next((operator for operator in ("&&", "||", "|&", "|") if before.endswith(operator)), "\n")
    return next((operator for operator in SEPARATORS if before.endswith(operator)), None)


def cd_moves_shell(command_text, segments, position):
    if "(" in segments[position][0] or ")" in segments[position][0]:
        return False
    if separator_before(command_text, segments[position][1]) not in (None, ";", "\n", "&"):
        return False
    following = [separator_after(command_text, end) for _segment, _start, end in segments[position:]]
    if following[0] in ("|", "|&"):
        return False
    for operator in following:
        if operator in (None, ";", "\n"):
            return True
        if operator in ("||", "&"):
            return False
    return True


COMMAND_POSITION_CHARS = ("", ";", "&", "|", "(", "\n")


def hash_starts_comment(opened, closed_command, prev_char):
    if opened and opened[-1] == "${":
        return False
    if prev_char == "(":
        return opened[-1] is True
    if prev_char == ")":
        return closed_command
    return prev_char in COMMAND_POSITION_CHARS or prev_char in " \t"


def drop_continuations_and_comments(text):
    out = []
    single = False
    double = False
    last_operator = ""
    opened = []
    word_paren_seen = False
    closed_command = True
    index = 0
    while index < len(text):
        char = text[index]
        if char == "\\" and not single:
            if text.startswith("\n", index + 1):
                index += 2
                continue
            out.append(text[index:index + 2])
            last_operator = "w"
            index += 2
            continue
        quoted = single or double
        if char == "'" and not double:
            single = not single
        elif char == '"' and not single:
            double = not double
        elif char == "#" and not quoted and hash_starts_comment(opened, closed_command, out[-1] if out else ""):
            end = text.find("\n", index)
            index = len(text) if end < 0 else end
            continue
        elif char == "(" and not quoted:
            opens_command = last_operator in COMMAND_POSITION_CHARS
            word_paren_seen |= not opens_command
            opened.append(opens_command)
        elif char == ")" and not quoted:
            if opened and opened[-1] != "${":
                closed_command = opened.pop()
            else:
                closed_command = not word_paren_seen and not opened
        elif char == "{" and not quoted and out and out[-1] == "$":
            opened.append("${")
        elif char == "}" and not quoted and opened and opened[-1] == "${":
            opened.pop()
        if char not in " \t":
            last_operator = char if not quoted and char in COMMAND_POSITION_CHARS else "w"
        out.append(char)
        index += 1
    return "".join(out)


def check_failed_cd(command_text, variables):
    command_text = drop_continuations_and_comments(command_text)
    current = cwd
    segments = split_segments(command_text)
    for position, (segment, _start, end) in enumerate(segments):
        words = scan_words(segment)
        name, index = command_name(words)
        if name not in {"cd", "pushd"}:
            literal_assignments(segment, variables)
            continue
        operands = [word for word in words[index + 1:] if word not in SHELL_OPERATORS and not unquote_word(word).startswith("-")]
        target = operands[0] if operands else ""
        resolved = resolve_known_expansion(target, variables) if target else None
        unknown = not resolved or has_dynamic(target) and resolved is None
        target_value = resolved if resolved is not None else target or os.environ.get("HOME", current)
        target_cwd, enterable = cd_target(target_value, current)
        failed = unknown or not enterable or not cd_moves_shell(command_text, segments, position)
        if failed:
            tail = command_text[end:].lstrip(";&| \t\n")
            if tail:
                for candidate in (current, target_cwd):
                    verdict = main_result(tail, candidate)
                    if verdict is None:
                        deny("failed or unknown cd state could not be classified")
                    if verdict.startswith("DENY\t"):
                        deny("failed or unknown cd state can reach a guarded write")
        elif not failed:
            current = target_cwd
        literal_assignments(segment, variables)


if not isinstance(command, str) or not command:
    print("ABSTAIN")
    raise SystemExit(0)

_budget_candidate = bool(re.search(
    r"(?:^|[\s;&|])"
    r"(?:cp|mv|rm|rmdir|mkdir|install|ln|touch|truncate|tee|dd|chmod|chown|chgrp|curl|wget|rsync|patch|npm|pnpm|yarn|pip|make|cmake|tar|unzip|zip|split|csplit|mktemp|mkfifo|mknod|shred|base64|gzip|gunzip|openssl|ssh-keygen|script|sudoedit|sudo|doas|sed|ditto|find|git|cd|pushd|>|>>)",
    command,
))
_classification_complete = True
if len(command) > 100000 and not _budget_candidate:
    print("ABSTAIN")
    raise SystemExit(0)
if command.count(";") + command.count("\n") > 10000 and not _budget_candidate:
    print("ABSTAIN")
    raise SystemExit(0)

function_git_write = (
    re.search(r"\b(?:GIT_DIR|GIT_WORK_TREE)=", command) is not None
    and re.search(r"\bgit\s+(?:add|apply|am|branch|checkout|cherry-pick|clean|clone|commit|config|fetch|gc|init|merge|mv|pull|push|rebase|reset|restore|revert|rm|stash|switch|tag|update-ref|worktree)\b", command) is not None
    and ("()" in command or "{" in command)
)
if function_git_write and command_mentions_guarded_path(command, cwd, {}):
    deny("function git write uses a guarded path")

variables = {}
for segment, _start, _end in split_segments(command):
    check_sudo(segment, variables)
    check_write_expansions(segment, variables)
    literal_assignments(segment, variables)
if not SKIP_CD:
    check_failed_cd(command, {})
print("ABSTAIN")
