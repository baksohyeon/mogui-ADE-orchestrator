#!/usr/bin/env bash
# Rows for scripts/hooks/seat-peer-warn.sh against a fake ps and a fake lsof.
# HOOK_OVERRIDE points the same rows at a mutated copy of the wrapper; PY_OVERRIDE at a mutated seat_peer_warn.py
# (a mutant must fail at least one row).
set -u

S="$(cd "$(dirname "$0")" && pwd)"
HOOK_SRC="${HOOK_OVERRIDE:-$S/hooks/seat-peer-warn.sh}"
PY_SRC="${PY_OVERRIDE:-$S/hooks/seat_peer_warn.py}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
F=0
ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*"; F=1; }

# The hook finds lib/process_tree.py and the python helper relative to itself: build a miniature ops tree.
mkdir -p "$T/ops/scripts/hooks" "$T/ops/scripts/lib" "$T/bin" "$T/home"
cp "$S/lib/process_tree.py" "$T/ops/scripts/lib/process_tree.py"
cp "$HOOK_SRC" "$T/ops/scripts/hooks/seat-peer-warn.sh"
cp "$PY_SRC" "$T/ops/scripts/hooks/seat_peer_warn.py"
HOOK="$T/ops/scripts/hooks/seat-peer-warn.sh"

# Fake ps: the table form and the `-o pid=,lstart= -p` form. Fake lsof: -Fpn rows for the asked pids.
cat > "$T/bin/ps" <<'EOF'
#!/usr/bin/env bash
[ "${FAKE_PS_FAIL:-}" = 1 ] && { echo "ps: boom" >&2; exit 1; }
case "$*" in
  *lstart*) while IFS=$'\t' read -r pid when; do
              case ",${*: -1}," in *",$pid,"*) printf '%s %s\n' "$pid" "$when" ;; esac
            done < "$FAKE_DIR/lstart" ;;
  *) cat "$FAKE_DIR/table" ;;
esac
EOF
cat > "$T/bin/lsof" <<'EOF'
#!/usr/bin/env bash
[ "${FAKE_LSOF_FAIL:-}" = 1 ] && { echo "lsof: boom" >&2; exit 2; }
echo "$*" >> "$FAKE_DIR/lsof-calls"
while IFS=$'\t' read -r pid cwd; do
  case ",$3," in *",$pid,"*) printf 'p%s\nfcwd\nn%s\n' "$pid" "$cwd" ;; esac
done < "$FAKE_DIR/cwds"
EOF
chmod +x "$T/bin/ps" "$T/bin/lsof"

ROOT="$T/seat root"   # a space in the root path is a row of its own
mkdir -p "$ROOT" "$ROOT/.orca/worktrees/w"
ROOT_REAL="$(cd "$ROOT" && pwd -P)"
WT_REAL="$(cd "$ROOT/.orca/worktrees/w" && pwd -P)"
SELF=103

# Base tree: 40 claude (ancestor) > 50 app > 100 this master claude > 101 bash > 102 hook bash > 103 self.
base_table() {
  cat <<EOF
40 1 ?? claude --some-ancestor
50 40 ?? /Applications/Orca.app/Contents/MacOS/Orca
100 50 s001 claude --model x
101 100 s001 -zsh
102 101 s001 bash seat-peer-warn.sh
$SELF 102 s001 python3 seat_peer_warn.py
EOF
}
base_cwds() { printf '40\t%s\n100\t%s\n' "$ROOT_REAL" "$ROOT_REAL"; }
base_lstart() { printf '100\tMon Dec 22 09:00:00 2026\n'; }

setup() { # table_extra cwds_extra lstart_extra
  mkdir -p "$T/fake"; rm -f "$T/fake/lsof-calls" "$T/fire.jsonl"
  { base_table; printf '%s' "$1"; } > "$T/fake/table"
  { base_cwds; printf '%s' "$2"; } > "$T/fake/cwds"
  { base_lstart; printf '%s' "$3"; } > "$T/fake/lstart"
}
run_hook() { # extra env...
  (cd "$ROOT" && env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" MOGUI_HOOK_FIRE_LOG="$T/fire.jsonl" \
    CLAUDE_PROJECT_DIR="$ROOT" FAKE_DIR="$T/fake" MOGUI_SEAT_PEER_SELF_PID="$SELF" "$@" bash "$HOOK"; echo "rc=$?")
}
last_verdict() { sed -n 's/.*"verdict":"\([a-z]*\)".*/\1/p' "$T/fire.jsonl" | tail -1; }
lines() { grep -v '^rc=0$' <<<"$1"; }
expect_silent() { # label out
  grep -q '^rc=0$' <<<"$2" || { fail "$1: exit was not 0: $2"; return; }
  [ -z "$(lines "$2")" ] && [ "$(last_verdict)" = pass ] && ok "$1: silent, verdict pass" || fail "$1: printed [$(lines "$2")] verdict $(last_verdict)"
}
expect_line() { # label out pattern [count]
  grep -q '^rc=0$' <<<"$2" || { fail "$1: exit was not 0: $2"; return; }
  [ "$(lines "$2" | wc -l | tr -d ' ')" = "${4:-1}" ] || { fail "$1: wanted ${4:-1} line(s): $2"; return; }
  grep -qF -- "$3" <<<"$2" && [ "$(last_verdict)" = warn ] && ok "$1: $3" || fail "$1: missing '$3' (verdict $(last_verdict)): $2"
}

PEER_START='Mon Dec 22 09:39:45 2026'

setup "" "" ""
expect_silent "no peer" "$(run_hook)"

setup "200 50 s009 claude --resume 3f2a9c1e-1111-2222-3333-444455556666
" "200	$ROOT_REAL
" "200	$PEER_START
"
expect_line "peer with --resume" "$(run_hook)" "[seat-peer] pid 200 tty s009 started $PEER_START resume 3f2a9c1e-1111-2222-3333-444455556666 at $ROOT_REAL; this session pid 100 started Mon Dec 22 09:00:00 2026"

setup "200 50 s009 claude --model x
" "200	$ROOT_REAL
" "200	$PEER_START
"
expect_line "peer without --resume" "$(run_hook)" "no --resume at $ROOT_REAL"

# Executable file name is a version number; argv[0] is still claude (lsof -c claude would miss this one).
setup "200 50 s009 claude --resume abc
" "200	$ROOT_REAL
" "200	$PEER_START
"
expect_line "version-named binary, argv[0] claude" "$(run_hook)" "pid 200"
setup "200 50 s009 /opt/tools/2.1.348 --resume abc
" "200	$ROOT_REAL
" "200	$PEER_START
"
expect_silent "argv[0] not claude is not a peer" "$(run_hook)"

setup "" "" ""
out="$(run_hook)"; expect_silent "own claude (pid 100) and ancestor claude (pid 40) at the root" "$out"

setup "110 101 s001 claude -p hello
" "110	$ROOT_REAL
" "110	x
"
expect_silent "descendant claude -p at the root" "$(run_hook)"

setup "200 50 s009 claude --resume abc
" "200	$WT_REAL
" "200	$PEER_START
"
expect_silent "claude in a worktree below the root" "$(run_hook)"

setup "200 50 s009 claude --resume abc
201 50 s010 claude
" "200	$ROOT_REAL
201	$ROOT_REAL
" "200	$PEER_START
201	$PEER_START
"
out="$(run_hook)"
expect_line "two peers print two lines" "$out" "pid 201" 2
[ "$(lines "$out" | grep -c '^\[seat-peer\] pid 200 ')" = 1 ] && [ "$(lines "$out" | grep -c '^\[seat-peer\] pid 201 ')" = 1 ] \
  && ok "two peers: pid 200 and pid 201 each on their own line" || fail "two peers: both pids must appear once each: $out"

# No agent-looking ancestor: the printed session is the parent that own_session_pids treats as the master (62), not the hook's own pid.
setup "" "" ""
printf '60 1 ?? /Applications/Orca.app/Contents/MacOS/Orca\n62 60 s002 -zsh\n63 62 s002 python3 seat_peer_warn.py\n200 60 s009 claude --resume abc\n' > "$T/fake/table"
printf '200\t%s\n' "$ROOT_REAL" > "$T/fake/cwds"
printf '62\tMon Dec 22 08:00:00 2026\n200\t%s\n' "$PEER_START" > "$T/fake/lstart"
expect_line "no agent ancestor falls back to the parent" "$(run_hook MOGUI_SEAT_PEER_SELF_PID=63)" "this session pid 62 started Mon Dec 22 08:00:00 2026"

setup "200 50 s009 claude --resume abc
" "200	$ROOT_REAL
" "200	$PEER_START
"
run_hook >/dev/null
[ "$(wc -l < "$T/fake/lsof-calls" | tr -d ' ')" = 1 ] && ! grep -q '[ ,]40[ ,]\|,100\|100,\|-p 100 ' "$T/fake/lsof-calls" \
  && ok "one lsof call, only claude pids outside the own tree" || fail "lsof calls: $(cat "$T/fake/lsof-calls")"

setup "" "" ""
expect_line "ps failing" "$(run_hook FAKE_PS_FAIL=1)" "the seat was not measured (ps exited"
setup "200 50 s009 claude --resume abc
" "200	$ROOT_REAL
" "200	$PEER_START
"
expect_line "lsof failing" "$(run_hook FAKE_LSOF_FAIL=1)" "the seat was not measured (lsof exited 2"

grep -q '"hook":"seat-peer-warn"' "$T/fire.jsonl" && ok "fire log names the hook" || fail "fire log row missing"

[ "$F" = 0 ] && echo "test-seat-peer-warn: all rows passed" || echo "test-seat-peer-warn: FAILED"
exit "$F"
