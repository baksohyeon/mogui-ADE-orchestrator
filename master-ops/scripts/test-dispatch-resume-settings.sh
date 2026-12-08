#!/bin/bash
# Regression checks for --resume-reattach-settings: a recorded resume command
# is input data only. Dispatch strictly extracts the session id and optional cd
# path, matches them to ledger fields, regenerates the owned settings file, and
# builds a fresh `cd ... && claude --resume ... --settings ...` command. It
# refuses environment prefixes, executable paths, unknown flags, and any shape
# whose values could swallow --settings.
#
# The mode is a dedicated top-level CLI early exit, reached before any
# contract/gate work, so these cases invoke the real dispatch binary
# directly with a scratch MOGUI_STATE_DIR rather than extracting a function.
set -eu

dispatch=$(cd "$(dirname "$0")" && pwd)/dispatch
dispatch=${1:-$dispatch}
CWD_BEFORE="$(ls -A)"
MCP_CONFIG="$(dirname "$dispatch")/../templates/mcp-servers.json"

TMP_BASE="${TMPDIR:-/tmp}"
SESS_ID="sess_123"
SESS_CMD="claude --resume $SESS_ID"
MODEL_ID="claude-haiku-4-5-20251001"
NONCLAUDE_CMD="codex resume $SESS_ID"
ALREADY_SETTINGS="/elsewhere/already.json"
NONEXISTENT_WT="/nonexistent"

new_work() {
  local suffix="$1" work
  work="$TMP_BASE/mogui-dispatch-resume-settings-$suffix.$$"
  mkdir -p "$work/worktree" "$work/state"
  printf '%s\n' "$work"
}

baseline_bypass_rows_test() (
  set +e
  local work base_dispatch base_round5_dispatch out status settings_file settings_cmd env_cmd

  work=$(new_work baseline)
  trap 'rm -rf "$work"' EXIT
  mkdir -p "$work/hooks"
  cp "$(dirname "$dispatch")/hooks/product-path-guard.sh" "$work/hooks/"
  cp "$(dirname "$dispatch")/approval-prompt-markers.txt" "$work/"
  chmod +x "$work/hooks/product-path-guard.sh"
  base_dispatch="$work/dispatch-9e909d80"
  base_tree_path=$(printf 'master-ops\057scripts\057dispatch')
  if ! git show "9e909d80:$base_tree_path" >"$base_dispatch" 2>/dev/null; then
    echo "ok   : baseline row deferred: 9e909d80 is unavailable in this rendered checkout; the source checkout exercises both bypasses"
    return 0
  fi
  base_round5_dispatch="$work/dispatch-9b971109"
  if ! git show "9b971109:$base_tree_path" >"$base_round5_dispatch" 2>/dev/null; then
    echo "ok   : baseline row deferred: 9b971109 is unavailable in this rendered checkout; the source checkout exercises the model and MCP rows"
    return 0
  fi
  chmod +x "$base_dispatch"
  chmod +x "$base_round5_dispatch"

  settings_file="$work/state/worker-settings/resume-baseline-settings.json"
  settings_cmd="$SESS_CMD --append-system-prompt --settings $settings_file"
  out=$(MOGUI_STATE_DIR="$work/state" "$base_dispatch" --resume-reattach-settings \
    --resume-command "$settings_cmd" --dispatch-id baseline-settings \
    --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: 9e909d80 baseline did not expose --append-system-prompt swallowing --settings" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi

  env_cmd="PATH=/tmp/evil $SESS_CMD"
  out=$(MOGUI_STATE_DIR="$work/state" "$base_dispatch" --resume-reattach-settings \
    --resume-command "$env_cmd" --dispatch-id baseline-env \
    --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: 9e909d80 baseline did not expose the environment-prefix bypass" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: both round-five bypass rows fail against the 9e909d80 dispatch baseline"

  settings_cmd="$SESS_CMD --model $MODEL_ID --mcp-config $MCP_CONFIG"
  out=$(MOGUI_STATE_DIR="$work/state" "$base_round5_dispatch" --resume-reattach-settings \
    --resume-command "$settings_cmd" --dispatch-id baseline-model-mcp \
    --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -eq 0 ] && printf '%s\n' "$out" | grep -qF -- '--model' \
      && printf '%s\n' "$out" | grep -qF -- '--mcp-config'; then
    echo "FAIL: 9b971109 baseline unexpectedly preserved both resume launch pins" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: both new resume-pin rows fail against the 9b971109 dispatch baseline"
)
baseline_bypass_rows_test || exit 1

# --- Case: Orca's measured "cd '<worktree>' && claude --resume ID" shape ---
cd_chain_reattach_test() (
  set +e
  local work out status cmd expected

  work=$(new_work cd-chain)
  trap 'rm -rf "$work"' EXIT
  cmd="cd '$work/worktree' && claude --resume '$SESS_ID'"
  expected=$(printf 'cd %q && claude --resume %q --settings %q' \
    "$work/worktree" "$SESS_ID" "$work/state/worker-settings/resume-disp_cd_chain.json")

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_cd_chain \
    --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: cd-chain reattach case should exit 0" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  [ "$out" = "$expected" ] || { echo "FAIL: output was not composed from the ledger fields" >&2; printf '%s\n' "$out" >&2; return 1; }
  echo "ok   : failability: removing strict cd extraction or ledger-backed command composition changes the safe resume command"
)
cd_chain_reattach_test || exit 1

# --- Case: launch model and MCP config survive safe composition -------------
model_mcp_config_reattach_test() (
  set +e
  local work out status cmd expected

  work=$(new_work model-mcp-config)
  trap 'rm -rf "$work"' EXIT
  cmd="claude --model $MODEL_ID --resume '$SESS_ID' --mcp-config '$MCP_CONFIG'"
  expected=$(printf 'cd %q && claude --model %q --resume %q --mcp-config %q --settings %q' \
    "$work/worktree" "$MODEL_ID" "$SESS_ID" "$MCP_CONFIG" \
    "$work/state/worker-settings/resume-disp_model_mcp_config.json")

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_model_mcp_config \
    --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -ne 0 ] || [ "$out" != "$expected" ]; then
    echo "FAIL: model and MCP config should survive ledger-backed composition" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: dropping --model or --mcp-config from composition would change the pinned worker launch"
)
model_mcp_config_reattach_test || exit 1

# --- Case: a model shell expression is refused ------------------------------
model_shell_syntax_refuses_test() (
  set +e
  local work out status cmd

  work=$(new_work model-shell-syntax)
  trap 'rm -rf "$work"' EXIT
  cmd="claude --model 'claude-\$(touch '$work/pwned')' --resume $SESS_ID"

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_model_shell_syntax \
    --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -eq 0 ] || [ -e "$work/pwned" ] || ! printf '%s\n' "$out" | grep -qF 'shell expansion'; then
    echo "FAIL: model shell syntax should refuse before composition" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: accepting shell syntax in --model would let the recorded value escape its model-id shape"
)
model_shell_syntax_refuses_test || exit 1

# --- Case: a foreign MCP config path is refused -----------------------------
foreign_mcp_config_refuses_test() (
  set +e
  local work out status cmd

  work=$(new_work foreign-mcp-config)
  trap 'rm -rf "$work"' EXIT
  cmd="claude --model $MODEL_ID --resume $SESS_ID --mcp-config /tmp/foreign-mcp.json"

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_foreign_mcp_config \
    --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -eq 0 ] || ! printf '%s\n' "$out" | grep -qF 'dispatch-owned config file'; then
    echo "FAIL: a foreign MCP config path should refuse before composition" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: accepting a foreign --mcp-config path would let the resume choose an unapproved MCP surface"
)
foreign_mcp_config_refuses_test || exit 1

# --- Case: an environment-prefixed claude invocation is refused ------------
environment_prefix_refuses_test() (
  set +e
  local work out status cmd
  local -a commands

  work=$(new_work env-prefix)
  trap 'rm -rf "$work"' EXIT
  commands=(
    "env FOO=1 $SESS_CMD"
    "PATH=/tmp/evil $SESS_CMD"
    "BASH_ENV=/tmp/x $SESS_CMD"
    "/tmp/evil/claude --resume $SESS_ID"
    "cd /tmp && env claude --resume $SESS_ID"
  )
  for cmd in "${commands[@]}"; do
    out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
      --resume-command "$cmd" --dispatch-id disp_env_prefix \
      --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
    status=$?
    if [ "$status" -eq 0 ] || ! printf '%s\n' "$out" | grep -qF 'bare claude executable'; then
      echo "FAIL: attacker-controlled environment or executable should refuse before composition: $cmd" >&2
      printf '%s\n' "$out" >&2
      return 1
    fi
  done
  echo "ok   : failability: accepting env assignments, env, or a Claude path would preserve attacker-controlled execution"
)
environment_prefix_refuses_test || exit 1

# --- Case: a path to the Claude binary is refused --------------------------
binary_path_refuses_test() (
  set +e
  local work out status cmd

  work=$(new_work quoted-binary)
  trap 'rm -rf "$work"' EXIT
  cmd="'/opt/bin/claude' --resume '$SESS_ID'"

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_quoted_binary \
    --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -eq 0 ] || ! printf '%s\n' "$out" | grep -qF 'bare claude executable'; then
    echo "FAIL: an absolute Claude binary path should refuse before composition" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: accepting a path to Claude would allow the recorded command to choose the executable"
)
binary_path_refuses_test || exit 1

# --- Case: --settings as a substring of another token is not an existing guard ---
settings_substring_reattach_test() (
  set +e
  local work out status cmd

  work=$(new_work settings-substring)
  trap 'rm -rf "$work"' EXIT
  cmd="claude --resume sess_--settings-x"

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_settings_substring \
    --session-id "sess_--settings-x" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "FAIL: settings-substring case should exit 0" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  printf '%s\n' "$out" | grep -qF 'claude --resume sess_--settings-x --settings' \
    || { echo "FAIL: a session id containing --settings as a substring was not composed safely" >&2; printf '%s\n' "$out" >&2; return 1; }
  echo "ok   : failability: matching a settings substring instead of a whole token would corrupt ledger-backed command composition"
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
    --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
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
  local work out status cmd

  work=$(new_work cd-substitution)
  trap 'rm -rf "$work"' EXIT
  cmd="cd \"\$(touch '$work/pwned')\" && $SESS_CMD"

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --dispatch-id disp_cd_substitution \
    --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -eq 0 ] || ! printf '%s\n' "$out" | grep -qF 'shell expansion'; then
    echo "FAIL: a cd command substitution should refuse before composition" >&2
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
  expected=$(printf 'cd %q && claude --resume %q --settings %q' \
    "$work/worktree" "$SESS_ID" "$settings_file")

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" \
    --dispatch-id disp_present --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -ne 0 ] || [ "$out" != "$expected" ] || [ ! -f "$settings_file" ] \
      || ! grep -qF "$work/worktree" "$settings_file"; then
    echo "FAIL: a dispatch-owned --settings file should be rebuilt from ledger fields" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: accepting a wrong settings path or skipping guard regeneration would fail the dispatch-owned file and worktree checks"
)
already_has_settings_test || exit 1

# --- Case: a non-claude resume command is refused ---------------------------
non_claude_refuses_test() (
  set +e
  local work out status

  work=$(new_work nonclaude)
  trap 'rm -rf "$work"' EXIT

  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$NONCLAUDE_CMD" --dispatch-id disp_codex \
    --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -eq 0 ] || ! printf '%s\n' "$out" | grep -qF 'bare claude executable'; then
    echo "FAIL: a non-claude resume command should refuse before composition" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: passing another runtime through would preserve free-text command execution"
)
non_claude_refuses_test || exit 1

# --- Case: missing session identity refuses before composition --------------
missing_session_id_test() (
  set +e
  local out status work

  work=$(new_work missing-session-id)
  trap 'rm -rf "$work"' EXIT
  out=$(MOGUI_STATE_DIR="$work/state" "$dispatch" --resume-reattach-settings \
    --resume-command "$SESS_CMD" --dispatch-id disp_missing_session \
    --worktree-path "$work/worktree" 2>&1)
  status=$?
  if [ "$status" -eq 0 ] || ! printf '%s\n' "$out" | grep -qF -- '--session-id'; then
    echo "FAIL: a Claude resume command missing ledger session identity should refuse" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  echo "ok   : failability: composing without the dispatch ledger session id is refused"
)
missing_session_id_test || exit 1

# --- Case: an existing settings file cannot be verified without task identity ---
claude_already_guarded_needs_flags_test() (
  set +e
  local out status cmd

  cmd="$SESS_CMD --settings $ALREADY_SETTINGS"
  out=$(MOGUI_STATE_DIR="$TMP_BASE" "$dispatch" --resume-reattach-settings \
    --resume-command "$cmd" --session-id "$SESS_ID" 2>&1)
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
    --session-id "$SESS_ID" --worktree-path "relative/worktree" 2>&1)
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
    --resume-command "$SESS_CMD" --dispatch-id disp_x --session-id "$SESS_ID" 2>&1)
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
    --resume-command "$SESS_CMD" --session-id "$SESS_ID" --worktree-path "$work/worktree" 2>&1)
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
    --dispatch-id disp_unrecognized --session-id "$SESS_ID" --worktree-path "$NONEXISTENT_WT" 2>&1)
  status=$?
  if [ "$status" -eq 0 ]; then
    echo "FAIL: an unrecognised resume command shape should refuse, not exit 0" >&2
    printf '%s\n' "$out" >&2
    return 1
  fi
  if ! printf '%s\n' "$out" | grep -qF 'unrecognized resume command shape'; then
    echo "FAIL: refusal does not name the unrecognised command shape" >&2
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
    --dispatch-id disp_hash --session-id "$SESS_ID" --worktree-path "$NONEXISTENT_WT" 2>&1)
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
    --dispatch-id disp_doubledash --session-id "$SESS_ID" --worktree-path "$NONEXISTENT_WT" 2>&1)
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
