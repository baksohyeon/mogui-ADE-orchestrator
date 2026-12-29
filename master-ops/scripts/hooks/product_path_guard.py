#!/usr/bin/env python3
"""Accident guard: refuse a write that lands outside the tree the caller may write to.

What it cannot read passes; the runtime sandbox is the boundary, not this file.

Worker seat (MOGUI_WORKER_WRITE_ROOT set): a file tool may write only under that root or a temp
root, and a shell command may not write into a protected checkout.
Master seat (no root): a file tool may not write into a product repository or a Claude profile
settings file; its shell commands are not checked (owner decision 2026-12-28, cut step 5).
"""
import json
import os
import re
import shlex
import subprocess
import sys

TEMP = [os.path.realpath(p) for p in ("/tmp", "/var/folders", os.environ.get("TMPDIR") or "/tmp", "/dev")]
GIT_WRITE = set(
    "add am apply checkout cherry-pick clean commit merge mv pull rebase "
    "reset restore revert rm stash switch".split()
)
PATCH_PATH = r"\*\*\* (?:(?:Add|Update|Delete) File|Move to): *([^\n\"]+)"
HEREDOC = r"(<<-?\s*['\"]?(\w+)['\"]?[^\n]*\n).*?^\s*\2$"
SEPARATORS = (";", "&&", "||", "|", "&", "(", ")")
PREFIX = r"\w+=|(then|do|else|time|env|nohup|command|timeout|\d+)$"
# Wrappers whose next non-option word is the command, with the options that take a separate value.
WRAPPERS = {
    "sudo": "-u -g -C -h -p -D -R -T -U", "doas": "-u -C", "nice": "-n", "stdbuf": "-i -o -e", "exec": "-a",
}


def under(path, roots):
    return any(path == r or path.startswith(r + os.sep) for r in roots)


def real(path, base):
    return os.path.realpath(os.path.join(base, os.path.expanduser(os.path.expandvars(path))))


def uncomment(command):
    """Drop Bash comments: a # that starts a word, outside quotes, up to its line end. `a#b` stays a word."""
    out, quote, prev, skip, escaped = [], "", "\n", False, False
    for ch in command:
        if skip:
            skip = ch != "\n"
            if skip:
                continue
        if escaped:
            escaped = False
        elif ch == "\\" and quote != "'":
            escaped = True
        elif quote:
            quote = "" if ch == quote else quote
        elif ch in "'\"":
            quote = ch
        elif ch == "#" and prev in " \t\n;&|()<>":
            skip = True
            continue
        prev = ch
        out.append(ch)
    return "".join(out)


def segments(command):
    """Shell words grouped per command, heredoc bodies and comments dropped. Unreadable: none."""
    command = uncomment(re.sub(HEREDOC, r"\1", command, flags=re.S | re.M))
    lexer = shlex.shlex(command.replace("\\\n", "").replace("\n", " ;"), posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    lexer.commenters = ""
    try:
        words = list(lexer) + [";"]
    except ValueError:
        return
    seg = []
    for word in words:
        if word not in SEPARATORS:
            seg.append(word)
            continue
        while seg and (re.match(PREFIX, seg[0]) or os.path.basename(seg[0]) in WRAPPERS):
            valued = WRAPPERS.get(os.path.basename(seg.pop(0)), "").split()
            while seg and seg[0].startswith("-"):
                if seg.pop(0) in valued and seg:
                    seg.pop(0)
        if seg:
            yield seg
        seg = []


def write_targets(seg):
    """Paths this one command writes, as spelled."""
    name = os.path.basename(seg[0])
    args = [a for a in seg[1:] if a[:1] not in ("-", "<", ">")]
    targets = [b for a, b in zip(seg, seg[1:]) if a in (">", ">>", "&>", ">|")]
    if name in ("rm", "mv", "tee", "touch", "mkdir", "truncate"):
        targets += args
    if name == "sed" and any(a.startswith("-i") for a in seg):
        targets += args
    if name in ("cp", "ln", "install"):
        targets += args[-1:]
    if name == "git":
        sub = re.match(r"(?:(?:-C|-c) \S+ |-\S+ )*(\S+)", " ".join(seg[1:]))
        if sub and sub[1] in GIT_WRITE:
            targets.append(seg[seg.index("-C") + 1] if "-C" in seg[:-1] else ".")
    return targets


def verdict(payload, root, protected, products, settings, allowed):
    """root = the worker worktree. "" = master seat: file tools only (its shell path is not checked)."""
    tool = payload.get("tool_input") or {}
    cwd = payload.get("cwd") or os.getcwd()
    files = [tool[k] for k in ("file_path", "notebook_path") if tool.get(k)]
    files += re.findall(PATCH_PATH, json.dumps(tool).replace("\\n", "\n"))
    for path in (real(f, cwd) for f in files):
        if path in allowed:
            continue
        if under(path, settings):
            return "write to a Claude profile settings file: " + path
        if (not under(path, [root] + TEMP)) if root else under(path, products):
            return "write outside the allowed tree: " + path
    if not root:
        return None
    command = str(tool.get("command") or "")
    for seg in segments(command):
        name = os.path.basename(seg[0])
        kills = name == "kill" or (name == "xargs" and "kill" in seg)
        if name in ("pkill", "killall") or (kills and re.search(r"\b(pgrep|pidof)\b", command)):
            return "kill by process name"
        if name == "cd" and len(seg) > 1:
            cwd = real(seg[-1], cwd)
        for path in (real(t, cwd) for t in write_targets(seg)):
            if under(path, protected) and not under(path, [root]):
                return "shell write into a protected checkout: " + path
    return None


def roots(variable):
    return [os.path.realpath(p) for p in os.environ.get(variable, "").split(":") if p]


def settings_files():
    """The Claude profile settings a session runs from, both spellings the seat uses."""
    config_dir = os.environ.get("CLAUDE_CONFIG_DIR")
    names = [os.path.join(os.path.expanduser("~"), ".claude", "settings.json")]
    if config_dir:
        names.append(os.path.join(os.path.expanduser(config_dir), "settings.json"))
    return [os.path.realpath(name) for name in names]


def checkout():
    """The ops checkout the seat runs, also when this hook sits in a worktree nested under it."""
    here = os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
    try:
        common = subprocess.run(["git", "-C", here, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                capture_output=True, text=True, timeout=5).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        common = ""
    return os.path.dirname(common) if common.endswith(os.sep + ".git") else here


def instance_products(ops, root):
    """product_repositories from the instance runtime config, the key the seat already ships.

    A missing file is an empty list for a worker and an error for the master, whose only check is this list."""
    path = os.environ.get("MOGUI_INSTANCE_RUNTIME_CONFIG") or os.path.join(ops, "config", "instance-runtime.json")
    if not os.path.exists(path):
        if root:
            return []
        raise FileNotFoundError("instance runtime config not found: " + path)
    with open(path, encoding="utf-8") as stream:
        data = json.load(stream)
    listed = data.get("product_repositories")
    if listed is None:
        listed = [data["product_repo"]] if data.get("product_repo") else []
    if not isinstance(listed, list) or any(not isinstance(p, str) or not p.strip() for p in listed):
        raise ValueError("product_repositories is not a list of paths: " + path)
    return [os.path.realpath(os.path.expanduser(p)) for p in listed]


def main():
    ops = checkout()
    root = os.environ.get("MOGUI_WORKER_WRITE_ROOT", "")
    try:
        payload = json.load(sys.stdin)
        tool = payload.get("tool_input") if isinstance(payload, dict) else None
        if not isinstance(tool, dict):
            raise ValueError("invalid hook input")
        if root and not os.path.isabs(root):
            raise ValueError("MOGUI_WORKER_WRITE_ROOT is not an absolute path: " + root)
        # Both seats read the product list: the master needs it for the file-tool rule, and a worker needs it because
        # a shell write into a product primary is refused for a worker too (the plan's sketch protects "ops + product
        # primaries"). A worker's own root stays writable through the `not under(path, [root])` clause in verdict().
        products = roots("MOGUI_PRODUCTS") or instance_products(ops, root)
        allowed = []
        if os.environ.get("MOGUI_INLINE_EDIT_OVERRIDE") == "1":
            allowed += products
        if os.environ.get("MOGUI_SETTINGS_JSON_EDIT_OVERRIDE") == "1":
            allowed += settings_files()
        why = verdict(payload, root and os.path.realpath(root), roots("MOGUI_PROTECTED") or [ops] + products,
                      products, [] if root else settings_files(), allowed)
    except Exception as error:  # a guard that cannot decide must not admit the call
        print("[product-path-guard] BLOCKED: guard could not decide: %s" % error, file=sys.stderr)
        sys.exit(2)
    if why:
        print("[product-path-guard] BLOCKED: " + why, file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
