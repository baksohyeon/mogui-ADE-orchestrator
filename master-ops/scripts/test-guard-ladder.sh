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
# sweep: an ended session's entries are forgotten by any later row, or the state grows without bound
old = 10 * 86400
rowA = {"session_id": "A", "rule": "r", "target": "t", "verdict": "warn"}
state = {gl._key("B", "r", "t"): gl.Entry(gl.WARN, (0,), 0), gl._key("C", "r", "v"): gl.Entry(gl.VIOLATION, (0,), 0)}
state, emitted = gl.apply_row(state, rowA, old, P)
check("10-day-old entries of other sessions are dropped", set(state) == {gl._key("A", "r", "t")})
check("a dropped violation of another session closes with one would-relax under its own session", emitted == [("C", "r", "v", gl.RELAX)])
state = {gl._key("C", "r", "v"): gl.Entry(gl.VIOLATION, (old - 4000,), old - 4000)}
state, emitted = gl.apply_row(state, rowA, old, P)
check("another session's recent violation is left alone (not relaxed, not dropped)",
      emitted == [] and state[gl._key("C", "r", "v")].state == gl.VIOLATION)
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
mutant "other sessions never swept" 's/if not mine and now - entry\.last_ts < policy\.forgettime:/if not mine:/'
mutant "other sessions relaxed too" 's/if not mine and now - entry\.last_ts < policy\.forgettime:/if False:/'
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
# Same hook, three helper states: present (shadow on), absent, unreadable. Output must be identical,
# and a lone surrogate in the command must not change it (a UnicodeEncodeError in the inline python would).
for d in p h abs; do mkdir -p "$T/$d/scripts/hooks"; done
mkdir -p "$T/p/scripts/lib" "$T/h/scripts/lib"
for hook in bash-bare-cd-warn bash-output-size-warn; do
  for d in p h abs; do cp "$S/hooks/$hook.sh" "$T/$d/scripts/hooks/$hook.sh"; done
done
for d in p h; do cp "$S/lib/hook-fire-keys.sh" "$S/lib/guard_ladder.py" "$T/$d/scripts/lib/"; done
chmod 000 "$T/h/scripts/lib/hook-fire-keys.sh"
run_copy() { # root hook payload
  printf '%s' "$3" | MOGUI_GUARD_LADDER_SYNC=1 MOGUI_GUARD_LADDER_STATE="$T/copy-state.json" MOGUI_HOOK_FIRE_LOG="$T/copy.jsonl" \
    bash "$1/scripts/hooks/$2" >"$T/stdout" 2>"$T/stderr"
  echo $? >"$T/rc"
}
SURR_CD="{\"session_id\":\"$SID\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd /tmp/\\ud800x && ls\"}}"
SURR_SZ="{\"session_id\":\"$SID\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"\\ud800cat f\"},\"tool_response\":{\"stdout\":\"$big\"}}"
ROWS=("bash-bare-cd-warn.sh|cd|$CD" "bash-output-size-warn.sh|size|$SZ" "bash-bare-cd-warn.sh|cd surrogate|$SURR_CD" "bash-output-size-warn.sh|size surrogate|$SURR_SZ")
for row in "${ROWS[@]}"; do
  hook="${row%%|*}"; rest="${row#*|}"; label="${rest%%|*}"; payload="${rest#*|}"
  run_copy "$T/p" "$hook" "$payload"; want="$(sig)"
  [ "$(cat "$T/rc")" = 0 ] || fail "$hook ($label): helper present, exit code not 0"
  [ -s "$T/stderr" ] || [ -s "$T/stdout" ] || fail "$hook ($label): helper present, the hook printed nothing (warning dropped)"
  grep -q Traceback "$T/stderr" && fail "$hook ($label): a traceback reached stderr"
  for d in abs h; do
    run_copy "$T/$d" "$hook" "$payload"; got="$(sig)"
    [ "$got" = "$want" ] && ok "$hook ($label): helper $d, output identical to helper present" || fail "$hook ($label): helper $d, output differs from helper present ($got vs $want)"
  done
done
chmod 600 "$T/h/scripts/lib/hook-fire-keys.sh"

# Against the merged version and against the hooks before the ladder existed (this template's origin/main).
# A git read that fails is a SKIP with its reason, never a quiet fall back to this checkout's hook.
fetch_root() { # dir ref file... : the files at ref; returns 1 and prints the reason if git cannot read one
  local dir="$1" ref="$2" f
  shift 2
  for f in "$@"; do
    mkdir -p "$dir/$(dirname "$f")"
    git -C "$S/.." show "$ref:./$f" >"$dir/$f" 2>"$T/git-err" || { head -1 "$T/git-err"; return 1; }
  done
}
base_compare() { # label ref file...
  local label="$1" ref="$2" reason row hook rest plabel payload want got
  shift 2
  if ! reason=$(fetch_root "$T/base-$label" "$ref" "$@"); then
    echo "SKIP: $label comparison, git cannot read $ref: $reason"
    return 0
  fi
  for row in "${CMP_ROWS[@]}"; do
    hook="${row%%|*}"; rest="${row#*|}"; plabel="${rest%%|*}"; payload="${rest#*|}"
    run_copy "$T/base-$label" "$hook" "$payload"; want="$(sig)"
    run_copy "$T/p" "$hook" "$payload"; got="$(sig)"
    [ "$got" = "$want" ] && ok "$hook ($plabel): output identical to $label" || fail "$hook ($plabel): output differs from $label ($got vs $want)"
  done
}
# The merged version still raises on a lone surrogate (that is this change), so it is compared on the two plain rows only.
CMP_ROWS=("${ROWS[@]:0:2}")
base_compare "origin/main" origin/main scripts/hooks/bash-bare-cd-warn.sh scripts/hooks/bash-output-size-warn.sh scripts/lib/hook-fire-keys.sh scripts/lib/guard_ladder.py
CMP_ROWS=("${ROWS[@]}")
base_compare "pre-ladder" origin/main scripts/hooks/bash-bare-cd-warn.sh scripts/hooks/bash-output-size-warn.sh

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

# time-mask: the shadow is detached, so a held state lock does not delay the hook. An orca body is
# a surface that only warns; a bd write is denied and logs verdict block, which the ladder does not take.
TM="{\"session_id\":\"tm-$$\",\"tool_name\":\"Bash\",\"cwd\":\"$T\",\"tool_input\":{\"command\":\"orca orchestration send --body 13:3x\"}}"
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
seen=no  # the detached warn started under the held lock may land after the two sync runs: wait for it, bounded
for _ in $(seq 1 50); do grep -q would-escalate "$T/tm.jsonl" 2>/dev/null && { seen=yes; break; }; sleep 0.1; done
[ "$seen" = yes ] && ok "time-mask: repeats still reach the ladder" || fail "time-mask: no would-escalate after repeats"

# no payload at all: no session id, no shadow row, same exit 0
printf '' | MOGUI_HOOK_FIRE_LOG="$T/nopay.jsonl" MOGUI_GUARD_LADDER_STATE="$T/nopay-state.json" bash "$S/hooks/bash-output-size-warn.sh" >/dev/null 2>&1 </dev/null
[ ! -e "$T/nopay-state.json" ] && ok "hook: no session id, no state file" || fail "hook: wrote state without a session id"

# --- round 3: Claude Code hands a hook its stdin as a unix socket, not a pipe or a file
cat > "$T/sockrun.py" <<'PY'
import socket, subprocess, sys
payload, out, err = sys.argv[1:4]
a, b = socket.socketpair()
with open(out, "wb") as o, open(err, "wb") as e:
    proc = subprocess.Popen(sys.argv[4:], stdin=b, stdout=o, stderr=e)
    b.close()
    try:
        a.sendall(payload.encode("utf-8", "surrogatepass"))
        a.shutdown(socket.SHUT_WR)
    except (BrokenPipeError, ConnectionResetError):
        pass  # the child exited without reading: Linux answers even a zero-byte send with EPIPE; its own exit status is the result
    sys.exit(proc.wait())
PY
if python3 "$T/sockrun.py" "" "$T/stdout" "$T/stderr" bash -c '[ -S /dev/stdin ] && [ ! -p /dev/stdin ] && [ ! -f /dev/stdin ]' 2>"$T/sockrun.err"; then
  ok "socket harness: the hook's stdin really is a socket, neither pipe nor file"
else
  fail "socket harness: child exit $? (stdin is not a socket, or the harness failed): $(tail -n 1 "$T/sockrun.err")"
fi
sock_hook() { # root hook payload [env...] : the hook with a socket on stdin, shadow in the foreground
  local r="$1" hook="$2" payload="$3"
  shift 3
  env MOGUI_GUARD_LADDER_SYNC=1 MOGUI_HOOK_FIRE_LOG="$T/sock.jsonl" MOGUI_GUARD_LADDER_STATE="$T/sock-state.json" "$@" \
    python3 "$T/sockrun.py" "$payload" "$T/stdout" "$T/stderr" bash "$r/scripts/hooks/$hook"
  local rc=$?
  echo "$rc" >"$T/rc"  # sig reads it: the parity row compares this run's exit code, not an earlier one
  return "$rc"
}
mut_root() { # root hook hook-sed lib-sed : copies of one hook and the helper with one sed each ('' leaves it unchanged)
  local r="$1" hook="$2" hs="${3:-}" ls="${4:-}"
  rm -rf "$r"; mkdir -p "$r/scripts/hooks" "$r/scripts/lib"
  cp "$S/lib/guard_ladder.py" "$r/scripts/lib/"
  if [ -n "$hs" ]; then sed -E "$hs" "$S/hooks/$hook" > "$r/scripts/hooks/$hook"; else cp "$S/hooks/$hook" "$r/scripts/hooks/$hook"; fi
  if [ -n "$ls" ]; then sed -E "$ls" "$S/lib/hook-fire-keys.sh" > "$r/scripts/lib/hook-fire-keys.sh"; else cp "$S/lib/hook-fire-keys.sh" "$r/scripts/lib/"; fi
  if [ -n "$hs" ] && cmp -s "$S/hooks/$hook" "$r/scripts/hooks/$hook"; then fail "mutant did not change $hook ($hs)"; fi
  if [ -n "$ls" ] && cmp -s "$S/lib/hook-fire-keys.sh" "$r/scripts/lib/hook-fire-keys.sh"; then fail "mutant did not change the helper ($ls)"; fi
}
sock_escalates() { # root hook payload sid [env...] : three socket runs; 0 if a would-escalate row for sid appeared
  local r="$1" hook="$2" payload="$3" sid="$4" i
  shift 4
  rm -f "$T/sock.jsonl" "$T/sock-state.json"
  for i in 1 2 3; do sock_hook "$r" "$hook" "$payload" "$@" >/dev/null 2>&1; done
  grep -Eq "\"verdict\": ?\"would-escalate\".*\"session_id\": ?\"$sid\"" "$T/sock.jsonl" 2>/dev/null
}
SSID="sock-$$"
SOCK_CD="{\"session_id\":\"$SSID\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd /tmp/proj && ls\"}}"
SOCK_SZ="{\"session_id\":\"$SSID\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat f\"},\"tool_response\":{\"stdout\":\"$big\"}}"
mut_root "$T/sk" bash-bare-cd-warn.sh
mut_root "$T/sk-mut" bash-bare-cd-warn.sh '' 's# \|\| \[ -S /dev/stdin \]##'
mut_root "$T/sk2" bash-output-size-warn.sh
if sock_escalates "$T/sk" bash-bare-cd-warn.sh "$SOCK_CD" "$SSID"; then ok "socket stdin: bash-bare-cd-warn captured session_id and wrote would-escalate"; else fail "socket stdin: bash-bare-cd-warn wrote no would-escalate row"; fi
grep -q "\"session_id\":\"$SSID\"" "$T/sock.jsonl" && ok "socket stdin: bash-bare-cd-warn row carries session_id" || fail "socket stdin: bash-bare-cd-warn row has an empty session_id"
if sock_escalates "$T/sk2" bash-output-size-warn.sh "$SOCK_SZ" "$SSID"; then ok "socket stdin: bash-output-size-warn captured session_id and wrote would-escalate"; else fail "socket stdin: bash-output-size-warn wrote no would-escalate row"; fi
sock_escalates "$T/sk-mut" bash-bare-cd-warn.sh "$SOCK_CD" "$SSID" && fail "mutant 'socket not captured' survived" || ok "mutant 'socket not captured' caught"
# the socket run prints what the pipe run prints
sock_hook "$T/sk" bash-bare-cd-warn.sh "$SOCK_CD" MOGUI_GUARD_LADDER_SHADOW=0; sock_out="$(sig)"
run_copy "$T/p" bash-bare-cd-warn.sh "$SOCK_CD"; pipe_out="$(sig)"
[ "$sock_out" = "$pipe_out" ] && ok "socket stdin: output identical to the pipe run" || fail "socket stdin: output differs from the pipe run"

# a large payload with session_id last: the key capture is one regex match (prefix stripping was quadratic, over 40 s at 200k)
late=$(python3 -c 'import json; print(json.dumps({"tool_name": "Bash", "tool_input": {"command": "ls"}, "tool_response": {"stdout": "x" * 200000}, "session_id": "late-id"}))')
late_s=$(printf '%s' "$late" | python3 -c 'import subprocess, sys, time
t = time.monotonic()
subprocess.run(sys.argv[1:], stdin=sys.stdin, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
print("%.2f" % (time.monotonic() - t))' env MOGUI_HOOK_FIRE_LOG="$T/late.jsonl" MOGUI_GUARD_LADDER_SHADOW=0 bash "$S/hooks/bash-output-size-warn.sh")
small=$(python3 -c 'import json; print(json.dumps({"tool_name": "Bash", "tool_input": {"command": "ls"}, "tool_response": {"stdout": "x"}, "session_id": "late-id"}))')
small_s=$(printf '%s' "$small" | python3 -c 'import subprocess, sys, time
t = time.monotonic()
subprocess.run(sys.argv[1:], stdin=sys.stdin, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
print("%.2f" % (time.monotonic() - t))' env MOGUI_HOOK_FIRE_LOG="$T/late-small.jsonl" MOGUI_GUARD_LADDER_SHADOW=0 bash "$S/hooks/bash-output-size-warn.sh")
python3 -c 'import sys; sys.exit(0 if float(sys.argv[1]) < float(sys.argv[2]) + 3 else 1)' "$late_s" "$small_s" && ok "a 200k payload with session_id last runs in ${late_s} s against ${small_s} s for a small one (bound: small + 3; the old capture took 19 s here)" || fail "a 200k payload with session_id last took ${late_s} s against ${small_s} s for a small one"
grep -q '"session_id":"late-id"' "$T/late.jsonl" && ok "session_id after a large field is still read" || fail "session_id after a large field was not read"
nul_id=$(bash -c '. "$1"; HOOK_PAYLOAD=$2; hook_keys_capture; printf %s "$HOOK_SESSION_ID"' _ "$S/lib/hook-fire-keys.sh" '{"session_id":null,"cwd":"/x"}')
[ -z "$nul_id" ] && ok "a null session_id reads as empty, not the next key" || fail "a null session_id read as '$nul_id'"

# secrets: a command's first word may be an env assignment; its value must reach neither the log nor the state
SECRET="not-a-secret-sentinel-7731"
leaks() { grep -rqF -- "$SECRET" "$T/sec.jsonl" "$T/sec-state.json" "$T/sec-state.json.lock" 2>/dev/null; }
sec_run() { # hook payload [env...]
  local hook="$1" payload="$2" i
  shift 2
  rm -rf "$T/sec.jsonl" "$T/sec-state.json"
  for i in 1 2 3; do
    printf '%s' "$payload" | env MOGUI_GUARD_LADDER_SYNC=1 MOGUI_HOOK_FIRE_LOG="$T/sec.jsonl" MOGUI_GUARD_LADDER_STATE="$T/sec-state.json" "$@" \
      bash "$S/hooks/$hook" >/dev/null 2>&1
  done
}
SEC_SZ="{\"session_id\":\"sec-$$\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"API_TOKEN=$SECRET curl https://x\"},\"tool_response\":{\"stdout\":\"$big\"}}"
sec_run bash-output-size-warn.sh "$SEC_SZ"
leaks && fail "output-size: the env-assignment value reached the fire log or state" || ok "output-size: no env-assignment value in the fire log or state"
grep -q '"target":"env-assignment"' "$T/sec.jsonl" && ok "output-size: target is the fixed 'env-assignment'" || fail "output-size: target is not 'env-assignment'"
grep -q would-escalate "$T/sec.jsonl" && ok "output-size: repeats of an env-assignment command still escalate" || fail "output-size: no would-escalate for the env-assignment target"
sec_run bash-output-size-warn.sh "${SEC_SZ/API_TOKEN=$SECRET curl/curl}"
grep -q '"target":"curl"' "$T/sec.jsonl" && ok "output-size: a plain first word is still recorded" || fail "output-size: plain first word lost"
SEC_CD="{\"session_id\":\"sec-$$\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd /x && API_TOKEN=$SECRET curl https://x\"}}"
sec_run bash-bare-cd-warn.sh "$SEC_CD"
leaks && fail "bare-cd: a later env-assignment value reached the fire log or state" || ok "bare-cd: target is the cd operand only, no later value"
grep -q '"target":"/x"' "$T/sec.jsonl" && ok "bare-cd: target is /x" || fail "bare-cd: target is not /x"
SEC_CD_NL="{\"session_id\":\"sec-$$\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd\\nAPI_TOKEN=$SECRET ./run\"}}"
sec_run bash-bare-cd-warn.sh "$SEC_CD_NL"
leaks && fail "bare-cd: an assignment on the line after a bare cd reached the fire log or state" || ok "bare-cd: an assignment on the line after a bare cd logs no value"
grep -q '"target":"env-assignment"' "$T/sec.jsonl" && ok "bare-cd: that target is 'env-assignment'" || fail "bare-cd: the next-line assignment target is not 'env-assignment'"
NUL_CD='{"session_id":"nul","tool_name":"Bash","tool_input":{"command":"cd /tmp/\u0000x"}}'
nul_err=$(printf '%s' "$NUL_CD" | env MOGUI_HOOK_FIRE_LOG="$T/nul.jsonl" MOGUI_GUARD_LADDER_SHADOW=0 bash "$S/hooks/bash-bare-cd-warn.sh" 2>&1 >/dev/null)
printf '%s' "$nul_err" | grep -qi 'null byte' && fail "bare-cd: a NUL in the cd target made bash warn on stderr: $nul_err" || ok "bare-cd: a NUL in the cd target adds no bash null-byte warning"
# the byte check: bash 3.2 never warns about a NUL, so read what python printed; a tee wrapper stands in for MOGUI_PYTHON
PY_TEE="$T/py-tee"
printf '%s\n' '#!/usr/bin/env bash' 'set -o pipefail' 'python3 "$@" | tee "$NUL_TEE_OUT"' > "$PY_TEE"
chmod +x "$PY_TEE"
nul_out() { printf '%s/nul-%s.py' "$T" "$1"; } # label : where python's stdout lands
nul_probe() { # label hook payload : fails when the hook printed nothing
  printf '%s' "$3" | env MOGUI_PYTHON="$PY_TEE" NUL_TEE_OUT="$(nul_out "$1")" MOGUI_HOOK_FIRE_LOG="$T/nul-$1.jsonl" MOGUI_GUARD_LADDER_SHADOW=0 \
    bash "$S/hooks/$2" >/dev/null 2>&1
  [ -s "$(nul_out "$1")" ]
}
nul_count() { # label : the NUL byte count, or "none" when python's output file is missing or empty
  [ -s "$(nul_out "$1")" ] || { printf none; return; }
  tr -dc '\000' < "$(nul_out "$1")" | wc -c | tr -d ' '
}
nul_probe cd bash-bare-cd-warn.sh "$NUL_CD" \
  && [ "$(head -n1 "$(nul_out cd)")" = warn ] && [ "$(sed -n 2p "$(nul_out cd)" | tr -d '\000')" = /tmp/x ] \
  && ok "bare-cd: python printed warn and the cd target" || fail "bare-cd: python did not print warn and the target"
[ "$(nul_count cd)" = 0 ] && ok "bare-cd: python printed 0 NUL bytes for a NUL in the cd target" || fail "bare-cd: NUL count for a NUL in the cd target is $(nul_count cd), want 0"
nul_probe sz bash-output-size-warn.sh "{\"session_id\":\"nul\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"l\\u0000s\"},\"tool_response\":{\"stdout\":\"$big\"}}" \
  && [[ "$(head -n1 "$(nul_out sz)")" == "[output-size]"* ]] \
  && [ "$(tr -d '\000\036' < "$(nul_out sz)" | tail -n1)" = ls ] \
  && ok "output-size: python printed the size line and the first word" || fail "output-size: python did not print the size line and the first word"
[ "$(nul_count sz)" = 0 ] && ok "output-size: python printed 0 NUL bytes for a NUL in the first word" || fail "output-size: NUL count for a NUL in the first word is $(nul_count sz), want 0"
for form in 'API_TOKEN+=' 'API_TOKEN[0]=' 'API_TOKEN[k]+='; do
  SEC_CD_F="{\"session_id\":\"sec-$$\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd\\n${form}$SECRET ./run\"}}"
  sec_run bash-bare-cd-warn.sh "$SEC_CD_F"
  leaks && fail "bare-cd: the value of '${form}' on the next line reached the fire log or state" || ok "bare-cd: '${form}' on the next line logs no value"
done
SEC_CD_EQ="{\"session_id\":\"sec-$$\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd /tmp/project=blue\"}}"
sec_run bash-bare-cd-warn.sh "$SEC_CD_EQ"
grep -q '"target":"/tmp/project=blue"' "$T/sec.jsonl" && ok "bare-cd: a path holding = that is not an assignment keeps its target" || fail "bare-cd: the path /tmp/project=blue lost its target"
SEC_TM="{\"session_id\":\"sec-$$\",\"tool_name\":\"Bash\",\"cwd\":\"$T\",\"tool_input\":{\"command\":\"orca orchestration send --body 'API_TOKEN=$SECRET at 13:3x'\"}}"
sec_run time-mask-warn.sh "$SEC_TM" MOGUI_TIME_MASK_OPS_ROOT="$T"
grep -q '"verdict": "warn"' "$T/sec.jsonl" || fail "time-mask: the hook did not warn, the secret row would be vacuous"
leaks && fail "time-mask: the env-assignment value reached the fire log or state" || ok "time-mask: target is the masked time only, no value"
for h in bd-gap-warn orch-inbox-warn seat-peer-warn sweep-due-warn worker-block-warn disk-space-warn; do
  [ -f "$S/hooks/$h.sh" ] || continue
  grep -E '^\s*TARGET=' "$S/hooks/$h.sh" | sed -E 's/\$\{?TARGET[#%}]?[^"]*//' | grep -Eq '\$|`' && fail "$h: a TARGET is built from a variable, check it for secrets" || ok "$h: every TARGET is a fixed word"
done

# the two mutants that survived round 2: the shadow call deleted in bd-gap-warn and orch-inbox-warn, the session-id sanitising line
mkdir -p "$T/bin"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/bd"; printf '#!/bin/sh\nexit 1\n' > "$T/bin/orca"
chmod +x "$T/bin/bd" "$T/bin/orca"  # before any row below puts $T/bin first: a non-executable stub lets the real tool run

# noninterference by construction: a hook whose read is bounded must not read the payload, so a cut-short read can
# change only its fire-log row, never its output; only hooks that pass `whole` may read HOOK_PAYLOAD
for f in "$S"/hooks/*.sh; do
  grep -q 'hook_keys_capture' "$f" || continue
  if grep -v '^[[:space:]]*#' "$f" | grep -q 'HOOK_PAYLOAD'; then
    grep -q '^hook_keys_capture whole' "$f" && ok "$(basename "$f"): reads HOOK_PAYLOAD and captures it whole" || fail "$(basename "$f"): reads HOOK_PAYLOAD after a bounded read"
  fi
done
# a writer that keeps stdin open (a tool shell's socket, a test runner): a hook that only needs session_id
# stops reading after HOOK_READ_MAX_S and keeps what it read; before, these hooks waited for an end that never came
cat > "$T/openrun.py" <<'PY'
import socket, subprocess, sys, time
mode, out = sys.argv[1], sys.argv[2]
a, b = socket.socketpair()
a.sendall(sys.argv[3].encode())
if mode == "closed":
    a.shutdown(socket.SHUT_WR)
t = time.monotonic()
with open(out + ".out", "wb") as so, open(out + ".err", "wb") as se:
    try:
        rc = subprocess.run(sys.argv[4:], stdin=b, stdout=so, stderr=se, timeout=10).returncode
    except subprocess.TimeoutExpired:
        print("hung")
        raise SystemExit(0)
with open(out + ".rc", "w") as f:
    f.write(str(rc))
print("%.2f" % (time.monotonic() - t))
PY
open_log() { printf '%s/open-%s-%s.jsonl' "$T" "$1" "$2"; } # mode hook.sh : the fire log of an open-writer run
open_run() { # mode root hook : prints seconds, or hung past 10 s; output in $T/open-<mode>.out/.err/.rc
  env PATH="$T/bin:$PATH" MOGUI_HOOK_FIRE_LOG="$(open_log "$1" "$3")" MOGUI_GUARD_LADDER_SHADOW=0 \
    python3 "$T/openrun.py" "$1" "$T/open-$1" "{\"session_id\":\"open-${3%.sh}\",\"prompt\":\"x\"}" bash "$2/scripts/hooks/$3"
}
open_sig() { cat "$T/open-$1.out" "$T/open-$1.err" "$T/open-$1.rc" 2>/dev/null | shasum | cut -c1-40; }
within3() { [ "$1" != hung ] && [ "$2" != hung ] && python3 -c 'import sys; sys.exit(0 if float(sys.argv[1]) < float(sys.argv[2]) + 3 else 1)' "$1" "$2"; }
for h in bd-gap-warn orch-inbox-warn worker-block-warn sweep-due-warn seat-peer-warn disk-space-warn; do
  [ -f "$S/hooks/$h.sh" ] || continue
  closed=$(open_run closed "$S/.." "$h.sh"); closed_sig=$(open_sig closed)
  held=$(open_run held "$S/.." "$h.sh"); held_sig=$(open_sig held)
  within3 "$held" "$closed" && ok "$h: a writer that keeps stdin open costs ${held} s against ${closed} s closed (bound: closed + 3)" || fail "$h: a writer that keeps stdin open held the hook (${held} s against ${closed} s closed)"
  [ "$held_sig" = "$closed_sig" ] && ok "$h: stdout, stderr and exit code are the same with stdin held open" || fail "$h: output differs when the writer keeps stdin open"
  grep -q "\"session_id\":\"open-$h\"" "$(open_log held "$h.sh")" 2>/dev/null && ok "$h: the bounded read still gives the session_id" || fail "$h: no session_id after the bounded read"
done
# a whole-read hook still skips a bad setting before reading stdin, so a held writer cannot hold it (as before unit 1)
el=$(env MOGUI_BASH_OUTPUT_WARN_CHARS=abc MOGUI_HOOK_FIRE_LOG="$T/open-inv.jsonl" MOGUI_GUARD_LADDER_SHADOW=0 \
  python3 "$T/openrun.py" held "$T/open-inv" '{"session_id":"inv","tool_response":{"stdout":"x"}}' bash "$S/hooks/bash-output-size-warn.sh")
[ "$el" != hung ] && ok "output-size: an invalid threshold skips without waiting on a held writer (${el} s)" || fail "output-size: an invalid threshold waited on a held writer"
mut_root "$T/m-open" orch-inbox-warn.sh '' 's#HOOK_PAYLOAD=\$\(_hk_read_stdin 2>/dev/null\)#HOOK_PAYLOAD=$(cat 2>/dev/null)#'
el=$(open_run held "$T/m-open" orch-inbox-warn.sh)
[ "$el" = hung ] && ok "mutant 'unbounded stdin read' caught (hung)" || fail "mutant 'unbounded stdin read' survived (${el} s)"
chmod +x "$T/bin/bd" "$T/bin/orca"
printf '{"ts":%s,"decision":"ALLOW","job_id":"j1"}\n' "$(date +%s)" > "$T/ledger.jsonl"
ESID="esc-$$"
ESC_UP="{\"session_id\":\"$ESID\",\"prompt\":\"hi\"}"
mut_root "$T/m1" bd-gap-warn.sh
mut_root "$T/m1x" bd-gap-warn.sh '/^  hook_ladder_shadow "bd-gap-warn"/d'
sock_escalates "$T/m1" bd-gap-warn.sh "$ESC_UP" "$ESID" DISPATCH_GATE_LEDGER="$T/ledger.jsonl" PATH="$T/bin:$PATH" \
  && ok "bd-gap-warn: 3 repeats write would-escalate" || fail "bd-gap-warn: no would-escalate after 3 repeats"
sock_escalates "$T/m1x" bd-gap-warn.sh "$ESC_UP" "$ESID" DISPATCH_GATE_LEDGER="$T/ledger.jsonl" PATH="$T/bin:$PATH" \
  && fail "mutant 'bd-gap-warn shadow call deleted' survived" || ok "mutant 'bd-gap-warn shadow call deleted' caught"
mut_root "$T/m2" orch-inbox-warn.sh
mut_root "$T/m2x" orch-inbox-warn.sh '/^  hook_ladder_shadow "orch-inbox-warn"/d'
sock_escalates "$T/m2" orch-inbox-warn.sh "$ESC_UP" "$ESID" PATH="$T/bin:$PATH" \
  && ok "orch-inbox-warn: 3 repeats write would-escalate" || fail "orch-inbox-warn: no would-escalate after 3 repeats"
sock_escalates "$T/m2x" orch-inbox-warn.sh "$ESC_UP" "$ESID" PATH="$T/bin:$PATH" \
  && fail "mutant 'orch-inbox-warn shadow call deleted' survived" || ok "mutant 'orch-inbox-warn shadow call deleted' caught"
mut_root "$T/m3x" bash-bare-cd-warn.sh '' '\#rest="\$\{rest//\[\^A-Za-z0-9_-\]/\}"#d'
DIRTY="{\"session_id\":\"ab/c d\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cd /x\"}}"
rm -f "$T/sock.jsonl"; sock_hook "$T/sk" bash-bare-cd-warn.sh "$DIRTY" >/dev/null 2>&1
grep -q '"session_id":"abcd"' "$T/sock.jsonl" && ok "session id: characters outside [A-Za-z0-9_-] are dropped" || fail "session id: not sanitised"
rm -f "$T/sock.jsonl"; sock_hook "$T/m3x" bash-bare-cd-warn.sh "$DIRTY" >/dev/null 2>&1
grep -q '"session_id":"abcd"' "$T/sock.jsonl" && fail "mutant 'session id not sanitised' survived" || ok "mutant 'session id not sanitised' caught"

[ "$F" -eq 0 ] && echo "test-guard-ladder: all passed" || echo "test-guard-ladder: FAILED"
exit "$F"
