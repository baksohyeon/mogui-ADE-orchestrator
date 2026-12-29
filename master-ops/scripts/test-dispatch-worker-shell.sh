#!/bin/bash
# A Claude worker gets the shell rules in its brief and a scratch folder that its write-root guard accepts.
set -u
SCRIPTS=$(cd "$(dirname "$0")" && pwd)
D="$SCRIPTS/dispatch"
TMP=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

fn() { awk -v n="$1() {" '$0==n{f=1} f{print} f&&$0=="}"{exit}' "$D"; }
block=$(awk '/^# 1\.6c2 worker-shell/{f=1} f{print} f&&/^fi$/{exit}' "$D")
[ -n "$block" ] || fail "no worker-shell block in dispatch"
{ echo "set -u"; fn markdown_section; fn standing_rule_block; fn write_worker_settings; } > "$TMP/fns.sh"
export SCRIPTS_DIR="$SCRIPTS" STATE_DIR="$TMP/state"

brief() { # runtime, names already appended
  RUNTIME="$1" STANDING_RULE_NAMES="$2" SPEC=spec bash -c ". '$TMP/fns.sh'
$block
printf '%s' \"\$SPEC\"" | grep -c '^Standing rules (worker-shell):$'
}
[ "$(brief claude '')" = 1 ] || fail "a claude brief must carry the worker-shell rules"
[ "$(brief codex '')" = 0 ] || fail "a codex brief must not carry the worker-shell rules"
[ "$(brief claude 'worker-shell')" = 0 ] || fail "a named worker-shell must not be appended twice"

root="$TMP/tree"
git init -q "$root"
file=$(bash -c ". '$TMP/fns.sh'; write_worker_settings task_t '$root'") || fail "write_worker_settings failed"
pad=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["env"]["CLAUDE_CODE_TMPDIR"])' "$file") \
  || fail "settings carry no CLAUDE_CODE_TMPDIR"
[ "$pad" = "$root/.review/scratch/tmp" ] || fail "CLAUDE_CODE_TMPDIR is not <worktree>/.review/scratch/tmp: $pad"
[ -d "$pad" ] || fail "scratch folder missing: $pad"
# The worktree keeps one scratch folder, .review/scratch/; no second one appears beside it.
[ ! -e "$root/.scratch" ] || fail "a .scratch/ folder was created in the worktree"
python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["hooks"]["PreToolUse"]' "$file" \
  || fail "the guard hooks are gone from the settings"

guard() { # tool name, json body of tool_input
  local payload
  payload=$(printf '{"tool_name":"%s","tool_input":%s}' "$1" "$2")
  printf '%s' "$payload" \
    | (cd "$root" && MOGUI_WORKER_WRITE_ROOT="$root" MOGUI_RUNTIME_HINT=claude MOGUI_HOOK_FIRE_LOG=/dev/null MOGUI_EVENT_LOG=/dev/null \
      "$SCRIPTS/hooks/product-path-guard.sh" >/dev/null 2>&1)
  echo $?
}
[ "$(guard Bash "{\"command\":\"ls > $pad/a.txt\"}")" = 0 ] || fail "the guard refuses the scratch folder"
# A temp path is admitted by design (the owner kept that allowance on 2026-12-28), so the outside rows name a path
# that is not under a temp root: a file-tool write outside the root, and a shell write into the checkout this
# worktree belongs to.
[ "$(guard Write '{"file_path":"/nonexistent-guard-probe/a.txt","content":"x"}')" = 2 ] \
  || fail "the guard no longer refuses a file-tool write outside the write root"
[ "$(guard Bash '{"command":"git commit -m x"}')" = 0 ] \
  || fail "the guard refuses a shell command that stays in a temp cwd"
[ "$(guard Bash "{\"command\":\"echo x > $SCRIPTS/../guard-probe.txt\"}")" = 2 ] \
  || fail "the guard no longer refuses a shell write into the checkout the worktree belongs to"

# A linked part of the scratch path is refused before mkdir, and nothing is created through it.
for part in .review .review/scratch .review/scratch/tmp; do
  linked="$TMP/linked-$(printf '%s' "$part" | tr '/.' '__')"
  git init -q "$linked"
  mkdir -p "$TMP/outside" "$(dirname "$linked/$part")"
  ln -s "$TMP/outside" "$linked/$part"
  if bash -c ". '$TMP/fns.sh'; write_worker_settings task_l '$linked'" >/dev/null 2>&1; then
    fail "write_worker_settings accepted a symlinked $part"
  fi
  [ -z "$(ls -A "$TMP/outside")" ] || fail "write_worker_settings created files through a symlinked $part"
done
echo "dispatch worker-shell tests passed"
