#!/usr/bin/env bash
# PreToolUse(Bash|Write|Edit) time-mask hook: a masked time in a bd write or a git commit
# message denies the call (exit 2); on every other surface it is reported and logged and
# the call proceeds. One row per surface; see docs/runbooks/time-mask-warn.md.
set -u
D="$(cd "$(dirname "$0")" && pwd)/hooks"; F=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export MOGUI_HOOK_FIRE_LOG="$T/fire.jsonl"
export MOGUI_TIME_MASK_OPS_ROOT="$T"
H="$D/time-mask-warn.sh"

# payload <kind> <text> [cwd_override]: prints the PreToolUse JSON for one surface.
# Write/Edit kinds also prepare the on-disk fixture file under $T, which always stands in
# for the operations repository root (MOGUI_TIME_MASK_OPS_ROOT above). cwd_override lets a
# row claim a different session cwd than $T without moving the fixture file, to prove scope
# is judged by the repo root, not by cwd. "__NONSTRING__" emits a non-string JSON cwd.
payload() {
  T="$T" python3 - "$1" "$2" "${3:-}" <<'PY'
import json, os, sys

cwd = os.environ["T"]
kind, text, cwd_override = sys.argv[1], sys.argv[2], (sys.argv[3] if len(sys.argv) > 3 else "")
emit_cwd = cwd_override if cwd_override and cwd_override != "__NONSTRING__" else cwd
if cwd_override == "__NONSTRING__":
    emit_cwd = 5


def bash(command):
    print(json.dumps({"tool_name": "Bash", "tool_input": {"command": command}, "cwd": emit_cwd}))


def write(rel, existing, content):
    path = os.path.join(cwd, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if existing is None:
        if os.path.exists(path):
            os.remove(path)
    else:
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(existing)
    print(json.dumps({"tool_name": "Write", "tool_input": {"file_path": path, "content": content}, "cwd": emit_cwd}))


def edit(rel, old_string, new_string):
    path = os.path.join(cwd, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if not os.path.exists(path):
        with open(path, "w", encoding="utf-8") as fh:
            fh.write("old line\n")
    print(json.dumps({"tool_name": "Edit", "tool_input": {"file_path": path, "old_string": old_string, "new_string": new_string}, "cwd": emit_cwd}))


if kind == "comments_add":
    bash(f'bd comments add bd-7 "{text}"')
elif kind == "close_reason":
    bash(f'bd close bd-1 --reason "{text}"')
elif kind == "create_title":
    bash(f'bd create --title "{text}"')
elif kind == "create_description":
    bash(f'bd create --title "T" --description "{text}"')
elif kind == "update_notes":
    bash(f'bd update bd-1 --notes "{text}"')
elif kind == "update_append_notes":
    bash(f'bd update bd-1 --append-notes "{text}"')
elif kind == "update_description":
    bash(f'bd update bd-1 --description "{text}"')
elif kind == "remember":
    bash(f'bd remember "{text}"')
elif kind == "orca_send_body":
    bash(f'orca orchestration send --body "{text}"')
elif kind == "orca_reply_text":
    bash(f'orca orchestration reply --text "{text}"')
elif kind == "orca_bodyfile":
    path = os.path.join(cwd, "body.txt")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text)
    bash("orca orchestration send --body-file " + path)
elif kind == "write_memory":
    write("memory/note.md", "old line\n", "old line\n" + text + "\n")
elif kind == "write_docs":
    write("docs/note.md", "old line\n", "old line\n" + text + "\n")
elif kind == "write_memory_newfile":
    write("memory/new.md", None, text + "\n")
elif kind == "edit_memory":
    edit("memory/note.md", "old line", text)
elif kind == "edit_docs":
    edit("docs/note.md", "old line", text)
elif kind == "edit_old_masked_new_clean":
    edit("memory/note2.md", text, "13:30 exactly")
elif kind == "untracked_write":
    write("scratch/note.md", "old line\n", "old line\n" + text + "\n")
elif kind == "write_quoted_legacy":
    write("memory/legacy.md", "already here: " + text + "\n", "already here: " + text + "\nclean addition\n")
elif kind == "create_positional_title":
    bash(f'bd create "{text}"')
elif kind == "create_dash_d":
    bash(f'bd create --title T -d "{text}"')
elif kind == "close_dash_r":
    bash(f'bd close bd-1 -r "{text}"')
elif kind == "remember_after_newline":
    bash("echo start\n" + f'bd remember "{text}"')
elif kind == "remember_unbalanced_quote":
    bash(f'bd remember "unterminated ; bd remember "{text}"')
elif kind == "remember_hash":
    bash(f'bd remember "13:30" # comment ; bd remember "{text}"')
elif kind == "remember_env_prefix":
    bash(f'BEADS_DIR=/x bd remember "{text}"')
elif kind == "remember_flag_equals":
    bash(f'bd close --reason="{text}"')
elif kind == "remember_abs_path":
    bash(f'/fixture/bin/bd remember "{text}"')
elif kind == "oversized_command_skipped":
    bash("echo " + ("x" * 250000) + f' ; bd remember "{text}"')
elif kind == "oversized_write":
    write("memory/oversized.md", None, ("x" * 250000) + text)
elif kind == "oversized_edit":
    edit("memory/oversized-edit.md", "old line", ("x" * 250000) + text)
elif kind == "oversized_bodyfile":
    path = os.path.join(cwd, "oversized-body.txt")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(("x" * 250000) + text)
    bash("orca orchestration send --body-file " + path)
elif kind == "large_command_under_cap_fast":
    bash("echo " + ("x" * 150000) + f' ; bd remember "{text}"')
elif kind == "remember_many_matches":
    repeated = " ".join([text] * 7)
    bash(f'bd remember "{repeated}"')
elif kind == "orca_many_matches":
    repeated = " ".join([text] * 7)
    bash(f'orca orchestration send --body "{repeated}"')
elif kind == "note":
    bash(f'bd note bd-1 "{text}"')
elif kind == "commit_m":
    bash(f'git commit -m "{text}"')
elif kind == "commit_dir_repeat":
    bash(f'git -C repo commit -m ok -m "{text}"')
elif kind == "commit_file":
    with open(os.path.join(cwd, "msgfile"), "w", encoding="utf-8") as fh:
        fh.write("subject\n\n" + text + "\n")
    bash("git commit -F msgfile")
elif kind == "commit_dir_file":
    # A name only sub/ holds, so a hook that ignores -C finds no file at all.
    os.makedirs(os.path.join(cwd, "sub"), exist_ok=True)
    with open(os.path.join(cwd, "sub", "dirmsg"), "w", encoding="utf-8") as fh:
        fh.write(text + "\n")
    bash("git -C sub commit --file=dirmsg")
elif kind == "commit_work_tree":
    # git, run from outside --work-tree, reads -F under it; the session cwd holds no such file.
    os.makedirs(os.path.join(cwd, "wt"), exist_ok=True)
    with open(os.path.join(cwd, "wt", "wtmsg"), "w", encoding="utf-8") as fh:
        fh.write(text + "\n")
    bash("git --git-dir=wt/.git --work-tree=wt commit -F wtmsg")
elif kind == "commit_link_parent":
    # link/../lmsg follows the link: git reads ext/lmsg, never repo/lmsg.
    os.makedirs(os.path.join(cwd, "repo"), exist_ok=True)
    os.makedirs(os.path.join(cwd, "ext", "nested"), exist_ok=True)
    link = os.path.join(cwd, "repo", "link")
    if not os.path.islink(link):
        os.symlink(os.path.join("..", "ext", "nested"), link)
    for rel, body in ((("ext", "lmsg"), text), (("repo", "lmsg"), "at 13:30")):
        with open(os.path.join(cwd, *rel), "w", encoding="utf-8") as fh:
            fh.write(body + "\n")
    bash("git -C repo commit -F link/../lmsg")
elif kind == "commit_work_tree_dot":
    # --work-tree=. names the same file twice; it is read once, so one BLOCKED line.
    with open(os.path.join(cwd, "dotmsg"), "w", encoding="utf-8") as fh:
        fh.write(text + "\n")
    bash("git --work-tree=. commit -F dotmsg")
elif kind in ("commit_two_files", "commit_two_files_last"):
    # git commits only the last -F file.
    masked_first = kind == "commit_two_files"
    for name, body in (("first.txt", text if masked_first else "at 13:30"), ("last.txt", "at 13:30" if masked_first else text)):
        with open(os.path.join(cwd, name), "w", encoding="utf-8") as fh:
            fh.write(body + "\n")
    bash("git commit -F first.txt -F last.txt")
elif kind == "commit_no_message":
    bash(f'git commit -m "{text}" --no-message -m "at 13:30"')
elif kind == "commit_after_no_message":
    bash(f'git commit -m ok --no-message -m "{text}"')
elif kind == "commit_am":
    bash(f'git commit -am "{text}"')
elif kind == "commit_attached":
    bash(f'git commit -m"{text}"')
elif kind == "commit_amend_message_eq":
    bash(f'git commit --amend --message="{text}"')
elif kind == "commit_heredoc":
    bash("git commit -m \"$(cat <<'EOF'\nsubject\n\n" + text + "\nEOF\n)\"")
elif kind == "commit_editor":
    bash(f'echo "{text}" && git commit --amend')
elif kind == "commit_stdin":
    bash(f'echo "{text}" | git commit -F -')
elif kind == "tag_m":
    bash(f'git tag -a v1 -m "{text}"')
elif kind == "unparseable":
    bash(f'bd remember "{text}')
PY
}

run_hook() { # kind text [cwd_override]
  local json
  json=$(payload "$1" "$2" "${3:-}")
  STDOUT=$(printf '%s' "$json" | "$H" 2>"$T/stderr.txt")
  RC=$?
  STDERR=$(cat "$T/stderr.txt")
}

assert_no_block() { # uses global $STDOUT; true (0) when no block decision is present
  ! printf '%s' "$STDOUT" | grep -q '"permissionDecision"\|"decision"'
}

expect_flag() { # label kind text [cwd_override]
  run_hook "$2" "$3" "${4:-}"
  if [ "$RC" -eq 0 ] && printf '%s' "$STDERR" | grep -qF -- "$3" && printf '%s' "$STDOUT" | grep -q '"additionalContext"' && assert_no_block; then
    echo "  ok:   $1 flagged, exit 0, no block decision"
  else
    echo "  FAIL: $1 rc=$RC stderr='$STDERR' stdout='$STDOUT'"; F=1
  fi
}

expect_clean() { # label kind text [cwd_override]
  run_hook "$2" "$3" "${4:-}"
  if [ "$RC" -eq 0 ] && [ -z "$STDOUT" ] && assert_no_block; then
    echo "  ok:   $1 silent, exit 0, no block decision"
  else
    echo "  FAIL: $1 rc=$RC stdout='$STDOUT'"; F=1
  fi
}

# A blocking surface (bd writes, git commit messages) denies the call: exit 2, the BLOCKED
# line naming the masked text and the clock advice on stderr, nothing on stdout.
expect_deny() { # label kind text [masked part of text, default all of it]
  run_hook "$2" "$3"
  if [ "$RC" -eq 2 ] && [ -z "$STDOUT" ] && printf '%s' "$STDERR" | grep -q '^\[time-mask-warn\] BLOCKED: ' \
    && printf '%s' "$STDERR" | grep -qF -- "'${4:-$3}'" && printf '%s' "$STDERR" | grep -qF -- "$CLOCK_ADVICE"; then
    echo "  ok:   $1 denied, exit 2, masked text and clock advice on stderr"
  else
    echo "  FAIL: $1 not denied rc=$RC stderr='$STDERR' stdout='$STDOUT'"; F=1
  fi
}

# A warn-only surface keeps its output byte for byte: exit 0, one JSON line on stdout.
expect_warn_exact() { # label kind text surface
  run_hook "$2" "$3"
  local want
  want="{\"hookSpecificOutput\": {\"hookEventName\": \"PreToolUse\", \"additionalContext\": \"[time-mask-warn] $4: masked time '$3': write the exact minute, anchored to one named event\"}}"
  if [ "$RC" -eq 0 ] && [ "$STDOUT" = "$want" ]; then
    echo "  ok:   $1 warns only, exit 0, output unchanged"
  else
    echo "  FAIL: $1 rc=$RC stdout='$STDOUT' want='$want'"; F=1
  fi
}

MASKED="13:3x"
EXACT="13:30"
KOREAN_MASKED="17시 2x분"
MASKED_PAREN="13:3x)"
CLOCK_ADVICE="read the clock (date +%H:%M) and write the exact minute"

# Owner decision 2026-12-26: bd writes and commit messages block.
for row in comments_add:"bd comments add" close_reason:"bd close --reason" \
           create_title:"bd create --title" create_description:"bd create --description" \
           update_notes:"bd update --notes" update_append_notes:"bd update --append-notes" \
           update_description:"bd update --description" remember:"bd remember" note:"bd note"; do
  kind="${row%%:*}"; label="${row#*:}"
  expect_deny "$label" "$kind" "$MASKED"
  expect_clean "$label (exact minute)" "$kind" "$EXACT"
done

# Every other surface stays warn-only.
for row in orca_send_body:"orca send --body" orca_reply_text:"orca reply --text" \
           orca_bodyfile:"orca send --body-file" write_memory:"Write memory/" \
           write_docs:"Write docs/" edit_memory:"Edit memory/" edit_docs:"Edit docs/"; do
  kind="${row%%:*}"; label="${row#*:}"
  expect_flag "$label" "$kind" "$MASKED"
  expect_clean "$label (exact minute)" "$kind" "$EXACT"
done
expect_warn_exact "orca send --body" orca_send_body "$MASKED" "orca orchestration send --body"
expect_warn_exact "Write docs/" write_docs "$MASKED" "Write $T/docs/note.md"
expect_warn_exact "Edit memory/" edit_memory "$MASKED" "Edit $T/memory/note.md"

# Commit messages: -m/--message (repeated, clustered, attached) and -F/--file content.
expect_deny "git commit -m" commit_m "fix at 16:4x" "16:4x"
expect_clean "git commit -m (exact minute)" commit_m "fix at 16:40"
expect_deny "git -C repo commit -m ok -m" commit_dir_repeat "about 16:30"
expect_clean "git -C repo commit -m ok -m (exact minute)" commit_dir_repeat "at 16:30"
expect_deny "git commit -F msgfile (relative to the session cwd)" commit_file "$KOREAN_MASKED"
expect_clean "git commit -F msgfile (exact minute)" commit_file "17시 20분"
expect_deny "git -C sub commit --file=dirmsg" commit_dir_file "$MASKED"
expect_deny "git --work-tree=wt commit -F (read under the work tree)" commit_work_tree "$MASKED"
expect_deny "git -C repo commit -F link/../lmsg (follows the link as git does)" commit_link_parent "$MASKED"
run_hook commit_work_tree_dot "$MASKED"
if [ "$RC" -eq 2 ] && [ "$(printf '%s\n' "$STDERR" | grep -c '^\[time-mask-warn\] BLOCKED: ')" -eq 1 ]; then
  echo "  ok:   git --work-tree=. commit -F reads the file once: one BLOCKED line"
else
  echo "  FAIL: git --work-tree=. commit -F rc=$RC stderr='$STDERR'"; F=1
fi
expect_clean "git commit -F masked -F exact (git keeps the last file)" commit_two_files "$MASKED"
expect_deny "git commit -F exact -F masked" commit_two_files_last "$MASKED"
expect_clean "git commit -m masked --no-message -m exact (git drops the first)" commit_no_message "$MASKED"
expect_deny "git commit -m ok --no-message -m masked" commit_after_no_message "$MASKED"
expect_deny "git commit -am" commit_am "$MASKED"
expect_deny "git commit -m attached value" commit_attached "$MASKED"
expect_deny "git commit --amend --message=" commit_amend_message_eq "$MASKED"
expect_deny "git commit -m with a heredoc body" commit_heredoc "$MASKED"
expect_clean "git commit -m with a heredoc body (exact minute)" commit_heredoc "$EXACT"
expect_clean "git commit --amend in the editor (no -m/-F) is out of scope" commit_editor "$MASKED"
expect_clean "git commit -F - (stdin) is not read" commit_stdin "$MASKED"
expect_clean "git tag -m is not a commit" tag_m "$MASKED"

# Known gap, kept as it is: a segment the tokenizer cannot parse is skipped and logged.
run_hook unparseable "$MASKED"
if [ "$RC" -eq 0 ] && [ -z "$STDOUT" ] && [ "$STDERR" = "time-mask-warn: skipped (ValueError)" ]; then
  echo "  ok:   unparseable command skipped, exit 0, one diagnostic line"
else
  echo "  FAIL: unparseable command rc=$RC stdout='$STDOUT' stderr='$STDERR'"; F=1
fi

expect_deny "bd remember (Korean hour)" remember "$KOREAN_MASKED"
expect_deny "masked clock before a closing delimiter" remember "$MASKED_PAREN" "$MASKED"
expect_deny "approximate clock" remember "about 13:30"
expect_clean "approximate clock with an invalid minute" remember "about 13:300"
expect_clean "approximate clock with an invalid hour" remember "about 25:30"
expect_clean "punctuation is not a masked minute" remember "13:!x"
expect_clean "slash is not a masked minute" remember "13:/x"
expect_clean "Korean hour does not match a longer number" remember "113시쯤"
expect_flag "Write to a brand-new memory/ file" write_memory_newfile "$MASKED"
expect_clean "Write repeats an existing masked line (old text)" write_quoted_legacy "$MASKED"
expect_clean "Edit: old_string masked, new_string exact" edit_old_masked_new_clean "$MASKED"
expect_clean "Write outside memory/docs" untracked_write "$MASKED"

o=$(printf 'not json' | "$H" 2>/dev/null); rc=$?
[ "$rc" -eq 0 ] && [ -z "$o" ] && echo "  ok:   malformed payload, exit 0, silent" || { echo "  FAIL: malformed payload rc=$rc '$o'"; F=1; }

# M1: scope is judged by the path relative to the operations repository root (resolved
# from the hook's own location via MOGUI_TIME_MASK_OPS_ROOT in this test), never by the
# payload's cwd. Same fixture file under both an ops-root-style and a master-workspace-
# root-style (one level up) session cwd.
expect_flag "Edit memory/ (cwd = ops root, worker-style)" edit_memory "$MASKED" "$T"
expect_flag "Edit memory/ (cwd = one level above ops root, master-style)" edit_memory "$MASKED" "$T/.."

# M2: a non-string cwd must not crash the hook; it fails open.
run_hook orca_send_body "$MASKED" __NONSTRING__
if [ "$RC" -eq 0 ] && assert_no_block && printf '%s' "$STDOUT" | grep -q '"additionalContext"'; then
  echo "  ok:   non-string cwd, exit 0 (fails open)"
else
  echo "  FAIL: non-string cwd rc=$RC stdout='$STDOUT' stderr='$STDERR'"; F=1
fi

# M2: the wrapper reports when neither the configured interpreter nor python3 exists.
assert_no_python_notice() {
  local hook="$1" diagnostic rc
  diagnostic=$(printf '{}' | PATH=/nonexistent MOGUI_PYTHON=/nonexistent/no-such-python "$BASH" "$hook" 2>&1 >/dev/null)
  rc=$?
  [ "$rc" -eq 0 ] && printf '%s' "$diagnostic" | grep -q 'MOGUI_PYTHON .*failed to execute'
}

check_no_python_notice() {
  local m; m=$(mktemp -d)
  cp "$D/time-mask-warn.sh" "$m/"
  if assert_no_python_notice "$m/time-mask-warn.sh"; then
    echo "  ok:   missing Python interpreter reports a skipped check"
  else
    echo "  FAIL: missing Python interpreter did not report a skipped check"; F=1
  fi
  sed '/MOGUI_PYTHON .*failed to execute/d' "$D/time-mask-warn.sh" > "$m/time-mask-warn.mutant.sh"
  if assert_no_python_notice "$m/time-mask-warn.mutant.sh"; then
    echo "  FAIL: missing Python diagnostic mutant survived the assertion"; F=1
  else
    echo "  ok:   missing Python diagnostic mutant caught"
  fi
  rm -rf "$m"
}
check_no_python_notice

# M2: a broken time_mask_patterns.py (SyntaxError) must still exit 0: the import is deferred
# into main()'s try, and the operator-visible diagnostic is part of the assertion.
assert_fail_open_diagnostic() {
  local hook="$1" fire_log="$2" json diagnostic rc
  json=$(payload remember "$MASKED")
  diagnostic=$(printf '%s' "$json" | MOGUI_HOOK_FIRE_LOG="$fire_log" MOGUI_TIME_MASK_OPS_ROOT="$T" "$hook" 2>&1 >/dev/null)
  rc=$?
  [ "$rc" -eq 0 ] && [ "$diagnostic" = "time-mask-warn: skipped (SyntaxError)" ]
}

check_broken_patterns() {
  local m; m=$(mktemp -d)
  cp "$D/time-mask-warn.sh" "$D/time_mask_warn.py" "$m/"
  { cat "$D/time_mask_patterns.py"; printf '\nthis is not valid python (((\n'; } > "$m/time_mask_patterns.py"
  chmod +x "$m/time-mask-warn.sh"
  if assert_fail_open_diagnostic "$m/time-mask-warn.sh" "$T/fire-mutant.jsonl"; then
    echo "  ok:   broken time_mask_patterns.py, exit 0 with one fail-open diagnostic"
  else
    echo "  FAIL: broken time_mask_patterns.py did not produce the expected diagnostic"; F=1
  fi
  rm -rf "$m"
}
check_broken_patterns

# M2: removing the fail-open diagnostic must make the same assertion fail.
check_diagnostic_mutant() {
  local m; m=$(mktemp -d)
  cp "$D/time-mask-warn.sh" "$D/time_mask_warn.py" "$D/time_mask_patterns.py" "$m/"
  { cat "$D/time_mask_patterns.py"; printf '\nthis is not valid python (((\n'; } > "$m/time_mask_patterns.py"
  sed '/print(f"time-mask-warn: skipped ({type(exc).__name__})", file=sys.stderr)/d' \
    "$D/time_mask_warn.py" > "$m/time_mask_warn.mutant.py"
  mv "$m/time_mask_warn.mutant.py" "$m/time_mask_warn.py"
  chmod +x "$m/time-mask-warn.sh"
  if assert_fail_open_diagnostic "$m/time-mask-warn.sh" "$T/fire-diagnostic-mutant.jsonl"; then
    echo "  FAIL: fail-open diagnostic mutant survived the assertion"; F=1
  else
    echo "  ok:   fail-open diagnostic mutant caught"
  fi
  rm -rf "$m"
}
check_diagnostic_mutant

# M2: a bad MOGUI_PYTHON must fall back to python3, which then runs the hook: a bd write
# with a masked time is still denied (exit 2), which a wrapper that ran nothing could not show.
json=$(payload remember "$MASKED")
printf '%s' "$json" | MOGUI_PYTHON=/nonexistent/no-such-python MOGUI_HOOK_FIRE_LOG="$T/fire-badpy.jsonl" MOGUI_TIME_MASK_OPS_ROOT="$T" "$H" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 2 ]; then
  echo "  ok:   bad MOGUI_PYTHON falls back to python3, which denies (exit 2)"
else
  echo "  FAIL: bad MOGUI_PYTHON rc=$rc"; F=1
fi

# M3: bd forms beyond the first round's flag set.
expect_deny "bd create (positional title)" create_positional_title "$MASKED"
expect_clean "bd create (positional title, exact)" create_positional_title "$EXACT"
expect_deny "bd create -d" create_dash_d "$MASKED"
expect_deny "bd close -r" close_dash_r "$MASKED"
expect_deny "bd remember after a newline" remember_after_newline "$MASKED"
run_hook remember_unbalanced_quote "$MASKED"
if [ "$RC" -eq 2 ] && [ -z "$STDOUT" ] && printf '%s' "$STDERR" | grep -qF -- "BLOCKED: bd remember: masked time '$MASKED'" \
   && printf '%s' "$STDERR" | grep -qF -- "time-mask-warn: skipped (ValueError)"; then
  echo "  ok:   bd remember after an unbalanced quote is denied and reports the skipped segment"
else
  echo "  FAIL: unbalanced-quote fallback diagnostic rc=$RC stderr='$STDERR' stdout='$STDOUT'"; F=1
fi
expect_deny "bd remember after an inline hash" remember_hash "$MASKED"
expect_deny "bd remember (VAR=value env prefix)" remember_env_prefix "$MASKED"
expect_deny "bd close --reason=value" remember_flag_equals "$MASKED"
expect_deny "bd remember (absolute path to bd)" remember_abs_path "$MASKED"

# M4: a Bash command over the scan size cap is skipped, not scanned (fails open).
expect_clean "Oversized Bash command (over the scan cap) is skipped" oversized_command_skipped "$MASKED"
expect_clean "Oversized Write content is skipped" oversized_write "$MASKED"
expect_clean "Oversized Edit new_string is skipped" oversized_edit "$MASKED"
expect_clean "Oversized --body-file content is skipped" oversized_bodyfile "$MASKED"

# M4: a large but under-cap Bash command is still scanned (its bd write is denied) and finishes quickly.
start_ts=$(date +%s)
run_hook large_command_under_cap_fast "$MASKED"
end_ts=$(date +%s)
elapsed=$(( end_ts - start_ts ))
if [ "$RC" -eq 2 ] && [ "$elapsed" -le 5 ] && printf '%s' "$STDERR" | grep -qF -- "$MASKED"; then
  echo "  ok:   large (under-cap) Bash command still scanned and denied in ${elapsed}s"
else
  echo "  FAIL: large command rc=$RC elapsed=${elapsed}s stderr='$STDERR'"; F=1
fi

# L1: findings are capped to the first 5 plus a count of the rest, on the deny and the warn path.
run_hook remember_many_matches "$MASKED"
printed=$(printf '%s' "$STDERR" | grep -c '^\[time-mask-warn\] BLOCKED: ')
if [ "$RC" -eq 2 ] && [ "$printed" -eq 5 ] && printf '%s' "$STDERR" | grep -q '^\[time-mask-warn\] ...and 2 more masked time'; then
  echo "  ok:   deny findings capped to first 5 plus a count"
else
  echo "  FAIL: deny findings cap rc=$RC printed=$printed stderr='$STDERR'"; F=1
fi
run_hook orca_many_matches "$MASKED"
printed=$(printf '%s' "$STDERR" | grep -c '^\[time-mask-warn\]')
if [ "$RC" -eq 0 ] && [ "$printed" -eq 6 ] && printf '%s' "$STDERR" | grep -q 'and 2 more masked time'; then
  echo "  ok:   warn findings capped to first 5 plus a count"
else
  echo "  FAIL: warn findings cap rc=$RC printed=$printed stderr='$STDERR'"; F=1
fi

# L2: every call logs one event line to the fire log.
rm -f "$T/fire.jsonl"
run_hook remember "$MASKED"
if [ -s "$T/fire.jsonl" ] && tail -1 "$T/fire.jsonl" | grep -q '"hook": "time-mask-warn"'; then
  echo "  ok:   fire-log event line written"
else
  echo "  FAIL: fire-log event line missing after a call"; F=1
fi

# M1 (default root): with MOGUI_TIME_MASK_OPS_ROOT unset, the hook must still derive the
# scope root from its own file location, two levels above scripts/hooks/, and still flag
# a memory/ path there under a master-style cwd ("/", not the repo). Edit never reads the
# file, so no fixture needs to exist on disk.
check_default_root_master_cwd() {
  local saved_root="$MOGUI_TIME_MASK_OPS_ROOT"
  unset MOGUI_TIME_MASK_OPS_ROOT
  local repo_root fixture json out rc
  repo_root="$(cd "$D/../.." && pwd)"
  fixture="$repo_root/memory/.time-mask-warn-r3-default-root-check.md"
  json=$(python3 - "$fixture" "$MASKED" <<'PY'
import json, sys
path, text = sys.argv[1], sys.argv[2]
print(json.dumps({"tool_name": "Edit", "tool_input": {"file_path": path, "old_string": "old line", "new_string": text}, "cwd": "/"}))
PY
)
  out=$(printf '%s' "$json" | MOGUI_HOOK_FIRE_LOG="$T/fire-default-root.jsonl" "$H" 2>/dev/null)
  rc=$?
  export MOGUI_TIME_MASK_OPS_ROOT="$saved_root"
  if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q '"additionalContext"'; then
    echo "  ok:   default OPS_ROOT (variable unset), master-style cwd, still flags memory/ under the real repo"
  else
    echo "  FAIL: default OPS_ROOT row rc=$rc out='$out'"; F=1
  fi
}
check_default_root_master_cwd

# L3 (exit code): the hook's own exit code, checked directly against the Python script
# with the wrapper omitted, which passes exit 2 through and turns every other status
# into 0. Only a deny exits 2; a direct sys.exit(2) mutant on a warn surface must fail
# this check.
check_direct_exit_code() { # label kind text [want_rc]
  local label="$1" kind="$2" text="$3" want="${4:-0}"
  local json rc
  json=$(payload "$kind" "$text")
  printf '%s' "$json" | MOGUI_HOOK_FIRE_LOG="$T/fire-direct.jsonl" python3 "$D/time_mask_warn.py" >/dev/null 2>&1
  rc=$?
  if [ "$rc" -eq "$want" ]; then
    echo "  ok:   direct Python exit code $want for $label"
  else
    echo "  FAIL: direct Python exit code for $label rc=$rc want=$want"; F=1
  fi
}
check_direct_exit_code "a warning input" orca_send_body "$MASKED"
check_direct_exit_code "a blocking input" remember "$MASKED" 2
check_direct_exit_code "a clean input" remember "$EXACT"
direct_rc=$(printf 'not json' | MOGUI_HOOK_FIRE_LOG="$T/fire-direct.jsonl" python3 "$D/time_mask_warn.py" >/dev/null 2>&1; echo $?)
if [ "$direct_rc" -eq 0 ]; then
  echo "  ok:   direct Python exit code 0 for malformed JSON"
else
  echo "  FAIL: direct Python exit code for malformed JSON rc=$direct_rc"; F=1
fi

check_exit2_mutant() {
  local m; m=$(mktemp -d)
  cp "$D/time_mask_patterns.py" "$m/"
  sed 's/print(json.dumps(output, ensure_ascii=False))/print(json.dumps(output, ensure_ascii=False))\n            sys.exit(2)/' \
    "$D/time_mask_warn.py" > "$m/time_mask_warn.py"
  local json rc
  json=$(payload orca_send_body "$MASKED")
  printf '%s' "$json" | MOGUI_HOOK_FIRE_LOG="$T/fire-exit2.jsonl" MOGUI_TIME_MASK_OPS_ROOT="$T" python3 "$m/time_mask_warn.py" >/dev/null 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "  FAIL: sys.exit(2) mutant not caught by the direct exit-code check (rc=0, wrapper not involved here)"; F=1
  else
    echo "  ok:   sys.exit(2) mutant caught by the direct exit-code check (rc=$rc)"
  fi
  rm -rf "$m"
}
check_exit2_mutant

# Failability: a mutant that removes one surface loses only that surface's finding; a
# control row on a different surface must still warn, so a broken mutant can't pass vacuously.
mutate() { # label sed-expr probe_kind control_kind
  local label="$1" expr="$2" probe="$3" control="$4"
  local m; m=$(mktemp -d)
  cp "$D/time-mask-warn.sh" "$D/time_mask_patterns.py" "$m/"
  sed "$expr" "$D/time_mask_warn.py" > "$m/time_mask_warn.py"
  chmod +x "$m/time-mask-warn.sh"

  local json out
  json=$(payload "$probe" "$MASKED")
  out=$(printf '%s' "$json" | MOGUI_HOOK_FIRE_LOG="$T/fire-mutant.jsonl" MOGUI_TIME_MASK_OPS_ROOT="$T" "$m/time-mask-warn.sh" 2>&1 1>/dev/null)
  if printf '%s' "$out" | grep -qF -- "$MASKED"; then
    echo "  FAIL: mutant '$label' still flags its own surface ($probe)"; F=1
  else
    echo "  ok:   mutant '$label' loses its own surface ($probe)"
  fi

  json=$(payload "$control" "$MASKED")
  out=$(printf '%s' "$json" | MOGUI_HOOK_FIRE_LOG="$T/fire-mutant.jsonl" MOGUI_TIME_MASK_OPS_ROOT="$T" "$m/time-mask-warn.sh" 2>&1 1>/dev/null)
  if printf '%s' "$out" | grep -qF -- "$MASKED"; then
    echo "  ok:   mutant '$label' control ($control) still flags"
  else
    echo "  FAIL: mutant '$label' also silenced control ($control): $out"; F=1
  fi
  rm -rf "$m"
}

mutate_size_cap() { # label sed-expr probe_kind
  local label="$1" expr="$2" probe="$3"
  local m; m=$(mktemp -d)
  cp "$D/time-mask-warn.sh" "$D/time_mask_patterns.py" "$m/"
  sed "$expr" "$D/time_mask_warn.py" > "$m/time_mask_warn.py"
  chmod +x "$m/time-mask-warn.sh"

  local json out
  json=$(payload "$probe" "$MASKED")
  out=$(printf '%s' "$json" | MOGUI_HOOK_FIRE_LOG="$T/fire-mutant.jsonl" MOGUI_TIME_MASK_OPS_ROOT="$T" "$m/time-mask-warn.sh" 2>&1 1>/dev/null)
  if printf '%s' "$out" | grep -qF -- "$MASKED"; then
    echo "  ok:   mutant '$label' removes the size cap and is caught ($probe)"
  else
    echo "  FAIL: mutant '$label' stayed fail-open ($probe)"; F=1
  fi

  json=$(payload remember "$MASKED")
  out=$(printf '%s' "$json" | MOGUI_HOOK_FIRE_LOG="$T/fire-mutant.jsonl" MOGUI_TIME_MASK_OPS_ROOT="$T" "$m/time-mask-warn.sh" 2>&1 1>/dev/null)
  if printf '%s' "$out" | grep -qF -- "$MASKED"; then
    echo "  ok:   mutant '$label' control still flags"
  else
    echo "  FAIL: mutant '$label' control lost its finding"; F=1
  fi
  rm -rf "$m"
}

mutate "bd comments add"      's/sub == "comments" and len(args) >= 2 and args\[1\] == "add"/False/'    comments_add       remember
mutate "bd remember"          's/elif sub == "remember":/elif False:/'                                    remember           close_reason
mutate "bd close --reason"    's/elif sub == "close":/elif False:/'                                       close_reason       remember
mutate "bd create --title"    's/flag_values(rest, "--title")/[]/'                                       create_title       update_notes
mutate "bd ... --description" 's/flag_values(rest, "--description")/[]/'                                 create_description update_notes
mutate "bd ... --notes"       's/flag_values(rest, "--notes")/[]/'                                        update_notes       update_append_notes
mutate "bd ... --append-notes" 's/flag_values(rest, "--append-notes")/[]/'                                update_append_notes update_notes
mutate "orca ... --body"      's/flag_values(rest, "--body")/[]/'                                         orca_send_body     orca_reply_text
mutate "orca ... --text"      's/flag_values(rest, "--text")/[]/'                                         orca_reply_text    orca_send_body
mutate "orca ... --body-file" 's/flag_values(rest, "--body-file")/[]/'                                    orca_bodyfile      orca_send_body
mutate "Write"                's/elif tool_name == "Write":/elif False:/'                                 write_memory       edit_memory
mutate "Edit"                 's/elif tool_name == "Edit":/elif False:/'                                  edit_memory        write_memory
mutate "unbalanced quote segment recovery" 's/return _fallback_segments(command)/return []/'                  remember_unbalanced_quote remember
mutate "inline hash comment handling" 's/lexer.commenters = ""/lexer.commenters = "#"/'                   remember_hash       remember
mutate "bd create (positional title)" 's/sub == "create" and rest and not rest\[0\]\.startswith("-")/False/' create_positional_title update_notes
mutate "bd create -d"         's/flag_values(rest, "-d")/[]/'                                             create_dash_d      update_notes
mutate "bd close -r"          's/flag_values(rest, "-r")/[]/'                                              close_dash_r       remember
mutate "bd close --reason=value" 's/flag_values(rest, "--reason")/[]/'                                     remember_flag_equals remember
mutate_size_cap "Write size cap"     's/len(content) > MAX_SCAN_CHARS/False/'               oversized_write
mutate_size_cap "Edit size cap"      's/len(new_string) > MAX_SCAN_CHARS/False/'            oversized_edit
mutate_size_cap "body-file size cap" 's/os.path.getsize(path) > MAX_SCAN_CHARS/False/'      oversized_bodyfile
mutate "bd note"              's/elif sub == "note":/elif False:/'                                        note               remember
mutate "git commit -m"        's/texts = \[(m, "git commit -m") for m in messages\]/texts = []/'          commit_m           commit_file
mutate "git commit -F"        's/content = read_capped(place)/content = None/'                             commit_file        commit_m
mutate "git -C dir for -F"    's/base = os.path.join(cwd, \*dirs)/base = cwd/'                               commit_dir_file    commit_file
mutate "git --work-tree for -F" 's/places.append(os.path.join(base, work_tree, path))/pass/'                commit_work_tree   commit_file
mutate "git commit -am cluster" 's/^COMMIT_VALUE_SHORTS = .*/COMMIT_VALUE_SHORTS = ""/'                   commit_am          commit_amend_message_eq

# The deny rows must be failable: a hook that only warns on bd, or a wrapper that drops
# exit 2, makes a masked bd write exit 0, which expect_deny rejects.
check_deny_mutant() { # label sed-expr-for-py sed-expr-for-wrapper
  local m; m=$(mktemp -d)
  cp "$D/time_mask_patterns.py" "$m/"
  sed "$2" "$D/time_mask_warn.py" > "$m/time_mask_warn.py"
  sed "$3" "$D/time-mask-warn.sh" > "$m/time-mask-warn.sh"
  chmod +x "$m/time-mask-warn.sh"
  local json rc
  json=$(payload remember "$MASKED")
  printf '%s' "$json" | MOGUI_HOOK_FIRE_LOG="$T/fire-mutant.jsonl" MOGUI_TIME_MASK_OPS_ROOT="$T" "$m/time-mask-warn.sh" >/dev/null 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "  ok:   mutant '$1' caught: a masked bd write exits 0, so the deny rows fail"
  else
    echo "  FAIL: mutant '$1' still exits $rc (mutant ineffective)"; F=1
  fi
  rm -rf "$m"
}
check_deny_mutant "bd and git only warn" 's/^BLOCKING_COMMANDS = .*/BLOCKING_COMMANDS = ()/' 's/^$//'
check_deny_mutant "wrapper drops exit 2" 's/^$//' 's/^\[ "\$?" -eq 2 \] && exit 2$//'

check_fallback_diagnostic_mutant() {
  local m; m=$(mktemp -d)
  cp "$D/time-mask-warn.sh" "$D/time_mask_patterns.py" "$m/"
  sed '/print("time-mask-warn: skipped (ValueError)", file=sys.stderr)/d' "$D/time_mask_warn.py" > "$m/time_mask_warn.py"
  chmod +x "$m/time-mask-warn.sh"
  local json out
  json=$(payload remember_unbalanced_quote "$MASKED")
  out=$(printf '%s' "$json" | MOGUI_HOOK_FIRE_LOG="$T/fire-mutant.jsonl" MOGUI_TIME_MASK_OPS_ROOT="$T" "$m/time-mask-warn.sh" 2>&1 1>/dev/null)
  if printf '%s' "$out" | grep -qF -- "time-mask-warn: skipped (ValueError)"; then
    echo "  FAIL: unbalanced-quote diagnostic mutant retained the skip notice"; F=1
  else
    echo "  ok:   unbalanced-quote diagnostic mutant caught"
  fi
  rm -rf "$m"
}
check_fallback_diagnostic_mutant

# H1: a hook that also emits a block decision must be caught by expect_flag/expect_clean's
# no-block assertion.
check_block_decision_mutant() {
  local m; m=$(mktemp -d)
  cp "$D/time-mask-warn.sh" "$D/time_mask_patterns.py" "$m/"
  sed 's/print(json.dumps(output, ensure_ascii=False))/output["permissionDecision"] = "deny"\n            output["decision"] = "block"\n            print(json.dumps(output, ensure_ascii=False))/' \
    "$D/time_mask_warn.py" > "$m/time_mask_warn.py"
  chmod +x "$m/time-mask-warn.sh"

  local saved_H="$H"
  H="$m/time-mask-warn.sh"
  run_hook orca_send_body "$MASKED"
  if assert_no_block; then
    echo "  FAIL: deny-decision mutant was not caught (stdout carries a block key, assertion still passed)"; F=1
  else
    echo "  ok:   deny-decision mutant caught: no-block assertion correctly fails"
  fi
  H="$saved_H"
  rm -rf "$m"
}
check_block_decision_mutant

# L2: the fire-log check above must catch a mutant that disables log_event entirely.
check_no_log_mutant() {
  local m; m=$(mktemp -d)
  cp "$D/time-mask-warn.sh" "$D/time_mask_patterns.py" "$m/"
  sed -E "s/^(def log_event\(.*\):)$/\1\n    return/" \
    "$D/time_mask_warn.py" > "$m/time_mask_warn.py"
  chmod +x "$m/time-mask-warn.sh"
  rm -f "$T/fire-nolog.jsonl"
  local json
  json=$(payload remember "$MASKED")
  printf '%s' "$json" | MOGUI_HOOK_FIRE_LOG="$T/fire-nolog.jsonl" MOGUI_TIME_MASK_OPS_ROOT="$T" "$m/time-mask-warn.sh" >/dev/null 2>&1
  if [ -s "$T/fire-nolog.jsonl" ]; then
    echo "  FAIL: no-log mutant still wrote a fire-log line (mutant ineffective)"; F=1
  else
    echo "  ok:   no-log mutant caught: fire-log line missing as expected"
  fi
  rm -rf "$m"
}
check_no_log_mutant

[ "$F" -eq 0 ] && echo "test-time-mask-warn: all passed" || echo "test-time-mask-warn: FAILED"
exit "$F"
