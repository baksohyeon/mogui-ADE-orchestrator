#!/usr/bin/env bash
# Guard ladder unit 1: fixed-clock transitions, one mutant per rule, and proof that the shadow
# changes no hook stdout, stderr or exit code. Run: scripts/test-guard-ladder.sh
set -u
S="$(cd "$(dirname "$0")" && pwd)"
GL="$S/lib/guard_ladder.py"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
F=0
ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*"; F=1; }

# --- 1. transitions on a fixed clock (the same cases run against every mutant below)
cat > "$T/cases.py" <<'PY'
import importlib.util, json, os, sys, tempfile

spec = importlib.util.spec_from_file_location("gl", os.environ["GL_PATH"])
gl = importlib.util.module_from_spec(spec)
sys.modules["gl"] = gl
spec.loader.exec_module(gl)
P = gl.Policy()  # maxretry 3, findtime 900, bantime 3600, relapse 2, forgettime 86400
failed = []


def check(name, cond):
    if not cond:
        failed.append(name)


def run(events, policy=P):
    """events: (ts, outcome); returns (entry, [verdicts]) for one key."""
    entry, verdicts = None, []
    for ts, outcome in events:
        res = gl.transition(entry, ts, outcome, policy)
        entry = res.entry
        verdicts.append(res.verdict)
    return entry, verdicts


# warn -> violation at maxretry inside findtime
e, v = run([(0, "warn"), (100, "warn"), (200, "warn")])
check("escalate at maxretry", e.state == gl.VIOLATION and v == [None, None, gl.ESCALATE])
e, v = run([(0, "warn"), (100, "warn")])
check("two warns stay warn", e.state == gl.WARN and v == [None, None])
# window edge: a warn exactly findtime old is outside, findtime-1 is inside
e, v = run([(0, "warn"), (450, "warn"), (900, "warn")])
check("edge: 900s old warn is outside the window", e.state == gl.WARN)
e, v = run([(0, "warn"), (450, "warn"), (899, "warn")])
check("edge: 899s old warn is inside the window", e.state == gl.VIOLATION)
# escalation is emitted once, not on every later warn
e, v = run([(0, "warn"), (1, "warn"), (2, "warn"), (3, "warn"), (4, "warn")])
check("escalate once", v.count(gl.ESCALATE) == 1)
# correction: a pass of the same key relaxes a violation at once
e, v = run([(0, "warn"), (1, "warn"), (2, "warn"), (3, "pass")])
check("correction relaxes", e.state == gl.RELAXED and v[-1] == gl.RELAX)
# correction in warn state clears the count
e, v = run([(0, "warn"), (1, "warn"), (2, "pass"), (3, "warn")])
check("pass clears repeats", e.state == gl.WARN)
# clean period: violation relaxes at exactly bantime of silence, not before
e, v = run([(0, "warn"), (1, "warn"), (2, "warn")])
res = gl.decay(e, 2 + 3599, P)
check("no relax one second early", res.entry.state == gl.VIOLATION and res.verdict is None)
res = gl.decay(e, 2 + 3600, P)
check("relax at bantime", res.entry.state == gl.RELAXED and res.verdict == gl.RELAX)
# relapse: from relaxed, relapse_maxretry (2) warns raise again, faster than maxretry
e, v = run([(0, "warn"), (1, "warn"), (2, "warn"), (2 + 3600, "warn"), (2 + 3601, "warn")])
check("relapse escalates on 2nd warn", e.state == gl.VIOLATION and v[-1] == gl.ESCALATE and v[-2] == gl.RELAX)
# a long-idle relaxed entry is forgotten and needs maxretry again
relaxed = gl.Entry(gl.RELAXED, (), 0)
check("forgotten after forgettime", gl.decay(relaxed, 86400, P).entry is None)
check("kept just before forgettime", gl.decay(relaxed, 86399, P).entry is not None)
viol = gl.Entry(gl.VIOLATION, (0,), 0)
res = gl.decay(viol, 86399, P)
check("violation just before forgettime relaxes", res.entry.state == gl.RELAXED and res.verdict == gl.RELAX)
res = gl.decay(viol, 86400, P)
check("violation at forgettime is forgotten with one would-relax", res.entry is None and res.verdict == gl.RELAX)
state = {gl._key("A", "r", "t"): viol}
state, _ = gl.apply_row(state, {"session_id": "A", "rule": "r", "target": "t", "verdict": "warn"}, 86400, P)
state, emitted = gl.apply_row(state, {"session_id": "A", "rule": "r", "target": "t", "verdict": "warn"}, 86401, P)
check("warn after a forgotten violation is not a relapse", emitted == [] and state[gl._key("A", "r", "t")].state == gl.WARN)
# per-session isolation: a repeat in session B does not escalate session A
state, out = {}, []
rows = [("A", 0), ("A", 10), ("B", 20), ("B", 30)]
for sess, ts in rows:
    state, emitted = gl.apply_row(state, {"session_id": sess, "rule": "r", "target": "t", "verdict": "warn"}, ts, P)
    out.extend(emitted)
check("two sessions, two warns each: nothing escalates", out == [])
state, emitted = gl.apply_row(state, {"session_id": "A", "rule": "r", "target": "t", "verdict": "warn"}, 40, P)
check("A's own third warn escalates A", [x[0] for x in emitted] == ["A"] and emitted[0][3] == gl.ESCALATE)
check("B is still warn", state[gl._key("B", "r", "t")].state == gl.WARN)
# a different target is a different key
state, emitted = gl.apply_row({}, {"session_id": "A", "rule": "r", "target": "x", "verdict": "warn"}, 0, P)
state, emitted = gl.apply_row(state, {"session_id": "A", "rule": "r", "target": "y", "verdict": "warn"}, 1, P)
check("targets do not mix", emitted == [])
# apply_row sweeps idle keys of its own session and emits would-relax for them
v_entry = gl.Entry(gl.VIOLATION, (0,), 0)
state = {gl._key("A", "r", "old"): v_entry}
state, emitted = gl.apply_row(state, {"session_id": "A", "rule": "r", "target": "new", "verdict": "warn"}, 3600, P)
check("sweep relaxes an idle violation", emitted == [("A", "r", "old", gl.RELAX)])
# purity: apply_row never mutates its input
before = {gl._key("A", "r", "t"): gl.Entry(gl.WARN, (1,), 1)}
snapshot = dict(before)
gl.apply_row(before, {"session_id": "A", "rule": "r", "target": "t", "verdict": "warn"}, 5, P)
check("apply_row does not mutate", before == snapshot)

# run_shadow: files. Missing state file: no note, no crash. Corrupt: one note, rewritten, no crash.
d = tempfile.mkdtemp()
log, st, notes = os.path.join(d, "fire.jsonl"), os.path.join(d, "state.json"), os.path.join(d, "ladder-notes")
row = {"hook": "h", "cwd": "/x", "session_id": "S", "rule": "r", "target": "t", "verdict": "warn"}
n = [gl.run_shadow(row, log, st, now=ts) for ts in (0, 1, 2)]
check("missing state file: no note", not os.path.exists(notes))
check("third warn appended one row", n == [0, 0, 1])
rows = [json.loads(x) for x in open(log)]
check("row is would-escalate with keys", len(rows) == 1 and rows[0]["verdict"] == "would-escalate"
      and rows[0]["hook"] == "guard-ladder" and rows[0]["session_id"] == "S" and rows[0]["rule"] == "r")
open(st, "w").write("{not json")
gl.run_shadow(row, log, st, now=3)
check("corrupt state file: one note", os.path.exists(notes) and len(open(notes).read().splitlines()) == 1)
check("corrupt state file: rewritten valid", isinstance(json.load(open(st)), dict))
check("no session id: no-op", gl.run_shadow({**row, "session_id": ""}, log, st, now=4) == 0)

print("\n".join("FAILED: " + f for f in failed))
sys.exit(1 if failed else 0)
PY

if out=$(GL_PATH="$GL" python3 "$T/cases.py" 2>&1); then
  ok "transitions, window edge, isolation, relapse, corrupt and missing state"
else
  fail "transition cases: $out"
fi

# --- 2. one mutant per rule: each must be caught by the cases above
mutant() { # label, sed expression
  local label="$1" expr="$2"
  sed -E "$expr" "$GL" > "$T/mutant.py"
  if cmp -s "$GL" "$T/mutant.py"; then fail "mutant '$label' did not change the source (stale expression)"; return; fi
  if GL_PATH="$T/mutant.py" python3 "$T/cases.py" >/dev/null 2>&1; then
    fail "mutant '$label' survived"
  else
    ok "mutant '$label' caught"
  fi
}
mutant "window edge inclusive" 's/now - t < policy\.findtime/now - t <= policy.findtime/'
mutant "maxretry off by one" 's/len\(fires\) >= need/len(fires) > need/'
mutant "no faster relapse" 's/policy\.relapse_maxretry if entry\.state == RELAXED else policy\.maxretry/policy.maxretry/'
mutant "bantime doubled" 's/idle >= policy\.bantime/idle >= policy.bantime * 2/'
mutant "correction ignored" 's/return Result\(Entry\(RELAXED, \(\), now\), RELAX\)/return Result(Entry(VIOLATION, (), now), None)/'
mutant "session dropped from key" 's/join\(\(session, rule, target\)\)/join(("", rule, target))/'
mutant "forgettime ignored" 's/idle >= policy\.forgettime/idle >= policy.forgettime * 1000/'
mutant "violation relaxes before forgettime" 's/^    if idle >= policy\.forgettime:/    if entry.state != VIOLATION and idle >= policy.forgettime:/'
mutant "corrupt state raises" 's/except \(OSError, ValueError, KeyError, TypeError, AttributeError\):/except OSError:/'
mutant "escalation emitted on every warn" 's/if entry\.state == VIOLATION:$/if False:/'

# --- 3. shadow wiring: hook stdout, stderr and exit code are byte-identical with and without it
SID="sess-$$"
run_hook() { # shadow(0|1) fire-log state hook payload [env...]
  local shadow="$1" log="$2" state="$3" hook="$4" payload="$5"
  shift 5
  printf '%s' "$payload" | env MOGUI_GUARD_LADDER_SYNC=1 MOGUI_GUARD_LADDER_SHADOW="$shadow" MOGUI_HOOK_FIRE_LOG="$log" \
    MOGUI_GUARD_LADDER_STATE="$state" "$@" bash "$S/hooks/$hook" >"$T/stdout" 2>"$T/stderr"
  echo $? >"$T/rc"
}
sig() { printf '%s|%s|%s' "$(cat "$T/stdout" "$T/stderr" | shasum | cut -c1-40)" "$(cat "$T/rc")" "$(wc -c <"$T/stdout")/$(wc -c <"$T/stderr")"; }
big=$(printf 'x%.0s' $(seq 1 7000))
CD="{\"session_id\":\"$SID\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd /tmp/proj && ls\"}}"
SZ="{\"session_id\":\"$SID\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat f\"},\"tool_response\":{\"stdout\":\"$big\"}}"
UP="{\"session_id\":\"$SID\",\"prompt\":\"hi\"}"
check_identical() { # label hook payload [env...]
  local label="$1" hook="$2" payload="$3"
  shift 3
  local off on i
  run_hook 0 "$T/off.jsonl" "$T/off-state.json" "$hook" "$payload" "$@"; off="$(sig)"
  [ "$(cat "$T/rc")" = 0 ] || fail "$label: exit code not 0"
  [ -s "$T/stdout" ] || [ -s "$T/stderr" ] || fail "$label: the hook did not warn, so the proof would be vacuous"
  for i in 1 2 3; do
    run_hook 1 "$T/on.jsonl" "$T/on-state.json" "$hook" "$payload" "$@"; on="$(sig)"
    [ "$on" = "$off" ] || { fail "$label: run $i differs with shadow on ($on vs $off)"; return; }
  done
  ok "$label: stdout, stderr and exit code identical (shadow on, 3 repeats vs off)"
  grep -Eq "\"verdict\": ?\"would-escalate\".*\"session_id\": ?\"$SID\"" "$T/on.jsonl" \
    && ok "$label: 3rd repeat wrote a would-escalate row" || fail "$label: no would-escalate row after 3 repeats"
  grep -q '"hook":"guard-ladder"' "$T/off.jsonl" 2>/dev/null && fail "$label: shadow off still wrote a ladder row"
  grep -q "\"rule\":\"[a-z-]*\",\"target\":\"[^\"]*\",\"session_id\":\"$SID\"" "$T/on.jsonl" \
    && ok "$label: fire-log row carries rule, target, session_id" || fail "$label: row keys missing"
  rm -f "$T/off.jsonl" "$T/on.jsonl" "$T/off-state.json" "$T/on-state.json"
}
check_identical "bash-bare-cd-warn" bash-bare-cd-warn.sh "$CD"
check_identical "bash-output-size-warn" bash-output-size-warn.sh "$SZ"
mkdir -p "$T/bin"
cat > "$T/bin/df" <<'DF'
#!/bin/sh
printf 'Filesystem 1024-blocks Used Available Capacity Mounted\n/dev/x 100 50 1048576 50%% /\n'
DF
chmod +x "$T/bin/df"
# disk-space-warn ships in the operations repository only; the template copy of this test skips it out loud.
if [ -f "$S/hooks/disk-space-warn.sh" ]; then
  check_identical "disk-space-warn" disk-space-warn.sh "$UP" MOGUI_DISK_FLOOR_GB=30 PATH="$T/bin:$PATH"
else
  echo "SKIP: disk-space-warn.sh is not in this repository"
fi

# a session id from a different session never escalates this one
run_hook 1 "$T/iso.jsonl" "$T/iso-state.json" bash-bare-cd-warn.sh "$CD"
run_hook 1 "$T/iso.jsonl" "$T/iso-state.json" bash-bare-cd-warn.sh "${CD/$SID/other-$$}"
run_hook 1 "$T/iso.jsonl" "$T/iso-state.json" bash-bare-cd-warn.sh "$CD"
grep -q would-escalate "$T/iso.jsonl" && fail "hook: interleaved sessions escalated" || ok "hook: interleaved sessions do not escalate each other"

# detached mode (the default in production): the row still arrives, polled for up to 5 seconds
printf '%s' "$CD" | MOGUI_GUARD_LADDER_SHADOW=1 MOGUI_HOOK_FIRE_LOG="$T/det.jsonl" MOGUI_GUARD_LADDER_STATE="$T/det-state.json" \
  bash "$S/hooks/bash-bare-cd-warn.sh" >/dev/null 2>&1
for _ in 1 2; do
  printf '%s' "$CD" | MOGUI_GUARD_LADDER_SHADOW=1 MOGUI_HOOK_FIRE_LOG="$T/det.jsonl" MOGUI_GUARD_LADDER_STATE="$T/det-state.json" \
    bash "$S/hooks/bash-bare-cd-warn.sh" >/dev/null 2>&1
  sleep 0.3
done
seen=no
for _ in $(seq 1 50); do grep -q would-escalate "$T/det.jsonl" 2>/dev/null && { seen=yes; break; }; sleep 0.1; done
[ "$seen" = yes ] && ok "hook: detached shadow wrote its row" || fail "hook: detached shadow wrote no row in 5 seconds"

# --- round 2: a helper that cannot be loaded, empty-target corrections, cd targets, detached time-mask
MAIN="$T/main"
mkdir -p "$MAIN/scripts/hooks" "$T/h/scripts/hooks" "$T/h/scripts/lib"
for hook in bash-bare-cd-warn bash-output-size-warn; do
  git -C "$S/.." show "origin/main:scripts/hooks/$hook.sh" > "$MAIN/scripts/hooks/$hook.sh" 2>/dev/null || cp "$S/hooks/$hook.sh" "$MAIN/scripts/hooks/$hook.sh"
  cp "$S/hooks/$hook.sh" "$T/h/scripts/hooks/$hook.sh"
done
cp "$S/lib/hook-fire-keys.sh" "$S/lib/guard_ladder.py" "$T/h/scripts/lib/"
chmod 000 "$T/h/scripts/lib/hook-fire-keys.sh"
run_copy() { # root hook payload
  printf '%s' "$3" | MOGUI_HOOK_FIRE_LOG="$T/copy.jsonl" bash "$1/scripts/hooks/$2" >"$T/stdout" 2>"$T/stderr"
  echo $? >"$T/rc"
}
for pair in "bash-bare-cd-warn.sh|$CD" "bash-output-size-warn.sh|$SZ"; do
  hook="${pair%%|*}"; payload="${pair#*|}"
  run_copy "$MAIN" "$hook" "$payload"; want="$(sig)"
  run_copy "$T/h" "$hook" "$payload"; got="$(sig)"
  [ -s "$T/stderr" ] || [ -s "$T/stdout" ] || fail "$hook: helper unreadable, the hook printed nothing (warning dropped)"
  [ "$got" = "$want" ] && ok "$hook: helper unreadable, output identical to main" || fail "$hook: helper unreadable, output differs from main ($got vs $want)"
done
chmod 600 "$T/h/scripts/lib/hook-fire-keys.sh"

# empty target (a bare `cd`): a clean pass clears the count, so two warns, a pass, two warns never escalate
BARE="{\"session_id\":\"bare-$$\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd\"}}"
PASS="{\"session_id\":\"bare-$$\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ls\"}}"
empty_target_run() { # root fire-log state
  local r="$1" l="$2" st="$3" p
  for p in "$BARE" "$BARE" "$PASS" "$BARE" "$BARE"; do
    printf '%s' "$p" | MOGUI_GUARD_LADDER_SYNC=1 MOGUI_HOOK_FIRE_LOG="$l" MOGUI_GUARD_LADDER_STATE="$st" bash "$r/scripts/hooks/bash-bare-cd-warn.sh" >/dev/null 2>&1
  done
}
mkdir -p "$T/real/scripts"
ln -s "$S/hooks" "$T/real/scripts/hooks"; ln -s "$S/lib" "$T/real/scripts/lib"
empty_target_run "$T/real" "$T/et.jsonl" "$T/et-state.json"
grep -q would-escalate "$T/et.jsonl" && fail "empty target: a pass did not clear the count (false would-escalate)" || ok "empty target: a clean pass clears the count"
# mutant: the old condition that skipped an empty target
mkdir -p "$T/mut/scripts/hooks" "$T/mut/scripts/lib"
cp "$S/hooks/bash-bare-cd-warn.sh" "$T/mut/scripts/hooks/"; cp "$S/lib/guard_ladder.py" "$T/mut/scripts/lib/"
sed -E 's/\[ -f "\$state" \] && grep -qF/[ -n "$target" ] \&\& [ -f "$state" ] \&\& grep -qF/' "$S/lib/hook-fire-keys.sh" > "$T/mut/scripts/lib/hook-fire-keys.sh"
cmp -s "$S/lib/hook-fire-keys.sh" "$T/mut/scripts/lib/hook-fire-keys.sh" && fail "empty-target mutant did not change the source"
empty_target_run "$T/mut" "$T/etm.jsonl" "$T/etm-state.json"
grep -q would-escalate "$T/etm.jsonl" && ok "empty-target mutant caught" || fail "empty-target mutant survived"

# cd targets: `--` ends the options, `-` is an operand
cd_target() { # command -> target of the row it logged
  local cmd="$1" l="$T/cdt.jsonl"
  rm -f "$l"
  printf '{"session_id":"cdt-%s","tool_name":"Bash","tool_input":{"command":"%s"}}' "$$" "$cmd" \
    | MOGUI_GUARD_LADDER_SHADOW=0 MOGUI_HOOK_FIRE_LOG="$l" bash "$S/hooks/bash-bare-cd-warn.sh" >/dev/null 2>&1
  grep -o '"target":"[^"]*"' "$l" | head -1 | sed 's/"target":"//; s/"$//'
}
for pair in "cd /x|/x" "cd -P /x|/x" "cd -|-" "cd -- -dir|-dir" "cd|" "cd -- /y|/y" "cd -L -- -z|-z"; do
  cmd="${pair%%|*}"; want="${pair#*|}"; got="$(cd_target "$cmd")"
  [ "$got" = "$want" ] && ok "cd target: '$cmd' -> '$want'" || fail "cd target: '$cmd' expected '$want' got '$got'"
done

# time-mask: the shadow is detached, so a held state lock does not delay the hook
TM="{\"session_id\":\"tm-$$\",\"tool_name\":\"Bash\",\"cwd\":\"$T\",\"tool_input\":{\"command\":\"bd remember 13:3x\"}}"
mkdir -p "$T/tm-state.json.lock"
t0=$(python3 -c 'import time;print(time.time())')
printf '%s' "$TM" | MOGUI_HOOK_FIRE_LOG="$T/tm.jsonl" MOGUI_GUARD_LADDER_STATE="$T/tm-state.json" MOGUI_TIME_MASK_OPS_ROOT="$T" bash "$S/hooks/time-mask-warn.sh" >/dev/null 2>&1
t1=$(python3 -c 'import time;print(time.time())')
elapsed=$(python3 -c "print(int(($t1 - $t0) * 1000))")
grep -q '"verdict": "warn"' "$T/tm.jsonl" || fail "time-mask: the hook did not warn, the lock row would be vacuous"
[ "$elapsed" -lt 1500 ] && ok "time-mask: lock held, hook wall time ${elapsed} ms (the lock wait is 2000 ms)" || fail "time-mask: hook waited ${elapsed} ms with the lock held"
rmdir "$T/tm-state.json.lock"
for _ in 1 2; do
  printf '%s' "$TM" | MOGUI_GUARD_LADDER_SYNC=1 MOGUI_HOOK_FIRE_LOG="$T/tm.jsonl" MOGUI_GUARD_LADDER_STATE="$T/tm-state.json" MOGUI_TIME_MASK_OPS_ROOT="$T" bash "$S/hooks/time-mask-warn.sh" >/dev/null 2>&1
done
grep -q would-escalate "$T/tm.jsonl" && ok "time-mask: repeats still reach the ladder" || fail "time-mask: no would-escalate after repeats"

# no payload at all: no session id, no shadow row, same exit 0
printf '' | MOGUI_HOOK_FIRE_LOG="$T/nopay.jsonl" MOGUI_GUARD_LADDER_STATE="$T/nopay-state.json" bash "$S/hooks/bash-output-size-warn.sh" >/dev/null 2>&1 </dev/null
[ ! -e "$T/nopay-state.json" ] && ok "hook: no session id, no state file" || fail "hook: wrote state without a session id"

[ "$F" -eq 0 ] && echo "test-guard-ladder: all passed" || echo "test-guard-ladder: FAILED"
exit "$F"
