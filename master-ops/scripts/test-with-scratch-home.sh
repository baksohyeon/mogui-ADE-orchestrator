#!/usr/bin/env bash
# Tests scripts/with-scratch-home. HELPER overrides the script under test, so a mutant can be run to see a row fail.
# Rows run inside a throwaway git repository, so no scratch lands in the real worktree.
set -u
here=$(cd "${0%/*}/.." && pwd) || exit 2
helper=${HELPER:-$here/scripts/with-scratch-home}
# A relative override is read against the caller's directory; the rows below run from inside the throwaway repository.
case $helper in /*) ;; *) helper="$PWD/$helper";; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/with-scratch-home-test.XXXXXX") || exit 2
# git reports the resolved path (macOS /var is a symlink to /private/var), so compare against the resolved one.
work=$(cd "$work" && pwd -P) || exit 2
trap 'rm -rf -- "${work:?}"' EXIT
repo="$work/repo"
git init -q "$repo" || exit 2
fail=0

ok()  { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fail=1; }
# check <label> <want> <got>
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: want '$2', got '$3'"; fi; }
# run <command...>: the helper from inside the throwaway repo.
run() { (cd "$repo" && "$helper" "$@"); }
leftover() { find "$repo/.review/scratch" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' '; }

run true;           check "exit status 0 passes through" 0 $?
run sh -c 'exit 7'; check "exit status 7 passes through" 7 $?
check "dir removed after success and failure" 0 "$(leftover)"

out=$(run true 2>&1); check "prints nothing on success" "" "$out"

seen="$work/seen"
run sh -c 'printf "%s\n%s\n" "$HOME" "$TMPDIR" > "$0"; touch "$HOME/marker"' "$seen"
home_seen=$(sed -n 1p "$seen"); tmp_seen=$(sed -n 2p "$seen")
case $home_seen in "$repo"/.review/scratch/home.*) ok "HOME is inside the worktree";; *) bad "HOME is inside the worktree: $home_seen";; esac
case $tmp_seen in "$home_seen"/*) ok "TMPDIR is a subdirectory of HOME";; *) bad "TMPDIR is a subdirectory of HOME: $tmp_seen";; esac
if [ ! -e "$home_seen" ]; then ok "dir holding a file removed"; else bad "dir holding a file removed"; fi

fake_home="$work/fake-home"; mkdir -p "$fake_home/.local/share/mise" "$work/bare-home"
(cd "$repo" && env -u MISE_DATA_DIR HOME="$fake_home" "$helper" sh -c 'echo "$MISE_DATA_DIR" > "$0"' "$seen")
check "MISE_DATA_DIR defaults to the caller's real mise dir" "$fake_home/.local/share/mise" "$(cat "$seen")"
(cd "$repo" && env -u MISE_DATA_DIR HOME="$work/bare-home" "$helper" sh -c 'echo "${MISE_DATA_DIR-unset}" > "$0"' "$seen")
check "MISE_DATA_DIR stays unset when the caller has no mise dir" unset "$(cat "$seen")"
(cd "$repo" && MISE_DATA_DIR=/carried/in "$helper" sh -c 'echo "$MISE_DATA_DIR" > "$0"' "$seen")
check "MISE_DATA_DIR from the caller wins" /carried/in "$(cat "$seen")"

# MOGUI_RUNTIME_ROOT: the caller's value wins; the rendered fallback is the installed runtime root.
installed_runtime_root="{{RUNTIME_ROOT}}"
(cd "$repo" && MOGUI_RUNTIME_ROOT="$work" "$helper" sh -c 'echo "$MOGUI_RUNTIME_ROOT" > "$0"' "$seen")
check "MOGUI_RUNTIME_ROOT from the caller wins" "$work" "$(cat "$seen")"
(cd "$repo" && env -u MOGUI_RUNTIME_ROOT HOME="$fake_home" "$helper" sh -c 'echo "${MOGUI_RUNTIME_ROOT-unset}" > "$0"' "$seen")
case "$installed_runtime_root" in
  *'{{'*) check "an unrendered runtime placeholder stays unset" unset "$(cat "$seen")";;
  *) check "MOGUI_RUNTIME_ROOT defaults to the installed runtime root" "$installed_runtime_root" "$(cat "$seen")";;
esac
(cd "$repo" && MOGUI_RUNTIME_ROOT="$work/missing-runtime" "$helper" sh -c 'echo "${MOGUI_RUNTIME_ROOT-unset}" > "$0"' "$seen")
check "MOGUI_RUNTIME_ROOT stays unset when the selected directory is absent" unset "$(cat "$seen")"

printf 'piped' | run sh -c 'cat > "$0"' "$seen"
check "stdin reaches the command" piped "$(cat "$seen")"

# unset HOME: the mise fallback is skipped instead of aborting the helper.
(cd "$repo" && env -u HOME -u MISE_DATA_DIR "$helper" true); check "unset HOME still runs the command" 0 $?
check "dir removed after unset HOME" 0 "$(leftover)"

# A symlinked scratch base would put HOME outside the worktree, so the helper refuses it.
# symlink_row <link path inside the repository>
symlink_row() {
  local linked="$work/linked.$1" outside="$work/outside.$1" stderr_file="$work/symlink-error.$1"
  git init -q "$linked"; mkdir -p "$outside" "$(dirname "$linked/$2")"
  ln -s "$outside" "$linked/$2"
  (cd "$linked" && "$helper" true 2>"$stderr_file"); check "symlinked $2 refused with exit 2" 2 $?
  check "symlinked $2 reports the symlink refusal" \
    "with-scratch-home: $linked/$2 is a symlink; scratch must stay inside the worktree" \
    "$(cat "$stderr_file")"
  check "nothing created behind symlinked $2" 0 "$(find "$outside" -mindepth 1 | wc -l | tr -d ' ')"
}
symlink_row review .review
symlink_row scratch .review/scratch

# TERM during setup reaches the handler before any background pid exists.
prefork_row() {
  local hook="$work/prefork-hook" started="$work/started.prefork" err="$work/prefork.err" rc line
  line=$(grep -n '^mkdir "\$scratch/tmp"' "$helper" | cut -d: -f1)
  [ -n "$line" ] || { bad "pre-fork row: no scratch setup line found"; return; }
  printf '%s\n' '[ "$1" = "'"$line"'" ] && kill -TERM "$2"' >"$hook"
  (cd "$repo" && env PREFORK_HOOK="$hook" PS4='$(sh "$PREFORK_HOOK" "$LINENO" "$$")' bash -x "$helper" sh -c 'touch "$0"' "$started" 2>"$err"); rc=$?
  check "TERM before the fork exits 143" 143 "$rc"
  check "dir removed after TERM before the fork" 0 "$(leftover)"
  if [ -e "$started" ]; then bad "TERM before the fork started the command"; else ok "TERM before the fork leaves the command unstarted"; fi
}
prefork_row

# Signal rows: the helper is signalled while its command sleeps, and the command's own child must not survive.
# set -m keeps the background job from starting with INT ignored, as a shell does for an async command without job control.
# signal_row <signal> <want exit>
signal_row() {
  local ready="$work/ready.$1" kid="$work/kid.$1" pid rc
  set -m
  (cd "$repo" && exec "$helper" sh -c 'sleep 30 & echo $! > "$1"; touch "$0"; wait' "$ready" "$kid") &
  pid=$!
  set +m
  for _ in $(seq 100); do [ -e "$ready" ] && break; sleep 0.1; done
  [ -e "$ready" ] || bad "$1 row: command never started"
  kill -"$1" "$pid"; wait "$pid"; rc=$?
  check "$1 exits $2" "$2" "$rc"
  check "dir removed after $1" 0 "$(leftover)"
  if kill -0 "$(cat "$kid")" 2>/dev/null; then bad "$1 leaves the command's child running"; kill "$(cat "$kid")" 2>/dev/null; else ok "$1 reaps the command's child"; fi
}
signal_row TERM 143
signal_row INT 130

# A descendant that ignores TERM must be gone (KILL after the grace period) by the time the helper exits and scratch goes.
descendant_row() {
  local ready="$work/ready.desc" kid="$work/kid.desc" pid rc
  set -m
  (cd "$repo" && exec "$helper" sh -c 'sh -c "trap \"\" TERM; exec sleep 30" & echo $! > "$1"; touch "$0"; wait' "$ready" "$kid") &
  pid=$!
  set +m
  for _ in $(seq 100); do [ -e "$ready" ] && break; sleep 0.1; done
  [ -e "$ready" ] || bad "descendant row: command never started"
  kill -TERM "$pid"; wait "$pid"; rc=$?
  check "TERM exits 143 with a TERM-ignoring descendant" 143 "$rc"
  check "dir removed after TERM with a TERM-ignoring descendant" 0 "$(leftover)"
  if kill -0 "$(cat "$kid")" 2>/dev/null; then bad "a TERM-ignoring descendant outlives the helper"; kill -KILL "$(cat "$kid")" 2>/dev/null; else ok "a TERM-ignoring descendant is gone when the helper exits"; fi
}
descendant_row

# TERM that lands after the fork and before the pid is recorded still stops the command. The xtrace prompt of the line
# that starts the command sends the TERM, so the signal is pending exactly across that window.
prepid_row() {
  local kid="$work/kid.prepid" hook="$work/prepid-hook" rc line
  line=$(grep -n '^child=\$!$' "$helper" | cut -d: -f1)
  [ -n "$line" ] || { bad "pre-pid row: no line in the helper starts the command"; return; }
  printf '%s\n' \
    '[ "$1" = "'"$line"'" ] || exit 0' \
    'for _ in $(seq 100); do [ -s "$3" ] && break; sleep 0.05; done' \
    'kill -TERM "$2"' >"$hook"
  (cd "$repo" && env PREPID_HOOK="$hook" PREPID_KID="$kid" PS4='$(sh "$PREPID_HOOK" "$LINENO" "$$" "$PREPID_KID")' bash -x "$helper" sh -c 'echo $$ > "$0"; exec sleep 30' "$kid" 2>/dev/null); rc=$?
  check "TERM between fork and pid record exits 143" 143 "$rc"
  check "dir removed after TERM between fork and pid record" 0 "$(leftover)"
  sleep 1
  [ -s "$kid" ] || { bad "pre-pid row: command never recorded its pid"; return; }
  if kill -0 "$(cat "$kid")" 2>/dev/null; then bad "TERM between fork and pid record leaves the command running"; kill -KILL "$(cat "$kid")" 2>/dev/null; else ok "TERM between fork and pid record stops the command"; fi
}
prepid_row

[ "$fail" = 0 ] && echo "with-scratch-home tests passed"
exit "$fail"
