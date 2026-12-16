#!/usr/bin/env bash
# Tests scripts/heavy-lock: serialization, stale-lock takeover, exit-code passthrough, and release on SIGINT.
# HEAVY_LOCK overrides the script under test, so a mutant can be run to see a row fail.
set -u
here=$(cd "${0%/*}/.." && pwd) || exit 2
hl=${HEAVY_LOCK:-$here/scripts/heavy-lock}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/heavy-lock-test.XXXXXX") || exit 2
trap 'rm -rf "$scratch"' EXIT
fail=0

# row <label> <want> <got>
row() {
  local label=$1 want=$2 got=$3
  if [ "$got" = "$want" ]; then printf 'ok   %s (got %s)\n' "$label" "$got"
  else printf 'FAIL %s: want %s, got %s\n' "$label" "$want" "$got"; fail=1; fi
}

# --- the exit code passes through -------------------------------------------
state1="$scratch/exit-state"
MOGUI_STATE_DIR="$state1" "$hl" false
row "a failing command's exit code passes through" 1 "$?"
MOGUI_STATE_DIR="$state1" "$hl" sh -c 'exit 7'
row "an arbitrary exit code passes through" 7 "$?"

# --- two concurrent runs serialise (the second starts after the first ends) -
# Each run logs its own start and end time (seconds, sub-second precision); the assertion below checks that one
# run's interval ends at or before the other's begins, not just that no overlap happened to be observed.
state2="$scratch/serial-state"
work="$scratch/serial-work"
mkdir -p "$work"
cat >"$work/worker.sh" <<'EOF'
#!/usr/bin/env bash
cd "$(dirname "$0")" || exit 2
printf '%s start %s\n' "$1" "$(date +%s.%N)" >> log
sleep 0.4
printf '%s end %s\n' "$1" "$(date +%s.%N)" >> log
EOF
chmod +x "$work/worker.sh"
MOGUI_STATE_DIR="$state2" "$hl" "$work/worker.sh" A &
p1=$!
MOGUI_STATE_DIR="$state2" "$hl" "$work/worker.sh" B &
p2=$!
wait "$p1" "$p2"
start_a=$(awk '$1=="A" && $2=="start" {print $3}' "$work/log")
end_a=$(awk '$1=="A" && $2=="end" {print $3}' "$work/log")
start_b=$(awk '$1=="B" && $2=="start" {print $3}' "$work/log")
end_b=$(awk '$1=="B" && $2=="end" {print $3}' "$work/log")
if [ -n "$start_a" ] && [ -n "$end_a" ] && [ -n "$start_b" ] && [ -n "$end_b" ] \
  && awk -v ea="$end_a" -v sb="$start_b" -v eb="$end_b" -v sa="$start_a" \
       'BEGIN{exit !(ea<=sb || eb<=sa)}'; then
  echo "ok   the second run's interval does not overlap the first's"
else
  echo "FAIL the two runs' intervals overlap: $(cat "$work/log" 2>/dev/null)"
  fail=1
fi

# --- a stale lock whose pid is dead is taken over ---------------------------
state3="$scratch/stale-state"
mkdir -p "$state3/locks/heavy.lock"
deadpid=$(bash -c 'echo $$')
printf '%s\n' "$deadpid" >"$state3/locks/heavy.lock/pid"
start=$(date +%s)
MOGUI_STATE_DIR="$state3" timeout 5 "$hl" true
rc=$?
elapsed=$(( $(date +%s) - start ))
if [ "$rc" = 0 ] && [ "$elapsed" -lt 3 ]; then
  printf 'ok   a dead holder'"'"'s lock is taken over promptly (exit %s, %ss)\n' "$rc" "$elapsed"
else
  printf 'FAIL a dead holder'"'"'s lock is taken over promptly: exit %s, %ss\n' "$rc" "$elapsed"
  fail=1
fi

# --- the lock is released after SIGINT --------------------------------------
state4="$scratch/int-state"
(
  sleep 0.3
  pid=$(cat "$state4/locks/heavy.lock/pid" 2>/dev/null)
  [ -n "$pid" ] && kill -INT "$pid"
) &
MOGUI_STATE_DIR="$state4" "$hl" sleep 5
row "heavy-lock exits 128+SIGINT on SIGINT" 130 "$?"
if [ -d "$state4/locks/heavy.lock" ]; then
  echo "FAIL the lock directory survives SIGINT"
  fail=1
else
  echo "ok   the lock directory is gone after SIGINT"
fi

exit "$fail"
