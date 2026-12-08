#!/bin/bash
# Regression checks for --resume-reattach-settings: a resume command
# recorded for a claude worker carries its write-root guard only through
# --settings. A resume path that resends the bare resumeCommand silently
# loses that guard. classify_resume_command (scripts/dispatch) finds the
# claude invocation anywhere in a "cd ... && agent ..." chain, matches
# --settings as a whole word rather than a substring, and refuses by name
# any shape it does not recognise. This mode re-attaches the flag when it is
# missing from a claude command, passes a command through unchanged when it
# already names the dispatch-owned --settings file or is not a claude command,
# and refuses by name when the guard cannot be verified or regenerated.
# --dispatch-id and --worktree-path are required whenever a Claude settings
# file must be verified or regenerated; a non-claude command needs neither.
#
# The mode is a dedicated top-level CLI early exit, reached before any
# contract/gate work, so these cases invoke the real dispatch binary
# directly with a scratch MOGUI_STATE_DIR rather than extracting a function.
set -eu

dispatch=$(cd "$(dirname "$0")" && pwd)/dispatch
dispatch=${1:-$dispatch}
CWD_BEFORE="$(ls -A)"

TMP_BASE="${TMPDIR:-/tmp}"
SESS_ID="sess_123"
SESS_CMD="claude --resume $SESS_ID"
NONCLAUDE_CMD="codex resume $SESS_ID"
ALREADY_SETTINGS="/elsewhere/already.json"
NONEXISTENT_WT="/nonexistent"

new_work() {
  local suffix="$1" work
  work="$TMP_BASE/mogui-dispatch-resume-settings-$suffix.$$"
  mkdir -p "$work/worktree" "$work/state"
  printf '%s\n' "$work"
}

# --- Case: Orca's measured "cd '<worktree>' && claude --resume ID" shape ---
cd_chain_reattach_test() (
  set +e
  local work out status cmd

  work=$(new_work cd-chain)
  trap 'rm -rf "$work"' EXIT
  cmd="cd '$work/worktree' && claude --resume '$SESS_ID'"

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_cd_chain \
    --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: cd-chain reattach case should exit 0" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  case "$out" in
    "$cmd --settings "*) ;;
    *) echo "FAIL: output does not re-attach --settings to the claude segment of a cd chain" >&2; printf '%s\n' "$out" >&2; return 1;;
  esac
  echo "ok   : failability: removing classify_resume_command's cd-chain handling drops --settings re-attachment"
)
cd_chain_reattach_test || exit 1

# --- Case: an env-prefixed claude invocation still gets --settings ---
env_prefix_reattach_test() (
  set +e
  local work out status cmd

  work=$(new_work env-prefix)
  trap 'rm -rf "$work"' EXIT
  cmd="env FOO=1 $SESS_CMD"

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_env_prefix \
    --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: env-prefixed reattach case should exit 0" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  case "$out" in
    "$cmd --settings "*) ;;
    *) echo "FAIL: output does not re-attach --settings after an env-prefixed claude command" >&2; printf '%s\n' "$out" >&2; return 1;;
  esac
  echo "ok   : failability: removing classify_resume_command's env-prefix handling drops --settings re-attachment"
)
env_prefix_reattach_test || exit 1

# --- Case: a quoted/absolute claude binary path is still recognised ---
quoted_binary_path_reattach_test() (
  set +e
  local work out status cmd

  work=$(new_work quoted-binary)
  trap 'rm -rf "$work"' EXIT
  cmd="'/opt/bin/claude' --resume '$SESS_ID'"

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_quoted_binary \
    --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: quoted-binary-path reattach case should exit 0" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  case "$out" in
    "$cmd --settings "*) ;;
    *) echo "FAIL: output does not re-attach --settings after a quoted absolute claude path" >&2; printf '%s\n' "$out" >&2; return 1;;
  esac
  echo "ok   : failability: removing basename matching for an absolute Claude path drops --settings re-attachment"
)
quoted_binary_path_reattach_test || exit 1

# --- Case: --settings as a substring of another token is not an existing guard ---
settings_substring_reattach_test() (
  set +e
  local work out status cmd

  work=$(new_work settings-substring)
  trap 'rm -rf "$work"' EXIT
  cmd="claude --resume sess_--settings-x"

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_settings_substring \
    --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: settings-substring case should exit 0" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  case "$out" in
    "$cmd --settings "*) ;;
    *) echo "FAIL: a session id containing --settings as a substring was treated as an existing guard" >&2; printf '%s\n' "$out" >&2; return 1;;
  esac
  echo "ok   : failability: matching a settings substring instead of a whole token would skip --settings re-attachment"
)
settings_substring_reattach_test || exit 1

# --- Case: an arbitrary existing settings path is refused ------------------
untrusted_settings_refuses_test() (
  set +e
  local work out status cmd

  work=$(new_work untrusted-settings)
  trap 'rm -rf "$work"' EXIT
  cmd="$SESS_CMD --settings $work/empty.json"
  printf '%s\n' '{}' > "$work/empty.json"

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_untrusted_settings \
    --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -eq 0 ] || ! printf '%s\n' "$out" | grep -qF 'dispatch-owned settings file'; then
    echo "FAIL: an arbitrary --settings path should refuse instead of passing through" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: accepting any --settings operand would restore the 95404757 resume guard bypass"
)
untrusted_settings_refuses_test || exit 1

# --- Case: shell substitution in a cd segment is refused -------------------
cd_substitution_refuses_test() (
  set +e
  local work out status cmd marker

  work=$(new_work cd-substitution)
  marker="$work/pwned"
  trap 'rm -rf "$work"' EXIT
  cmd="cd \"\$(touch '$marker')\" && $SESS_CMD"

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_cd_substitution \
    --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -eq 0 ] || [ -e "$marker" ] || ! printf '%s\n' "$out" | grep -qF 'shell expansion'; then
    echo "FAIL: a cd command substitution should refuse without executing the substitution" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: allowing shell expansion in a cd segment would restore the 95404757 resume-path substitution bypass"
)
cd_substitution_refuses_test || exit 1

# --- Case: a command that already names the dispatch-owned --settings file passes through unchanged ---
already_has_settings_test() (
  set +e
  local work out status cmd settings_file

  work=$(new_work present)
  trap 'rm -rf "$work"' EXIT
  settings_file="$work/state/worker-settings/resume-disp_present.json"
  cmd="$SESS_CMD --settings $settings_file"

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" \
    --dispatch-id disp_present --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -ne 0 ] || [ "$out" != "$cmd" ] || [ ! -f "$settings_file" ] \
      || ! grep -qF "$work/worktree" "$settings_file"; then
    echo "FAIL: a dispatch-owned --settings file should pass through with a regenerated guard" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: accepting a wrong settings path or skipping guard regeneration would fail the dispatch-owned file and worktree checks"
)
already_has_settings_test || exit 1

# --- Case: a non-claude resume command passes through unchanged ---
non_claude_passthrough_test() (
  set +e
  local work out status

  work=$(new_work nonclaude)
  trap 'rm -rf "$work"' EXIT

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$NONCLAUDE_CMD" --dispatch-id disp_codex \
    --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -ne 0 ] || [ "$out" != "$NONCLAUDE_CMD" ]; then
    echo "FAIL: a non-claude resume command should pass through unchanged" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: treating every agent as Claude would rewrite a non-claude resume command"
)
non_claude_passthrough_test || exit 1

# --- Case: a non-claude command needs neither --dispatch-id nor --worktree-path ---
# claude is the only runtime write_worker_settings guards; requiring the
# flags that exist only to support it for every runtime would refuse a
# codex/agy/etc. resume that never had a --settings concept to begin with.
non_claude_needs_no_flags_test() (
  set +e
  local out status

  out=$(MOGUI_STATE_DIR="$TMP_BASE" "$dispatch" --resume-reattach-settings \
    --resume-command "$NONCLAUDE_CMD" 2>&1)
  status=$?
  if [ "$status" -ne 0 ] || [ "$out" != "$NONCLAUDE_CMD" ]; then
    echo "FAIL: a non-claude resume command should not require --dispatch-id or --worktree-path" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: requiring Claude-only resume flags for every agent would reject this non-claude command"
)
non_claude_needs_no_flags_test || exit 1

# --- Case: an existing settings file cannot be verified without task identity ---
claude_already_guarded_needs_flags_test() (
  set +e
  local out status cmd

  cmd="$SESS_CMD --settings $ALREADY_SETTINGS"
  out=$(MOGUI_STATE_DIR="$TMP_BASE" "$dispatch" --resume-reattach-settings --resume-command "$cmd" 2>&1)
  status=$?
  if [ "$status" -eq 0 ] || ! printf '%s\n' "$out" | grep -qF -- '--dispatch-id'; then
    echo "FAIL: an existing settings file should require --dispatch-id to prove task ownership" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: skipping task identity would accept an unverified existing settings file"
)
claude_already_guarded_needs_flags_test || exit 1

# --- Case: unable to regenerate the guard refuses by name, naming --settings ---
cannot_regenerate_refuses_test() (
  set +e
  local work out status

  work=$(new_work norootpath)
  rm -rf "$work/worktree"
  trap 'rm -rf "$work"' EXIT

  # write_worker_settings refuses a non-absolute write root; passing a
  # relative path here is the simplest way to make regeneration fail.
  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$SESS_CMD" --dispatch-id disp_norootpath \
    --worktree-path "relative/worktree" 2>&1)
  status=$?
  if [ "$status" -eq 0 ]; then
    echo "FAIL: an unregenerable guard should refuse, not exit 0" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  if ! printf '%s\n' "$out" | grep -q -- '--settings'; then
    echo "FAIL: refusal does not name --settings as the missing flag" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: accepting an unregenerable write-root guard would resume without --settings · rc=$status"
)
cannot_regenerate_refuses_test || exit 1

# --- Case: a claude command missing --worktree-path refuses, naming the flag ---
missing_worktree_path_test() (
  set +e
  local out status

  out=$(MOGUI_STATE_DIR="$TMP_BASE" "$dispatch" --resume-reattach-settings \
    --resume-command "$SESS_CMD" --dispatch-id disp_x 2>&1)
  status=$?
  if [ "$status" -eq 0 ] || ! printf '%s\n' "$out" | grep -qF -- '--worktree-path'; then
    echo "FAIL: a claude command missing --worktree-path should refuse, naming the flag" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: skipping the worktree-path precondition would attempt guard regeneration without a root"
)
missing_worktree_path_test || exit 1

# --- Case: a claude command missing --dispatch-id refuses, naming the flag ---
missing_dispatch_id_test() (
  set +e
  local work out status

  work=$(new_work missing-dispatch-id)
  trap 'rm -rf "$work"' EXIT

  out=$(MOGUI_STATE_DIR="$TMP_BASE" "$dispatch" --resume-reattach-settings \
    --resume-command "$SESS_CMD" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -eq 0 ] || ! printf '%s\n' "$out" | grep -qF -- '--dispatch-id'; then
    echo "FAIL: a claude command missing --dispatch-id should refuse, naming the flag" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: skipping the dispatch-id precondition would create an unowned resume guard"
)
missing_dispatch_id_test || exit 1

# --- Case: an unrecognised shape refuses by name instead of guessing ---
unrecognized_shape_refuses_test() (
  set +e
  local out status cmd

  cmd="rm -rf / && $SESS_CMD"
  out=$(MOGUI_STATE_DIR="$TMP_BASE" "$dispatch" --resume-reattach-settings --resume-command "$cmd" \
    --dispatch-id disp_unrecognized --worktree-path "$NONEXISTENT_WT" 2>&1)
  status=$?
  if [ "$status" -eq 0 ]; then
    echo "FAIL: an unrecognised resume command shape should refuse, not exit 0" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  if ! printf '%s\n' "$out" | grep -qF "'rm'"; then
    echo "FAIL: refusal does not name the unrecognised command word" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: accepting an unrecognised command shape would resume through an unguarded shell · rc=$status"
)
unrecognized_shape_refuses_test || exit 1

# --- Case: a '#' would start a shell comment and is refused outright ---
hash_comment_refuses_test() (
  set +e
  local out status cmd

  cmd="$SESS_CMD # trailing note"
  out=$(MOGUI_STATE_DIR="$TMP_BASE" "$dispatch" --resume-reattach-settings --resume-command "$cmd" \
    --dispatch-id disp_hash --worktree-path "$NONEXISTENT_WT" 2>&1)
  status=$?
  if [ "$status" -eq 0 ]; then
    echo "FAIL: a '#' in the resume command should refuse, not exit 0" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  if ! printf '%s\n' "$out" | grep -qF "'#'"; then
    echo "FAIL: refusal does not name the '#' as the reason" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: accepting a '#' would let shell comment parsing alter the recorded command · rc=$status"
)
hash_comment_refuses_test || exit 1

# --- Case: a '--' in the claude segment changes flag parsing and is refused ---
double_dash_refuses_test() (
  set +e
  local out status cmd

  cmd="$SESS_CMD -- --settings $ALREADY_SETTINGS"
  out=$(MOGUI_STATE_DIR="$TMP_BASE" "$dispatch" --resume-reattach-settings --resume-command "$cmd" \
    --dispatch-id disp_doubledash --worktree-path "$NONEXISTENT_WT" 2>&1)
  status=$?
  if [ "$status" -eq 0 ]; then
    echo "FAIL: a '--' in the claude invocation should refuse, not exit 0" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  if ! printf '%s\n' "$out" | grep -qF -- "'--'"; then
    echo "FAIL: refusal does not name the '--' as the reason" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: accepting '--' would trust a flag after the argument boundary · rc=$status"
)
double_dash_refuses_test || exit 1

CWD_AFTER="$(ls -A)"
if [ "$CWD_BEFORE" != "$CWD_AFTER" ]; then
  echo "FAIL: the run added files to the working directory" >&2
  exit 1
fi
echo "ok   : the run leaves the working directory unchanged"

echo "dispatch resume-reattach-settings regression tests passed"
