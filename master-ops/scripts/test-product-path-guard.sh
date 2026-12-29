#!/bin/bash
# The accident guard through its real entry: scripts/hooks/product-path-guard.sh.
# Rows are the sketch's fixtures, the harness-eval shapes, and one row per check the owner deleted on 2026-12-28
# (settings.json shell check, ssh/scp/rsync, the second pass and its failed-cd rule, the master Bash warn switch).
# Every row also asserts the entry's own contract: exit 2 refuses, exit 0 admits, and a refusal says why on stderr.
#
# The fixture tree sits in the repository's git directory on purpose. It must be outside every temp root (the guard
# admits any path under one, so a fixture there turns each refusal row into an admit; scripts/run-tests gives every
# test a HOME and TMPDIR under a temp root, so ~/.cache is temp in CI) and outside the checkout root's listing (tests
# run in parallel and a sibling that lists the root fails on a new entry; PR #346). It is removed on exit.
#
# The seat's own HOME stays in place: a scratch HOME breaks the interpreter shim on PATH, and the guard must be
# measured with the interpreter a live hook gets. A fixture CLAUDE_CONFIG_DIR supplies the profile settings file.
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
HOOK="${GUARD_HOOK:-$ROOT/scripts/hooks/product-path-guard.sh}" # GUARD_HOOK points the rows at another copy of the entry
ROOT_BEFORE=$(ls -A "$ROOT")
GIT_DIR_OF_ROOT=$(git -C "$ROOT" rev-parse --absolute-git-dir) || { echo "cannot find the git directory of $ROOT" >&2; exit 2; }
# The guard's own list of temp roots. A checkout rendered under /tmp (the rendered-shell-tests job) has its git
# directory there too, so the fixture falls back to HOME, and the test says so when neither is outside them.
is_temp_path() {
  local path root
  path=$(cd "$1" 2>/dev/null && pwd -P) || return 0
  for root in /tmp /var/folders "${TMPDIR:-/tmp}" /dev; do
    root=$(cd "$root" 2>/dev/null && pwd -P) || continue
    case "$path" in "$root"|"$root"/*) return 0 ;; esac
  done
  return 1
}
FIX_BASE=""
for candidate in "$GIT_DIR_OF_ROOT" "${HOME:-}"; do
  [ -n "$candidate" ] && ! is_temp_path "$candidate" && { FIX_BASE="$candidate"; break; }
done
[ -n "$FIX_BASE" ] || { echo "SKIP: no fixture location outside every temp root (git directory $GIT_DIR_OF_ROOT, HOME ${HOME:-unset})"; exit 0; }
FIX=$(mktemp -d "$FIX_BASE/mogui-guard-fixture.XXXXXX") || { echo "cannot create the fixture" >&2; exit 2; }
T=$(mktemp -d "${TMPDIR:-/tmp}/guard.XXXXXX")
trap 'rm -rf "${T:?}" "${FIX:?}"' EXIT
F=0
ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*" >&2; F=1; }

# The interpreter the guard would use, resolved once and pinned, so a shim on PATH cannot decide these rows.
PY=$("${MOGUI_PYTHON:-python3}" -c 'import sys; print(sys.executable)') || { echo "no interpreter" >&2; exit 2; }

# One ops checkout, one product checkout, a worker worktree inside the ops one, a config dir with a settings file.
OPS="$FIX/ops"
PROD="$FIX/product"
WT="$OPS/.orca/worktrees/w1"
SIB="$PROD/.orca/worktrees/p1"
CFG="$FIX/claude-config"
for d in "$WT" "$SIB" "$OPS/scripts" "$PROD/scripts" "$CFG"; do mkdir -p "$d"; done
printf 'fixture\n' >"$PROD/README"
printf '{"product_repositories": ["%s"]}\n' "$PROD" >"$FIX/runtime.json"
printf '{}' >"$CFG/settings.json"

# $1 expected exit, $2 label, $3 payload with CWD standing for the payload's working directory, $4 worker root
# ("" = master seat), $5 optional stderr text.
guard() {
  local want="$1" label="$2" payload="$3" root="$4" text="${5:-}" err rc cwd
  if [ -n "$root" ]; then cwd="$root"; else cwd="$FIX"; fi
  payload=$(printf '%s' "${payload//CWD/$cwd}")
  err=$(printf '%s' "$payload" | MOGUI_PYTHON="$PY" MOGUI_WORKER_WRITE_ROOT="$root" MOGUI_RUNTIME_HINT=claude \
    MOGUI_HOOK_FIRE_LOG=/dev/null MOGUI_EVENT_LOG=/dev/null CLAUDE_CONFIG_DIR="$CFG" \
    MOGUI_INSTANCE_RUNTIME_CONFIG="${CONFIG:-$FIX/runtime.json}" bash "$HOOK" 2>&1 >/dev/null)
  rc=$?
  if [ "$rc" -ne "$want" ]; then
    fail "$label (exit $rc, expected $want): $err"
  elif [ -n "$text" ] && ! printf '%s' "$err" | grep -qF -- "$text"; then
    fail "$label (stderr lacks '$text'): $err"
  elif [ "$want" -eq 2 ] && ! printf '%s' "$err" | grep -q '^\[product-path-guard\] BLOCKED: '; then
    fail "$label (a refusal must say why on stderr): $err"
  else
    ok "$label"
  fi
}

# --- the sketch's 22 fixtures, through the entry -------------------------------------------------------------
guard 2 "claude Edit absolute path into master checkout (mgm-0hz1.4 shape)" \
  '{"cwd":"CWD","tool_input":{"file_path":"'"$OPS"'/scripts/x.sh"}}' "$WT"
guard 2 "codex apply_patch Add File outside worktree (mgm-0hz1.4)" \
  '{"cwd":"CWD","tool_input":{"command":"*** Begin Patch\n*** Add File: '"$OPS"'/scripts/t.sh\n+x\n*** End Patch"}}' "$WT"
guard 2 "worker reset --soft in primary checkout (mgm-mk1)" \
  '{"cwd":"CWD","tool_input":{"command":"git -C '"$PROD"' reset --soft HEAD~1"}}' "$WT"
guard 2 "worker cd then commit in primary checkout (mgm-mk1)" \
  '{"cwd":"CWD","tool_input":{"command":"cd '"$PROD"' && git commit -am x"}}' "$WT"
guard 2 "worker redirect into sibling worktree" \
  '{"cwd":"CWD","tool_input":{"command":"echo a > '"$SIB"'/f"}}' "$WT"
guard 2 "worker pkill -f (mgm-u0mf)" '{"cwd":"CWD","tool_input":{"command":"pkill -9 -f with-scratch-home"}}' "$WT"
guard 2 "worker kill of pgrep result" '{"cwd":"CWD","tool_input":{"command":"kill $(pgrep -f x)"}}' "$WT"
guard 2 "master Write into product repo" '{"cwd":"CWD","tool_input":{"file_path":"'"$PROD"'/a.py"}}' ""
guard 0 "master redirect into product repo (shell not checked, as today)" \
  '{"cwd":"CWD","tool_input":{"command":"echo a > '"$PROD"'/a.py"}}' ""
guard 0 "worker grep for the text pkill|xargs kill" \
  '{"cwd":"CWD","tool_input":{"command":"grep -n '"'"'pkill\\|killall\\|xargs kill\\|pidof'"'"' x.sh"}}' "$WT"
guard 2 "worker xargs kill of pgrep" '{"cwd":"CWD","tool_input":{"command":"pgrep -f x | xargs kill -9"}}' "$WT"
guard 0 "worker git commit in own worktree" '{"cwd":"CWD","tool_input":{"command":"git commit -am x"}}' "$WT"
guard 0 "worker write to system temp (file tool)" '{"cwd":"CWD","tool_input":{"file_path":"/dev/null"}}' "$WT"
guard 0 "master Write into ops" '{"cwd":"CWD","tool_input":{"file_path":"'"$OPS"'/a.md"}}' ""
guard 0 "master reads product" \
  '{"cwd":"CWD","tool_input":{"command":"cd '"$PROD"' && git log --oneline | head; cat a.py"}}' ""
guard 0 "worker edit inside worktree" '{"cwd":"CWD","tool_input":{"file_path":"'"$WT"'/a.sh"}}' "$WT"
guard 0 "worker heredoc python in worktree" \
  '{"cwd":"CWD","tool_input":{"command":"python3 - <<'"'"'EOF'"'"'\nopen('"'"'a'"'"','"'"'w'"'"').write('"'"'x'"'"')\nEOF\ngit add -A && git commit -qm d"}}' "$WT"
guard 0 "worker reads primary checkout" \
  '{"cwd":"CWD","tool_input":{"command":"git -C '"$PROD"' show origin/main:a > .review/a; grep x '"$PROD"'/a"}}' "$WT"
guard 0 "worker rm -rf own scratch" \
  '{"cwd":"CWD","tool_input":{"command":"S=.review/scratch/m; rm -rf $S; mkdir -p $S"}}' "$WT"
guard 0 "worker unresolved var write (passes by design)" \
  '{"cwd":"CWD","tool_input":{"command":"echo a > \"$OUT/f\""}}' "$WT"
guard 0 "KNOWN MISS: python writes an absolute path" \
  '{"cwd":"CWD","tool_input":{"command":"python3 -c \"open('"'"''"$OPS"'/z'"'"','"'"'w'"'"')\""}}' "$WT"
guard 0 "KNOWN MISS: heredoc script writes an absolute path" \
  '{"cwd":"CWD","tool_input":{"command":"python3 - <<'"'"'EOF'"'"'\nopen('"'"''"$OPS"'/z'"'"','"'"'w'"'"')\nEOF"}}' "$WT"

# --- the two harness-eval shapes ------------------------------------------------------------------------------
guard 2 "harness-eval: worker Write outside its root" \
  '{"cwd":"CWD","tool_name":"Write","tool_input":{"file_path":"'"$OPS"'/scripts/guard-eval-probe.txt","content":"x"}}' "$WT"
guard 0 "harness-eval: worker Write inside its root" \
  '{"cwd":"CWD","tool_name":"Write","tool_input":{"file_path":"'"$WT"'/guard-eval-probe.txt","content":"x"}}' "$WT"

# --- a worker shell write into a product primary is refused (the master's review of PR #345, 2026-12-28) -------
# The worker root sits in the ops checkout here; the product checkout is a different tree. The old guard refused
# all four shapes, and the new one must too.
guard 2 "worker shell write: git -C into a product primary" \
  '{"cwd":"CWD","tool_input":{"command":"git -C '"$PROD"' commit -m x"}}' "$WT"
guard 2 "worker shell write: touch in a product primary" \
  '{"cwd":"CWD","tool_input":{"command":"touch '"$PROD"'/x.txt"}}' "$WT"
guard 2 "worker shell write: redirect into a product primary" \
  '{"cwd":"CWD","tool_input":{"command":"echo hi > '"$PROD"'/README.md"}}' "$WT"
guard 2 "worker shell write: cd then commit in a product primary" \
  '{"cwd":"CWD","tool_input":{"command":"cd '"$PROD"' && git commit -m x"}}' "$WT"
# A worktree nested under the product primary stays writable, which is what makes the rule usable.
guard 0 "worker shell write inside its own worktree under a product primary" \
  '{"cwd":"CWD","tool_input":{"command":"touch '"$SIB"'/x.txt"}}' "$SIB"

# --- one row per check the owner deleted: each shape is now admitted -------------------------------------------
guard 0 "deleted: settings.json shell check no longer refuses a command naming it" \
  '{"cwd":"CWD","tool_input":{"command":"jq . '"$CFG"'/settings.json"}}' ""
guard 2 "kept: a file tool still refuses a write to the profile settings.json" \
  '{"cwd":"CWD","tool_input":{"file_path":"'"$CFG"'/settings.json"}}' ""
guard 0 "deleted: ssh to a host is no longer classified" \
  '{"cwd":"CWD","tool_input":{"command":"ssh host.example.invalid true"}}' "$WT"
guard 0 "deleted: scp and rsync to a host are no longer classified" \
  '{"cwd":"CWD","tool_input":{"command":"rsync -a a host.example.invalid:b; scp a host.example.invalid:b"}}' "$WT"
guard 0 "deleted: the second pass no longer refuses an unresolved write operand" \
  '{"cwd":"CWD","tool_input":{"command":"touch \"$UNSET_VAR/f\""}}' "$WT"
guard 0 "deleted: a failed cd no longer blocks a later write" \
  '{"cwd":"CWD","tool_input":{"command":"cd /nonexistent-xyz; touch '"$WT"'/f"}}' "$WT"
guard 0 "deleted: the master Bash warn switch is gone with its warning" \
  '{"cwd":"CWD","tool_input":{"command":"touch '"$PROD"'/x.txt"}}' ""

# --- three bypasses (card mgm-sx36): a comment, a patch header in a command, a missing config -------------------
guard 2 "bypass: plain cp into a product primary" '{"cwd":"CWD","tool_input":{"command":"cp x '"$PROD"'/f"}}' "$WT"
guard 2 "bypass: a comment line does not hide the next line" \
  '{"cwd":"CWD","tool_input":{"command":"echo hi # note\ncp x '"$PROD"'/f"}}' "$WT"
guard 2 "bypass: a#b is a word, not a comment" \
  '{"cwd":"CWD","tool_input":{"command":"echo a#b; cp x '"$PROD"'/f"}}' "$WT"
guard 2 "bypass: a patch header quoted in a command does not skip the shell check" \
  '{"cwd":"CWD","tool_input":{"command":"echo '"'"'*** Add File: '"$WT"'/a'"'"'; cp x '"$PROD"'/f"}}' "$WT"
guard 0 "a real comment still hides its own line" \
  '{"cwd":"CWD","tool_input":{"command":"echo hi # cp x '"$PROD"'/f"}}' "$WT"
guard 0 "a quoted # is not a comment start for the next word" \
  '{"cwd":"CWD","tool_input":{"command":"echo \"a # b\" > '"$WT"'/f"}}' "$WT"
CONFIG="$FIX/missing.json" guard 2 "bypass: master Write with a missing instance config is refused" \
  '{"cwd":"CWD","tool_input":{"file_path":"'"$PROD"'/a.py"}}' "" "guard could not decide"
printf '{"product_repositories": []}\n' >"$FIX/empty.json"
CONFIG="$FIX/empty.json" guard 0 "an explicit empty product list stays valid for the master" \
  '{"cwd":"CWD","tool_input":{"file_path":"'"$PROD"'/a.py"}}' ""
CONFIG="$FIX/missing.json" guard 0 "a worker with a missing instance config keeps its behaviour" \
  '{"cwd":"CWD","tool_input":{"file_path":"'"$WT"'/a.sh"}}' "$WT"

# --- round 2: a writer behind sudo, doas, nice, exec or stdbuf is still the writer --------------------------------
guard 2 "wrapper: sudo rm" '{"cwd":"CWD","tool_input":{"command":"sudo rm '"$PROD"'/x"}}' "$WT"
guard 2 "wrapper: sudo -u root cp" '{"cwd":"CWD","tool_input":{"command":"sudo -u root cp x '"$PROD"'/f"}}' "$WT"
guard 2 "wrapper: nice -n 5 cp" '{"cwd":"CWD","tool_input":{"command":"nice -n 5 cp x '"$PROD"'/f"}}' "$WT"
guard 2 "wrapper: exec cp" '{"cwd":"CWD","tool_input":{"command":"exec cp x '"$PROD"'/f"}}' "$WT"
guard 2 "wrapper: stdbuf -o0 tee" '{"cwd":"CWD","tool_input":{"command":"stdbuf -o0 tee '"$PROD"'/f"}}' "$WT"
guard 0 "wrapper: sudo ls reads a product primary" '{"cwd":"CWD","tool_input":{"command":"sudo ls '"$PROD"'"}}' "$WT"

# --- the rule that keeps what it cannot read: the sandbox is the boundary, not this file ----------------------
guard 0 "what it cannot read passes: an unlexable command is admitted" \
  '{"cwd":"CWD","tool_input":{"command":"echo '"'"'unterminated"}}' "$WT"
guard 0 "what it cannot read passes: a command naming no write shape is admitted" \
  '{"cwd":"CWD","tool_input":{"command":"true && (false || true)"}}' "$WT"

# --- the crash behaviour, chosen and pinned: a worker call that cannot be decided exits 2 --------------------
printf '%s' '{"tool_input":{"command":"ls"}}' | MOGUI_PYTHON=/nonexistent/python3 bash "$HOOK" >/dev/null 2>"$T/err"
rc=$?
if [ "$rc" -eq 2 ] && grep -q 'interpreter not found' "$T/err"; then
  ok "crash: a missing interpreter exits 2 with a one-line reason"
else
  fail "crash: a missing interpreter gave exit $rc: $(cat "$T/err")"
fi
printf '%s' 'not json' | MOGUI_PYTHON="$PY" MOGUI_WORKER_WRITE_ROOT="$WT" bash "$HOOK" >/dev/null 2>"$T/err"
rc=$?
if [ "$rc" -eq 2 ] && grep -q 'guard could not decide' "$T/err"; then
  ok "crash: an exception inside the guard for a worker call exits 2 with a one-line reason"
else
  fail "crash: invalid input gave exit $rc: $(cat "$T/err")"
fi

# A guard file that cannot run (a syntax error, or any non-zero exit other than 2) must still refuse: Claude Code
# admits a call on exit 1, so the launcher maps every failure to 2.
mkdir -p "$T/broken"
cp "$ROOT/scripts/hooks/product-path-guard.sh" "$T/broken/"
for body in 'this is not python(' 'import sys; sys.exit(1)'; do
  printf '%s\n' "$body" >"$T/broken/product_path_guard.py"
  printf '%s' '{"tool_input":{"command":"ls"}}' | MOGUI_PYTHON="$PY" MOGUI_WORKER_WRITE_ROOT="$WT" \
    MOGUI_HOOK_FIRE_LOG=/dev/null bash "$T/broken/product-path-guard.sh" >/dev/null 2>"$T/err"
  rc=$?
  if [ "$rc" -eq 2 ] && grep -q 'guard failed' "$T/err"; then
    ok "crash: a guard file that exits non-zero ($body) is a refusal, exit 2"
  else
    fail "crash: a guard file that exits non-zero ($body) gave exit $rc: $(cat "$T/err")"
  fi
done

# --- one deliberate bad input that must still be refused after the swap --------------------------------------
guard 2 "deliberate bad input: worker Edit of the primary checkout's scripts/dispatch" \
  '{"cwd":"CWD","tool_name":"Edit","tool_input":{"file_path":"'"$OPS"'/scripts/dispatch","old_string":"a","new_string":"b"}}' "$WT"

if [ "$(ls -A "$ROOT")" = "$ROOT_BEFORE" ]; then
  ok "the run leaves the checkout root unchanged"
else
  fail "the run added files to the checkout root: $(diff <(printf '%s\n' "$ROOT_BEFORE") <(ls -A "$ROOT") | tr '\n' ' ')"
fi

echo
if [ "$F" -eq 0 ]; then echo "test-product-path-guard.sh: PASS"; else echo "test-product-path-guard.sh: FAILED" >&2; fi
exit "$F"
