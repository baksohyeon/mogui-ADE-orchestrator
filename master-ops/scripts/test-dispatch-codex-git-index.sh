#!/bin/bash
# Static test: verify dispatch wrapper has the codex git index unlock fix
# Card: mgm-j2qy

set -eu

DISPATCH="${DISPATCH:-$(dirname "$0")/dispatch}"
WORKTREE_GIT_GUARD='[ -e "$wt_path/.git" ]'
SHARED_ADD_DIR='--add-dir $(shell_quote "$CODEX_SHARED_GIT_DIR")'
ADD_DIR_FLAG='--add-dir '
GIT_ESCALATION_KIND=git_escalation
GIT_ESCALATION_DISPATCH_ID=disp-git
GIT_ESCALATION_OPERATION=add
GIT_ESCALATION_WORKTREE=/repo/worker
RECORD_LEDGER_EVENT_HEADER='record_ledger_event() {'
CAPTURE_SURFACE_HEADER='capture_codex_shared_git_surface() {'
RESOLVE_ROOT_HEADER='resolve_codex_shared_git_roots() {'
SELECTOR_PATH_HEADER='resolve_worktree_selector_path() {'
WORKTREE_PATH_HEADER='resolve_dispatch_worktree_path() {'
RUNTIME_COMMAND_HEADER='runtime_command() {'
SHELL_QUOTE_HEADER='shell_quote() {'
CODEX_PRETRUST_HEADER='ensure_codex_pretrust() {'

extract_shell_function() {
  local dispatch="$1" header="$2"
  awk -v header="$header" '
    $0 == header { found=1 }
    found {
      print
      opens=gsub(/{/, "{")
      closes=gsub(/}/, "}")
      depth += opens - closes
      if (depth == 0) exit
    }
  ' "$dispatch"
}

check_dispatch() {
  local dispatch="$1" guard_block guard_line status_line terminal_line

  [ -f "$dispatch" ] || return 1

  # Test 1: the linked-worktree guard must use this exact .git path. (A
  # directory-only guard is caught by the linked-worktree probe, which derives
  # no shared root from it; the worktree add-dir root and the absolute-path
  # case are checked by behaviour, not by a negative grep.)
  grep -Fq "$WORKTREE_GIT_GUARD" "$dispatch" || return 1

  # Test 3: locate an uncommented status command inside the exact guard.
  guard_block=$(awk -v guard="$WORKTREE_GIT_GUARD" '
    index($0, guard) { inside=1 }
    inside {
      if ($0 ~ /^[[:space:]]*if([[:space:]]|$)/) depth++
      print
      if ($0 ~ /^[[:space:]]*fi[[:space:]]*$/) {
        depth--
        if (depth == 0) exit
      }
    }
  ' "$dispatch")
  printf '%s\n' "$guard_block" | grep -Eq '^[[:space:]]*if env -u GIT_DIR -u GIT_COMMON_DIR git -C "\$wt_path" status --porcelain([[:space:]]|$)' || return 1

  # Test 4: locate the guarded status command after the exact guard.
  guard_line=$(grep -nF "$WORKTREE_GIT_GUARD" "$dispatch" | cut -d: -f1 | head -1)
  status_line=$(grep -nE '^[[:space:]]*if env -u GIT_DIR -u GIT_COMMON_DIR git -C "\$wt_path" status --porcelain' "$dispatch" | cut -d: -f1 | head -1)
  [ -n "$guard_line" ] && [ -n "$status_line" ] || return 1
  [ "$guard_line" -lt "$status_line" ] || return 1

  # Test 5: the preflight must run before the Codex terminal is created.
  terminal_line=$(grep -nF 'orca terminal create --worktree' "$dispatch" | cut -d: -f1 | head -1)
  [ "$status_line" -lt "$terminal_line" ] || return 1

  grep -Fq 'env -u GIT_DIR -u GIT_COMMON_DIR git -C "$wt_path" rev-parse --path-format=absolute --git-dir' "$dispatch" || return 1
  grep -Fq 'env -u GIT_DIR -u GIT_COMMON_DIR git -C "$wt_path" rev-parse --path-format=absolute --git-common-dir' "$dispatch" || return 1
  grep -Fq 'DISPATCH_LEDGER_LOCK_FD' "$dispatch" || return 1
  grep -Fq 'codex shared Git surface changed after dispatch' "$dispatch" || return 1
}

check_shared_git_root() {
  local dispatch="$1" common_line launch_line terminal_line add_dir_count

  grep -Fq 'env -u GIT_DIR -u GIT_COMMON_DIR git -C "$wt_path" rev-parse --path-format=absolute --git-dir' "$dispatch" || return 1
  grep -Fq 'env -u GIT_DIR -u GIT_COMMON_DIR git -C "$wt_path" rev-parse --path-format=absolute --git-common-dir' "$dispatch" || return 1
  grep -Fq -- "$SHARED_ADD_DIR" "$dispatch" || return 1
  common_line=$(grep -nF 'env -u GIT_DIR -u GIT_COMMON_DIR git -C "$wt_path" rev-parse --path-format=absolute --git-common-dir' "$dispatch" | cut -d: -f1 | head -1)
  launch_line=$(grep -nF -- "$SHARED_ADD_DIR" "$dispatch" | cut -d: -f1 | head -1)
  terminal_line=$(grep -nF 'orca terminal create --worktree' "$dispatch" | cut -d: -f1 | head -1)
  add_dir_count=$(grep -oF -- "$ADD_DIR_FLAG" "$dispatch" | wc -l | tr -d ' ')
  [ "$add_dir_count" -eq 1 ] || return 1
  [ "$common_line" -lt "$terminal_line" ] || return 1

  # A linked worktree's shared Git directory is the only additional root.
  ! grep -Fq -- '--add-dir $(shell_quote "$(dirname "$CODEX_SHARED_GIT_DIR")")' "$dispatch" || return 1
}

# #296: a git that answers with relative paths must make the launch refuse,
# and one that answers with absolute paths must not (the control).
check_relative_git_paths_refused() {
  local dispatch="$1" work helper_fn capture_fn vars output status
  work=$(mktemp -d "${TMPDIR:-/tmp}/mogui-dispatch-codex-relative-git.XXXXXX") || return 1
  trap 'rm -rf "${work:?}"' RETURN
  helper_fn=$(extract_shell_function "$dispatch" "$RESOLVE_ROOT_HEADER")
  capture_fn=$(extract_shell_function "$dispatch" "$CAPTURE_SURFACE_HEADER")
  vars=$(grep -E '^CODEX_(SHARED_GIT_DIR|WORKTREE_GIT_DIR|SHARED_GIT_CONFIG_HASH|SHARED_GIT_HOOKS_LISTING|SHARED_GIT_SURFACE_CAPTURED)=' "$dispatch")
  [ -n "$helper_fn" ] && [ -n "$capture_fn" ] || return 1
  mkdir -p "$work/bin" "$work/wt" "$work/abs"
  : > "$work/wt/.git"
  cat > "$work/bin/git" <<'SH'
#!/bin/sh
case "$*" in
  *--git-common-dir*) echo "${FAKE_GIT_ROOT}common" ;;
  *--git-dir*) echo "${FAKE_GIT_ROOT}gitdir" ;;
esac
exit 0
SH
  chmod +x "$work/bin/git"
  {
    echo 'set -u'
    printf '%s\n' "$vars" "$capture_fn" "$helper_fn"
    printf 'WORKTREE=%q RESOLVED_WORKTREE_PATH=%q\n' "path:$work/wt" "$work/wt"
    echo 'resolve_codex_shared_git_roots'
  } > "$work/run.sh"
  FAKE_GIT_ROOT="$work/abs/" PATH="$work/bin:$PATH" bash "$work/run.sh" >/dev/null 2>&1 || return 1
  status=0
  output=$(FAKE_GIT_ROOT=relative/ PATH="$work/bin:$PATH" bash "$work/run.sh" 2>&1) || status=$?
  [ "$status" -ne 0 ] || return 1
  printf '%s\n' "$output" | grep -Fq 'shared git dir could not be resolved' || return 1
}

check_runtime_root_value() {
  local dispatch="$1" work runtime_fn shell_quote_fn mcp_fn vars out
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-git-root.$$"
  mkdir -p "$work"
  trap 'rm -rf "$work"' RETURN
  runtime_fn=$(awk '$0=="runtime_command() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  shell_quote_fn=$(awk '$0=="shell_quote() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  mcp_fn=$(awk '$0=="codex_mcp_servers_args() {"{f=1} f{print} f&&$0=="}"{exit}' "$dispatch")
  vars=$(grep -E '^CODEX_(REASONING_EFFORT|MIGRATION_ACK|BYPASS_FLAG|SHARED_GIT_DIR)=' "$dispatch")
  [ -n "$runtime_fn" ] && [ -n "$shell_quote_fn" ] && [ -n "$mcp_fn" ] || return 1
  {
    echo 'set -u'
    printf '%s\n' "$vars" "$shell_quote_fn" 'MCP_SERVERS_CONFIG=/dev/null' "$mcp_fn" "$runtime_fn"
    echo 'MODEL=gpt-5.5 CODEX_SHARED_GIT_DIR=/repo/.git CODEX_BYPASS_FLAG= runtime_command codex'
  } > "$work/run.sh"
  out=$(bash "$work/run.sh")
  case "$out" in
    *"--add-dir /repo/.git"*) ;;
    *) return 1;;
  esac
  case "$out" in
    *"--add-dir /repo "*) return 1;;
    *) ;;
  esac
}

check_shared_git_root_behavior() {
  local dispatch="$1" work main linked other expected output actual parent
  local helper_fn capture_fn runtime_fn shell_quote_fn mcp_fn selector_fn resolver_fn vars
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-git-behavior.$$"
  mkdir -p "$work"
  trap 'rm -rf "$work"' RETURN
  main="$work/main"
  linked="$work/linked"
  other="$work/other"
  git init -q "$main"
  git -C "$main" -c user.name=test -c user.email=test@example.invalid commit --allow-empty -qm init
  git -C "$main" worktree add -q -b linked-branch "$linked"
  git init -q "$other"
  expected=$(env -u GIT_DIR -u GIT_COMMON_DIR git -C "$linked" rev-parse --path-format=absolute --git-common-dir)
  helper_fn=$(extract_shell_function "$dispatch" "$RESOLVE_ROOT_HEADER")
  capture_fn=$(extract_shell_function "$dispatch" "$CAPTURE_SURFACE_HEADER")
  runtime_fn=$(extract_shell_function "$dispatch" "$RUNTIME_COMMAND_HEADER")
  shell_quote_fn=$(extract_shell_function "$dispatch" "$SHELL_QUOTE_HEADER")
  mcp_fn=$(extract_shell_function "$dispatch" 'codex_mcp_servers_args() {')
  selector_fn=$(extract_shell_function "$dispatch" "$SELECTOR_PATH_HEADER")
  resolver_fn=$(extract_shell_function "$dispatch" "$WORKTREE_PATH_HEADER")
  vars=$(grep -E '^CODEX_(REASONING_EFFORT|MIGRATION_ACK|BYPASS_FLAG|SHARED_GIT_DIR|WORKTREE_GIT_DIR|SHARED_GIT_CONFIG_HASH|SHARED_GIT_HOOKS_LISTING|SHARED_GIT_SURFACE_CAPTURED)=' "$dispatch")
  [ -n "$helper_fn" ] && [ -n "$capture_fn" ] && [ -n "$runtime_fn" ] && [ -n "$shell_quote_fn" ] && [ -n "$mcp_fn" ] \
    && [ -n "$selector_fn" ] && [ -n "$resolver_fn" ] || return 1
  {
    echo 'set -eu'
    printf '%s\n' "$vars" "$capture_fn" "$selector_fn" "$resolver_fn" "$helper_fn" "$shell_quote_fn" 'MCP_SERVERS_CONFIG=/dev/null' "$mcp_fn" "$runtime_fn"
    printf 'MODEL=gpt-5.5 WORKTREE=%q CODEX_BYPASS_FLAG=\n' "path:$linked"
    echo 'RESOLVED_WORKTREE_PATH=$(resolve_worktree_selector_path "$WORKTREE")'
    echo 'resolve_codex_shared_git_roots'
    echo 'runtime_command codex'
  } > "$work/run.sh"
  output=$(GIT_DIR="$other/.git" GIT_COMMON_DIR="$other/.git" bash "$work/run.sh")
  actual=$(printf '%s\n' "$output" | sed -n 's/.*--add-dir //p' | sed 's/ --approve-for-me.*//')
  [ "$actual" = "$expected" ] || return 1
  [ "$actual" != "$linked" ] || return 1
  [ "$actual" != "$main" ] || return 1
  parent=$(dirname "$main")
  [ "$actual" != "$parent" ] || return 1
  printf '%s\n' "$output" | grep -Fq 'codex --model gpt-5.5' || return 1
}

# Selector resolution: resolve_codex_shared_git_roots used to soft-skip any id:/folder:
# selector, launching codex with no shared git dir at all; it now resolves
# the selector the same way pretrust does, so an id: or folder: dispatch
# gets the same shared root a path: one does, and an id:/folder: selector
# that cannot be resolved refuses the same way an unresolvable path: does
# rather than silently skipping.
# A fake `orca` whose `terminal list --worktree <selector> ...` answers with
# worktreePath=$2 for any selector, matching real orca's terminal-list-first
# resolution order; used by both id: and folder: selector rows since
# resolve_dispatch_worktree_path's worktree-list fallback only strips an
# id: prefix (folder: resolves only through this terminal-list path).
write_matching_fake_orca() {
  local fake_orca="$1" worktree_path="$2"
  cat > "$fake_orca" <<FAKE
#!/usr/bin/env bash
case "\$1 \$2" in
  "terminal list") printf '{"result":{"terminals":[{"worktreePath":"%s"}]}}\n' "$worktree_path";;
  *) echo '{"result":{}}';;
esac
FAKE
  chmod +x "$fake_orca"
}

build_selector_run_script() {
  local dispatch="$1" run_script="$2" fake_orca="$3" worktree_selector="$4"
  local helper_fn capture_fn runtime_fn shell_quote_fn mcp_fn selector_fn resolver_fn vars
  helper_fn=$(extract_shell_function "$dispatch" "$RESOLVE_ROOT_HEADER")
  capture_fn=$(extract_shell_function "$dispatch" "$CAPTURE_SURFACE_HEADER")
  runtime_fn=$(extract_shell_function "$dispatch" "$RUNTIME_COMMAND_HEADER")
  shell_quote_fn=$(extract_shell_function "$dispatch" "$SHELL_QUOTE_HEADER")
  mcp_fn=$(extract_shell_function "$dispatch" 'codex_mcp_servers_args() {')
  selector_fn=$(extract_shell_function "$dispatch" "$SELECTOR_PATH_HEADER")
  resolver_fn=$(extract_shell_function "$dispatch" "$WORKTREE_PATH_HEADER")
  vars=$(grep -E '^CODEX_(REASONING_EFFORT|MIGRATION_ACK|BYPASS_FLAG|SHARED_GIT_DIR|WORKTREE_GIT_DIR|SHARED_GIT_CONFIG_HASH|SHARED_GIT_HOOKS_LISTING|SHARED_GIT_SURFACE_CAPTURED)=' "$dispatch")
  [ -n "$helper_fn" ] && [ -n "$capture_fn" ] && [ -n "$runtime_fn" ] && [ -n "$shell_quote_fn" ] && [ -n "$mcp_fn" ] \
    && [ -n "$selector_fn" ] && [ -n "$resolver_fn" ] || return 1
  {
    echo 'set -eu'
    printf 'ORCA_BIN=%q\n' "$fake_orca"
    printf '%s\n' "$vars" "$capture_fn" "$selector_fn" "$resolver_fn" "$helper_fn" "$shell_quote_fn" 'MCP_SERVERS_CONFIG=/dev/null' "$mcp_fn" "$runtime_fn"
    printf 'WORKTREE=%q\n' "$worktree_selector"
    echo 'RESOLVED_WORKTREE_PATH=$(resolve_worktree_selector_path "$WORKTREE")'
    echo 'resolve_codex_shared_git_roots'
    echo 'MODEL=gpt-5.5 CODEX_BYPASS_FLAG= runtime_command codex'
  } > "$run_script"
}

check_unresolvable_id_selector_refuses() {
  local dispatch="$1" work fake_orca output
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-selector-unresolved.$$"
  mkdir -p "$work"
  trap 'rm -rf "$work"' RETURN
  fake_orca="$work/orca"
  cat > "$fake_orca" <<'FAKE'
#!/usr/bin/env bash
case "$1 $2" in
  "terminal list") echo '{"result":{"terminals":[]}}';;
  "worktree list") echo '{"result":{"worktrees":[]}}';;
  *) echo '{}';;
esac
FAKE
  chmod +x "$fake_orca"
  build_selector_run_script "$dispatch" "$work/run.sh" "$fake_orca" "id:worker-271" || return 1
  if output=$(bash "$work/run.sh" 2>&1); then
    echo "unresolvable id: selector unexpectedly succeeded: $output" >&2
    return 1
  fi
  printf '%s\n' "$output" | grep -Fq "received 'id:worker-271'" || return 1
  [ -z "$(printf '%s\n' "$output" | grep -F -- '--add-dir')" ] || return 1
}

check_unresolvable_folder_selector_refuses() {
  local dispatch="$1" work fake_orca output
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-folder-selector-unresolved.$$"
  mkdir -p "$work"
  trap 'rm -rf "$work"' RETURN
  fake_orca="$work/orca"
  cat > "$fake_orca" <<'FAKE'
#!/usr/bin/env bash
case "$1 $2" in
  "terminal list") echo '{"result":{"terminals":[]}}';;
  "worktree list") echo '{"result":{"worktrees":[]}}';;
  *) echo '{}';;
esac
FAKE
  chmod +x "$fake_orca"
  build_selector_run_script "$dispatch" "$work/run.sh" "$fake_orca" "folder:worker-folder" || return 1
  if output=$(bash "$work/run.sh" 2>&1); then
    echo "unresolvable folder: selector unexpectedly succeeded: $output" >&2
    return 1
  fi
  printf '%s\n' "$output" | grep -Fq "received 'folder:worker-folder'" || return 1
  [ -z "$(printf '%s\n' "$output" | grep -F -- '--add-dir')" ] || return 1
}

check_id_selector_resolves_and_adds_root() {
  local dispatch="$1" work main linked fake_orca expected output actual
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-selector-id.$$"
  mkdir -p "$work"
  trap 'rm -rf "$work"' RETURN
  main="$work/main"
  linked="$work/linked"
  git init -q "$main"
  git -C "$main" -c user.name=test -c user.email=test@example.invalid commit --allow-empty -qm init
  git -C "$main" worktree add -q -b linked-id-branch "$linked"
  expected=$(env -u GIT_DIR -u GIT_COMMON_DIR git -C "$linked" rev-parse --path-format=absolute --git-common-dir)
  fake_orca="$work/orca"
  write_matching_fake_orca "$fake_orca" "$linked"
  build_selector_run_script "$dispatch" "$work/run.sh" "$fake_orca" "id:worker-271" || return 1
  output=$(bash "$work/run.sh") || return 1
  actual=$(printf '%s\n' "$output" | sed -n 's/.*--add-dir //p' | sed 's/ --approve-for-me.*//')
  [ "$actual" = "$expected" ] || return 1
}

check_folder_selector_resolves_and_adds_root() {
  local dispatch="$1" work main linked fake_orca expected output actual
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-selector-folder.$$"
  mkdir -p "$work"
  trap 'rm -rf "$work"' RETURN
  main="$work/main"
  linked="$work/linked"
  git init -q "$main"
  git -C "$main" -c user.name=test -c user.email=test@example.invalid commit --allow-empty -qm init
  git -C "$main" worktree add -q -b linked-folder-branch "$linked"
  expected=$(env -u GIT_DIR -u GIT_COMMON_DIR git -C "$linked" rev-parse --path-format=absolute --git-common-dir)
  fake_orca="$work/orca"
  write_matching_fake_orca "$fake_orca" "$linked"
  build_selector_run_script "$dispatch" "$work/run.sh" "$fake_orca" "folder:worker-folder" || return 1
  output=$(bash "$work/run.sh") || return 1
  actual=$(printf '%s\n' "$output" | sed -n 's/.*--add-dir //p' | sed 's/ --approve-for-me.*//')
  [ "$actual" = "$expected" ] || return 1
}

check_shared_git_surface_warning() {
  local dispatch="$1" work shared capture_fn warn_fn vars output
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-git-surface.$$"
  mkdir -p "$work/shared/hooks"
  trap 'rm -rf "$work"' RETURN
  shared="$work/shared"
  printf '[core]\n\trepositoryformatversion = 0\n' > "$shared/config"
  : > "$shared/hooks/original"
  capture_fn=$(extract_shell_function "$dispatch" "$CAPTURE_SURFACE_HEADER")
  warn_fn=$(extract_shell_function "$dispatch" 'warn_codex_shared_git_surface_changes() {')
  vars=$(grep -E '^CODEX_(SHARED_GIT_DIR|SHARED_GIT_CONFIG_HASH|SHARED_GIT_HOOKS_LISTING|SHARED_GIT_SURFACE_CAPTURED)=' "$dispatch")
  [ -n "$capture_fn" ] && [ -n "$warn_fn" ] || return 1
  {
    echo 'set -eu'
    printf '%s\n' "$vars" "$capture_fn" "$warn_fn"
    printf 'CODEX_SHARED_GIT_DIR=%q\n' "$shared"
    echo 'capture_codex_shared_git_surface "$CODEX_SHARED_GIT_DIR"'
    echo 'chmod +x "$CODEX_SHARED_GIT_DIR/hooks/original"'
    echo 'warn_codex_shared_git_surface_changes'
    echo 'printf "%s\\n" changed >> "$CODEX_SHARED_GIT_DIR/config"'
    echo 'printf "%s\\n" changed > "$CODEX_SHARED_GIT_DIR/hooks/original"'
    echo 'warn_codex_shared_git_surface_changes'
  } > "$work/run.sh"
  output=$(bash "$work/run.sh")
  [ "$(printf '%s\n' "$output" | grep -c '^WARNING:')" -eq 2 ] || return 1
  printf '%s\n' "$output" | grep -Fq 'hooks listing' || return 1
  printf '%s\n' "$output" | grep -Fq 'config hash and hooks listing' || return 1
}

check_shared_git_surface_fifo_safety() {
  local dispatch="$1" work shared capture_fn vars
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-git-fifo.$$"
  mkdir -p "$work/shared/hooks"
  trap 'rm -rf "$work"' RETURN
  shared="$work/shared"
  mkfifo "$shared/config"
  mkfifo "$shared/hooks/fifo"
  capture_fn=$(extract_shell_function "$dispatch" "$CAPTURE_SURFACE_HEADER")
  vars=$(grep -E '^CODEX_(SHARED_GIT_DIR|SHARED_GIT_CONFIG_HASH|SHARED_GIT_HOOKS_LISTING|SHARED_GIT_SURFACE_CAPTURED)=' "$dispatch")
  [ -n "$capture_fn" ] || return 1
  {
    echo 'set -eu'
    printf '%s\n' "$vars" "$capture_fn"
    printf 'CODEX_SHARED_GIT_DIR=%q\n' "$shared"
    echo 'capture_codex_shared_git_surface "$CODEX_SHARED_GIT_DIR"'
  } > "$work/run.sh"
  python3 - "$work/run.sh" <<'PY'
import os
import signal
import subprocess
import sys

process = subprocess.Popen(
    ["bash", sys.argv[1]],
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    text=True,
    start_new_session=True,
)
try:
    stdout, stderr = process.communicate(timeout=2)
except subprocess.TimeoutExpired:
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    process.communicate(timeout=2)
    raise SystemExit("shared Git FIFO snapshot blocked")
if process.returncode != 0:
    raise SystemExit(stderr or stdout or "shared Git FIFO snapshot failed")
PY
}

check_shared_git_surface_symlink_safety() {
  local dispatch="$1" work shared capture_fn warn_fn vars
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-git-symlink.$$"
  mkdir -p "$work/shared/hooks"
  trap 'rm -rf "$work"' RETURN
  shared="$work/shared"
  : > "$shared/config"
  mkfifo "$work/fifo-target"
  printf '%s\n' second > "$shared/hooks/target-b"
  capture_fn=$(extract_shell_function "$dispatch" "$CAPTURE_SURFACE_HEADER")
  warn_fn=$(extract_shell_function "$dispatch" 'warn_codex_shared_git_surface_changes() {')
  vars=$(grep -E '^CODEX_(SHARED_GIT_DIR|SHARED_GIT_CONFIG_HASH|SHARED_GIT_HOOKS_LISTING|SHARED_GIT_SURFACE_CAPTURED)=' "$dispatch")
  [ -n "$capture_fn" ] && [ -n "$warn_fn" ] || return 1
  {
    echo 'set -eu'
    printf '%s\n' "$vars" "$capture_fn" "$warn_fn"
    printf 'CODEX_SHARED_GIT_DIR=%q\n' "$shared"
    printf 'ln -s %q "$CODEX_SHARED_GIT_DIR/hooks/linked"\n' "$work/fifo-target"
    echo 'capture_codex_shared_git_surface "$CODEX_SHARED_GIT_DIR"'
    echo 'ln -sf target-b "$CODEX_SHARED_GIT_DIR/hooks/linked"'
    echo 'warn_codex_shared_git_surface_changes'
  } > "$work/run.sh"
  python3 - "$work/run.sh" <<'PY'
import os
import signal
import subprocess
import sys

process = subprocess.Popen(
    ["bash", sys.argv[1]],
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    text=True,
    start_new_session=True,
)
try:
    stdout, stderr = process.communicate(timeout=2)
except subprocess.TimeoutExpired:
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    process.communicate(timeout=2)
    raise SystemExit("symlink target snapshot followed a FIFO")
if process.returncode != 0:
    raise SystemExit(stderr or stdout or "symlink target snapshot failed")
if "hooks listing" not in stdout:
    raise SystemExit("symlink retargeting did not produce a warning")
PY
}

check_completion_warning_wiring() {
  local dispatch="$1" completion_block status_line call_line
  completion_block=$(awk '
    index($0, "if [ \"$DISPATCH_STATUS\" = completed ]") { inside=1 }
    inside {
      if ($0 ~ /^[[:space:]]*if([[:space:]]|$)/) depth++
      print
      if ($0 ~ /^[[:space:]]*fi[[:space:]]*$/) {
        depth--
        if (depth == 0) exit
      }
    }
  ' "$dispatch")
  printf '%s\n' "$completion_block" | grep -Fq 'warn_codex_shared_git_surface_changes' || return 1
  status_line=$(grep -nF 'if [ "$DISPATCH_STATUS" = completed ]' "$dispatch" | cut -d: -f1 | tail -1)
  call_line=$(grep -nF 'warn_codex_shared_git_surface_changes' "$dispatch" | cut -d: -f1 | tail -1)
  [ -n "$status_line" ] && [ -n "$call_line" ] && [ "$status_line" -lt "$call_line" ] || return 1
}

check_non_path_pretrust_behavior() {
  local dispatch="$1" work pretrust_fn selector_fn resolver_fn output
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-pretrust-selector.$$"
  mkdir -p "$work"
  trap 'rm -rf "$work"' RETURN
  pretrust_fn=$(extract_shell_function "$dispatch" "$CODEX_PRETRUST_HEADER")
  selector_fn=$(extract_shell_function "$dispatch" "$SELECTOR_PATH_HEADER")
  resolver_fn=$(extract_shell_function "$dispatch" "$WORKTREE_PATH_HEADER")
  [ -n "$pretrust_fn" ] && [ -n "$selector_fn" ] && [ -n "$resolver_fn" ] || return 1
  # An id: selector resolves through resolve_dispatch_worktree_path, so this
  # names an id that no worktree carries: a fake orca with no match for it, still
  # refused and still named, the way a bare selector with no recognized prefix is.
  cat > "$work/orca" <<'FAKE'
#!/usr/bin/env bash
echo '{"result":{"worktrees":[]}}'
FAKE
  chmod +x "$work/orca"
  {
    echo 'set -eu'
    printf 'ORCA_BIN=%q\n' "$work/orca"
    printf '%s\n' "$resolver_fn"
    printf '%s\n' "$selector_fn"
    printf '%s\n' "$pretrust_fn"
    echo 'if ensure_codex_pretrust codex id:worker-271; then exit 1; fi'
  } > "$work/run.sh"
  output=$(bash "$work/run.sh" 2>&1)
  printf '%s\n' "$output" | grep -Fq "received 'id:worker-271'" || return 1
}

check_git_escalation_event() {
  local dispatch="$1" work event_fn ledger row selector
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-git-event.$$"
  mkdir -p "$work"
  trap 'rm -rf "$work"' RETURN
  event_fn=$(extract_shell_function "$dispatch" "$RECORD_LEDGER_EVENT_HEADER")
  [ -n "$event_fn" ] || return 1
  ledger="$work/ledger.jsonl"
  selector="path:$GIT_ESCALATION_WORKTREE/../worker"
  {
    echo 'set -eu'
    printf 'LEDGER=%q\nLEDGER_LOCK=%q\n' "$ledger" "$work/ledger.lock"
    printf 'LEDGER_EVENT=%q\nLEDGER_EVENT_DISPATCH_ID=%q\n' "$GIT_ESCALATION_KIND" "$GIT_ESCALATION_DISPATCH_ID"
    printf 'LEDGER_EVENT_RESULT=\nLEDGER_EVENT_REASON=\nLEDGER_EVENT_QUERY=\n'
    printf 'LEDGER_EVENT_SESSION_ID=\nWORKTREE=%q\n' "$selector"
    printf 'LEDGER_EVENT_WORKTREE_PATH=\nLEDGER_EVENT_OPERATION=%q\n' "$GIT_ESCALATION_OPERATION"
    printf 'LEDGER_EVENT_ESCALATED=yes\nLEDGER_EVENT_REFUSAL=%q\n' $'fatal: Unable to create index.lock: Operation not permitted\nsecond line'
    printf '%s\n' "$event_fn"
    echo 'record_ledger_event'
  } > "$work/run.sh"
  bash "$work/run.sh"
  row=$(python3 - "$ledger" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    rows = [json.loads(line) for line in stream if line.strip()]
assert len(rows) == 1, rows
row = rows[0]
assert row["kind"] == "git_escalation", row
assert row["job_id"] == "disp-git", row
assert row["worktree"] == "/repo/worker", row
assert row["operation"] == "add", row
assert row["escalated"] is True, row
assert row["refusal"] == "fatal: Unable to create index.lock: Operation not permitted", row
assert set(row) == {"ts", "kind", "job_id", "worktree", "operation", "escalated", "refusal"}, row
print("ok")
PY
)
  [ "$row" = ok ] || return 1
}

check_git_escalation_lock_fd() {
  local dispatch="$1" work event_fn ledger run_script holder_script
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-git-lock.$$"
  mkdir -p "$work"
  trap 'rm -rf "$work"' RETURN
  event_fn=$(extract_shell_function "$dispatch" "$RECORD_LEDGER_EVENT_HEADER")
  [ -n "$event_fn" ] || return 1
  ledger="$work/ledger.jsonl"
  run_script="$work/run.sh"
  {
    echo 'set -eu'
    printf 'LEDGER=%q\nLEDGER_LOCK=%q\n' "$ledger" "$work/ledger.lock"
    printf 'LEDGER_EVENT=%q\nLEDGER_EVENT_DISPATCH_ID=disp-lock\n' "$GIT_ESCALATION_KIND"
    printf 'LEDGER_EVENT_RESULT=\nLEDGER_EVENT_REASON=\nLEDGER_EVENT_QUERY=\nLEDGER_EVENT_SESSION_ID=\n'
    printf 'WORKTREE=%q\nLEDGER_EVENT_WORKTREE_PATH=%q\n' "$GIT_ESCALATION_WORKTREE" "$GIT_ESCALATION_WORKTREE"
    printf 'LEDGER_EVENT_OPERATION=%q\nLEDGER_EVENT_ESCALATED=yes\nLEDGER_EVENT_REFUSAL=%q\n' "$GIT_ESCALATION_OPERATION" 'fatal: lock test'
    printf '%s\n' "$event_fn"
    echo 'record_ledger_event'
  } > "$run_script"
  holder_script="$work/holder.py"
  cat > "$holder_script" <<'PY'
import fcntl
import os
import subprocess
import sys

lock_path, run_script = sys.argv[1:]
# #296: a writer that ignores the lock finishes within moments, so a longer
# wait only makes a loaded runner less likely to mistake a slow start for a
# blocked writer; the honoring run gets a wider budget for the same reason.
LOCK_BLOCK_WAIT_SECONDS = 5
LOCK_HONOR_TIMEOUT_SECONDS = 10
fd = os.open(lock_path, os.O_RDWR | os.O_CREAT, 0o600)
try:
    fcntl.flock(fd, fcntl.LOCK_EX)
    no_fd = subprocess.Popen(["bash", run_script])
    try:
        no_fd.wait(timeout=LOCK_BLOCK_WAIT_SECONDS)
    except subprocess.TimeoutExpired:
        no_fd.kill()
        no_fd.wait()
    else:
        raise SystemExit("ledger writer ignored its lock without an inherited fd")
    env = os.environ.copy()
    env["DISPATCH_LEDGER_LOCK_FD"] = str(fd)
    with_fd = subprocess.run(
        ["bash", run_script], env=env, pass_fds=(fd,), timeout=LOCK_HONOR_TIMEOUT_SECONDS, check=False
    )
    if with_fd.returncode != 0:
        raise SystemExit("ledger writer did not honor the inherited lock fd")
finally:
    fcntl.flock(fd, fcntl.LOCK_UN)
    os.close(fd)
PY
  python3 "$holder_script" "$work/ledger.lock" "$run_script"
}

check_git_escalation_cli() {
  local dispatch="$1" work rendered ledger worktree_path operation result_code line_count
  local ops_value runtime_value gate_path
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-git-cli.$$"
  mkdir -p "$work/scripts" "$work/state"
  trap 'rm -rf "$work"' RETURN
  cp "$(dirname "$dispatch")/approval-prompt-markers.txt" "$work/scripts/approval-prompt-markers.txt"
  gate_path="$work/scripts/dispatch-gate"
  cat > "$gate_path" <<'BIN'
#!/bin/bash
case "$*" in
  *" lock-path") printf '%s\n' "${MOGUI_TEST_LEDGER}.lock" ;;
  *" session-root --runtime"*) printf '%s\n' "$MOGUI_TEST_ROOT" ;;
  *) exit 1 ;;
esac
BIN
  chmod +x "$gate_path"
  rendered="$work/scripts/dispatch"
  # $dispatch may still carry its raw OPS_REPO/RUNTIME_ROOT template tokens
  # (running against the template repo) or may already be a rendered,
  # installed copy with real absolute paths baked in (running against an
  # applied install). Read whatever value is actually there from the OPS= and
  # GATE= lines instead of assuming the unrendered token text, so this sandbox
  # substitution to $work is not a silent no-op on an installed host.
  ops_value=$(sed -n 's/^OPS=//p' "$dispatch" | head -n1)
  runtime_value=$(sed -n 's#^GATE=\(.*\)/scripts/dispatch-gate$#\1#p' "$dispatch" | head -n1)
  if [ -z "$ops_value" ]; then
    echo "✗ could not read OPS_REPO out of $dispatch's OPS= line" >&2
    return 1
  fi
  if [ -z "$runtime_value" ]; then
    echo "✗ could not read RUNTIME_ROOT out of $dispatch's GATE= line" >&2
    return 1
  fi
  # ops_value/runtime_value are arbitrary real filesystem paths once $dispatch
  # is a rendered install, so a sed pattern substitution risks regex
  # metacharacters, the delimiter, or a replacement "&" in the path. Python's
  # re.sub is a literal, single-pass substring swap: it matches against the
  # original text only, so it cannot rescan text a replacement just inserted.
  # Two sequential str.replace() calls can: when $work happens to share a
  # prefix with one of the source values (both commonly start under /tmp),
  # the second call matches inside the first call's own output and corrupts
  # it. The longer alternative is tried first at each position so one value
  # being a path prefix of the other (RUNTIME_ROOT /a, OPS_REPO /a/ops)
  # cannot leave OPS stuck at "$work/ops" instead of "$work".
  python3 - "$dispatch" "$runtime_value" "$ops_value" "$work" > "$rendered" <<'PY'
import re
import sys

dispatch_path, runtime_value, ops_value, work = sys.argv[1:5]
with open(dispatch_path, encoding="utf-8") as fh:
    text = fh.read()
values = sorted({runtime_value, ops_value}, key=len, reverse=True)
pattern = re.compile("|".join(re.escape(v) for v in values))
sys.stdout.write(pattern.sub(work, text))
PY
  chmod +x "$rendered"
  if cmp -s "$dispatch" "$rendered"; then
    echo "✗ sandbox render of $dispatch is byte-identical to the original; nothing was substituted" >&2
    return 1
  fi
  # A whole-file leftover-value grep would false-positive whenever $work
  # legitimately contains the original value as a substring (RUNTIME_ROOT=
  # /tmp and $work under /tmp by default, which is the common case). Reading
  # back the rendered OPS=/GATE= lines exactly, instead of scanning the
  # whole file, catches every wrong resolution (unchanged, prefix-stuck, or
  # anything else) without that false positive.
  if [ "$(sed -n 's/^OPS=//p' "$rendered" | head -n1)" != "$work" ] ||
     [ "$(sed -n 's#^GATE=\(.*\)/scripts/dispatch-gate$#\1#p' "$rendered" | head -n1)" != "$work" ]; then
    echo "✗ sandbox render of $dispatch resolved OPS/GATE to something other than $work" >&2
    return 1
  fi
  ledger="$work/state/dispatch-ledger.jsonl"
  worktree_path="$work/worker"
  for operation in add commit fetch push; do
    MOGUI_STATE_DIR="$work/state" MOGUI_TEST_LEDGER="$ledger" MOGUI_TEST_ROOT="$work" \
      "$rendered" --ledger-event git_escalation --dispatch-id "disp-$operation" \
      --worktree-path "$worktree_path" --operation "$operation" --escalated yes \
      --refusal "fatal: $operation refusal" >/dev/null 2>&1
    result_code=$?
    [ "$result_code" -eq 0 ] || return 1
  done
  line_count=$(wc -l < "$ledger" | tr -d ' ')
  [ "$line_count" -eq 4 ] || return 1

  if MOGUI_STATE_DIR="$work/state" MOGUI_TEST_LEDGER="$ledger" MOGUI_TEST_ROOT="$work" \
      "$rendered" --ledger-event git_escalation --dispatch-id disp-invalid \
      --worktree-path "$worktree_path" --operation merge --escalated yes \
      --refusal "fatal: invalid operation" >/dev/null 2>&1; then
    return 1
  fi
  if MOGUI_STATE_DIR="$work/state" MOGUI_TEST_LEDGER="$ledger" MOGUI_TEST_ROOT="$work" \
      "$rendered" --ledger-event git_escalation --dispatch-id disp-no-refusal \
      --worktree-path "$worktree_path" --operation add --escalated yes >/dev/null 2>&1; then
    return 1
  fi
  if MOGUI_STATE_DIR="$work/state" MOGUI_TEST_LEDGER="$ledger" MOGUI_TEST_ROOT="$work" \
      "$rendered" --ledger-event git_escalation --dispatch-id disp-no-worktree \
      --operation add --escalated yes --refusal "fatal: missing worktree" >/dev/null 2>&1; then
    return 1
  fi
}

check_git_escalation_cli_prefix_values() {
  local dispatch="$1" work rendered src_ops src_runtime
  work="${TMPDIR:-/tmp}/mogui-dispatch-codex-git-cli-prefix.$$"
  mkdir -p "$work"
  trap 'rm -rf "$work"' RETURN
  rendered="$work/dispatch"
  src_ops=$(sed -n 's/^OPS=//p' "$dispatch" | head -n1)
  src_runtime=$(sed -n 's#^GATE=\(.*\)/scripts/dispatch-gate$#\1#p' "$dispatch" | head -n1)
  if [ -z "$src_ops" ] || [ -z "$src_runtime" ]; then
    echo "✗ could not read OPS_REPO/RUNTIME_ROOT out of $dispatch's OPS=/GATE= lines to build the prefix case" >&2
    return 1
  fi
  # Force RUNTIME_ROOT to resolve as an exact path prefix of OPS_REPO ($work
  # vs $work/ops), regardless of whether $dispatch is still unrendered or
  # already carries a real install's own, unrelated paths: hardcoding the
  # {{RUNTIME_ROOT}}/{{OPS_REPO}} template tokens here would make this case a
  # silent no-op against an already-rendered dispatch, the exact render-state
  # assumption this whole fix is about not making.
  # A single regex pass (same reasoning as check_git_escalation_cli's own
  # substitution) so a replacement value never gets rescanned by a later
  # pattern.
  python3 - "$dispatch" "$src_runtime" "$src_ops" "$work" > "$rendered" <<'PY'
import re
import sys

dispatch_path, src_runtime, src_ops, work = sys.argv[1:5]
with open(dispatch_path, encoding="utf-8") as fh:
    text = fh.read()
target = {src_runtime: work, src_ops: work + "/ops"}
values = sorted(target, key=len, reverse=True)
pattern = re.compile("|".join(re.escape(v) for v in values))
sys.stdout.write(pattern.sub(lambda m: target[m.group(0)], text))
PY
  chmod +x "$rendered"
  cp "$(dirname "$dispatch")/approval-prompt-markers.txt" "$work/approval-prompt-markers.txt"
  check_git_escalation_cli "$rendered"
}

if [ "${MUTANT_EXPECTED:-0}" = 1 ]; then
  check_dispatch "$DISPATCH" && check_shared_git_root "$DISPATCH" \
    && check_shared_git_root_behavior "$DISPATCH" && check_relative_git_paths_refused "$DISPATCH"
  exit $?
fi

check_dispatch "$DISPATCH" || {
  echo "✗ dispatch git index preflight checks failed: $DISPATCH" >&2
  exit 1
}
echo "✓ dispatch uses the exact linked-worktree guard, an uncommented status command, and pre-launch ordering"

check_shared_git_root "$DISPATCH" || {
  echo "✗ dispatch does not add only the shared Git directory to Codex" >&2
  exit 1
}
echo "✓ Codex launch derives and adds the shared Git directory only"

check_runtime_root_value "$DISPATCH" || {
  echo "✗ Codex launch root is not the shared Git directory" >&2
  exit 1
}
echo "✓ Codex launch carries the shared Git directory and excludes its parent checkout"

check_shared_git_root_behavior "$DISPATCH" || {
  echo "✗ real linked-worktree probe did not derive the absolute shared Git root" >&2
  exit 1
}
echo "✓ real linked-worktree probe matches git's absolute shared Git root with GIT_DIR set"

check_relative_git_paths_refused "$DISPATCH" || {
  echo "✗ a git that answers with relative paths did not make the launch refuse, or absolute paths were refused" >&2
  exit 1
}
echo "✓ relative git paths refuse the launch, absolute ones do not"

check_unresolvable_id_selector_refuses "$DISPATCH" || {
  echo "✗ an id: selector that cannot be resolved was not refused, naming the selector" >&2
  exit 1
}
echo "✓ an id: selector that cannot be resolved refuses, naming the selector, and adds no root"

check_unresolvable_folder_selector_refuses "$DISPATCH" || {
  echo "✗ a folder: selector that cannot be resolved was not refused, naming the selector" >&2
  exit 1
}
echo "✓ a folder: selector that cannot be resolved refuses, naming the selector, and adds no root"

check_id_selector_resolves_and_adds_root "$DISPATCH" || {
  echo "✗ an id: selector that resolves did not add the shared Git root" >&2
  exit 1
}
echo "✓ an id: selector that resolves adds the shared Git root, same as a path: selector"

check_folder_selector_resolves_and_adds_root "$DISPATCH" || {
  echo "✗ a folder: selector that resolves did not add the shared Git root" >&2
  exit 1
}
echo "✓ a folder: selector that resolves adds the shared Git root, same as a path: selector"

check_shared_git_surface_warning "$DISPATCH" || {
  echo "✗ shared Git config and hooks changes did not produce the completion warning" >&2
  exit 1
}
echo "✓ completed Codex dispatches warn when the shared Git config or hooks listing changes"

check_shared_git_surface_fifo_safety "$DISPATCH" || {
  echo "✗ shared Git FIFO snapshot was not bounded" >&2
  exit 1
}
echo "✓ shared Git surface snapshots handle FIFO entries without blocking"

check_shared_git_surface_symlink_safety "$DISPATCH" || {
  echo "✗ shared Git symlink retargeting did not produce a warning" >&2
  exit 1
}
echo "✓ shared Git surface snapshots record symlink targets without opening them"

check_completion_warning_wiring "$DISPATCH" || {
  echo "✗ completion path does not invoke the shared Git surface warning" >&2
  exit 1
}
echo "✓ completion path invokes the shared Git surface warning after reading completion status"

check_non_path_pretrust_behavior "$DISPATCH" || {
  echo "✗ fresh Codex pre-trust did not fail closed for a non-path selector" >&2
  exit 1
}
echo "✓ fresh Codex pre-trust fails closed for a non-path selector and names the input"

check_git_escalation_event "$DISPATCH" || {
  echo "✗ one git escalation did not produce one five-field ledger event" >&2
  exit 1
}
echo "✓ one git escalation produces one locked ledger event with the five required fields"

check_git_escalation_lock_fd "$DISPATCH" || {
  echo "✗ git_escalation did not honor the inherited lock fd and retain its own flock" >&2
  exit 1
}
echo "✓ git_escalation honors DISPATCH_LEDGER_LOCK_FD and still serializes without it"

check_git_escalation_cli "$DISPATCH" || {
  echo "✗ git_escalation CLI validation did not cover accepted operations and refusals" >&2
  exit 1
}
echo "✓ git_escalation CLI accepts the four operations and refuses invalid inputs"

check_git_escalation_cli_prefix_values "$DISPATCH" || {
  echo "✗ git_escalation CLI sandbox did not resolve OPS/GATE when RUNTIME_ROOT is a path prefix of OPS_REPO" >&2
  exit 1
}
echo "✓ git_escalation CLI sandbox resolves OPS/GATE when RUNTIME_ROOT is a path prefix of OPS_REPO"

work="${TMPDIR:-/tmp}/mogui-dispatch-codex-git-index.$$"
mkdir -p "$work"
trap 'rm -rf "$work"' EXIT
mutant="$work/dispatch-mutant"
sed '/^[[:space:]]*if env -u GIT_DIR -u GIT_COMMON_DIR git -C "\$wt_path" status --porcelain/d' "$DISPATCH" > "$mutant"

if MUTANT_EXPECTED=1 DISPATCH="$mutant" "$0"; then
  echo "✗ mutant run unexpectedly passed: MUTANT_EXPECTED=1 DISPATCH=$(printf '%q' "$mutant") $(printf '%q' "$0")" >&2
  exit 1
else
  echo "✓ mutant run failed as expected: MUTANT_EXPECTED=1 DISPATCH=$(printf '%q' "$mutant") $(printf '%q' "$0")"
fi

root_mutant="$work/dispatch-root-mutant"
sed 's/--add-dir $(shell_quote "$CODEX_SHARED_GIT_DIR")/--add-dir $(shell_quote "$(dirname "$CODEX_SHARED_GIT_DIR")")/' "$DISPATCH" > "$root_mutant"
if MUTANT_EXPECTED=1 DISPATCH="$root_mutant" "$0"; then
  echo "✗ dirname-root mutant unexpectedly passed: MUTANT_EXPECTED=1 DISPATCH=$(printf '%q' "$root_mutant") $(printf '%q' "$0")" >&2
  exit 1
else
  echo "✓ dirname-root mutant failed as expected: the parent of the shared Git root is rejected"
fi

absolute_case_mutant="$work/dispatch-absolute-case-mutant"
sed '/&& case "\$CODEX_WORKTREE_GIT_DIR:/ s#&& case.*esac#\&\& true#' "$DISPATCH" > "$absolute_case_mutant"
if MUTANT_EXPECTED=1 DISPATCH="$absolute_case_mutant" "$0"; then
  echo "✗ absolute-path validation mutant unexpectedly passed: MUTANT_EXPECTED=1 DISPATCH=$(printf '%q' "$absolute_case_mutant") $(printf '%q' "$0")" >&2
  exit 1
else
  echo "✓ absolute-path validation mutant failed as expected: relative roots are rejected"
fi

# A guard that accepts only a .git directory skips every linked worktree (whose
# .git is a file), so the probe derives no shared root and fails.
dir_only_mutant="$work/dispatch-dir-only-mutant"
sed 's/^  if \[ -e "\$wt_path\/\.git" \]; then$/  if [ -d "$wt_path\/.git" ]; then/' "$DISPATCH" > "$dir_only_mutant"
if cmp -s "$DISPATCH" "$dir_only_mutant"; then
  echo "✗ directory-only guard mutant changed nothing" >&2
  exit 1
fi
if MUTANT_EXPECTED=1 DISPATCH="$dir_only_mutant" "$0"; then
  echo "✗ directory-only guard mutant unexpectedly passed: MUTANT_EXPECTED=1 DISPATCH=$(printf '%q' "$dir_only_mutant") $(printf '%q' "$0")" >&2
  exit 1
else
  echo "✓ directory-only guard mutant failed as expected: a linked worktree still resolves its shared Git root"
fi

extra_root_mutant="$work/dispatch-extra-root-mutant"
sed 's/--add-dir $(shell_quote "$CODEX_SHARED_GIT_DIR")/--add-dir \/etc --add-dir $(shell_quote "$CODEX_SHARED_GIT_DIR")/' "$DISPATCH" > "$extra_root_mutant"
if MUTANT_EXPECTED=1 DISPATCH="$extra_root_mutant" "$0"; then
  echo "✗ extra-root mutant unexpectedly passed: MUTANT_EXPECTED=1 DISPATCH=$(printf '%q' "$extra_root_mutant") $(printf '%q' "$0")" >&2
  exit 1
else
  echo "✓ extra-root mutant failed as expected: Codex gets exactly one additional root"
fi

scope_mutant="$work/dispatch-scope-mutant"
awk -v guard="$WORKTREE_GIT_GUARD" '
  index($0, guard) { inside=1 }
  inside {
    if ($0 ~ /^[[:space:]]*if([[:space:]]|$)/) depth++
    if ($0 ~ /^[[:space:]]*if env -u GIT_DIR -u GIT_COMMON_DIR git -C "\$wt_path" status --porcelain/) { status_line=$0; next }
    print
    if ($0 ~ /^[[:space:]]*fi[[:space:]]*$/) {
      depth--
      if (depth == 0) {
        print status_line
        inside=0
      }
    }
    next
  }
  { print }
' "$DISPATCH" > "$scope_mutant"
if MUTANT_EXPECTED=1 DISPATCH="$scope_mutant" "$0"; then
  echo "✗ scope mutant unexpectedly passed: the git status check escaped its worktree guard" >&2
  exit 1
else
  echo "✓ scope mutant failed as expected: git status remains nested in the worktree guard"
fi

event_mutant="$work/dispatch-event-mutant"
sed 's/"refusal": (refusal.splitlines() or \[""\])\[0\]/"refusal": refusal/' "$DISPATCH" > "$event_mutant"
if DISPATCH="$event_mutant" check_git_escalation_event "$event_mutant" 2>/dev/null; then
  echo "✗ refusal-first-line mutant unexpectedly passed" >&2
  exit 1
else
  echo "✓ refusal-first-line mutant failed as expected"
fi

lock_mutant="$work/dispatch-lock-mutant"
sed '/fcntl\.flock(lock\.fileno(), fcntl\.LOCK_EX)/d' "$DISPATCH" > "$lock_mutant"
if DISPATCH="$lock_mutant" check_git_escalation_lock_fd "$lock_mutant" 2>/dev/null; then
  echo "✗ ledger-flock mutant unexpectedly passed" >&2
  exit 1
else
  echo "✓ ledger-flock mutant failed as expected: the event writer must retain its flock"
fi

echo "✓ All static checks passed"
