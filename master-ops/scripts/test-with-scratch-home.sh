#!/usr/bin/env bash
# Tests scripts/with-scratch-home. HELPER overrides the script under test, so a mutant can be run to see a row fail.
# Rows run inside a throwaway git repository, so no scratch lands in the real worktree.
set -u
here=$(cd "${0%/*}/.." && pwd) || exit 2
helper=${HELPER:-$here/scripts/with-scratch-home}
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

printf 'piped' | run sh -c 'cat > "$0"' "$seen"
check "stdin reaches the command" piped "$(cat "$seen")"

# TERM: the helper is signalled while its command sleeps.
ready="$work/ready"
(cd "$repo" && exec "$helper" sh -c 'touch "$0"; sleep 30' "$ready") &
pid=$!
for _ in $(seq 100); do [ -e "$ready" ] && break; sleep 0.1; done
[ -e "$ready" ] || bad "TERM row: command never started"
kill -TERM "$pid"; wait "$pid"; rc=$?
check "TERM exits 143" 143 "$rc"
check "dir removed after TERM" 0 "$(leftover)"

[ "$fail" = 0 ] && echo "with-scratch-home tests passed"
exit "$fail"
