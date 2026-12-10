#!/usr/bin/env python3

import atexit, collections, errno, functools, ipaddress, json, os, re, shlex, signal, socket, subprocess, sys, threading, time
payload=json.load(sys.stdin)
tool=payload.get("tool_input", {})
command=tool.get("command", "")
cwd=os.path.realpath(os.path.expanduser(tool.get("working_directory") or payload.get("cwd") or os.getcwd()))
roots=[os.path.realpath(os.path.expanduser(line)) for line in os.environ["PRODUCT_ROOTS"].splitlines() if line.strip()]
LEGACY_MODE = os.environ["FAIL_CLOSED"] != "1"
# Worker mode: roots holds the one write root, and under() answers "is this
# guarded", which there means outside that root. Four device files stay
# writable so 2>/dev/null is not a denial; any other /dev path is guarded.
# They are compared resolved, since /dev/stdout resolves to /dev/fd/1. The raw
# substring heuristics below exist to catch a mentioned product path; in
# worker mode a mention of the root is the normal case, so mentions_root() is
# off there and only resolved paths count.
WORKER_MODE = os.environ.get("WORKER_MODE") == "1"
WRITABLE_DEVICES = {os.path.realpath(p) for p in ("/dev/null", "/dev/stdout", "/dev/stderr", "/dev/tty")}
# The outside path a worker-mode deny rests on, set only where the deny names
# one; printed as a trailing OUTSIDE line for the denial text.
deny_cause=[]
if WORKER_MODE:
    atexit.register(lambda: deny_cause and print("OUTSIDE\t" + deny_cause[-1]))
# pkill/killall match and kill by process name across every process the
# caller owns, not only one it started; worker mode refuses them outright.
PROCESS_KILL_REFUSED=("pkill", "killall", "killall5")
PROCESS_KILL_REFUSED_MESSAGE=" is refused in worker mode: it kills by process name across every process the user owns, not only its own; kill a pid you started and recorded instead"
KILL_BY_PGREP_MESSAGE="kill is refused in worker mode: its pid comes from a pgrep or pidof name match somewhere in the same command, not a pid you started and recorded; kill a pid you started and recorded instead"
PGREP_OR_PIDOF_RE=re.compile(r"\b(pgrep|pidof)\b", re.IGNORECASE)
BARE_KILL_RE=re.compile(r"\bkill\b", re.IGNORECASE)
if WORKER_MODE and PGREP_OR_PIDOF_RE.search(command) and BARE_KILL_RE.search(command):
    print("DENY\tkill\t" + KILL_BY_PGREP_MESSAGE)
    raise SystemExit
def mentions_root(text):
    return not WORKER_MODE and any(root in text for root in roots)
INTERPRETER_NAMES = {"bash", "sh", "dash", "ksh", "zsh", "python", "python3", "perl", "ruby", "node"}
SHELL_INTERPRETER_NAMES = {"bash", "sh", "dash", "ksh", "zsh"}
PLAIN_PATH_TARGET_EXEMPT = {"cp", "install", "ln"} | (INTERPRETER_NAMES if LEGACY_MODE else set())
ASSIGNMENT_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)=")
WRAPPER_NAMES = {
    "env", "nice", "nohup", "time", "command", "builtin", "exec", "xargs",
    "timeout", "stdbuf", "ionice", "chrt", "taskset", "sudo", "doas",
}
SHELL_REDIRECTION_OPERATORS = {"<", "<<", ">", ">>", "2>", "2>>", "&>", ">&", ">|"}
SEGMENT_SEPARATORS = {";", "&&", "||", "|", "&"}
SHELL_OPERATOR_TOKENS = SEGMENT_SEPARATORS | SHELL_REDIRECTION_OPERATORS
SHELL_PUNCTUATION_CHARS = ";&|><"
CD_FD_SENTINEL_OPEN = "MOGUICDFDSENTINEL"
CD_FD_SENTINEL_CLOSE = "ENDSENTINEL"
SUBSTITUTION_MARKER = "MOGUISUBSTITUTION"
DEFAULT_HOSTS_FILE = "/etc/hosts"
SAFE_ASSIGNMENT_NAMES = {"LANG", "TZ", "GIT_DIR", "GIT_WORK_TREE", "REDACTION_REQUIRE_EXTRA"}
SQ=chr(39)
WRITE_REDIRECTION_OPERATORS={">",">>","2>","2>>","&>",">&",">|"}
WRITE_ARGUMENT_FLAGS={"-exec","-execdir","xargs","--in-place"}
FIND_WRITE_ACTIONS={"-delete","-exec","-execdir","-fls","-ok","-okdir"}
FIND_VALUE_OPTIONS={"-amin","-atime","-cmin","-ctime","-gid","-group","-iname","-inum","-ipath","-iregex","-iwholename","-links","-mmin","-mtime","-name","-newer","-newermt","-path","-perm","-printf","-regex","-samefile","-size","-type","-uid","-user","-wholename"}
WRITE_COMMANDS={"cp","mv","rm","rmdir","mkdir","install","ln","touch","truncate","tee","dd","sudoedit"}
GIT_WRITE_COMMANDS={"add","checkout","cherry-pick","commit","merge","mv","rebase","reset","restore","revert","rm"}
LEGACY_READONLY_COMMANDS={
    "pwd","ls","ll","cat","head","tail","grep","rg","find","stat","file","whoami","env","true","false","test","printf",
    "diff","cmp","comm","wc","sort","uniq","cut","tr","shasum","sha256sum","md5","xxd","od","less","more","jq",
}
LEGACY_GIT_READONLY_SUBCOMMANDS={
    "status","log","diff","show","rev-parse","ls-files","describe","for-each-ref",
    "blame","cat-file","ls-tree","merge-base","merge-tree","rev-list","fetch","grep",
}
LEGACY_GIT_READONLY_COMMANDS={
    "git status","git log","git diff","git show","git rev-parse","git ls-files","git describe","git for-each-ref","git remote",
    "git blame","git cat-file","git ls-tree","git merge-base","git merge-tree","git rev-list",
    "git branch --show-current","git worktree","git fetch","git grep","git tag",
}
TAG_LISTING_FLAGS={"-l","--list","-n","--column","--no-column","--merged","--no-merged","-i","--ignore-case"}
TAG_VALUE_OPTIONS={"--contains","--no-contains","--points-at","--merged","--no-merged","--sort","--format"}
TAG_OPTION_PREFIXES=("--sort=","--format=","--color","--contains=","--no-contains=","--points-at=")
HEREDOC_OPERATOR_RE = re.compile(r"<<(?!<)(-)?\s*(?:" + SQ + r"([^" + SQ + r"]*)" + SQ + r"|\"([^\"]*)\"|\\(\S+)|([^\s<>|&;()]+))")
def unquoted_mask(line):
    mask=[]
    comment_mask=[]
    in_single=False
    in_double=False
    in_comment=False
    escaped=False
    prev_char=""
    prev_escaped=False
    brace_depth=0
    hash_denied=False
    after_continuation=False
    index=0
    while index < len(line):
        ch=line[index]
        if ch == "\\" and not in_single and not in_comment and not escaped and line.startswith("\n", index + 1):
            mask.extend([not in_double] * 2)
            comment_mask.extend([False] * 2)
            index+=2
            after_continuation=True
            continue
        if ch == "\n":
            in_comment=False
        if not in_single and not in_double and not in_comment and ch == "#" and not prev_escaped:
            if after_continuation or prev_char in (";", "&", "|", "(", ")") or brace_depth and prev_char in ("", " ", "\t", "\n"):
                hash_denied=True
            elif prev_char in ("", " ", "\t", "\n"):
                in_comment=True
        mask.append(not in_single and not in_double and not in_comment)
        comment_mask.append(in_comment)
        if not in_single and not in_double and not in_comment and not escaped:
            if ch == "{" and (brace_depth or prev_char == "$" and not prev_escaped):
                brace_depth+=1
            elif ch == "}" and brace_depth:
                brace_depth-=1
        prev_char=ch
        prev_escaped=escaped
        after_continuation=False
        index+=1
        if in_comment:
            continue
        if escaped:
            escaped=False
            continue
        if ch == "\\" and not in_single:
            escaped=True
        elif ch == SQ and not in_double:
            in_single = not in_single
        elif ch == chr(34) and not in_single:
            in_double = not in_double
    return mask, comment_mask, hash_denied
def strip_unquoted_comments(text):
    # The default shlex comment handling (commenters="#") discards the
    # newline along with the rest of the commented line, which would merge
    # the next physical line into the same segment; dropping only the
    # comment text here keeps the newline as its own token for the lexer.
    _, comment_mask, _=unquoted_mask(text)
    return "".join(ch for ch, in_comment in zip(text, comment_mask) if not in_comment)
def find_heredoc_operators(line):
    mask, _, _=unquoted_mask(line)
    operators=[]
    for match in HEREDOC_OPERATOR_RE.finditer(line):
        start=match.start()
        if start > 0 and line[start - 1] == "<":
            continue
        if start < len(mask) and not mask[start]:
            continue
        # unquoted_mask marks a backslash-escaped character as unquoted, but
        # bash reads an escaped < as a literal (ls \<<EOF is ls with a literal
        # < and an input redirection from EOF), so an odd run of backslashes
        # right before the operator means it is not a heredoc.
        backslashes=len(line[:start]) - len(line[:start].rstrip("\\"))
        if backslashes % 2 == 1:
            continue
        word=next(g for g in match.groups()[1:] if g is not None)
        operators.append((word, bool(match.group(1)), match.group(5) is not None, start))
    return operators
def heredoc_bearing_interpreter_segments(line):
    try:
        line_tokens=list(shlex.shlex(line, posix=True, punctuation_chars=SHELL_PUNCTUATION_CHARS))
    except Exception:
        return []
    segments=[]
    current=[]
    for token in line_tokens:
        if token in SEGMENT_SEPARATORS:
            if current: segments.append(current)
            current=[]
        else:
            current.append(token)
    if current: segments.append(current)
    found=[]
    for segment in segments:
        if not any(token.startswith("<<") for token in segment):
            continue
        index=0
        while index < len(segment):
            token=segment[index]
            if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", token) or token in ("env", "exec"):
                index += 1
                continue
            break
        if index >= len(segment):
            continue
        seg_name=os.path.basename(segment[index])
        seg_has_dash_c="-c" in segment[index + 1 :]
        if seg_name in INTERPRETER_NAMES and not seg_has_dash_c:
            found.append(seg_name)
    return found
def strip_heredocs(text):
    lines=text.split("\n")
    out=[]
    i=0
    n=len(lines)
    forced_deny_name=None
    while i < n:
        line=lines[i]
        out.append(line)
        operators=find_heredoc_operators(line)
        if operators:
            opaque_interpreter_segments=heredoc_bearing_interpreter_segments(line)
            j=i + 1
            for word, strip_tabs, unquoted_word, op_start in operators:
                # A cd earlier on this same line changes the directory that
                # relative paths in the body resolve against, and the body
                # is stripped before the segment loop below ever sees that
                # cd token. The line text up to the operator is checked
                # directly for one instead, the way contains_cd_token already
                # checks a body or a -c argument for one.
                line_prefix=line[:op_start]
                body_lines=[]
                terminated=False
                while j < n:
                    raw_line=lines[j]
                    candidate=raw_line.lstrip("\t") if strip_tabs else raw_line
                    j += 1
                    if candidate == word:
                        terminated=True
                        break
                    body_lines.append(raw_line)
                if not terminated:
                    return None, None
                # With an unquoted delimiter bash expands the body, so a
                # command substitution there runs as code. A bare parameter
                # expansion alone runs no code, so "${" is not checked here,
                # except a "@P}" transformation, which runs prompt expansion
                # on the variable value and so can run code the same way.
                # A quoted delimiter (quotes or a backslash on the word)
                # keeps the body literal. A backslash-newline line
                # continuation in the body is removed first, matching the
                # removal bash itself does, so an opener split across two
                # lines still triggers the check.
                body_text="\n".join(body_lines).replace("\\\n", "")
                if unquoted_word and ("$(" in body_text or "`" in body_text or "@P}" in body_text):
                    # Under FAIL_CLOSED this denies outright. In legacy mode
                    # the opener gets the same root/cd/redirect scrutiny
                    # already applied to an interpreter-fed heredoc body
                    # below, admitted unless that scrutiny finds a write. A
                    # cwd already inside a product root denies it too, since
                    # a relative write the body checks cannot see (no root
                    # substring, no redirect token) would still land inside
                    # the root.
                    if not LEGACY_MODE or (
                        contains_cd_token(body_text)
                        or contains_cd_token(line_prefix)
                        or body_targets_root(body_text, cwd)
                        or redirects_into_root(body_text, cwd)
                        or under(cwd)
                    ):
                        return None, "heredoc body expansion"
                # A heredoc feeding an interpreter stdin is as opaque as a -c
                # body (no -c means the heredoc itself is the script), so it
                # gets the same root/cd/redirect scrutiny before being admitted.
                # The interpreter need not be the line first token (true &&
                # bash <<EOF, cd /tmp; python3 <<EOF), so every segment on the
                # line that itself carries a heredoc redirect is checked.
                if opaque_interpreter_segments:
                    if (
                        contains_cd_token(body_text)
                        or contains_cd_token(line_prefix)
                        or body_targets_root(body_text, cwd)
                        or redirects_into_root(body_text, cwd)
                    ):
                        forced_deny_name=opaque_interpreter_segments[0]
            i=j
            continue
        i += 1
    return "\n".join(out), forced_deny_name
def resolve(base, value):
    value=os.path.expanduser(expand_home_var(value))
    return os.path.realpath(value if os.path.isabs(value) else os.path.join(base, value))
def under(value):
    value=os.path.realpath(os.path.expanduser(value))
    inside=any(value == root or value.startswith(root + os.sep) for root in roots)
    if not WORKER_MODE:
        return inside
    return not inside and value not in WRITABLE_DEVICES
def contains_cd_token(value):
    return re.search(r"(^|[\s;&|()])cd([\s;&|()]|$)", value) is not None
def redirects_into_root(value, base):
    try:
        body_tokens=list(shlex.shlex(value, posix=True, punctuation_chars=SHELL_PUNCTUATION_CHARS))
    except Exception:
        return False
    i=0
    while i < len(body_tokens):
        token=body_tokens[i]
        if token in WRITE_REDIRECTION_OPERATORS and redirection_is_writing(body_tokens, i):
            if i + 1 >= len(body_tokens):
                return True
            if under(resolve(base, body_tokens[i + 1])):
                return True
            i += 2
            continue
        i += 1
    return False
def redirection_target_is_nonwriting(parts, index):
    # /dev/null consumes output without changing guarded state. A file
    # descriptor duplicate also leaves the filesystem untouched, even though
    # shlex presents its operator and target as separate tokens.
    if index + 1 >= len(parts):
        return False
    operator=parts[index]
    target=parts[index + 1]
    if os.path.realpath(os.path.expanduser(expand_home_var(target))) == "/dev/null":
        return True
    return operator == ">&" and (target.isdigit() or target == "-")
def redirection_is_writing(parts, index):
    return parts[index] in WRITE_REDIRECTION_OPERATORS and not redirection_target_is_nonwriting(parts, index)
def unwrap_command_prefix(parts):
    # Remove shell assignments and execution wrappers before command policy
    # classification. Wrapper options are returned separately from the nested
    # command so values such as timeout durations and sudo users never become
    # operands of that command. A wrapper with no command remains intact and
    # follows its own policy, including a plain env invocation that prints the
    # environment.
    original=list(parts)
    index=0
    assignments={}
    wrapper_operands=[]
    wrapped=False
    prefix_allowed=True
    sudo_edit=False
    def assignment(token):
        match=ASSIGNMENT_RE.match(token)
        return match and token[match.end():]
    def take_assignment():
        nonlocal index, prefix_allowed
        token=parts[index]
        value=assignment(token)
        if value is None:
            return False
        name=token.split("=", 1)[0]
        consumed=1
        if value == "" and index + 1 < len(parts) and parts[index + 1] == "$":
            cursor=index + 2
            pieces=["$"]
            braced=False
            if cursor < len(parts) and parts[cursor] == "{":
                braced=True
                pieces.append(parts[cursor])
                cursor += 1
                while cursor < len(parts):
                    pieces.append(parts[cursor])
                    if parts[cursor] == "}":
                        cursor += 1
                        break
                    cursor += 1
            elif cursor < len(parts):
                pieces.append(parts[cursor])
                cursor += 1
            if braced and cursor < len(parts) and parts[cursor].startswith(("/", ".", "~")):
                pieces.append(parts[cursor])
                cursor += 1
            value="".join(pieces)
            consumed=cursor-index
        assignments[name]=value
        if name not in SAFE_ASSIGNMENT_NAMES and not name.startswith("LC_"):
            prefix_allowed=False
        index += consumed
        return True
    def take_options(value_options=(), flag_options=()):
        nonlocal index
        while index < len(parts):
            token=parts[index]
            if token in SHELL_OPERATOR_TOKENS:
                return False
            if token == "--":
                wrapper_operands.append(token)
                index += 1
                return True
            if token in value_options:
                wrapper_operands.append(token)
                index += 1
                if index < len(parts) and parts[index] not in SHELL_OPERATOR_TOKENS:
                    wrapper_operands.append(parts[index])
                    index += 1
                continue
            if any(token.startswith(option + "=") for option in value_options if option.startswith("--")):
                wrapper_operands.append(token)
                index += 1
                continue
            if token in flag_options or (token.startswith("-") and token != "-"):
                wrapper_operands.append(token)
                index += 1
                continue
            break
        return True
    def take_required_value():
        nonlocal index
        if index >= len(parts) or parts[index] in SHELL_OPERATOR_TOKENS:
            return False
        wrapper_operands.append(parts[index])
        index += 1
        return True
    def take_strict_options(value_options=(), flag_options=(), attached_prefixes=()):
        nonlocal index, prefix_allowed
        while index < len(parts):
            option=parts[index]
            if option in SHELL_OPERATOR_TOKENS:
                return True
            if option == "--":
                wrapper_operands.append(option)
                index += 1
                return True
            if option in value_options:
                wrapper_operands.append(option)
                index += 1
                if not take_required_value():
                    prefix_allowed=False
                    return False
                continue
            if any(option.startswith(value_option + "=") for value_option in value_options if value_option.startswith("--")):
                wrapper_operands.append(option)
                index += 1
                continue
            if any(option.startswith(prefix) and option != prefix for prefix in attached_prefixes):
                wrapper_operands.append(option)
                index += 1
                continue
            if option in flag_options:
                wrapper_operands.append(option)
                index += 1
                continue
            if option.startswith("-") and option != "-":
                prefix_allowed=False
                return False
            break
        return True
    while True:
        if not wrapped and not assignments and index < len(parts) and parts[index] == "export":
            index += 1
            while index < len(parts) and assignment(parts[index]) is not None:
                take_assignment()
            if index >= len(parts):
                return ([], assignments, prefix_allowed, wrapper_operands) if assignments else (original, {}, prefix_allowed, wrapper_operands)
            return original, assignments, prefix_allowed, wrapper_operands
        while index < len(parts) and assignment(parts[index]) is not None:
            take_assignment()
        if index >= len(parts):
            if assignments and not wrapped:
                return [], assignments, prefix_allowed, wrapper_operands
            return original, assignments, prefix_allowed, wrapper_operands
        token=parts[index]
        wrapper_name=os.path.basename(token)
        if wrapper_name == "xargs" and wrapped:
            return parts[index:], assignments, prefix_allowed, wrapper_operands
        if wrapper_name not in WRAPPER_NAMES:
            if not wrapped and not assignments:
                return original, {}, prefix_allowed, wrapper_operands
            if sudo_edit:
                return ["sudoedit"] + parts[index:], assignments, prefix_allowed, wrapper_operands
            return parts[index:], assignments, prefix_allowed, wrapper_operands
        wrapped=True
        index += 1
        token=wrapper_name
        requires_command=False
        if token == "env":
            while index < len(parts):
                if assignment(parts[index]) is not None:
                    take_assignment()
                    continue
                if parts[index] in SHELL_OPERATOR_TOKENS:
                    return original, assignments, prefix_allowed, wrapper_operands
                if parts[index] == "--":
                    wrapper_operands.append(parts[index])
                    index += 1
                    break
                if parts[index].startswith("--"):
                    option, separator, value=parts[index].partition("=")
                    if option in {"--split", "--sp", "--split-string"}:
                        # GNU env accepts unique long prefixes. Keep the
                        # nested command opaque and deny it when it reaches a
                        # product path through the prefix check below.
                        prefix_allowed=False
                        wrapper_operands.append("--split-string" + (("=" + value) if separator else ""))
                        index += 1
                        if not separator and index < len(parts) and parts[index] not in SHELL_OPERATOR_TOKENS:
                            wrapper_operands.append(parts[index])
                            index += 1
                        continue
                    if option in {"--ch", "--chd", "--chdir"}:
                        wrapper_operands.append("--chdir")
                        index += 1
                        if separator:
                            wrapper_operands.append(value)
                        elif index < len(parts) and parts[index] not in SHELL_OPERATOR_TOKENS:
                            wrapper_operands.append(parts[index])
                            index += 1
                        continue
                if parts[index].startswith("-") and not parts[index].startswith("--"):
                    short=parts[index][1:]
                    short_index=0
                    while short_index < len(short):
                        flag=short[short_index]
                        if flag == "i":
                            wrapper_operands.append("-i")
                            short_index += 1
                            continue
                        if flag == "S":
                            # env -S executes a second shell-word parse inside
                            # one argument. S consumes the rest of this bundle
                            # as its value, so a capital S in an attached -C
                            # directory is not mistaken for this option.
                            prefix_allowed=False
                            wrapper_operands.append("-S")
                            remainder=short[short_index + 1:]
                            if remainder:
                                wrapper_operands.append(remainder)
                            elif index + 1 < len(parts) and parts[index + 1] not in SHELL_OPERATOR_TOKENS:
                                wrapper_operands.append(parts[index + 1])
                                index += 1
                            short_index=len(short)
                            continue
                        if flag == "C":
                            # C consumes the remainder of this bundle as its
                            # directory value, never as additional flags.
                            wrapper_operands.append("--chdir")
                            remainder=short[short_index + 1:]
                            if remainder:
                                wrapper_operands.append(remainder)
                            elif index + 1 < len(parts) and parts[index + 1] not in SHELL_OPERATOR_TOKENS:
                                wrapper_operands.append(parts[index + 1])
                                index += 1
                            short_index=len(short)
                            continue
                        if flag == "u":
                            # env -u consumes the rest of this bundle, or the
                            # next argument, as a variable name. It must not
                            # be mistaken for the executable that follows.
                            wrapper_operands.append("-u")
                            remainder=short[short_index + 1:]
                            if remainder:
                                wrapper_operands.append(remainder)
                            elif index + 1 < len(parts) and parts[index + 1] not in SHELL_OPERATOR_TOKENS:
                                wrapper_operands.append(parts[index + 1])
                                index += 1
                            else:
                                prefix_allowed=False
                            short_index=len(short)
                            continue
                        # Unknown env short flags remain opaque and therefore
                        # fail closed if their command reaches a guarded root.
                        prefix_allowed=False
                        wrapper_operands.append(parts[index])
                        short_index=len(short)
                    index += 1
                    continue
                if parts[index] in {"-S", "--split-string"} or parts[index].startswith("--split-string="):
                    # env -S executes a second shell-word parse inside one
                    # argument. Refusing that opaque form keeps the guard from
                    # admitting a command hidden in the split-string body.
                    prefix_allowed=False
                    wrapper_operands.append(parts[index])
                    index += 1
                    if parts[index - 1] in {"-S", "--split-string"} and index < len(parts) and parts[index] not in SHELL_OPERATOR_TOKENS:
                        wrapper_operands.append(parts[index])
                        index += 1
                    continue
                if parts[index] in {"-i", "--ignore-environment"}:
                    wrapper_operands.append(parts[index])
                    index += 1
                    continue
                if parts[index] in {"-u", "--unset", "-C", "--chdir"}:
                    wrapper_operands.append(parts[index])
                    index += 1
                    if index < len(parts) and parts[index] not in SHELL_OPERATOR_TOKENS:
                        wrapper_operands.append(parts[index])
                        index += 1
                    continue
                if parts[index].startswith(("--unset=", "--chdir=")):
                    if parts[index].startswith("--chdir="):
                        wrapper_operands.extend(("--chdir", parts[index].split("=", 1)[1]))
                    else:
                        wrapper_operands.append(parts[index])
                    index += 1
                    continue
                if parts[index].startswith("-") and parts[index] != "-":
                    wrapper_operands.append(parts[index])
                    index += 1
                    continue
                break
        elif token == "nice":
            take_options(value_options=("-n", "--adjustment"))
        elif token == "nohup":
            if index < len(parts) and parts[index] == "--":
                wrapper_operands.append(parts[index])
                index += 1
        elif token == "time":
            while index < len(parts):
                time_token=parts[index]
                if time_token in SHELL_OPERATOR_TOKENS:
                    break
                if time_token in {"-a", "-p"}:
                    wrapper_operands.append(time_token)
                    index += 1
                    continue
                if time_token in {"-o", "--output", "-f", "--format"}:
                    canonical="--output" if time_token in {"-o", "--output"} else "--format"
                    wrapper_operands.append(canonical)
                    index += 1
                    if index < len(parts) and parts[index] not in SHELL_OPERATOR_TOKENS:
                        wrapper_operands.append(parts[index])
                        index += 1
                    continue
                if time_token.startswith("-o") and not time_token.startswith("--") and len(time_token) > 2:
                    wrapper_operands.extend(("--output", time_token[2:]))
                    index += 1
                    continue
                if time_token.startswith("-") and not time_token.startswith("--") and len(time_token) > 2:
                    short=time_token[1:]
                    short_index=0
                    parsed=True
                    while short_index < len(short):
                        flag=short[short_index]
                        if flag == "a":
                            wrapper_operands.append("-a")
                            short_index += 1
                            continue
                        if flag == "o":
                            wrapper_operands.append("--output")
                            attached=short[short_index + 1:]
                            if attached:
                                wrapper_operands.append(attached)
                                short_index=len(short)
                            elif index + 1 < len(parts) and parts[index + 1] not in SHELL_OPERATOR_TOKENS:
                                wrapper_operands.append(parts[index + 1])
                                index += 1
                                short_index=len(short)
                            else:
                                short_index=len(short)
                            continue
                        parsed=False
                        break
                    if parsed:
                        index += 1
                        continue
                if time_token.startswith("--"):
                    option, separator, value=time_token.partition("=")
                    if option in {"--o", "--out", "--output"}:
                        wrapper_operands.append("--output")
                        index += 1
                        if separator:
                            wrapper_operands.append(value)
                        elif index < len(parts) and parts[index] not in SHELL_OPERATOR_TOKENS:
                            wrapper_operands.append(parts[index])
                            index += 1
                        continue
                if time_token.startswith("--format="):
                    wrapper_operands.append(time_token)
                    index += 1
                    continue
                if time_token.startswith("-") and time_token != "-":
                    wrapper_operands.append(time_token)
                    index += 1
                    continue
                break
        elif token == "timeout":
            requires_command=True
            if not take_strict_options(
                value_options=("-k", "--kill-after", "-s", "--signal"),
                flag_options=("--foreground", "--preserve-status", "--verbose"),
                attached_prefixes=("-k", "-s"),
            ):
                return original, assignments, prefix_allowed, wrapper_operands
            if not take_required_value():
                prefix_allowed=False
                return original, assignments, prefix_allowed, wrapper_operands
        elif token == "stdbuf":
            requires_command=True
            if not take_strict_options(
                value_options=("-i", "-o", "-e", "--input", "--output", "--error"),
                attached_prefixes=("-i", "-o", "-e"),
            ):
                return original, assignments, prefix_allowed, wrapper_operands
        elif token == "ionice":
            requires_command=True
            if not take_strict_options(
                value_options=("-c", "--class", "-n", "--classdata", "-p", "--pid"),
                flag_options=("-t", "--ignore", "--help", "--version"),
                attached_prefixes=("-c", "-n", "-p"),
            ):
                return original, assignments, prefix_allowed, wrapper_operands
        elif token == "chrt":
            requires_command=True
            if not take_strict_options(
                value_options=("-T", "--sched-runtime", "-P", "--sched-period", "-D", "--sched-deadline"),
                flag_options=(
                    "-a", "--all-tasks", "-f", "--fifo", "-m", "--max", "-o", "--other",
                    "-p", "--pid", "-r", "--rr", "-b", "--batch", "-d", "--deadline", "-i", "--idle",
                ),
                attached_prefixes=("-T", "-P", "-D"),
            ):
                return original, assignments, prefix_allowed, wrapper_operands
            if not take_required_value():
                prefix_allowed=False
                return original, assignments, prefix_allowed, wrapper_operands
        elif token == "taskset":
            requires_command=True
            option_start=index
            if not take_strict_options(
                value_options=("-c", "--cpu-list"),
                flag_options=("-p", "--pid"),
                attached_prefixes=("-c",),
            ):
                return original, assignments, prefix_allowed, wrapper_operands
            taskset_options=parts[option_start:index]
            has_cpu_list=any(
                option in {"-c", "--cpu-list"}
                or option.startswith("-c")
                or option.startswith("--cpu-list=")
                for option in taskset_options
            )
            if not has_cpu_list and not take_required_value():
                prefix_allowed=False
                return original, assignments, prefix_allowed, wrapper_operands
        elif token == "sudo":
            requires_command=True
            option_start=index
            if not take_strict_options(
                value_options=(
                    "-C", "-D", "-g", "-h", "-p", "-r", "-R", "-T", "-t", "-U", "-u",
                    "--close-from", "--chdir", "--group", "--host", "--prompt", "--role",
                    "--chroot", "--timeout", "--type", "--user", "--other-user", "--command",
                ),
                flag_options=(
                    "-A", "-b", "-E", "-e", "-H", "-i", "-K", "-k", "-l", "-n", "-P", "-S", "-s",
                    "-V", "-v", "--askpass", "--background", "--edit", "--help", "--login",
                    "--non-interactive", "--preserve-env", "--remove-timestamp", "--reset-timestamp",
                    "--set-home", "--shell", "--validate", "--list", "--version",
                ),
                attached_prefixes=("-C", "-D", "-g", "-h", "-p", "-r", "-R", "-T", "-t", "-U", "-u"),
            ):
                return original, assignments, prefix_allowed, wrapper_operands
            sudo_edit=any(option in {"-e", "--edit"} for option in parts[option_start:index])
        elif token == "doas":
            requires_command=True
            if not take_strict_options(
                value_options=("-C", "-u", "--config", "--user"),
                flag_options=("-a", "-n", "-s", "--help", "--version"),
                attached_prefixes=("-C", "-u"),
            ):
                return original, assignments, prefix_allowed, wrapper_operands
        elif token == "command":
            take_options(flag_options=("-p",))
        elif token == "builtin":
            if index < len(parts) and parts[index] == "--":
                wrapper_operands.append(parts[index])
                index += 1
        elif token == "exec":
            take_options(value_options=("-a", "--argv0"), flag_options=("-c", "-l", "-e"))
        elif token == "xargs":
            if not take_strict_options(
                value_options=(
                    "-E", "-I", "-J", "-L", "-n", "-P", "-s", "-a", "-d",
                    "--delimiter", "--eof", "--max-args", "--max-chars", "--max-lines",
                    "--max-procs", "--replace", "--arg-file",
                ),
                flag_options=(
                    "-0", "-r", "-t", "--null", "--no-run-if-empty", "--verbose",
                    "--show-limits", "--version", "--help",
                ),
                attached_prefixes=("-E", "-I", "-J", "-L", "-n", "-P", "-s", "-a", "-d"),
            ):
                return original, assignments, prefix_allowed, wrapper_operands
        if index >= len(parts):
            if requires_command:
                prefix_allowed=False
            return original, assignments, prefix_allowed, wrapper_operands
        if parts[index] in SHELL_OPERATOR_TOKENS:
            if requires_command:
                prefix_allowed=False
            return original, assignments, prefix_allowed, wrapper_operands
def invokes_xargs(raw_parts, command_parts):
    if command_parts and os.path.basename(command_parts[0]) == "xargs":
        return True
    index=0
    while index < len(raw_parts) and ASSIGNMENT_RE.match(raw_parts[index]):
        index += 1
    while index < len(raw_parts):
        name=os.path.basename(raw_parts[index])
        if name == "xargs":
            return True
        if name not in WRAPPER_NAMES:
            if raw_parts[index].startswith("-"):
                return any(os.path.basename(token) == "xargs" for token in raw_parts[index:])
            return False
        index += 1
        # A wrapper may consume a duration, priority, cpu mask, or an option
        # value before the nested command. Follow those arities before looking
        # for xargs so a word such as `echo xargs` remains an ordinary argument.
        if name == "timeout":
            known_options={"-k", "--kill-after", "-s", "--signal", "--foreground", "--preserve-status", "--verbose"}
            while index < len(raw_parts) and raw_parts[index].startswith("-"):
                option=raw_parts[index]
                if option in {"-k", "--kill-after", "-s", "--signal"}:
                    index += 2
                elif option.startswith(("-k", "-s")) and len(option) > 2:
                    index += 1
                elif option in known_options:
                    index += 1
                else:
                    return any(os.path.basename(token) == "xargs" for token in raw_parts[index:])
            if index < len(raw_parts):
                index += 1
        elif name == "chrt":
            while index < len(raw_parts) and raw_parts[index].startswith("-"):
                option=raw_parts[index]
                if option in {"-T", "--sched-runtime", "-P", "--sched-period", "-D", "--sched-deadline"}:
                    index += 2
                elif option.startswith(("-T", "-P", "-D")) and len(option) > 2:
                    index += 1
                elif option in {"-a", "--all-tasks", "-f", "--fifo", "-m", "--max", "-o", "--other", "-p", "--pid", "-r", "--rr", "-b", "--batch", "-d", "--deadline", "-i", "--idle"}:
                    index += 1
                else:
                    return any(os.path.basename(token) == "xargs" for token in raw_parts[index:])
            if index < len(raw_parts):
                index += 1
        elif name == "taskset":
            has_cpu_list=False
            while index < len(raw_parts) and raw_parts[index].startswith("-"):
                option=raw_parts[index]
                if option in {"-c", "--cpu-list"}:
                    has_cpu_list=True
                    index += 2
                elif option.startswith("-c") and len(option) > 2:
                    has_cpu_list=True
                    index += 1
                elif option.startswith("--cpu-list="):
                    has_cpu_list=True
                    index += 1
                elif option in {"-p", "--pid"}:
                    index += 1
                else:
                    return any(os.path.basename(token) == "xargs" for token in raw_parts[index:])
            if not has_cpu_list and index < len(raw_parts):
                index += 1
        if index < len(raw_parts) and os.path.basename(raw_parts[index]) == "xargs":
            return True
    return False
PATH_TOKEN_SPLIT_RE=re.compile(r"[\s()`;&|<>\"=]+|" + SQ)
HOME_VAR_RE=re.compile(r"\$\{HOME\}|\$HOME(?![A-Za-z0-9_])")
def expand_home_var(value):
    home=os.environ.get("HOME")
    return HOME_VAR_RE.sub(home, value) if home else value
VARIABLE_REF_RE=re.compile(r"\$(?:\{(?P<braced>[A-Za-z_][A-Za-z0-9_]*)\}|(?P<plain>[A-Za-z_][A-Za-z0-9_]*))")
def referenced_variables(tokens):
    names=set()
    for index, token in enumerate(tokens):
        names.update(
            match.group("braced") or match.group("plain")
            for match in VARIABLE_REF_RE.finditer(token)
        )
        if token != "$" or index + 1 >= len(tokens):
            continue
        next_token=tokens[index + 1]
        if next_token == "{" and index + 3 < len(tokens) and tokens[index + 3] == "}":
            if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", tokens[index + 2]):
                names.add(tokens[index + 2])
        else:
            match=re.match(r"^([A-Za-z_][A-Za-z0-9_]*)", next_token)
            if match:
                names.add(match.group(1))
    return names
def has_unknown_variable(value, unknown_variables):
    return bool(referenced_variables([value]) & unknown_variables)
def expand_known_variables(value, variables):
    if "$(" in value or "`" in value:
        return value
    value=expand_home_var(value)
    def replacement(match):
        name=match.group("braced") or match.group("plain")
        return variables.get(name, match.group(0))
    return VARIABLE_REF_RE.sub(replacement, value)
def resolve_assignment_value(value, variables):
    return expand_known_variables(value, variables)
def expand_variable_tokens(tokens, variables):
    expanded=[]
    index=0
    while index < len(tokens):
        token=tokens[index]
        consumed=1
        expression=None
        if token.endswith("=") and index + 1 < len(tokens) and tokens[index + 1] == "$":
            cursor=index + 2
            pieces=[token, "$"]
            if cursor < len(tokens) and tokens[cursor] == "{":
                pieces.append(tokens[cursor])
                cursor += 1
                while cursor < len(tokens):
                    pieces.append(tokens[cursor])
                    if tokens[cursor] == "}":
                        cursor += 1
                        break
                    cursor += 1
                if cursor < len(tokens) and tokens[cursor].startswith(("/", ".", "~")):
                    pieces.append(tokens[cursor])
                    cursor += 1
            elif cursor < len(tokens):
                pieces.append(tokens[cursor])
                cursor += 1
            expression="".join(pieces)
            consumed=cursor-index
        elif token == "$" and index + 1 < len(tokens):
            cursor=index + 1
            pieces=["$"]
            if tokens[cursor] == "{":
                pieces.append(tokens[cursor])
                cursor += 1
                while cursor < len(tokens):
                    pieces.append(tokens[cursor])
                    if tokens[cursor] == "}":
                        cursor += 1
                        break
                    cursor += 1
                if cursor < len(tokens) and tokens[cursor].startswith(("/", ".", "~")):
                    pieces.append(tokens[cursor])
                    cursor += 1
            else:
                pieces.append(tokens[cursor])
                cursor += 1
            expression="".join(pieces)
            consumed=cursor-index
        if expression is None:
            expression=token
        expanded.append(expand_known_variables(expression, variables))
        index += consumed
    return expanded
def join_home_expansion_tokens(tokens):
    # shlex keeps an unquoted $ as its own token. Join only HOME expansions so
    # path operands and flag values can be resolved without modeling arbitrary
    # shell variables from earlier segments.
    joined=[]
    index=0
    def expansion_at(position):
        if position >= len(tokens) or tokens[position] != "$":
            return None
        cursor=position + 1
        if cursor >= len(tokens):
            return None
        if tokens[cursor] == "{":
            cursor += 1
            if cursor >= len(tokens) or tokens[cursor] != "HOME":
                return None
            cursor += 1
            if cursor >= len(tokens) or tokens[cursor] != "}":
                return None
            cursor += 1
            value="${HOME}"
            if cursor < len(tokens) and tokens[cursor].startswith(("/", ".", "~")):
                value += tokens[cursor]
                cursor += 1
            return value, cursor
        if not (tokens[cursor] == "HOME" or tokens[cursor].startswith("HOME/")):
            return None
        return "$" + tokens[cursor], cursor + 1
    while index < len(tokens):
        expansion=expansion_at(index)
        if expansion is None and tokens[index].endswith("="):
            expansion=expansion_at(index + 1)
            if expansion is not None:
                value, end=expansion
                joined.append(tokens[index] + value)
                index=end
                continue
        if expansion is None:
            joined.append(tokens[index])
            index += 1
            continue
        value, end=expansion
        joined.append(value)
        index=end
    return joined
def path_like(value):
    expanded=expand_home_var(value)
    return (
        expanded.startswith(("/", "~", "./", "../"))
        or value.startswith(("$HOME", "${HOME}"))
        or "/" in expanded
    )
DATA_VALUE_OPTIONS = {
    "bd": {"--description", "--title", "--notes", "--design", "--acceptance", "--comment", "--reason"},
}
DATA_VALUE_PREFIXES = {
    "bd": ("--description=", "--title=", "--notes=", "--design=", "--acceptance=", "--comment=", "--reason="),
}
def data_argument_indices(name, parts):
    # Option values such as the bd --description option are text, not shell commands or
    # path operands. A leading script/pattern argument is also data for the
    # common text processors when a later positional operand is present.
    indices=set()
    positional=[]
    index=1
    while index < len(parts):
        token=parts[index]
        if token == "--":
            positional.extend(range(index + 1, len(parts)))
            break
        if name in {"sed", "perl", "ruby"} and token == "" and index > 1 and parts[index - 1] in {"-i", "--in-place"}:
            index += 1
            continue
        if token in DATA_VALUE_OPTIONS.get(name, set()):
            if index + 1 < len(parts):
                indices.add(index + 1)
                index += 2
                continue
        if any(token.startswith(prefix) for prefix in DATA_VALUE_PREFIXES.get(name, ())):
            indices.add(index)
            index += 1
            continue
        if token.startswith("-") and token != "-":
            index += 1
            continue
        positional.append(index)
        index += 1
    if name in {"sed", "perl", "ruby", "awk", "grep", "rg"} and len(positional) >= 2:
        indices.add(positional[0])
    return indices
def find_has_write_action(parts):
    index=1
    while index < len(parts):
        token=parts[index]
        if token in FIND_WRITE_ACTIONS or token.startswith("-fprint"):
            return True
        if token in FIND_VALUE_OPTIONS:
            index += 2
            continue
        index += 1
    return False
def git_subcommand(parts):
    index=1
    while index < len(parts):
        token=parts[index]
        if token in {"-C", "--work-tree", "--git-dir"}:
            index += 2
            continue
        if token.startswith(("-C", "--work-tree=", "--git-dir=")) or token.startswith("-"):
            index += 1
            continue
        return token
    return ""
def command_is_known_readonly(parts):
    if not parts:
        return False
    name=os.path.basename(parts[0])
    if name == "find":
        return not find_has_write_action(parts)
    if name in LEGACY_READONLY_COMMANDS:
        return True
    if name != "git":
        return False
    sub=git_subcommand(parts)
    if sub in LEGACY_GIT_READONLY_SUBCOMMANDS:
        return True
    if sub == "branch":
        return [token for token in parts[1:] if token != "--"] == ["--show-current"]
    return "git " + sub in LEGACY_GIT_READONLY_COMMANDS
def xargs_command_is_known_readonly(parts):
    if not parts or os.path.basename(parts[0]) != "xargs":
        return command_is_known_readonly(parts)
    value_options={
        "-E", "-I", "-J", "-L", "-n", "-P", "-s", "-a", "-d",
        "--delimiter", "--eof", "--max-args", "--max-chars", "--max-lines",
        "--max-procs", "--replace", "--arg-file",
    }
    flag_options={
        "-0", "-r", "-t", "--null", "--no-run-if-empty", "--verbose",
        "--show-limits", "--version", "--help",
    }
    attached_prefixes=("-E", "-I", "-J", "-L", "-n", "-P", "-s", "-a", "-d")
    index=1
    while index < len(parts):
        token=parts[index]
        if token == "--":
            index += 1
            break
        if token in value_options:
            index += 2
            continue
        if any(token.startswith(option + "=") for option in value_options if option.startswith("--")):
            index += 1
            continue
        if any(token.startswith(prefix) and token != prefix for prefix in attached_prefixes):
            index += 1
            continue
        if token in flag_options:
            index += 1
            continue
        if token.startswith("-"):
            return False
        break
    if index >= len(parts):
        return True
    return command_is_known_readonly(parts[index:])
def function_body_is_readonly(body_tokens):
    current=[]
    commands=[]
    for token in body_tokens:
        if token in SEGMENT_SEPARATORS:
            if current:
                commands.append(current)
            current=[]
        else:
            current.append(token)
    if current:
        commands.append(current)
    if not commands:
        return False
    for raw_parts in commands:
        if any(token in {"(", ")", "{", "}"} for token in raw_parts):
            return False
        parts, _, prefix_allowed, wrapper_operands=unwrap_command_prefix(expand_variable_tokens(raw_parts, {}))
        if not parts or not prefix_allowed:
            return False
        if any(redirection_is_writing(parts, index) for index in range(1, len(parts))):
            return False
        if not xargs_command_is_known_readonly(parts):
            return False
    return True
def parse_function_definitions(tokens):
    definitions={}
    spans=[]
    records=[]
    index=0
    while index < len(tokens):
        name=None
        open_index=None
        if (
            index + 3 < len(tokens)
            and re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", tokens[index])
            and tokens[index + 1] == "("
            and tokens[index + 2] == ")"
            and tokens[index + 3] == "{"
        ):
            name=tokens[index]
            open_index=index + 3
        elif (
            index + 2 < len(tokens)
            and tokens[index] == "function"
            and re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", tokens[index + 1])
            and tokens[index + 2] == "{"
        ):
            name=tokens[index + 1]
            open_index=index + 2
        if name is None:
            index += 1
            continue
        depth=0
        close_index=None
        for cursor in range(open_index, len(tokens)):
            if tokens[cursor] == "{":
                depth += 1
            elif tokens[cursor] == "}":
                depth -= 1
                if depth == 0:
                    close_index=cursor
                    break
        if close_index is None:
            definitions[name]=False
            spans.append((index, len(tokens)))
            records.append((name, index, len(tokens), False, tokens[open_index + 1:]))
            break
        body_tokens=tokens[open_index + 1:close_index]
        body_readonly=function_body_is_readonly(body_tokens)
        definitions[name]=body_readonly
        spans.append((index, close_index + 1))
        records.append((name, index, close_index + 1, body_readonly, body_tokens))
        index=close_index + 1
    return definitions, spans, records
def shell_join_tokens(tokens):
    return " ".join(token if token in SHELL_OPERATOR_TOKENS else shlex.quote(token) for token in tokens)
def function_body_commands(body_tokens):
    current=[]
    commands=[]
    for token in body_tokens:
        if token in SEGMENT_SEPARATORS:
            if current:
                commands.append(current)
            current=[]
        else:
            current.append(token)
    if current:
        commands.append(current)
    return commands
def function_body_touches_root(records, base, substitution_records=()):
    names={name for name, _, _, _, _ in records}
    details=[]
    for name, start, _, _, body_tokens in records:
        body_text=" ".join(body_tokens)
        owned_markers={marker for marker, _ in substitution_records if marker in body_text}
        owned_bodies=[body for marker, body in substitution_records if marker in owned_markers]
        direct=any(nested_command_targets_root(body, base, set()) for body in owned_bodies)
        for raw_parts in function_body_commands(body_tokens):
            _, leading_assignments, _, _=unwrap_command_prefix(expand_variable_tokens(raw_parts, {}))
            if any(
                variable_name.startswith("GIT_")
                and VARIABLE_REF_RE.search(expand_home_var(variable_value))
                for variable_name, variable_value in leading_assignments.items()
            ):
                direct=True
        direct = direct or nested_command_targets_root(shell_join_tokens(body_tokens), base, set())
        calls=set()
        for raw_parts in function_body_commands(body_tokens):
            parts, _, _, _=unwrap_command_prefix(expand_variable_tokens(raw_parts, {}))
            if parts and parts[0] in names:
                calls.add(parts[0])
        details.append((name, start, direct, calls))
    statuses={(name, start): direct for name, start, direct, _ in details}
    changed=True
    while changed:
        changed=False
        for name, start, direct, calls in details:
            touches=direct or any(
                statuses.get((candidate_name, candidate_start), False)
                for called_name in calls
                for candidate_name, candidate_start, _, _ in details
                if candidate_name == called_name
            )
            if touches and not statuses[(name, start)]:
                statuses[(name, start)]=True
                changed=True
    return statuses
def body_targets_root(value, base):
    # The configured realpath spelling appearing anywhere in the raw text is
    # checked first: a whitespace-splitting tokenizer below can still cut a
    # quoted path apart at an internal space before isolating it (a product
    # root whose own name has a space in it), so this exact-string test
    # denies that shape even though the token split missed it. It is kept
    # alongside the token split below, not instead of it, since a symlinked
    # spelling, ~/product, a relative product/x beside the root, and
    # ../product/x from a sibling directory all resolve into a product root
    # without that exact string ever appearing.
    if mentions_root(value):
        return True
    # Splitting the body into path-shaped tokens and resolving each one
    # against cwd the way redirects_into_root already does for a redirect
    # target catches every spelling the substring test above cannot. A
    # quote-aware split (shlex, posix rules) keeps a single- or double-quoted
    # span with an internal space as one token instead of breaking it at
    # that space; the plain whitespace/punctuation split is a fallback for
    # text shlex rejects as unbalanced.
    try:
        tokens=shlex.split(value, posix=True)
    except Exception:
        tokens=[token for token in PATH_TOKEN_SPLIT_RE.split(value) if token]
    # env -S and similar wrappers keep an entire nested command in one shell
    # token. Recover absolute and HOME-relative path spans from that opaque
    # text as well, including roots whose names contain spaces.
    tokens.extend(re.findall(r"(?:/|~|\$HOME)[^`;&|<>\"=" + SQ + r"]+", value))
    for token in tokens:
        # A bare relative spelling (product/x, no dot prefix) carries no
        # path-opener prefix at all; the slash inside it is what marks it
        # as path-shaped. A token with neither an opener nor a slash (today,
        # date) is left alone so a harmless word is never resolved and
        # compared against a root.
        looks_path_shaped = token.startswith(("/", "~", "./", "../", "$HOME")) or "/" in token
        if looks_path_shaped and under(resolve(base, expand_home_var(token))):
            return True
    return False
FD_SENTINEL_RE=re.compile("^" + CD_FD_SENTINEL_OPEN + r"(\d+)" + CD_FD_SENTINEL_CLOSE + "$")
def mark_unquoted_newlines(text):
    # An unquoted, unescaped newline ends a command, so it becomes " ; " (the
    # spaces keep it from fusing with a neighbouring && or |). A backslash
    # newline outside single quotes is a line continuation that bash removes,
    # so it is dropped. A newline inside quotes stays part of its word.
    out=[]
    in_single=False
    in_double=False
    operator_tail=""
    i=0
    n=len(text)
    while i < n:
        ch=text[i]
        if ch == "\\" and not in_single:
            if i + 1 < n and text[i + 1] == "\n":
                i += 2
                continue
            out.append(text[i:i + 2])
            operator_tail=""
            i += 2
            continue
        if ch == SQ and not in_double:
            in_single=not in_single
        elif ch == chr(34) and not in_single:
            in_double=not in_double
        elif ch == "\n" and not in_single and not in_double:
            if operator_tail.endswith(("&&", "|")):
                out.append(" ")
            else:
                out.append(" ; ")
            i += 1
            continue
        if ch == "&" and not in_single and not in_double and out and out[-1] == "|":
            ch=" "
        elif ch in "|&" and not in_single and not in_double:
            operator_tail=(operator_tail + ch)[-2:]
        elif ch not in " \t":
            operator_tail=""
        out.append(ch)
        i += 1
    return "".join(out)
def has_ansi_c_quote_opener(text):
    # bash reads a dollar sign right before a single quote as the start of
    # ANSI-C quoting: a backslash-quote there is an escaped quote and does
    # not end the string. unquoted_mask,
    # mark_unquoted_newlines and shlex all read the same text as plain single
    # quoting, so from that point their quote state no longer matches bash.
    # The guard does not model ANSI-C quoting; an unescaped $ right before a
    # quote, outside single quotes, double quotes, and comments, denies the
    # command as unparseable. Quote state limits the match to an unquoted
    # occurrence of the pair, because the same pair also closes many
    # ordinary single-quoted patterns such as a regex ending in $. Inside
    # double quotes bash reads both characters literally. A comment starts at an
    # unquoted, unescaped # at the start of a word, the bash rule, so an
    # apostrophe inside a comment cannot open a span that hides a later
    # opener. A backslash newline outside single quotes and comments is a
    # line continuation that bash removes before reading quotes, the rule
    # mark_unquoted_newlines applies, so it is skipped here without touching
    # prev and a $ split from its quote by one still forms an opener.
    in_single=False
    in_double=False
    in_comment=False
    escaped=False
    prev=""
    prev_escaped=False
    for ch in text:
        if in_comment:
            if ch == "\n":
                in_comment=False
            prev=ch
            prev_escaped=False
            continue
        if in_single:
            if ch == SQ:
                in_single=False
            prev=ch
            prev_escaped=False
            continue
        was_escaped=escaped
        if escaped:
            escaped=False
            if ch == "\n":
                prev=before_backslash
                prev_escaped=before_backslash_escaped
                continue
        elif ch == "\\":
            escaped=True
            before_backslash=prev
            before_backslash_escaped=prev_escaped
        elif ch == SQ:
            if in_double:
                pass
            elif prev == "$" and not prev_escaped:
                return True
            else:
                in_single=True
        elif ch == chr(34):
            in_double=not in_double
        elif ch == "#" and not in_double and prev in ("", " ", "\t", "\n", ";", "&", "|", "(", ")", "<", ">") and not prev_escaped:
            in_comment=True
        prev=ch
        prev_escaped=was_escaped
    return False
def mark_attached_cd_fds(text):
    # shlex always splits a digit from an adjacent punctuation character, so
    # "2>" and "2 >" produce the identical two-token pair (a digit token,
    # then an operator token); marking a source-adjacent digit run with a
    # sentinel before lexing is the only way to tell the two apart
    # afterward, since a spaced digit keeps its own plain token and still
    # counts as a cd operand. A digit run only qualifies as a candidate fd
    # when it starts at a real word boundary (start of text, unquoted
    # whitespace, or one of ; & | (); a digit stuck to the end of a word
    # (/product2>, file2>out) is part of that word text, never a fd.
    mask, _, _=unquoted_mask(text)
    out=[]
    i=0
    n=len(text)
    while i < n:
        at_word_start = i == 0 or (mask[i - 1] and (text[i - 1].isspace() or text[i - 1] in ";&|("))
        if mask[i] and text[i].isdigit() and at_word_start:
            j=i
            while j < n and mask[j] and text[j].isdigit():
                j += 1
            if j < n and mask[j] and text[j] in "><":
                out.append(CD_FD_SENTINEL_OPEN + text[i:j] + CD_FD_SENTINEL_CLOSE)
            else:
                out.append(text[i:j])
            i=j
            continue
        out.append(text[i])
        i += 1
    return "".join(out)
CD_OUTPUT_REDIRECTION_OPERATORS={">",">>","2>","2>>","&>",">&",">|"}
CD_INPUT_REDIRECTION_OPERATORS={"<","<&","<<<"}
CD_REDIRECTION_TARGET_EXPANSION_RE=re.compile(r"[$`*?\[]|~(?!/)")
def strip_cd_redirections(parts):
    # A cd segment operand count must ignore its own redirection. A sentinel
    # from mark_attached_cd_fds, not a bare digit, is what identifies a
    # dropped file descriptor, so a digit that was spaced away from its
    # operator in the source text keeps its own token and still counts as a
    # cd operand. Output operators keep their target for the write check
    # that follows; input operators keep their target too, now, instead of
    # discarding it: bash still expands an input target before opening the
    # file, so the expansion refusal that follows has to see it even though
    # a read cannot write into a product root on its own. Either kind is
    # reported back via had_redirection: Bash resolves a cd segment own
    # redirection before running the builtin, and aborts the cd without
    # moving if that redirection target cannot be opened, so a segment
    # carrying one is never a safe basis for advancing the simulated cwd.
    operands=[parts[0]]
    output_targets=[]
    input_targets=[]
    had_redirection=False
    index=1
    while index < len(parts):
        token=parts[index]
        if FD_SENTINEL_RE.match(token) and index + 1 < len(parts) and (
            parts[index + 1] in CD_OUTPUT_REDIRECTION_OPERATORS
            or parts[index + 1] in CD_INPUT_REDIRECTION_OPERATORS
        ):
            index += 1
            continue
        if token in CD_OUTPUT_REDIRECTION_OPERATORS:
            if index + 1 < len(parts):
                output_targets.append(parts[index + 1])
                had_redirection=True
                index += 2
            else:
                operands.append(token)
                index += 1
            continue
        if token in CD_INPUT_REDIRECTION_OPERATORS:
            if index + 1 < len(parts):
                input_targets.append(parts[index + 1])
                had_redirection=True
                index += 2
            else:
                operands.append(token)
                index += 1
            continue
        operands.append(token)
        index += 1
    return operands, output_targets, input_targets, had_redirection
def collect_non_option_operands(parts, start, options_with_values):
    values=set(options_with_values)
    index=start
    out=[]
    while index < len(parts):
        token=parts[index]
        if token == "--":
            out.extend(parts[index + 1 :])
            break
        if token in values:
            index += 2
            continue
        if any(option.startswith("--") and token.startswith(option + "=") for option in values):
            index += 1
            continue
        if token.startswith("-") and token != "-":
            index += 1
            continue
        out.append(token)
        index += 1
    return out
def collect_sed_program_operands(parts):
    # sed file operands are paths, not programs. Parse the options with their
    # argument arity so every expression is inspected while input files stay
    # outside the program scan. Unknown options are marked unparseable by the
    # caller rather than guessed as either a program or a path.
    expressions=[]
    positional=[]
    saw_expression=False
    unknown_option=False
    index=1
    while index < len(parts):
        token=parts[index]
        if token == "--":
            positional.extend(parts[index + 1 :])
            break
        if token in {"-e", "--expression"}:
            saw_expression=True
            if index + 1 < len(parts):
                expressions.append(parts[index + 1])
                index += 2
            else:
                index += 1
            continue
        if token.startswith("--expression="):
            saw_expression=True
            expressions.append(token.split("=", 1)[1])
            index += 1
            continue
        if token in {"--file", "-f", "--line-length", "-l"}:
            if index + 1 >= len(parts):
                unknown_option=True
                index += 1
            else:
                index += 2
            continue
        if token.startswith("--file=") or token.startswith("--line-length="):
            index += 1
            continue
        if token.startswith("-") and token != "-":
            short=token[1:]
            short_index=0
            option_consumed=False
            while short_index < len(short):
                flag=short[short_index]
                if flag == "e":
                    saw_expression=True
                    expression=short[short_index + 1 :]
                    if expression:
                        expressions.append(expression)
                    elif index + 1 < len(parts):
                        expressions.append(parts[index + 1])
                        index += 1
                    else:
                        unknown_option=True
                    option_consumed=True
                    break
                if flag == "f":
                    if short_index + 1 == len(short) and index + 1 >= len(parts):
                        unknown_option=True
                    option_consumed=True
                    break
                if flag == "l":
                    if short_index + 1 == len(short):
                        if index + 1 >= len(parts):
                            unknown_option=True
                        else:
                            index += 1
                    option_consumed=True
                    break
                if flag not in "nrsEibzud":
                    unknown_option=True
                    option_consumed=True
                    break
                short_index += 1
            index += 1
            continue
        positional.append(token)
        index += 1
    if unknown_option:
        return ["__UNPARSEABLE_SED_OPTION__"]
    return expressions if saw_expression else positional[:1]
def has_install_directory_mode(option_tokens):
    install_value_short={"g", "m", "o", "S", "t"}
    install_flag_short={"d"}
    index=0
    while index < len(option_tokens):
        token=option_tokens[index]
        if token == "--":
            break
        if token == "--directory":
            return True
        if token.startswith("--"):
            index += 1
            continue
        if token.startswith("-") and token != "-":
            short=token[1:]
            pos=0
            while pos < len(short):
                flag=short[pos]
                if flag in install_flag_short:
                    return True
                if flag in install_value_short:
                    if pos + 1 < len(short):
                        break
                    index += 1
                    break
                pos += 1
        index += 1
    return False
def nested_expansion_spans(text):
    # Return only outermost executable expansion spans. The caller analyses
    # each returned body recursively, so returning every descendant here would
    # inspect inner bodies more than once and make deep nesting exponential.
    # $() and backticks remain active inside double quotes; process
    # substitutions do not, matching bash expansion rules.
    def opener_at(index, in_single, in_double):
        if in_single:
            return None
        if text.startswith("$(", index):
            return "$(", 2
        if text[index] == "`":
            return "`", 1
        if not in_double and index + 1 < len(text) and text[index] in "<>" and text[index + 1] == "(":
            return text[index] + "(", 2
        return None

    def parse(start, opener, body_start):
        index=body_start
        in_single=False
        in_double=False
        while index < len(text):
            char=text[index]
            if char == "\\" and not in_single:
                index += 2
                continue
            if in_single:
                if char == SQ:
                    in_single=False
                index += 1
                continue
            if char == SQ and not in_double:
                in_single=True
                index += 1
                continue
            if char == chr(34):
                in_double=not in_double
                index += 1
                continue
            if opener == "`" and char == "`":
                return index
            nested=opener_at(index, in_single, in_double)
            if nested is not None:
                nested_end=parse(index, nested[0], index + nested[1])
                if nested_end < 0:
                    return -1
                index=nested_end + 1
                continue
            if nested is None and char == "(" and index + 1 < len(text) and text[index + 1] == ")":
                index += 2
                continue
            if opener != "`" and char == ")" and not in_double:
                return index
            index += 1
        return -1

    spans=[]
    index=0
    in_single=False
    in_double=False
    while index < len(text):
        char=text[index]
        if char == "\\" and not in_single:
            index += 2
            continue
        if in_single:
            if char == SQ:
                in_single=False
            index += 1
            continue
        if char == SQ and not in_double:
            in_single=True
            index += 1
            continue
        if char == chr(34):
            in_double=not in_double
            index += 1
            continue
        opener=opener_at(index, in_single, in_double)
        if opener is not None:
            end=parse(index, opener[0], index + opener[1])
            if end < 0:
                return None
            spans.append((index, end + 1, text[index + opener[1]:end]))
            index=end + 1
            continue
        index += 1
    return spans
def command_substitution_bodies(text):
    # Keep this compatibility wrapper for the nested analyser. Each body is
    # top-level within this text; recursion in nested_command_targets_root then
    # reaches every descendant exactly once.
    spans=nested_expansion_spans(text)
    return None if spans is None else [body for _, _, body in spans]
def refused_name_at_command_position(tokens, names):
    for index, token in enumerate(tokens):
        if index and tokens[index - 1] not in COMMAND_POSITION_PRECEDERS:
            continue
        name=os.path.basename(token).lower()
        if name in names:
            return name
    return None
def shell_launcher_command_body(name, parts):
    # A shell launcher's -c argument, including a combined short-flag cluster
    # that bundles c with other flags (-lc, -ec, -xc), is executable shell code.
    if name not in SHELL_INTERPRETER_NAMES:
        return None
    for index, token in enumerate(parts[1:], 1):
        if not token.startswith("-") or token.startswith("--"):
            break
        if "c" in token[1:]:
            return parts[index + 1] if index + 1 < len(parts) else ""
    return None
def refused_process_kill_in_tokens(tokens):
    # Check command positions after the shell separators, then unwrap the
    # supported command prefixes so sudo/env/command/exec/xargs are covered.
    refused=refused_name_at_command_position(tokens, PROCESS_KILL_REFUSED)
    if refused:
        return refused
    commands=[]
    current=[]
    for token in tokens:
        if token in SEGMENT_SEPARATORS:
            if current:
                commands.append(current)
            current=[]
        else:
            current.append(token)
    if current:
        commands.append(current)
    for raw_parts in commands:
        if not raw_parts:
            continue
        ungrouped=strip_group_tokens(raw_parts)
        if ungrouped and ungrouped[0] == "!":
            ungrouped=ungrouped[1:]
        expanded=expand_variable_tokens(ungrouped, {})
        if expanded and os.path.basename(expanded[0]).lower() == "xargs":
            for token in expanded[1:]:
                candidate=os.path.basename(token).lower()
                if candidate in PROCESS_KILL_REFUSED:
                    return candidate
        parts, _, _, _=unwrap_command_prefix(expanded)
        name=os.path.basename(parts[0]).lower() if parts else ""
        if name in PROCESS_KILL_REFUSED:
            return name
        if name == "xargs":
            for token in expanded[1:]:
                candidate=os.path.basename(token).lower()
                if candidate in PROCESS_KILL_REFUSED:
                    return candidate
        if name == "eval" and len(parts) > 1:
            try:
                eval_tokens=shlex.split(" ".join(parts[1:]))
            except ValueError:
                eval_tokens=[]
            nested=refused_process_kill_in_tokens(eval_tokens)
            if nested:
                return nested
        launcher_body=shell_launcher_command_body(name, parts)
        if launcher_body:
            try:
                launcher_tokens=shlex.split(launcher_body)
            except ValueError:
                launcher_tokens=[]
            nested=refused_process_kill_in_tokens(launcher_tokens)
            if nested:
                return nested
    return None
def nested_body_refuses_process_kill(text):
    nested_bodies=command_substitution_bodies(strip_unquoted_comments(text))
    if nested_bodies is None:
        return None
    for body in nested_bodies:
        nested= nested_body_refuses_process_kill(body)
        if nested:
            return nested
    try:
        lexing_command=mark_attached_cd_fds(mark_unquoted_newlines(strip_unquoted_comments(text)))
        lexer=shlex.shlex(lexing_command, posix=True, punctuation_chars=SHELL_PUNCTUATION_CHARS)
        lexer.commenters=""
        nested_tokens=join_home_expansion_tokens(list(lexer))
    except Exception:
        return None
    return refused_process_kill_in_tokens(nested_tokens)
def interpreter_body_targets_root(parts, base, unknown_variables, inspect_nested=True):
    # Interpreter -c bodies are opaque to the shell lexer. Reuse the nested
    # command policy for the body so direct writes, nested expansions, and a
    # cwd-changing command cannot pass only because the body was an argument.
    name=os.path.basename(parts[0]) if parts else ""
    if name not in INTERPRETER_NAMES or "-c" not in parts[1:]:
        return False
    body_index=parts.index("-c") + 1
    if body_index >= len(parts):
        return False
    body=parts[body_index]
    return (
        contains_cd_token(body)
        or body_targets_root(body, base)
        or redirects_into_root(body, base)
        or (inspect_nested and name in SHELL_INTERPRETER_NAMES and nested_command_targets_root(body, base, unknown_variables))
    )
def mask_command_substitutions(text):
    # Replace each outermost executable expansion with a unique marker before
    # shell lexing so its body remains attached to the source segment that
    # contains it. Comments have already been removed, so the common scanner
    # only has to track shell quoting.
    spans=nested_expansion_spans(text)
    if spans is None:
        return None
    masked=[]
    bodies=[]
    cursor=0
    for start, end, body in spans:
        masked.append(text[cursor:start])
        marker=f"{SUBSTITUTION_MARKER}{len(bodies)}"
        bodies.append((marker, body))
        masked.append(marker)
        cursor=end
    masked.append(text[cursor:])
    return "".join(masked), bodies
def nested_command_targets_root(text, base, unknown_variables):
    # Command substitutions are parsed as commands, but option values carrying
    # prose are not. This deliberately reports only a product-root touch; the
    # outer loop applies the mode-specific policy to the enclosing segment.
    nested_bodies=command_substitution_bodies(strip_unquoted_comments(text))
    if nested_bodies is None:
        return True
    if any(nested_command_targets_root(body, base, unknown_variables) for body in nested_bodies):
        return True
    try:
        lexing_command=mark_attached_cd_fds(mark_unquoted_newlines(strip_unquoted_comments(text)))
        lexer=shlex.shlex(lexing_command, posix=True, punctuation_chars=SHELL_PUNCTUATION_CHARS)
        lexer.commenters=""
        nested_tokens=join_home_expansion_tokens(list(lexer))
    except Exception:
        return True
    nested_function_definitions, nested_function_spans, nested_function_records=parse_function_definitions(nested_tokens)
    if nested_function_spans:
        nested_definition_indices={index for start, end in nested_function_spans for index in range(start, end)}
        nested_function_touches_root=function_body_touches_root(nested_function_records, base)
        if any(nested_function_touches_root.values()):
            return True
        nested_function_positions=[
            (name, sum(index not in nested_definition_indices for index in range(start)), body_readonly)
            for name, start, _, body_readonly, _ in nested_function_records
        ]
        nested_tokens=[token for index, token in enumerate(nested_tokens) if index not in nested_definition_indices]
    else:
        nested_function_positions=[]
    nested_segments=[]
    current=[]
    current_start=None
    segment_boundary=None
    for token_index, token in enumerate(nested_tokens):
        if token in SEGMENT_SEPARATORS:
            if current:
                nested_segments.append((current, segment_boundary, current_start))
            current=[]
            current_start=None
            segment_boundary=token
        else:
            if not current:
                current_start=token_index
            current.append(token)
    if current:
        nested_segments.append((current, segment_boundary, current_start))
    write_args=WRITE_ARGUMENT_FLAGS | {"-i"}
    nested_cwd=base
    previous_nested_segment_touches=False
    for raw_parts, segment_boundary, segment_start in nested_segments:
        expanded_raw_parts=expand_variable_tokens(raw_parts, {})
        parts, leading_assignments, prefix_allowed, wrapper_operands=unwrap_command_prefix(expanded_raw_parts)
        if not parts:
            continue
        name=os.path.basename(parts[0])
        function_body_readonly=None
        for function_name, definition_position, body_readonly in reversed(nested_function_positions):
            if function_name == name and definition_position < segment_start:
                function_body_readonly=body_readonly
                break
        function_write_call = function_body_readonly is False
        xargs_invocation = invokes_xargs(raw_parts, parts)
        xargs_pipeline_input = segment_boundary == "|" and previous_nested_segment_touches and xargs_invocation
        xargs_command_readonly = xargs_command_is_known_readonly(parts)
        if interpreter_body_targets_root(parts, nested_cwd, unknown_variables, inspect_nested=False):
            return True
        if name == "cd":
            cd_args=[token for token in parts[1:] if token != "--"]
            if (
                len(cd_args) != 1
                or has_unknown_variable(cd_args[0], unknown_variables)
                or "$(" in cd_args[0]
                or "`" in cd_args[0]
            ):
                return True
            if body_targets_root(cd_args[0], nested_cwd):
                return True
            next_cwd=resolve(nested_cwd, cd_args[0])
            # A failed cd leaves the shell in the original directory, so do
            # not move the simulated cwd to a non-directory. Failing closed
            # also covers a path whose existence cannot be established here.
            if not os.path.isdir(next_cwd):
                return True
            nested_cwd=next_cwd
            continue
        if not prefix_allowed:
            for value in leading_assignments.values():
                if "$(" not in value and "`" not in value and body_targets_root(value, nested_cwd):
                    return True
        data_indices=data_argument_indices(name, parts)
        path_values=[]
        for wrapper_index, wrapper_token in enumerate(wrapper_operands):
            if wrapper_token == "--output" and wrapper_index + 1 < len(wrapper_operands):
                path_values.append(wrapper_operands[wrapper_index + 1])
            elif wrapper_token.startswith("--output="):
                path_values.append(wrapper_token.split("=", 1)[1])
            elif not wrapper_token.startswith("-") and path_like(wrapper_token):
                path_values.append(wrapper_token)
        for index, token in enumerate(parts[1:], 1):
            if index > 0 and parts[index - 1] in WRITE_REDIRECTION_OPERATORS and not redirection_is_writing(parts, index - 1):
                continue
            if token in WRITE_REDIRECTION_OPERATORS and index + 1 < len(parts) and redirection_is_writing(parts, index):
                path_values.append(parts[index + 1])
            elif token == "--output" and index + 1 < len(parts):
                path_values.append(parts[index + 1])
            elif token.startswith("--output="):
                path_values.append(token.split("=", 1)[1])
            elif index not in data_indices and path_like(token) and name not in PLAIN_PATH_TARGET_EXEMPT:
                path_values.append(token)
        if name == "git":
            git_target=nested_cwd
            work_tree=None
            git_dir=None
            index=1
            while index < len(parts):
                token=parts[index]
                if token == "-C" and index + 1 < len(parts):
                    path_values.append(parts[index + 1])
                    git_target=resolve(git_target, parts[index + 1])
                    index += 2
                    continue
                if token.startswith("-C") and token != "-C":
                    path_values.append(token[2:])
                    git_target=resolve(git_target, token[2:])
                    index += 1
                    continue
                if token in ("--work-tree", "--git-dir") and index + 1 < len(parts):
                    path_values.append(parts[index + 1])
                    value=resolve(git_target, parts[index + 1])
                    if token == "--work-tree": work_tree=value
                    else: git_dir=value
                    index += 2
                    continue
                if token.startswith("--work-tree="):
                    value=token.split("=", 1)[1]
                    path_values.append(value)
                    work_tree=resolve(git_target, value)
                elif token.startswith("--git-dir="):
                    value=token.split("=", 1)[1]
                    path_values.append(value)
                    git_dir=resolve(git_target, value)
                index += 1
            # A function-body command must resolve GIT_* prefixes the same way
            # as the top-level classifier, including GIT_DIR, GIT_WORK_TREE,
            # and path-bearing index/object/config variables.
            for variable_name, variable_value in leading_assignments.items():
                if not variable_name.startswith("GIT_"):
                    continue
                expanded_value=expand_home_var(variable_value)
                if VARIABLE_REF_RE.search(expanded_value) or has_unknown_variable(expanded_value, unknown_variables):
                    return True
                resolved_value=resolve(git_target, expanded_value)
                if variable_name == "GIT_DIR":
                    if git_dir is None:
                        git_dir=resolved_value
                elif variable_name == "GIT_WORK_TREE":
                    if work_tree is None:
                        work_tree=resolved_value
                elif path_like(variable_value) or under(resolved_value):
                    path_values.append(resolved_value)
            if work_tree is not None:
                path_values.append(work_tree)
            if git_dir is not None:
                path_values.append(git_dir)
        if name in WRITE_COMMANDS or any(token in write_args for token in parts[1:]):
            for index, token in enumerate(parts[1:], 1):
                if index not in data_indices and not token.startswith("-") and token not in {";"}:
                    path_values.append(token)
        git_sub=""
        git_sub_index=-1
        if name == "git":
            git_index=1
            while git_index < len(parts):
                token=parts[git_index]
                if token in {"-C", "--work-tree", "--git-dir"}:
                    git_index += 2
                    continue
                if token.startswith(("-C", "--work-tree=", "--git-dir=")) or token.startswith("-"):
                    git_index += 1
                    continue
                git_sub=token
                git_sub_index=git_index
                break
        git_nested_readonly=name == "git" and git_sub in LEGACY_GIT_READONLY_SUBCOMMANDS
        if name == "git" and git_sub_index >= 0:
            git_sub_args=parts[git_sub_index + 1 :]
            if git_sub == "branch":
                branch_args=[token for token in git_sub_args if token != "--"]
                git_nested_readonly=branch_args == ["--show-current"]
            elif git_sub == "remote":
                remote_action=""
                remote_index=0
                while remote_index < len(git_sub_args):
                    token=git_sub_args[remote_index]
                    if token in {"-v", "--verbose"}:
                        remote_index += 1
                        continue
                    if token.startswith("-"):
                        remote_index += 2
                        continue
                    remote_action=token
                    break
                git_nested_readonly=remote_action in {"", "show"}
            elif git_sub == "worktree":
                worktree_action=""
                for token in git_sub_args:
                    if not token.startswith("-"):
                        worktree_action=token
                        break
                git_nested_readonly=worktree_action == "list"
            elif git_sub == "tag":
                tag_tokens=git_sub_args
                tag_listing=any(token in {"-l","--list"} or token.startswith("-n") for token in tag_tokens)
                tag_index=0
                tag_glue=False
                git_nested_readonly=True
                while tag_index < len(tag_tokens):
                    token=tag_tokens[tag_index]
                    if token == ":" and tag_glue and tag_index + 1 < len(tag_tokens):
                        tag_index += 2
                        continue
                    tag_glue=False
                    if token in TAG_LISTING_FLAGS or token.startswith(TAG_OPTION_PREFIXES) or (token.startswith("-n") and token[2:].isdigit()):
                        tag_glue=token.startswith(("--sort=","--format="))
                        tag_index += 1
                        continue
                    if token in TAG_VALUE_OPTIONS and tag_index + 1 < len(tag_tokens):
                        tag_index += 2
                        continue
                    if tag_listing and not token.startswith("-") and token != ":":
                        tag_index += 1
                        continue
                    git_nested_readonly=False
                    break
        if name == "git" and git_sub == "grep":
            # Git grep -O/--open-files-in-pager executes a pager on matched
            # files, so it is not a read-only nested command even though the
            # grep subcommand itself normally is.
            if any(
                (token.startswith("-") and not token.startswith("--") and "O" in token)
                or token.startswith("--open-files-in-pager")
                for token in parts[git_sub_index + 1:]
            ):
                git_nested_readonly=False
        nested_is_readonly=name in LEGACY_READONLY_COMMANDS or git_nested_readonly
        git_write = name == "git" and (
            any(token in GIT_WRITE_COMMANDS for token in parts[1:] if not token.startswith("-"))
            or (git_sub in {"branch","tag","update-ref","config","remote","stash","gc","worktree"} and not git_nested_readonly)
        )
        write_shape = (
            name in WRITE_COMMANDS
            or git_write
            or (name == "find" and find_has_write_action(parts))
            or function_write_call
            or any(
                wrapper_token == "--output" or wrapper_token.startswith("--output=")
                for wrapper_token in wrapper_operands
            )
            or any(token in write_args for token in parts[1:])
            or any(redirection_is_writing(parts, index) for index in range(1, len(parts)))
            or any(token == "--output" or token.startswith("--output=") for token in parts)
        )
        if xargs_pipeline_input and not xargs_command_readonly:
            write_shape=True
        unresolved_destination=any(SUBSTITUTION_MARKER in value for value in path_values)
        if unresolved_destination and write_shape:
            return True
        root_reference=any(
            has_unknown_variable(value, unknown_variables) or under(resolve(nested_cwd, value))
            for value in path_values
        )
        if xargs_pipeline_input and not xargs_command_readonly:
            root_reference=True
        if root_reference and (write_shape or not nested_is_readonly):
            return True
        if under(nested_cwd) and (
            write_shape
        ):
            return True
        nested_touches=under(nested_cwd) or root_reference
        if segment_boundary == "|":
            previous_nested_segment_touches = previous_nested_segment_touches or nested_touches
        else:
            previous_nested_segment_touches = nested_touches
    return False
class RemoteShellMismatch(Exception):
    pass
REMOTE_SHELL_PLAIN_WORD_RE=re.compile(r"(?:~/)?[A-Za-z0-9_.@:=/-]+\Z")
REMOTE_SHELL_PATTERN_VALUE_RE=re.compile(r"\S*\Z")
REMOTE_SHELL_EXPANSION_RE=re.compile(r"[$`]|" + SUBSTITUTION_MARKER)
REMOTE_SHELL_UNQUOTED_RE=re.compile(r"[A-Za-z0-9_.@:/,+%~=-]*\Z")
REMOTE_SHELL_ENTRY_NAME_RE=re.compile(r"(?!\.\.?\Z)[A-Za-z0-9_.@:=,+%-]+\Z")
QUOTED_CHAR="_"
# Remote-shell tools the grammar below does not parse; worker mode refuses them outright.
REMOTE_SHELL_REFUSED=("sftp", "ssh-copy-id")
# Words after which the next word is still in command position.
COMMAND_POSITION_WORDS=("{", "(", "!", "if", "then", "else", "elif", "do", "while", "until")
COMMAND_POSITION_PRECEDERS=(";", "&&", "||", "|", "&") + COMMAND_POSITION_WORDS
def refused_remote_shell(raw_parts, variables):
    start=0
    while start < len(raw_parts):
        if raw_parts[start] in COMMAND_POSITION_WORDS:
            start+=1
        elif raw_parts[start+1:start+3] == ["(", ")"]:
            start+=3  # a function header: name ( )
        elif raw_parts[start] == "function" and start + 1 < len(raw_parts):
            start+=2  # function name
        else:
            break
    command=unwrap_command_prefix(expand_variable_tokens(raw_parts[start:], variables))[0]
    name=os.path.basename(command[0]).lower() if command else ""
    return name if name in REMOTE_SHELL_REFUSED else None
REMOTE_SHELL_BOOLEAN_FLAGS={"ssh": "46aCfKkNnqsTtvxy", "scp": "346BCOpqrv", "rsync": "0468aAbcCdDEgHhIiklLmnoOpPqrStuvWxXyz"}
REMOTE_SHELL_VALUE_FLAGS={"ssh": "iFplo", "scp": "iFPlo", "rsync": "e"}
SSH_PLAIN_OPTION_KEYS={"batchmode", "compression", "connecttimeout", "connectionattempts", "identitiesonly", "loglevel", "port", "requesttty", "serveralivecountmax", "serveraliveinterval", "stricthostkeychecking", "tcpkeepalive", "user"}
SSH_CONFIG_DIR="/.ssh/"
SSH_COMMAND_SETTINGS={"proxycommand", "localcommand", "knownhostscommand"}
SSH_LOOKUP_SECONDS=2
HOST_LOOKUP_BUDGET=4.0
LOOKUP_DEADLINE=[]
SCP_SESSIONS=((("-s",), ("sftp",)), ((), ("scp", "-t", "--", "x")), ((), ("scp", "-f", "--", "x")))
RSYNC_SESSIONS=(((), ("rsync", "--server", "--sender", ".")), ((), ("rsync", "--server", ".")))
NEVER_THIS_MACHINE=tuple(ipaddress.ip_network(net) for net in ("0.0.0.0/8", "::/96", "64:ff9b::/96"))
RSYNC_FLAG_LONG_OPTIONS={"--archive", "--checksum", "--compress", "--delete", "--dry-run", "--human-readable", "--ignore-existing", "--itemize-changes", "--links", "--mkpath", "--no-group", "--no-owner", "--no-perms", "--omit-dir-times", "--partial", "--perms", "--progress", "--quiet", "--recursive", "--size-only", "--stats", "--times", "--update", "--verbose"}
RSYNC_PATTERN_LONG_OPTIONS={"--chmod", "--exclude", "--include"}
RSYNC_PLAIN_LONG_OPTIONS={"--bwlimit", "--timeout"}
REMOTE_SHELL_PRECEDING_COMMANDS={"cat", "cd", "echo", "ls", "mkdir", "pwd", "true"}
RESOLVER_LOOPBACK_NAMES={"localhost", "localhost.localdomain", "ip6-localhost", "ip6-loopback"}
HOME_TILDE="MOGUIHOMETILDE"
RemoteShellWrites=collections.namedtuple("RemoteShellWrites", "paths destination entry_names recursive links_kept")
def exports_function(name):
    return bool({"BASH_FUNC_" + name + "%%", "BASH_FUNC_" + name + "()"} & set(os.environ))
def cd_target_unfixed(words):
    return words[0] == "cd" and any(".." in word.split("/") or (word != "." and not word.startswith(("/", "./", "~", HOME_TILDE))) for word in words[1:])
def is_loopback_address(address):
    try:
        packed=socket.inet_aton(address)
    except OSError:
        try:
            return socket.inet_pton(socket.AF_INET6, address) in (bytes(15) + bytes([1]), bytes(16))
        except OSError:
            return False
    return packed[0] == 127 or packed == bytes(4)
@functools.lru_cache(maxsize=None)
def this_machine_names():
    host_name=socket.gethostname().lower().rstrip(".")
    short_name=host_name.partition(".")[0]
    names=RESOLVER_LOOPBACK_NAMES | {host_name, short_name, short_name + ".local"}
    try:
        with open(os.environ.get("MOGUI_PRODUCT_GUARD_HOSTS_FILE") or DEFAULT_HOSTS_FILE, encoding="utf-8", errors="replace") as hosts:
            for line in hosts:
                fields=line.partition("#")[0].split()
                if len(fields) > 1 and is_loopback_address(fields[0]):
                    names.update(name.lower().rstrip(".") for name in fields[1:])
    except OSError:
        pass
    return names
def mark_home_tildes(text):
    out=[]
    in_single=False
    in_double=False
    at_word_start=True
    i=0
    while i < len(text):
        ch=text[i]
        if ch == "\\" and not in_single:
            out.append(text[i:i + 2])
            i += 2
            at_word_start=False
            continue
        if ch == "~" and at_word_start and not in_single and not in_double and text.startswith("~/", i):
            out.append(HOME_TILDE)
            i += 1
            at_word_start=False
            continue
        if ch == SQ and not in_double:
            in_single=not in_single
        elif ch == chr(34) and not in_single:
            in_double=not in_double
        at_word_start=not in_single and not in_double and ch in " \t;&|()<>"
        out.append(ch)
        i += 1
    return "".join(out)
def blank_quoted_chars(text):
    out=[]
    quote=""
    escaped=False
    for ch in text:
        if escaped:
            out.append(QUOTED_CHAR)
            escaped=False
        elif quote and ch == quote:
            quote=""
            out.append(ch)
        elif ch == "\\" and quote != SQ:
            escaped=True
            out.append(QUOTED_CHAR if quote else ch)
        elif quote:
            out.append(QUOTED_CHAR)
        else:
            if ch in (SQ, chr(34)):
                quote=ch
            out.append(ch)
    return "".join(out)
def is_redirection_word(word):
    return bool(word) and set(word) <= set("<>&|") and bool(set(word) & set("<>"))
def shell_leaves_word_alone(word, shape):
    if REMOTE_SHELL_EXPANSION_RE.search(word):
        return False
    if is_redirection_word(shape):
        return True
    # A lone } outside command position is an ordinary operand.
    if word == shape == "}":
        return True
    return bool(REMOTE_SHELL_UNQUOTED_RE.match(shape)) and not shape.startswith(("=", "~")) and "==" not in shape and not ("~" in shape and "=" in shape)
def shell_reads_word_as_guard_does(word, shape):
    if is_redirection_word(word) != is_redirection_word(shape):
        return False
    if CD_FD_SENTINEL_OPEN in word and not (word == shape and REDIRECTION_FD_RE.match(word)):
        return False
    return shell_leaves_word_alone(word, shape)
def lex_whole_words(text):
    lexer=shlex.shlex(text, posix=True, punctuation_chars=SHELL_PUNCTUATION_CHARS)
    lexer.whitespace_split=True
    lexer.commenters=""
    return list(lexer)
GROUP_OPENERS=("{", "(")
GROUP_CLOSERS=("}", ")")
def brace_closes(words, shapes, index, start=0):
    # Bash reads } as a group closer only in command position: first in the
    # group, right after a ) that ends a command, or right after another
    # closing }. After any other word it is an ordinary operand.
    if index <= start:
        return True
    if shapes[index - 1].endswith(")"):
        return True
    return words[index - 1] == "}" and shapes[index - 1] == "}" and brace_closes(words, shapes, index - 1, start)
def strip_group_tokens(tokens):
    start=0
    while start < len(tokens) and tokens[start] in GROUP_OPENERS:
        start+=1
    end=len(tokens)
    while end > start and tokens[end - 1] in GROUP_CLOSERS:
        if tokens[end - 1] == "}" and not brace_closes(tokens, tokens, end - 1, start):
            break
        end-=1
    return tokens[start:end]
def is_group_closer_segment(segment, words_by_start):
    words=words_by_start.get(segment[4])
    return bool(words) and all(word in GROUP_CLOSERS for word in words)
def strip_group_pairs(pairs):
    # The whole-word lexer keeps unquoted parentheses attached to words.
    pairs=list(pairs)
    while pairs:
        word, shape=pairs[0]
        if word in GROUP_OPENERS and word == shape:
            pairs=pairs[1:]
        elif word.startswith("(") and shape.startswith("("):
            pairs[0]=(word[1:], shape[1:])
            if not word[1:]:
                pairs=pairs[1:]
        else:
            break
    while pairs:
        word, shape=pairs[-1]
        if word == "}" and shape == "}" and not brace_closes([w for w, _ in pairs], [sh for _, sh in pairs], len(pairs) - 1):
            break
        if word in GROUP_CLOSERS and word == shape:
            pairs=pairs[:-1]
        elif word.endswith(")") and shape.endswith(")"):
            pairs[-1]=(word[:-1], shape[:-1])
            if not word[:-1]:
                pairs=pairs[:-1]
        else:
            break
    return pairs
def whole_words_by_segment(text, token_segments):
    if HOME_TILDE in text or "\r" in text:
        return {}
    marked=mark_home_tildes(text)
    try:
        words=lex_whole_words(marked)
        shapes=lex_whole_words(blank_quoted_chars(marked))
    except ValueError:
        return {}
    if len(words) != len(shapes):
        return {}
    word_segments=[]
    current=[]
    for word, shape in zip(words, shapes):
        if shape in SEGMENT_SEPARATORS:
            if current:
                word_segments.append(current)
            current=[]
            continue
        current.append((word, shape))
    if current:
        word_segments.append(current)
    if len(word_segments) != len(token_segments):
        return {}
    result={}
    for segment, pairs in zip(token_segments, word_segments):
        tokens=segment[0]
        # Only unquoted closers are syntax; a quoted ")" can name a command.
        if all(word and all(char in GROUP_CLOSERS for char in word) for word, _ in pairs):
            if all(word == shape for word, shape in pairs) and "".join(tokens) == "".join(word for word, _ in pairs):
                result[segment[4]]=tokens
            continue
        ungrouped=strip_group_pairs(pairs)
        if ungrouped and ungrouped[0][0] in REMOTE_SHELL_VALUE_FLAGS and ungrouped != pairs:
            tokens=strip_group_tokens(tokens)
            pairs=ungrouped
        if "".join(tokens) == "".join(word for word, _ in pairs).replace(HOME_TILDE, "~") and all(shell_reads_word_as_guard_does(word, shape) for word, shape in pairs):
            result[segment[4]]=[word for word, _ in pairs]
    return result
def cd_moves_shell(token_segments, position):
    _, boundary, depth, after, _ = token_segments[position]
    if boundary not in (None, ";", "&") or depth or after == "|":
        return False
    for _, _, _, separator, _ in token_segments[position:]:
        if separator in (None, ";"):
            return True
        if separator in ("||", "&"):
            return False
    return True
def remote_shell_admitted_writes(text, token_segments):
    words_by_start=whole_words_by_segment(text, token_segments)
    admitted={}
    # A separator after a group closes belongs to the command inside it.
    terminators=[]
    for position, segment in enumerate(token_segments):
        separator=segment[3]
        for later in token_segments[position + 1:]:
            if separator not in (";", None) or not is_group_closer_segment(later, words_by_start):
                break
            separator=later[3]
        terminators.append(separator)
    for position, segment in enumerate(token_segments):
        if is_group_closer_segment(segment, words_by_start):
            continue
        words=words_by_start.get(segment[4])
        writes=words and words[0] in REMOTE_SHELL_VALUE_FLAGS and remote_shell_writes(words, words[0])
        ends_the_command=all(is_group_closer_segment(later, words_by_start) for later in token_segments[position + 1:])
        earlier_terminators=[terminators[index] for index, earlier in enumerate(token_segments[:position]) if not is_group_closer_segment(earlier, words_by_start)]
        if writes and not (writes.links_kept and (not ends_the_command or terminators[position] == "&" or any(separator not in (";", "&&") for separator in earlier_terminators))):
            admitted[segment[4]]=writes
        elif writes or not words or words[0] not in REMOTE_SHELL_PRECEDING_COMMANDS or exports_function(words[0]) or any(is_redirection_word(word) for word in words):
            break
        elif words[0] == "cd" and (cd_target_unfixed(words) or not cd_moves_shell(token_segments, position)):
            break
    return admitted
def is_this_machine(host):
    name=host.rpartition("@")[2].lower().rstrip(".")
    return name in this_machine_names() or name.endswith(".localhost") or is_loopback_address(name)
def addresses_of(host):
    try:
        return [(info[0], info[4]) for info in socket.getaddrinfo(host, 0, type=socket.SOCK_DGRAM)]
    except (OSError, UnicodeError):
        return []
def binds_here(family, address):
    try:
        ip=ipaddress.ip_address(address[0].partition("%")[0])
    except (ValueError, IndexError):
        return True
    if ip.version == 6 and ip.ipv4_mapped:
        ip=ip.ipv4_mapped
    if ip.is_loopback or ip.is_unspecified or ip.is_link_local or ip.is_multicast:
        return True
    if any(ip in network for network in NEVER_THIS_MACHINE):
        return True
    # A successful bind identifies a local interface address. EADDRNOTAVAIL
    # classifies it as remote; a public/NAT route back here can still pass.
    try:
        with socket.socket(socket.AF_INET6 if ip.version == 6 else socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.bind((str(ip), 0))
        return True
    except OSError as error:
        return error.errno != errno.EADDRNOTAVAIL
def lookup_time_left():
    if not LOOKUP_DEADLINE:
        LOOKUP_DEADLINE.append(time.monotonic() + HOST_LOOKUP_BUDGET)
    return max(0, min(SSH_LOOKUP_SECONDS, LOOKUP_DEADLINE[0] - time.monotonic()))
def resolves_to_this_machine(host):
    addresses=[]
    lookup=threading.Thread(target=lambda: addresses.extend(addresses_of(host)), daemon=True)
    lookup.start()
    lookup.join(lookup_time_left())
    found=list(addresses)
    return not found or any(binds_here(family, address) for family, address in found)
def run_ssh_config_query(command, timeout):
    if timeout <= 0:
        return None
    try:
        child=subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, start_new_session=True)
    except OSError:
        return None
    try:
        output, _=child.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        # Match exec can leave a child holding stdout open after ssh exits.
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except OSError:
            pass
        try:
            child.communicate(timeout=1)
        except subprocess.TimeoutExpired:
            pass
        return None
    return output if child.returncode == 0 else None
@functools.lru_cache(maxsize=None)
def ssh_settings(host, ssh_args, session):
    flags, command=session
    output=run_ssh_config_query(["ssh", "-G", *ssh_args, *flags, "--", host, *command], lookup_time_left())
    if output is None:
        return None
    pairs=(line.split(None, 1) for line in output.splitlines())
    settings={pair[0]: pair[1] for pair in pairs if len(pair) == 2}
    return settings if "hostname" in settings else None
def runs_local_command(host, ssh_args, session):
    settings=ssh_settings(host, ssh_args, session)
    return settings is None or any(settings.get(key, "none") != "none" for key in SSH_COMMAND_SETTINGS | {"proxyjump"})
def reaches_this_machine(host, ssh_args, session):
    if is_this_machine(host) or runs_local_command(host, ssh_args, session):
        return True
    hostname=ssh_settings(host, ssh_args, session)["hostname"]
    return is_this_machine(hostname) or resolves_to_this_machine(hostname)
def ssh_lookup_args(name, flag, value):
    if name == "scp" and flag == "l":
        return []
    return ["-" + ("p" if name == "scp" and flag == "P" else flag), value.replace(HOME_TILDE, os.path.expanduser("~"))]
def plain_word(word, colon=True):
    if not REMOTE_SHELL_PLAIN_WORD_RE.match(word) or (not colon and ":" in word):
        raise RemoteShellMismatch
    return word
def check_option_value(name, flag, value, ssh_args):
    if name == "rsync":
        ssh_words=value.split()
        if not ssh_words or ssh_words[0] != "ssh":
            raise RemoteShellMismatch
        index=1
        while index < len(ssh_words):
            if not ssh_words[index].startswith("-"):
                raise RemoteShellMismatch
            index=take_option(ssh_words, index, "ssh", ssh_args)
        return
    plain_word(value)
    if flag == "o" and value.partition("=")[0].lower() not in SSH_PLAIN_OPTION_KEYS:
        raise RemoteShellMismatch
    if flag in "iF":
        home=os.path.expanduser("~")
        spelled=value.replace(HOME_TILDE, home)
        if flag == "i" and spelled.startswith("~/"):
            spelled=home + spelled[1:]
        if not os.path.realpath(spelled).startswith(os.path.realpath(home + SSH_CONFIG_DIR) + "/"):
            raise RemoteShellMismatch
        if flag == "F" and not value.startswith((HOME_TILDE + SSH_CONFIG_DIR, home + SSH_CONFIG_DIR)):
            raise RemoteShellMismatch
def boolean_flags(word, name):
    flags=word[1:]
    for position, flag in enumerate(flags):
        if flag in REMOTE_SHELL_VALUE_FLAGS[name]:
            return flags[:position]
    return flags
def take_option(words, index, name, ssh_args):
    flags=plain_word(words[index])[1:]
    if not flags:
        raise RemoteShellMismatch
    for position, flag in enumerate(flags, 1):
        if flag in REMOTE_SHELL_BOOLEAN_FLAGS[name]:
            if name == "ssh" and flag in "Ns":
                ssh_args.append("-" + flag)
            continue
        if flag not in REMOTE_SHELL_VALUE_FLAGS[name]:
            raise RemoteShellMismatch
        value=flags[position:]
        if not value:
            index += 1
            if index >= len(words):
                raise RemoteShellMismatch
            value=words[index]
        check_option_value(name, flag, value, ssh_args)
        if name != "rsync":
            ssh_args += ssh_lookup_args(name, flag, value)
        break
    return index + 1
def take_rsync_long_option(words, index, ssh_args):
    option, has_value, value=words[index].partition("=")
    if option in RSYNC_FLAG_LONG_OPTIONS and not has_value:
        return index + 1
    if option not in RSYNC_PATTERN_LONG_OPTIONS | RSYNC_PLAIN_LONG_OPTIONS | {"--rsh"}:
        raise RemoteShellMismatch
    if not has_value:
        index += 1
        if index >= len(words):
            raise RemoteShellMismatch
        value=words[index]
    if option == "--rsh":
        check_option_value("rsync", "e", value, ssh_args)
    elif option in RSYNC_PATTERN_LONG_OPTIONS:
        if not value or not REMOTE_SHELL_PATTERN_VALUE_RE.match(value):
            raise RemoteShellMismatch
    else:
        plain_word(value)
    return index + 1
REDIRECTION_FD_RE=re.compile(CD_FD_SENTINEL_OPEN + r"\d" + CD_FD_SENTINEL_CLOSE + r"\Z")
def starts_redirection(words, index):
    if is_redirection_word(words[index]):
        return True
    return bool(REDIRECTION_FD_RE.match(words[index])) and index + 1 < len(words) and is_redirection_word(words[index + 1])
def take_redirections(words, index):
    targets=[]
    while index < len(words):
        if not starts_redirection(words, index):
            raise RemoteShellMismatch
        if not is_redirection_word(words[index]):
            index += 1
        operator=words[index]
        if index + 1 >= len(words):
            raise RemoteShellMismatch
        target=words[index + 1]
        if ">" in operator and not (operator == ">&" and (target.isdigit() or target == "-")):
            targets.append(plain_word(target, colon=False))
        index += 2
    return targets
def remote_path_of(word, hosts, name):
    host, colon, remote_path=word.partition(":")
    if not colon:
        if word != "}":
            plain_word(word)
        return None
    if remote_path.startswith("//"):
        if (name, host) != ("scp", "scp"):
            raise RemoteShellMismatch
        authority, _, remote_path=remote_path[2:].partition("/")
        user, at, authority=plain_word(authority).rpartition("@")
        if ":" in user or authority.startswith("[") or "%" in remote_path or "+" in remote_path:
            raise RemoteShellMismatch
        host=user + at + authority.partition(":")[0]
    if "/" in plain_word(host) or remote_path.startswith(":") or word.lower().startswith("rsync://") or not REMOTE_SHELL_PATTERN_VALUE_RE.match(remote_path):
        raise RemoteShellMismatch
    hosts.append(host)
    return remote_path
def entry_name(source_path):
    name=source_path.rstrip("/").rpartition("/")[2]
    if not REMOTE_SHELL_ENTRY_NAME_RE.match(name):
        raise RemoteShellMismatch
    return name
def names_user(lookup_args):
    return lookup_args[:1] == ["-l"] or lookup_args[:1] == ["-o"] and lookup_args[1].partition("=")[0].lower() == "user"
def remote_shell_writes(words, name):
    try:
        if words[0] != name or exports_function(name):
            raise RemoteShellMismatch
        local=[]
        remote_paths=[]
        operands=[]
        source_paths=[]
        redirections=[]
        ssh_args=[]
        remote_command=[]
        hosts=[]
        index=1
        options_done=False
        recursive=False
        links_kept=False
        transport_given=False
        while index < len(words):
            word=words[index]
            if starts_redirection(words, index):
                redirections=take_redirections(words, index)
                break
            if name == "ssh" and operands:
                if not options_done and word == "--":
                    options_done=True
                elif not options_done and word.startswith("-"):
                    given=len(ssh_args)
                    index=take_option(words, index, name, ssh_args)
                    if names_user(ssh_args[given:]):
                        raise RemoteShellMismatch
                    continue
                else:
                    options_done=True
                    remote_command.append(word)
                index += 1
                continue
            if not options_done and word == "--":
                options_done=True
            elif not options_done and name == "rsync" and word.startswith("--"):
                if word.partition("=")[0] == "--rsh":
                    if transport_given:
                        raise RemoteShellMismatch
                    transport_given=True
                links_kept |= word in ("--archive", "--links")
                index=take_rsync_long_option(words, index, ssh_args)
                continue
            elif not options_done and word.startswith("-"):
                if name == "scp" and operands:
                    raise RemoteShellMismatch
                if name == "rsync" and "e" in word[1:]:
                    if transport_given:
                        raise RemoteShellMismatch
                    transport_given=True
                recursive |= "r" in boolean_flags(plain_word(word), name)
                links_kept |= name == "rsync" and bool(set("al") & set(boolean_flags(plain_word(word), name)))
                index=take_option(words, index, name, ssh_args)
                continue
            elif name == "ssh":
                if "/" in plain_word(word) or ":" in word:
                    raise RemoteShellMismatch
                hosts.append(word)
                operands.append(word)
            else:
                operands.append(word)
                remote_path=remote_path_of(word, hosts, name)
                if remote_path is None:
                    local.append(word)
                else:
                    remote_paths.append(remote_path)
                source_paths.append(word if remote_path is None else remote_path)
            index += 1
        if not operands or (name == "rsync" and remote_paths and not transport_given):
            raise RemoteShellMismatch
        sessions=(((), tuple(remote_command)),) if name == "ssh" else SCP_SESSIONS if name == "scp" else RSYNC_SESSIONS
        if any(reaches_this_machine(host, tuple(ssh_args), session) for host in hosts for session in sessions):
            raise RemoteShellMismatch
        destination=operands[-1]
        local_destination=bool(local) and local[-1] == destination
        entry_names=[]
        if name == "scp" and local_destination:
            entry_names=[entry_name(source_path) for source_path in source_paths[:-1]]
        links_kept=(links_kept or name == "scp" and recursive and len(local) > 1) and local_destination
        if links_kept and (len(operands) != 2 or not all(REMOTE_SHELL_UNQUOTED_RE.match(remote_path) for remote_path in remote_paths)):
            raise RemoteShellMismatch
        return RemoteShellWrites((local[-1:] if local_destination else []) + redirections, destination, entry_names, recursive, links_kept)
    except RemoteShellMismatch:
        return None
heredoc_stripped_command, heredoc_forced_deny_name=strip_heredocs(command)
if heredoc_stripped_command is None:
    print("DENY\tunparseable\t" + (heredoc_forced_deny_name or "unparseable command"))
    raise SystemExit
if heredoc_forced_deny_name:
    print("DENY\t" + heredoc_forced_deny_name + "\topaque interpreter heredoc body may contain an unparsed write")
    raise SystemExit
if CD_FD_SENTINEL_OPEN in heredoc_stripped_command:
    # The sentinel mark_attached_cd_fds injects must be unique in the text it
    # marks; if the literal token already occurs in the source, a mark would
    # be indistinguishable from source text and the fd/operand split below
    # would be unreliable, so this is denied instead of guessed.
    print("DENY\tunparseable\tsentinel collision")
    raise SystemExit
if has_ansi_c_quote_opener(heredoc_stripped_command):
    # Checking the stripped text avoids scanning the raw command, where a
    # heredoc body is just data to bash: an opener inside it is not a real
    # quote, and an apostrophe there could otherwise open a single-quoted
    # span that hides a later opener on a real command line.
    print("DENY\tunparseable\tansi-c quote")
    raise SystemExit
if unquoted_mask(heredoc_stripped_command)[2]:
    print("DENY\tunparseable\ta # right after ; & | ( ) or a backslash-newline is a comment in some positions and shells and a word in others")
    raise SystemExit
try:
    # A newline ends a segment the same way ; does, but only an unquoted,
    # unescaped one: shlex strips quotes, so a quoted newline argument would
    # come out as the same "\n" token, and mark_unquoted_newlines turns each
    # real separator into ";" while quote state is still known.
    # The default shlex comment handling would otherwise swallow a trailing
    # comment newline together with the rest of the line, merging the next
    # physical line into the same segment, so the comment text is stripped
    # first and commenters is cleared so shlex cannot do that on its own. A
    # cd segment own attached file-descriptor digit is marked with a
    # sentinel before lexing for the same reason the newline is handled
    # here: shlex throws the source adjacency away, so it has to be
    # captured before lexing runs.
    command_without_comments=strip_unquoted_comments(heredoc_stripped_command)
    masked_command, substitution_records=mask_command_substitutions(command_without_comments)
    if masked_command is None:
        print("DENY\tunparseable\tcommand substitution")
        raise SystemExit
    lexing_command=mark_attached_cd_fds(mark_unquoted_newlines(masked_command))
    lexer=shlex.shlex(lexing_command, posix=True, punctuation_chars=SHELL_PUNCTUATION_CHARS)
    lexer.commenters=""
    tokens=join_home_expansion_tokens(list(lexer))
except Exception:
    print("DENY\tunparseable\tunparseable command")
    raise SystemExit
if WORKER_MODE:
    refused_kill_name=refused_process_kill_in_tokens(tokens)
    if refused_kill_name:
        print("DENY\t" + refused_kill_name + "\t" + refused_kill_name + PROCESS_KILL_REFUSED_MESSAGE)
        raise SystemExit
    for kill_marker, kill_substitution_body in substitution_records:
        nested_kill_refused=nested_body_refuses_process_kill(kill_substitution_body)
        if nested_kill_refused:
            print("DENY\t" + nested_kill_refused + "\t" + nested_kill_refused + PROCESS_KILL_REFUSED_MESSAGE)
            raise SystemExit
function_definitions, function_spans, function_records=parse_function_definitions(tokens)
if function_spans:
    definition_indices={index for start, end in function_spans for index in range(start, end)}
    # Definition tokens leave the segment list below, so a body is checked here.
    for span_start, span_end in function_spans if WORKER_MODE else ():
        body_piece=[]
        for body_token in tokens[span_start:span_end] + [";"]:
            if body_token not in SEGMENT_SEPARATORS:
                body_piece.append(body_token)
                continue
            body_refused=refused_remote_shell(body_piece, {}) if body_piece else None
            if body_refused:
                print("DENY\t" + body_refused + "\t" + body_refused + " is refused in worker mode: its batch or key install writes are not parsed")
                raise SystemExit
            body_kill_refused=refused_process_kill_in_tokens(body_piece) if body_piece else None
            if body_kill_refused:
                print("DENY\t" + body_kill_refused + "\t" + body_kill_refused + PROCESS_KILL_REFUSED_MESSAGE)
                raise SystemExit
            body_piece=[]
    function_body_root_statuses=function_body_touches_root(function_records, cwd, substitution_records)
    if any(function_body_root_statuses.values()):
        print("DENY\tfunction\tfunction body writes to a guarded path")
        raise SystemExit
    function_definition_positions=[
        (name, sum(index not in definition_indices for index in range(start)), body_readonly)
        for name, start, _, body_readonly, _ in function_records
    ]
    tokens=[token for index, token in enumerate(tokens) if index not in definition_indices]
else:
    function_definition_positions=[]
segments=[]; current=[]; current_start=None
segment_boundary=None; segment_depth=0; nesting_depth=0
for token_index, token in enumerate(tokens):
    if token in SEGMENT_SEPARATORS:
        if current: segments.append((current, segment_boundary, segment_depth, token, current_start))
        current=[]; current_start=None
        segment_boundary=token
        continue
    if not current:
        segment_depth=nesting_depth
        current_start=token_index
    current.append(token)
    if token in ("(", "{"):
        nesting_depth += 1
    elif token in (")", "}") and nesting_depth:
        nesting_depth -= 1
if current: segments.append((current, segment_boundary, segment_depth, None, current_start))
remote_shell_admitted=remote_shell_admitted_writes(lexing_command, segments) if WORKER_MODE else {}
current_cwd=cwd
# False once a segment could have moved the shell by a path the cd branch
# does not model: pushd, popd, a subshell, builtin, eval, exec, source, env.
cwd_trusted=True
last_command_class=""
allow=set()
try:
    with open(os.environ["ALLOWLIST"], encoding="utf-8") as fh:
        allow={line.strip() for line in fh if line.strip() and not line.lstrip().startswith("#")}
except OSError:
    pass
shell_variables={}
inherited_git_assignments={
    variable_name: variable_value
    for variable_name, variable_value in os.environ.items()
    if variable_name.startswith("GIT_")
}
exported_variables=set(inherited_git_assignments)
exported_assignments=dict(inherited_git_assignments)
unknown_variables=set()
previous_segment_touches=False
for raw_parts, segment_boundary, segment_depth, segment_after, segment_start in segments:
    # A command substitution is executable code even when it appears in an
    # assignment, while ordinary quoted argument text remains data.
    segment_text=" ".join(raw_parts)
    for marker, substitution_body in substitution_records:
        # The marker can touch ordinary text after shell expansion, so a
        # boundary check would let an adjacent substitution body escape
        # inspection. The marker is generated uniquely by the masker; direct
        # containment keeps every recorded body tied to its source segment.
        if marker not in segment_text:
            continue
        if nested_command_targets_root(substitution_body, current_cwd, unknown_variables):
            print("DENY\tcommand substitution\tcommand substitution reaches a product path")
            raise SystemExit
    refused_name=refused_remote_shell(raw_parts, shell_variables) if WORKER_MODE else None
    if refused_name:
        print("DENY\t" + refused_name + "\t" + refused_name + " is refused in worker mode: its batch or key install writes are not parsed")
        raise SystemExit
    if WORKER_MODE:
        refused_kill_name=refused_process_kill_in_tokens(raw_parts)
        if refused_kill_name:
            print("DENY\t" + refused_kill_name + "\t" + refused_kill_name + PROCESS_KILL_REFUSED_MESSAGE)
            raise SystemExit
    if WORKER_MODE and raw_parts and (raw_parts[0] in GROUP_OPENERS or raw_parts[-1] in GROUP_CLOSERS):
        ungrouped_parts=strip_group_tokens(raw_parts)
        ungrouped_command=unwrap_command_prefix(expand_variable_tokens(ungrouped_parts, shell_variables))[0] if ungrouped_parts else []
        if ungrouped_command and os.path.basename(ungrouped_command[0]) in REMOTE_SHELL_VALUE_FLAGS:
            raw_parts=ungrouped_parts
    expanded_raw_parts=expand_variable_tokens(raw_parts, shell_variables)
    parts, leading_assignments, prefix_allowed, wrapper_operands = unwrap_command_prefix(expanded_raw_parts)
    if WORKER_MODE and parts:
        refused_kill_name=os.path.basename(parts[0]).lower()
        if refused_kill_name in PROCESS_KILL_REFUSED:
            print("DENY\t" + refused_kill_name + "\t" + refused_kill_name + PROCESS_KILL_REFUSED_MESSAGE)
            raise SystemExit
    # Wrapper options stay separate from the nested command so their values
    # cannot shift command operands. An env -C form still needs one explicit
    # safety check before the generic command policy runs:
    # a write-capable nested command executes relative to that wrapper cwd.
    if expanded_raw_parts and os.path.basename(expanded_raw_parts[0]) == "env" and parts:
        env_chdir_targets=[]
        for option_index, option in enumerate(wrapper_operands):
            if option == "--chdir" and option_index + 1 < len(wrapper_operands):
                env_chdir_targets.append(wrapper_operands[option_index + 1])
        if any(under(resolve(current_cwd, target)) for target in env_chdir_targets):
            if os.path.basename(parts[0]) in {"cp", "mv", "rm", "rmdir", "mkdir", "install", "ln", "touch", "truncate", "tee", "dd"}:
                print("DENY\tenv\twrite-capable command runs inside a product root")
                raise SystemExit
    assignment_names={match.group(1) for token in raw_parts if (match := ASSIGNMENT_RE.match(token))}
    top_level_assignment=(
        segment_depth == 0
        and segment_boundary in (None, ";")
        and segment_after in (None, ";")
        and not any(token in ("(", ")", "{", "}") for token in raw_parts)
    )
    if not top_level_assignment and assignment_names:
        unknown_variables.update(assignment_names)
        for variable_name in assignment_names:
            shell_variables.pop(variable_name, None)
    if expanded_raw_parts and os.path.basename(expanded_raw_parts[0]) == "export":
        unexport_mode = "-n" in expanded_raw_parts[1:]
        export_names=set(leading_assignments)
        for token in expanded_raw_parts[1:]:
            if token == "-n":
                continue
            match=ASSIGNMENT_RE.match(token)
            if match:
                export_names.add(match.group(1))
            elif re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", token):
                export_names.add(token)
        if unexport_mode:
            exported_variables.difference_update(export_names)
            for variable_name in export_names:
                exported_assignments.pop(variable_name, None)
        else:
            exported_variables.update(export_names)
        if not unexport_mode:
            for variable_name in export_names:
                if variable_name in shell_variables:
                    exported_assignments[variable_name]=shell_variables[variable_name]
                elif variable_name in leading_assignments:
                    resolved_value=resolve_assignment_value(leading_assignments[variable_name], shell_variables)
                    if "$(" in resolved_value or "`" in resolved_value or SUBSTITUTION_MARKER in resolved_value or VARIABLE_REF_RE.search(resolved_value):
                        unknown_variables.add(variable_name)
                        exported_assignments.pop(variable_name, None)
                    else:
                        exported_assignments[variable_name]=resolved_value
    if not parts:
        if top_level_assignment:
            for variable_name, variable_value in leading_assignments.items():
                resolved_value=resolve_assignment_value(variable_value, shell_variables)
                if "$(" in resolved_value or "`" in resolved_value or SUBSTITUTION_MARKER in resolved_value or VARIABLE_REF_RE.search(resolved_value):
                    unknown_variables.add(variable_name)
                    shell_variables.pop(variable_name, None)
                elif variable_name not in unknown_variables:
                    shell_variables[variable_name]=resolved_value
                    if variable_name in exported_variables:
                        exported_assignments[variable_name]=resolved_value
        continue
    deny_cause.clear()
    unknown_path_reference=False
    assignment_values=[value for value in leading_assignments.values() if "$(" not in value and "`" not in value]
    prefix_reaches_root=any(body_targets_root(value, current_cwd) for value in assignment_values)
    if not prefix_reaches_root and not leading_assignments and any(
        token in {"-S", "--split-string"} or (token.startswith("-") and not token.startswith("--") and "S" in token) or token.startswith(("--split=", "--split-string=", "--sp=", "--split-string="))
        for token in raw_parts
    ):
        prefix_reaches_root=body_targets_root(" ".join(raw_parts), current_cwd)
    if not prefix_allowed and prefix_reaches_root:
        print("DENY\t" + os.path.basename(raw_parts[0]) + "\tunsafe command prefix reaches a product path")
        raise SystemExit
    name=os.path.basename(parts[0])
    bare_name = parts[0] == name
    function_body_readonly=None
    for function_name, definition_position, body_readonly in reversed(function_definition_positions):
        if function_name == name and definition_position <= segment_start:
            function_body_readonly=body_readonly
            break
    function_write_call = function_body_readonly is False
    xargs_invocation = invokes_xargs(raw_parts, parts)
    xargs_pipeline_input = segment_boundary == "|" and previous_segment_touches and xargs_invocation
    xargs_command_readonly = xargs_command_is_known_readonly(parts)
    segment_cwd_trusted=cwd_trusted
    measured_wrapper=False
    if not WORKER_MODE and name == "measure" and len(parts) >= 2:
        # measure executes its argv as the command being measured. Validate the
        # operations wrapper, then classify that argv through the same path as
        # a top-level command so product reads and writes keep their verdicts.
        scripts_dir=os.path.dirname(os.path.realpath(os.environ["DISPATCH_WRAPPER"]))
        measure_wrapper=os.path.realpath(os.path.join(scripts_dir, "measure"))
        measure_path_ok = (os.path.isabs(parts[0]) or segment_cwd_trusted) and os.path.realpath(resolve(current_cwd, parts[0])) == measure_wrapper
        if measure_path_ok:
            parts=parts[1:]
            measured_wrapper=True
            parts, measured_assignments, measured_prefix_allowed, measured_wrapper_operands = unwrap_command_prefix(parts)
            wrapper_operands.extend(measured_wrapper_operands)
            leading_assignments.update(measured_assignments)
            prefix_allowed = prefix_allowed and measured_prefix_allowed
            if not parts:
                print("DENY\tmeasure\tmeasured command is missing")
                raise SystemExit
            name=os.path.basename(parts[0])
            bare_name=parts[0] == name
    substitution_indices=set()
    substitution_depth=0
    for token_index, token in enumerate(parts):
        if token == "$(" or (token == "$" and token_index + 1 < len(parts) and parts[token_index + 1] == "("):
            substitution_depth += 1
            substitution_indices.add(token_index)
            if token == "$(" and token_index + 1 < len(parts):
                substitution_indices.add(token_index + 1)
            continue
        if substitution_depth:
            substitution_indices.add(token_index)
            if token == ")":
                substitution_depth -= 1
    if name == "eval" and len(parts) > 1:
        eval_body=" ".join(parts[1:])
        if (
            body_targets_root(eval_body, current_cwd)
            or redirects_into_root(eval_body, current_cwd)
            or contains_cd_token(eval_body)
            or under(current_cwd)
        ):
            print("DENY\teval\topaque eval body may contain an unparsed write")
            raise SystemExit
    # The simulated cwd follows plain cd segments only. Any other segment
    # (pushd, a subshell or brace group, builtin, eval, a NAME=VALUE prefix
    # such as CDPATH=..., anything at all) may have moved the shell in a way
    # this model does not see, so a relative dispatch path is trusted only
    # while every earlier segment was a modeled cd.
    if name != "cd" or measured_wrapper:
        cwd_trusted=False
    measured_origin_cwd=current_cwd
    if name == "cd":
        operands, output_targets, input_targets, had_redirection = strip_cd_redirections(parts)
        if len(operands) != 2:
            print("DENY\tcd\tcd target cannot be resolved")
            raise SystemExit
        # resolve() reads a cd operand literally, but bash expands it first, so an operand carrying an expansion character is refused, with or without a redirection.
        if CD_REDIRECTION_TARGET_EXPANSION_RE.search(operands[1]):
            print("DENY\tcd\tcd target cannot be resolved")
            raise SystemExit
        if any(CD_REDIRECTION_TARGET_EXPANSION_RE.search(target) for target in output_targets + input_targets):
            print("DENY\tcd\tredirection target cannot be resolved")
            raise SystemExit
        if any(under(resolve(current_cwd, target)) for target in output_targets):
            print("DENY\tcd\tshell redirection is a write")
            raise SystemExit
        target_cwd=resolve(current_cwd, operands[1])
        if had_redirection and under(target_cwd):
            print("DENY\tcd\tredirection-bearing cd into a product root cannot be modeled")
            raise SystemExit
        if os.environ["FAIL_CLOSED"] != "1" and under(target_cwd):
            print("DENY\tcd\tlegacy policy blocks entering product root")
            raise SystemExit
        if not had_redirection:
            current_cwd=target_cwd
        if measured_wrapper:
            current_cwd=measured_origin_cwd
        previous_segment_touches=under(current_cwd)
        continue
    sub=""
    sub_pos=-1
    git_target=current_cwd
    work_tree=None
    git_dir=None
    effective_assignments=dict(exported_assignments)
    effective_assignments.update({
        variable_name: variable_value
        for variable_name, variable_value in shell_variables.items()
        if variable_name.startswith("GIT_")
    })
    effective_assignments.update(leading_assignments)
    git_environment_targets=[]
    if name == "git":
        i=1
        while i < len(parts):
            token=parts[i]
            if token == "-C":
                if i+1 >= len(parts): print("DENY\tgit\tgit -C target is missing"); raise SystemExit
                unknown_path_reference |= has_unknown_variable(parts[i+1], unknown_variables)
                git_target=resolve(git_target, parts[i+1]); i+=2; continue
            if token.startswith("-C") and token != "-C":
                unknown_path_reference |= has_unknown_variable(token[2:], unknown_variables)
                git_target=resolve(git_target, token[2:]); i+=1; continue
            if token in ("--work-tree", "--git-dir"):
                if i+1 >= len(parts): print("DENY\tgit\tgit target option is missing"); raise SystemExit
                unknown_path_reference |= has_unknown_variable(parts[i+1], unknown_variables)
                value=resolve(git_target, parts[i+1])
                if token == "--work-tree": work_tree=value
                else: git_dir=value
                i+=2; continue
            if token.startswith("--work-tree="):
                value=token.split("=",1)[1]
                unknown_path_reference |= has_unknown_variable(value, unknown_variables)
                work_tree=resolve(git_target, value); i+=1; continue
            if token.startswith("--git-dir="):
                value=token.split("=",1)[1]
                unknown_path_reference |= has_unknown_variable(value, unknown_variables)
                git_dir=resolve(git_target, value); i+=1; continue
            if token.startswith("-"): i+=1; continue
            sub=token; sub_pos=i; break
        if git_dir is None and effective_assignments.get("GIT_DIR"):
            unknown_path_reference |= has_unknown_variable(effective_assignments["GIT_DIR"], unknown_variables)
            git_dir=resolve(git_target, expand_home_var(effective_assignments["GIT_DIR"]))
        if work_tree is None and effective_assignments.get("GIT_WORK_TREE"):
            unknown_path_reference |= has_unknown_variable(effective_assignments["GIT_WORK_TREE"], unknown_variables)
            work_tree=resolve(git_target, expand_home_var(effective_assignments["GIT_WORK_TREE"]))
        for variable_name, variable_value in effective_assignments.items():
            if not variable_name.startswith("GIT_") or variable_name in {"GIT_DIR", "GIT_WORK_TREE"}:
                continue
            unknown_path_reference |= has_unknown_variable(variable_value, unknown_variables)
            resolved_value=resolve(git_target, expand_home_var(variable_value))
            if path_like(variable_value) or under(resolved_value):
                git_environment_targets.append(resolved_value)
        command_class="git" + (" " + sub if sub else "")
        if sub == "branch" and sub_pos >= 0:
            branch_args=[token for token in parts[sub_pos + 1 :] if token != "--"]
            if branch_args == ["--show-current"]:
                command_class="git branch --show-current"
        remote_action=""
        if sub == "remote" and sub_pos >= 0:
            remote_index=sub_pos + 1
            while remote_index < len(parts):
                if parts[remote_index] in {"-v", "--verbose"}:
                    remote_index += 1
                    continue
                if parts[remote_index].startswith("-"):
                    remote_index += 2
                    continue
                remote_action=parts[remote_index]
                break
        if git_dir and not work_tree:
            print("DENY\t"+command_class+"\tgit-dir has no resolvable work-tree")
            raise SystemExit
        target=work_tree or git_target
    else:
        command_class=name
        target=current_cwd
        if name in INTERPRETER_NAMES:
            bare_dash_c = "-c" in parts[1:]
            dash_c_index = parts.index("-c") if bare_dash_c else -1
            dash_c_body=""
            if bare_dash_c and dash_c_index + 1 < len(parts):
                dash_c_body=parts[dash_c_index + 1]
            if LEGACY_MODE:
                # A plain argument is a write shape only if it follows -o/--output, or
                # holds a root path after a literal ">" within the same token; the -c
                # body itself is excluded here and covered by legacy_dash_c_body_denied.
                root_token_in_args=False
                prev_token=None
                for arg_index, token in enumerate(parts[1:], 1):
                    if bare_dash_c and arg_index == dash_c_index + 1:
                        prev_token=token
                        continue
                    is_write_shape = (
                        (prev_token in ("-o", "--output") and mentions_root(token))
                        or (token.startswith("--output=") and mentions_root(token.split("=", 1)[1]))
                        or (">" in token and mentions_root(token.split(">", 1)[1]))
                    )
                    if is_write_shape:
                        root_token_in_args=True
                        break
                    prev_token=token
            else:
                root_token_in_args = any(mentions_root(token) for token in parts[1:])
            if name in {"bash", "sh", "dash", "ksh", "zsh"} and any(
                under(resolve(current_cwd, token)) for token in parts[1:] if not token.startswith("-")
            ):
                root_token_in_args=True
            legacy_dash_c_body_denied=False
            if bare_dash_c and LEGACY_MODE and not under(current_cwd):
                legacy_dash_c_body_denied = (
                    interpreter_body_targets_root(parts, current_cwd, unknown_variables)
                )
            if root_token_in_args or legacy_dash_c_body_denied or (
                bare_dash_c and (not LEGACY_MODE or under(current_cwd))
            ):
                print("DENY\t"+command_class+"\topaque interpreter command may contain an unparsed write")
                raise SystemExit
    if name == "orca":
        # Text handed to a pane runs as a shell command there, so the payload
        # of terminal send --text and terminal create --command gets the same
        # body scrutiny as an interpreter -c string: a product root, a cd, or a
        # redirection into a root inside it is denied before any touch test.
        pane_bodies=[]
        for index, token in enumerate(parts[1:], 1):
            if token in {"--text", "--command", "--prompt"} and index + 1 < len(parts):
                pane_bodies.append(parts[index + 1])
            elif token.startswith(("--text=", "--command=", "--prompt=")):
                pane_bodies.append(token.split("=", 1)[1])
        for body in pane_bodies:
            try:
                body_tokens=shlex.split(body)
            except Exception:
                body_tokens=None
            body_names_root = body_tokens is None or any(
                under(resolve(current_cwd, token)) for token in body_tokens
            )
            if body_names_root or mentions_root(body) or contains_cd_token(body) or redirects_into_root(body, current_cwd):
                print("DENY\torca\topaque pane input may contain an unparsed write")
                raise SystemExit
    last_command_class=command_class
    remote_shell_targets=remote_shell_admitted.get(segment_start) if name in REMOTE_SHELL_VALUE_FLAGS and parts == raw_parts else None
    remote_shell_unfit=WORKER_MODE and name in REMOTE_SHELL_VALUE_FLAGS and remote_shell_targets is None
    target_hits=[]
    redirect_hits=[]
    write_hits=[]
    data_indices=data_argument_indices(name, parts)
    target_hits.extend(git_environment_targets)
    for wrapper_index, wrapper_token in enumerate(wrapper_operands):
        if wrapper_token == "--output" and wrapper_index + 1 < len(wrapper_operands):
            value=wrapper_operands[wrapper_index + 1]
            unknown_path_reference |= has_unknown_variable(value, unknown_variables)
            target_hits.append(resolve(current_cwd, value))
            write_hits.append(target_hits[-1])
        elif wrapper_token.startswith("--output="):
            value=wrapper_token.split("=", 1)[1]
            unknown_path_reference |= has_unknown_variable(value, unknown_variables)
            target_hits.append(resolve(current_cwd, value))
            write_hits.append(target_hits[-1])
        elif not wrapper_token.startswith("-") and path_like(wrapper_token):
            unknown_path_reference |= has_unknown_variable(wrapper_token, unknown_variables)
            target_hits.append(resolve(current_cwd, wrapper_token))
    for i,token in enumerate(parts[1:],1):
        if i in substitution_indices:
            continue
        if i > 0 and parts[i - 1] in WRITE_REDIRECTION_OPERATORS and not redirection_is_writing(parts, i - 1):
            if function_write_call:
                unknown_path_reference |= has_unknown_variable(token, unknown_variables)
                target_hits.append(resolve(current_cwd, token))
            continue
        if token in WRITE_REDIRECTION_OPERATORS:
            if i+1 >= len(parts): print("DENY\t"+command_class+"\tredirection target is missing"); raise SystemExit
            unknown_path_reference |= has_unknown_variable(parts[i+1], unknown_variables)
            if redirection_is_writing(parts, i):
                target_hits.append(resolve(current_cwd, parts[i+1]))
                redirect_hits.append(target_hits[-1])
        elif token == "--output" and i + 1 < len(parts):
            unknown_path_reference |= has_unknown_variable(parts[i + 1], unknown_variables)
            target_hits.append(resolve(current_cwd, parts[i + 1]))
            write_hits.append(target_hits[-1])
        elif token.startswith("--output="):
            value=token.split("=", 1)[1]
            unknown_path_reference |= has_unknown_variable(value, unknown_variables)
            target_hits.append(resolve(current_cwd, value))
            write_hits.append(target_hits[-1])
        elif remote_shell_targets is None and i not in data_indices and "=" in token and not token.startswith("-") and path_like(token.split("=", 1)[1]) and name not in PLAIN_PATH_TARGET_EXEMPT:
            value=token.split("=", 1)[1]
            unknown_path_reference |= has_unknown_variable(value, unknown_variables)
            target_hits.append(resolve(current_cwd, value))
        elif remote_shell_targets is None and i not in data_indices and path_like(token) and name not in PLAIN_PATH_TARGET_EXEMPT:
            unknown_path_reference |= has_unknown_variable(token, unknown_variables)
            target_hits.append(resolve(current_cwd, token))
    if remote_shell_targets:
        for word in remote_shell_targets.paths:
            target_hits.append(resolve(current_cwd, word.replace(HOME_TILDE, "~")))
        destination_directory=remote_shell_targets.entry_names and resolve(current_cwd, remote_shell_targets.destination.replace(HOME_TILDE, "~"))
        if destination_directory and os.path.isdir(destination_directory):
            for entry_name in remote_shell_targets.entry_names:
                entry_path=os.path.realpath(os.path.join(destination_directory, entry_name))
                target_hits.append(entry_path)
                if remote_shell_targets.recursive and os.path.isdir(entry_path) and not under(entry_path):
                    print("DENY\t" + command_class + "\tscp -r into an existing directory follows the links inside it")
                    raise SystemExit
    git_dir_touches=bool(git_dir and under(git_dir))
    touches=under(target) or git_dir_touches or any(under(x) for x in target_hits)
    if "-exec" in parts and mentions_root(" ".join(parts)):
        touches=True
    option_tokens=parts[1 : parts.index("--")] if "--" in parts[1:] else parts[1:]
    apply_option_tokens=option_tokens
    write_args=WRITE_ARGUMENT_FLAGS.copy()
    if name in {"sed","perl","ruby"}:
        write_args.add("-i")
    git_subsub=""
    git_subsub_ambiguous=False
    if name == "git" and sub and sub_pos >= 0:
        sub_index=sub_pos + 1
        stash_value_options={"-m", "--message"}
        while sub_index < len(parts):
            token=parts[sub_index]
            if token in stash_value_options:
                git_subsub_ambiguous=True
                sub_index += 2
                continue
            if token.startswith("--message="):
                git_subsub_ambiguous=True
                sub_index += 1
                continue
            if token.startswith("-"):
                sub_index += 1
                continue
            git_subsub=token
            break
    apply_readonly_mode=any(token in {"--check", "--stat", "--numstat", "--summary"} for token in apply_option_tokens)
    apply_force_mode=any(token == "--apply" for token in apply_option_tokens)
    stash_show_writes_output = (
        sub == "stash"
        and git_subsub == "show"
        and any(token == "--output" or token.startswith("--output=") for token in parts[sub_pos + 1 :])
    )
    git_mutation = name == "git" and (
        (sub == "remote" and remote_action in {"rename","set-head","set-branches","update","prune","set-url","add","remove"})
        or (sub == "diff" and any(token == "--output" or token.startswith("--output=") for token in parts))
        or (sub in GIT_WRITE_COMMANDS)
        or (sub == "apply" and (not apply_readonly_mode or apply_force_mode))
        or stash_show_writes_output
        or (sub == "clean" and not any(token in {"-n", "--dry-run"} for token in parts))
        or (sub == "stash" and (git_subsub_ambiguous or git_subsub not in {"list", "show"}))
        or (sub == "worktree" and git_subsub not in {"list"})
    )
    command_write_capable = name in WRITE_COMMANDS
    find_write_capable = name == "find" and find_has_write_action(parts)
    write_capable=(
        any(token in write_args for token in parts[1:])
        or git_mutation
        or command_write_capable
        or find_write_capable
        or function_write_call
    )
    if "-exec" in parts and any(token in {"sh", "bash", "dash", "zsh", "ksh"} for token in parts):
        print("DENY\t"+command_class+"\topaque find exec wrapper is not admitted")
        raise SystemExit
    if write_capable:
        write_targets=[]
        if name == "dd":
            for token in parts[1:]:
                if token.startswith("of="):
                    write_targets.append(token.split("=", 1)[1])
        elif name == "cp":
            cp_operands=collect_non_option_operands(parts, 1, {"-t", "--target-directory"})
            for index,token in enumerate(parts[1:],1):
                if token in {"-t", "--target-directory"} and index + 1 < len(parts):
                    write_targets.append(parts[index + 1])
                elif token.startswith("--target-directory="):
                    write_targets.append(token.split("=", 1)[1])
            if not write_targets and len(cp_operands) >= 2:
                write_targets.append(cp_operands[-1])
        elif name == "install":
            install_value_options={"-g", "-m", "-o", "-S", "-t", "--suffix", "--target-directory", "--group", "--mode", "--owner", "--context"}
            install_operands=collect_non_option_operands(parts, 1, install_value_options)
            for index,token in enumerate(parts[1:],1):
                if token in {"-t", "--target-directory"} and index + 1 < len(parts):
                    write_targets.append(parts[index + 1])
                elif token.startswith("--target-directory="):
                    write_targets.append(token.split("=", 1)[1])
            if not write_targets and install_operands:
                install_directory_mode=has_install_directory_mode(option_tokens)
                if install_directory_mode:
                    write_targets.extend(install_operands)
                elif len(install_operands) >= 2:
                    write_targets.append(install_operands[-1])
        elif name == "ln":
            ln_operands=collect_non_option_operands(parts, 1, {"-t", "--target-directory", "-S", "--suffix"})
            ln_destination_mode=False
            for index,token in enumerate(parts[1:],1):
                if token in {"-t", "--target-directory"} and index + 1 < len(parts):
                    write_targets.append(parts[index + 1])
                    ln_destination_mode=True
                elif token.startswith("--target-directory="):
                    write_targets.append(token.split("=", 1)[1])
                    ln_destination_mode=True
            if not write_targets and len(ln_operands) >= 2:
                write_targets.append(ln_operands[-1])
            if ln_destination_mode:
                source_operands=ln_operands
            else:
                source_operands=ln_operands[:-1] if len(ln_operands) >= 2 else ln_operands
            write_targets.extend(source_operands)
        else:
            for index,token in enumerate(parts[1:],1):
                if index not in data_indices and not token.startswith("-") and token not in {";"}:
                    write_targets.append(token)
        for value in write_targets:
            unknown_path_reference |= has_unknown_variable(value, unknown_variables)
            unknown_path_reference |= SUBSTITUTION_MARKER in value
            target_hits.append(resolve(current_cwd, value))
            write_hits.append(target_hits[-1])
        touches=under(target) or git_dir_touches or any(under(x) for x in target_hits)
    if xargs_pipeline_input and not xargs_command_readonly:
        touches=True
        write_capable=True
    if (
        os.environ["FAIL_CLOSED"] == "1"
        and segment_boundary == "|"
        and previous_segment_touches
        and command_class not in allow
    ):
        # A downstream command can consume product input without spelling the
        # product path. Require an explicit measured read-only classification
        # for that segment so fail-closed mode cannot turn the preceding read
        # into an unmeasured pipeline.
        touches=True
    if unknown_path_reference:
        # An unresolved variable is conservative only when it can reach a path
        # operand or write target. Text in an argument value, such as a sed
        # program or a tracker description, is data and must not taint the
        # segment by itself.
        touches=True
    # The checkout operand is a path even when it is relative. Resolve it
    # against the simulated cwd before the no-touch fast path, otherwise a
    # same-named core-dev-sync copy can hide a product-root target behind
    # `../product`. Worker mode also keeps core-dev-sync master-only, even
    # when its checkout happens to sit inside the worker write root.
    if name == "core-dev-sync" and len(parts) >= 2:
        checkout_target=resolve(current_cwd, parts[1])
        if under(checkout_target):
            target_hits.append(checkout_target)
            touches=True
    if WORKER_MODE and name == "core-dev-sync":
        touches=True
    if WORKER_MODE and name == "measure" and len(parts) >= 2:
        if os.path.basename(parts[1]) == "core-dev-sync":
            touches=True
    redaction_scan_allowed=False
    if not WORKER_MODE and name == "redaction-scan.sh":
        scripts_dir=os.path.dirname(os.path.realpath(os.environ["DISPATCH_WRAPPER"]))
        wrapper=os.path.realpath(os.path.join(scripts_dir, "redaction-scan.sh"))
        if (os.path.isabs(parts[0]) or segment_cwd_trusted) and os.path.realpath(resolve(current_cwd, parts[0])) == wrapper:
            redaction_scan_allowed=True
        else:
            print("DENY\tredaction-scan.sh\tcommand is not in legacy read-only policy")
            raise SystemExit
    if segment_boundary == "|":
        previous_segment_touches = previous_segment_touches or touches
    else:
        previous_segment_touches = touches
    if not touches and not remote_shell_unfit:
        continue
    if WORKER_MODE:
        # Name a path only where the deny below rests on it: a write target for
        # a write-capable command, a redirect target for a redirection deny, and
        # the touching path for a read-only-policy deny. A read operand outside
        # the root is never named as the reason for a redirection deny.
        if write_capable:
            candidates=redirect_hits + write_hits + ([git_dir] if git_dir_touches else []) + [target]
        elif any(token in WRITE_REDIRECTION_OPERATORS for token in parts):
            candidates=redirect_hits
        else:
            candidates=[target] + target_hits
        read_flags=(":", "-i", "-F") if name in ("ssh", "scp") else (":",)
        not_written={resolve(current_cwd, parts[i + 1]) for i in range(1, len(parts) - 1) if parts[i] in read_flags} if remote_shell_unfit else set()
        deny_cause[:]=[x for x in candidates if under(x) and x not in not_written][:1]
    if write_capable and touches:
        print("DENY\t"+command_class+"\twrite-capable argument is not admitted")
        raise SystemExit
    if write_hits and touches:
        print("DENY\t"+command_class+"\toutput option target is a write")
        raise SystemExit
    if any(redirection_is_writing(parts, index) for index in range(1, len(parts))):
        print("DENY\t"+command_class+"\tshell redirection is a write")
        raise SystemExit
    if remote_shell_unfit:
        print("DENY\t" + command_class + "\tremote-shell command does not fit the worker grammar")
        raise SystemExit
    if os.environ["FAIL_CLOSED"] == "1" and (not prefix_allowed or not bare_name):
        print("DENY\t"+command_class+"\tcommand prefix is not admitted")
        raise SystemExit
    if os.environ["FAIL_CLOSED"] == "1" and command_class not in allow:
        print("DENY\t"+command_class+"\tcommand is not in measured read-only allowlist")
        raise SystemExit
    if LEGACY_MODE:
        legacy_readonly={command for command in LEGACY_READONLY_COMMANDS}
        is_measured_readonly = prefix_allowed and bare_name and (command_class in legacy_readonly or command_class in LEGACY_GIT_READONLY_COMMANDS)
        if is_measured_readonly and command_class == "git grep":
            # -O / --open-files-in-pager runs a program on the matched files. The
            # letter can sit anywhere in a bundled short cluster (-nOrm), so any
            # single-dash token that contains O is refused.
            if any((token.startswith("-") and not token.startswith("--") and "O" in token) or token.startswith("--open-files-in-pager") for token in parts[sub_pos + 1 :]):
                is_measured_readonly=False
        if is_measured_readonly and command_class == "git tag":
            # Listing grammar only: every token after `tag` must be a listing
            # option below, and a bare operand is a pattern only once -l, --list,
            # or -n has appeared. A tag name, -m, -d, -f, -a, -s, -u, -e, or any
            # unknown option keeps the existing denial. The lexer splits ":" into its
            # own token, so ":" plus the token after it are accepted only right
            # after a --sort= or --format= value; quote such values to be safe.
            tag_tokens=parts[sub_pos + 1 :]
            tag_value_options={"--contains","--no-contains","--points-at","--merged","--no-merged","--sort","--format"}
            tag_listing=any(token in {"-l","--list"} or token.startswith("-n") for token in tag_tokens)
            tag_index=0
            tag_glue=False
            while tag_index < len(tag_tokens):
                token=tag_tokens[tag_index]
                if token == ":" and tag_glue and tag_index + 1 < len(tag_tokens):
                    tag_index += 2
                    continue
                tag_glue=False
                if token in TAG_LISTING_FLAGS or token.startswith(TAG_OPTION_PREFIXES) or (token.startswith("-n") and token[2:].isdigit()):
                    tag_glue=token.startswith(("--sort=","--format="))
                    tag_index += 1
                    continue
                if token in TAG_VALUE_OPTIONS and tag_index + 1 < len(tag_tokens):
                    tag_index += 2
                    continue
                if tag_listing and not token.startswith("-") and token != ":":
                    tag_index += 1
                    continue
                is_measured_readonly=False
                break
        if not is_measured_readonly and name == "git" and sub == "push" and sub_pos >= 0:
            # The operations promotion path pushes the inspected checkout to
            # its public remote. Other push destinations remain mutating.
            push_args=parts[sub_pos + 1 :]
            if push_args == ["public"]:
                is_measured_readonly=True
        if not is_measured_readonly and name == "orca" and parts[0] == "orca":
            # Only the bare command name (a PATH lookup, never a file named orca)
            # and these subcommand pairs as the first two words, with no global
            # option in between. They create or inspect worktrees and read panes.
            # terminal create and send can run text inside a product worktree,
            # worktree rm deletes one, and a setup run or hook run executes
            # repository code: all of those keep the existing denial.
            orca_pairs={("worktree","create"),("worktree","list"),("worktree","show"),("worktree","current"),("worktree","ps"),("terminal","list"),("terminal","read"),("terminal","wait")}
            orca_runs_code=any(token in {"--run-hooks","--setup=run"} or (token == "--setup" and index + 1 < len(parts) and parts[index + 1] == "run") for index, token in enumerate(parts))
            if tuple(parts[1:3]) in orca_pairs and not orca_runs_code:
                is_measured_readonly=True
        if bare_name and not is_measured_readonly and name == "gh":
            # GitHub CLI read commands may carry a local product path in a
            # repository selector. Admit only read verbs so a path-bearing
            # merge, edit, delete, or API mutation remains denied.
            gh_pairs={("pr", "list"), ("pr", "view"), ("pr", "diff"), ("pr", "status"),
                      ("issue", "list"), ("issue", "view"), ("repo", "view"),
                      ("run", "list"), ("run", "view")}
            gh_args=parts[1:]
            gh_index=0
            gh_value_options={"--repo", "-R", "--hostname", "-X", "--method", "-f", "-F", "--field", "--raw-field", "--input"}
            while gh_index < len(gh_args):
                token=gh_args[gh_index]
                if token in gh_value_options:
                    gh_index += 1
                    if gh_index < len(gh_args):
                        gh_index += 1
                    if gh_index < len(gh_args) and gh_args[gh_index] == ":" and gh_index + 1 < len(gh_args):
                        gh_index += 2
                    continue
                if any(token.startswith(option + "=") for option in gh_value_options):
                    gh_index += 1
                    continue
                if token.startswith("-"):
                    gh_index += 1
                    continue
                break
            gh_action=tuple(gh_args[gh_index:gh_index + 2])
            if len(gh_action) == 1:
                gh_action=(gh_action[0], "")
            gh_mutation_options={"-f", "-F", "--field", "--raw-field", "--input"}
            gh_long_value_options={
                "--template", "--jq", "--header", "--hostname", "--cache",
                "--input", "--preview", "--raw-field", "--field", "--method",
                "--repo", "--output",
            }
            gh_long_mutation_options={"--raw-field", "--field", "--input"}
            gh_long_boolean_options={"--include", "--paginate", "--slurp", "--verbose", "--silent", "--allow-escape-sequences"}
            gh_method="GET"
            gh_method_is_valid=True
            gh_short_bundle_is_valid=True
            has_gh_mutation_option=False
            gh_index=0
            while gh_index < len(gh_args):
                token=gh_args[gh_index]
                if token in {"-X", "--method"}:
                    if gh_index + 1 >= len(gh_args):
                        gh_method_is_valid=False
                    else:
                        gh_method=gh_args[gh_index + 1]
                        gh_index += 1
                elif token.startswith("--method="):
                    gh_method=token.split("=", 1)[1]
                elif token.startswith("-") and token != "-" and not token.startswith("--"):
                    short_flags=token[1:]
                    short_index=0
                    while short_index < len(short_flags):
                        short_flag=short_flags[short_index]
                        if short_flag == "i":
                            short_index += 1
                            continue
                        if short_flag in {"X", "f", "F", "H", "q", "t", "p"}:
                            short_value=short_flags[short_index + 1:]
                            if not short_value:
                                if gh_index + 1 >= len(gh_args):
                                    if short_flag == "X":
                                        gh_method_is_valid=False
                                else:
                                    short_value=gh_args[gh_index + 1]
                                    gh_index += 1
                            if short_flag == "X":
                                gh_method=short_value[1:] if short_value.startswith("=") else short_value
                                if not gh_method:
                                    gh_method_is_valid=False
                            elif short_flag in {"f", "F"}:
                                has_gh_mutation_option=True
                            break
                        gh_short_bundle_is_valid=False
                        break
                elif token.startswith("--"):
                    if token in gh_long_value_options:
                        if token in gh_long_mutation_options:
                            has_gh_mutation_option=True
                        if gh_index + 1 >= len(gh_args):
                            gh_short_bundle_is_valid=False
                        else:
                            gh_index += 1
                    elif any(token.startswith(option + "=") for option in gh_long_value_options):
                        if any(token.startswith(option + "=") for option in gh_long_mutation_options):
                            has_gh_mutation_option=True
                    elif token not in gh_long_boolean_options:
                        # Unknown long options may take values, so do not let a
                        # later value that resembles -X alter the method.
                        gh_short_bundle_is_valid=False
                elif (
                    token in gh_mutation_options
                    or any(token.startswith(option + "=") for option in gh_mutation_options)
                    or (token.startswith(("-f", "-F")) and len(token) > 2)
                ):
                    has_gh_mutation_option=True
                gh_index += 1
            if gh_action in gh_pairs and not has_gh_mutation_option:
                is_measured_readonly=True
            if gh_action and gh_action[0] == "api" and gh_short_bundle_is_valid and gh_method_is_valid and not has_gh_mutation_option and gh_method.upper() in {"GET", "HEAD"}:
                is_measured_readonly=True
        if not is_measured_readonly and name == "dispatch":
            # The ops dispatch wrapper, matched by resolved path, is the sanctioned
            # way a product worktree path reaches a worker; a same-named file
            # elsewhere is not. A relative path is resolved against the simulated
            # cwd, which only follows plain cd segments, so it is trusted only
            # while no earlier segment could have moved the shell another way.
            wrapper=os.path.realpath(os.environ["DISPATCH_WRAPPER"])
            if (os.path.isabs(parts[0]) or segment_cwd_trusted) and os.path.realpath(resolve(current_cwd, parts[0])) == wrapper:
                is_measured_readonly=True
        if not WORKER_MODE and not is_measured_readonly and name == "core-dev-sync":
            # The ops core-dev-sync wrapper uses the same resolved-path boundary
            # as dispatch; a same-named file elsewhere stays denied.
            scripts_dir=os.path.dirname(os.path.realpath(os.environ["DISPATCH_WRAPPER"]))
            wrapper=os.path.realpath(os.path.join(scripts_dir, "core-dev-sync"))
            if (os.path.isabs(parts[0]) or segment_cwd_trusted) and os.path.realpath(resolve(current_cwd, parts[0])) == wrapper:
                is_measured_readonly=True
        if is_measured_readonly and name in ("diff", "cmp", "sort"):
            output_flag_operand=None
            for index, token in enumerate(parts[1:], 1):
                if token in ("-o", "--output") and index + 1 < len(parts):
                    output_flag_operand=parts[index + 1]
                elif token.startswith("--output="):
                    output_flag_operand=token.split("=", 1)[1]
                elif token.startswith("-o") and token != "-o" and not token.startswith("--"):
                    output_flag_operand=token[2:]
            if output_flag_operand is not None and under(resolve(current_cwd, output_flag_operand)):
                is_measured_readonly=False
        if is_measured_readonly and name in ("uniq", "xxd"):
            value_options = {"-f", "-s", "-w"} if name == "uniq" else {"-s", "-l", "-c", "-g"}
            positional_operands=collect_non_option_operands(parts, 1, value_options)
            if len(positional_operands) >= 2 and under(resolve(current_cwd, positional_operands[1])):
                is_measured_readonly=False
        if bare_name and not is_measured_readonly and name in ("sed", "awk"):
            has_inplace = any(
                token.startswith("-") and not token.startswith("--") and "i" in token[1:]
                for token in parts[1:]
            )
            has_external_script_file = any(
                token in {"-f", "--file"}
                or token.startswith(("-f", "--file="))
                or (token.startswith("-") and not token.startswith("--") and "f" in token[1:])
                for token in parts[1:]
            )
            program_option_values = {"-v"} if name == "awk" else set()
            program_operands = collect_sed_program_operands(parts) if name == "sed" else collect_non_option_operands(parts, 1, program_option_values)
            if name == "sed":
                has_unsafe_command = any(
                    operand == "__UNPARSEABLE_SED_OPTION__"
                    or re.search(r"(^|[^A-Za-z])[wWe]($|[^A-Za-z])", operand)
                    for operand in program_operands
                )
            else:
                has_unsafe_command = any(
                    "system(" in operand or ">" in operand or "|" in operand for operand in program_operands
                )
            if not has_inplace and not has_external_script_file and not has_unsafe_command:
                is_measured_readonly=True
        if bare_name and not is_measured_readonly and name == "python3" and not bare_dash_c:
            non_flag_args=[token for token in parts[1:] if not token.startswith("-")]
            if non_flag_args:
                first_arg=non_flag_args[0]
                if first_arg == "-" or not under(resolve(current_cwd, first_arg)):
                    is_measured_readonly=True
        if redaction_scan_allowed:
            is_measured_readonly=True
        if not is_measured_readonly:
            print("DENY\t"+command_class+"\tcommand is not in legacy read-only policy")
            raise SystemExit
print("ALLOW\t" + (last_command_class or "empty") + "\tread-only allowlist")
