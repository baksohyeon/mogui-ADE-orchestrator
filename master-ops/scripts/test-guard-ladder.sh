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
# The hooks that still call the ladder are worker-block-warn.sh (a shell hook) and
# time-mask-warn.sh (a Python hook that writes its own row and hands it to the same function).
SID="sess-$$"
mkdir -p "$T/bin"
# worker-block-warn asks orca for a pane listing; a fake keeps the row deterministic and offline.
cat > "$T/bin/orca" <<'EOFORCA'
#!/usr/bin/env bash
[ "$1 $2" = "terminal list" ] && printf '%s\n' "$FAKE_LISTING"
EOFORCA
chmod +x "$T/bin/orca"

run_hook() { # shadow(0|1) fire-log state hook payload [env...]
  local shadow="$1" log="$2" state="$3" hook="$4" payload="$5"
  shift 5
  printf '%s' "$payload" | env MOGUI_GUARD_LADDER_SYNC=1 MOGUI_GUARD_LADDER_SHADOW="$shadow" MOGUI_HOOK_FIRE_LOG="$log" \
    MOGUI_GUARD_LADDER_STATE="$state" "$@" bash "$S/hooks/$hook" >"$T/stdout" 2>"$T/stderr"
  echo $? >"$T/rc"
}
sig() { printf '%s|%s|%s' "$(cat "$T/stdout" "$T/stderr" | shasum | cut -c1-40)" "$(cat "$T/rc")" "$(wc -c <"$T/stdout")/$(wc -c <"$T/stderr")"; }

BLOCKED_PANE="term_aaaaaaaa  worker  Do you want to proceed?"
UP="{\"session_id\":\"$SID\",\"prompt\":\"hi\"}"
TM="{\"session_id\":\"$SID\",\"tool_name\":\"Bash\",\"cwd\":\"$T\",\"tool_input\":{\"command\":\"orca orchestration send --body 13:3x\"}}"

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
  # The shell hook writes a compact row; the Python hook writes json.dumps output with spaces after colons.
  grep -Eq "\"rule\": ?\"[a-z-]*\", ?\"target\": ?\"[^\"]*\", ?\"session_id\": ?\"$SID\"" "$T/on.jsonl" \
    && ok "$label: fire-log row carries rule, target, session_id" || fail "$label: row keys missing"
  rm -f "$T/off.jsonl" "$T/on.jsonl" "$T/off-state.json" "$T/on-state.json"
}
check_identical "worker-block-warn" worker-block-warn.sh "$UP" FAKE_LISTING="$BLOCKED_PANE" PATH="$T/bin:$PATH"
check_identical "time-mask-warn" time-mask-warn.sh "$TM" MOGUI_TIME_MASK_OPS_ROOT="$T"

# a session id from a different session never escalates this one
run_hook 1 "$T/iso.jsonl" "$T/iso-state.json" worker-block-warn.sh "$UP" FAKE_LISTING="$BLOCKED_PANE" PATH="$T/bin:$PATH"
run_hook 1 "$T/iso.jsonl" "$T/iso-state.json" worker-block-warn.sh "${UP/$SID/other-$$}" FAKE_LISTING="$BLOCKED_PANE" PATH="$T/bin:$PATH"
run_hook 1 "$T/iso.jsonl" "$T/iso-state.json" worker-block-warn.sh "$UP" FAKE_LISTING="$BLOCKED_PANE" PATH="$T/bin:$PATH"
grep -q would-escalate "$T/iso.jsonl" && fail "hook: interleaved sessions escalated" || ok "hook: interleaved sessions do not escalate each other"

# Against the merged version: the kept hooks' output must not change in this branch.
# A git read that fails is a SKIP with its reason, never a quiet fall back to this checkout's hook.
fetch_root() { # dir ref file... : the files at ref; returns 1 and prints the reason if git cannot read one
  local dir="$1" ref="$2" f
  shift 2
  for f in "$@"; do
    mkdir -p "$dir/$(dirname "$f")"
    git -C "$S/.." show "$ref:./$f" >"$dir/$f" 2>"$T/git-err" || { head -1 "$T/git-err"; return 1; }
  done
}
run_copy() { # root hook payload [env...]
  local root="$1" hook="$2" payload="$3"
  shift 3
  printf '%s' "$payload" | env MOGUI_GUARD_LADDER_SYNC=1 MOGUI_GUARD_LADDER_STATE="$T/copy-state.json" MOGUI_HOOK_FIRE_LOG="$T/copy.jsonl" \
    "$@" bash "$root/scripts/hooks/$hook" >"$T/stdout" 2>"$T/stderr"
  echo $? >"$T/rc"
}
base_compare() { # label ref file...
  local label="$1" ref="$2" reason hook payload extra want got
  shift 2
  if ! reason=$(fetch_root "$T/base-$label" "$ref" "$@"); then
    echo "SKIP: $label comparison, git cannot read $ref: $reason"
    return 0
  fi
  # worker-block-warn: a pane listing that warns, so the comparison is not between two silences.
  run_copy "$T/base-$label" worker-block-warn.sh "$UP" FAKE_LISTING="$BLOCKED_PANE" PATH="$T/bin:$PATH"; want="$(sig)"
  run_copy "$S/.." worker-block-warn.sh "$UP" FAKE_LISTING="$BLOCKED_PANE" PATH="$T/bin:$PATH"; got="$(sig)"
  [ "$got" = "$want" ] && ok "worker-block-warn: output identical to $label" || fail "worker-block-warn: output differs from $label ($got vs $want)"
  # time-mask-warn: a warn surface, same rule.
  run_copy "$T/base-$label" time-mask-warn.sh "$TM" MOGUI_TIME_MASK_OPS_ROOT="$T"; want="$(sig)"
  run_copy "$S/.." time-mask-warn.sh "$TM" MOGUI_TIME_MASK_OPS_ROOT="$T"; got="$(sig)"
  [ "$got" = "$want" ] && ok "time-mask-warn: output identical to $label" || fail "time-mask-warn: output differs from $label ($got vs $want)"
}
base_compare "origin/main" origin/main \
  scripts/hooks/worker-block-warn.sh scripts/hooks/time-mask-warn.sh \
  scripts/hooks/time_mask_warn.py scripts/hooks/time_mask_patterns.py \
  scripts/approval-prompt-markers.txt scripts/lib/hook-fire-keys.sh scripts/lib/guard_ladder.py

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
SEC_TM="{\"session_id\":\"sec-$$\",\"tool_name\":\"Bash\",\"cwd\":\"$T\",\"tool_input\":{\"command\":\"orca orchestration send --body 'API_TOKEN=$SECRET at 13:3x'\"}}"
sec_run time-mask-warn.sh "$SEC_TM" MOGUI_TIME_MASK_OPS_ROOT="$T"
grep -q '"verdict": "warn"' "$T/sec.jsonl" || fail "time-mask: the hook did not warn, the secret row would be vacuous"
leaks && fail "time-mask: the env-assignment value reached the fire log or state" || ok "time-mask: target is the masked time only, no value"
# every kept hook's TARGET is a fixed word, so a value can never reach a row
for h in worker-block-warn succession-due time-mask-warn; do
  [ -f "$S/hooks/$h.sh" ] || continue
  grep -E '^\s*TARGET=' "$S/hooks/$h.sh" | sed -E 's/\$\{?TARGET[#%}]?[^"]*//' | grep -Eq '\$|`' && fail "$h: a TARGET is built from a variable, check it for secrets" || ok "$h: every TARGET is a fixed word"
done

# --- 4. Claude Code hands a hook its stdin as a unix socket, not a pipe or a file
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
sock_hook() { # hook payload [env...] : the hook with a socket on stdin, shadow in the foreground
  local hook="$1" payload="$2"
  shift 2
  env MOGUI_GUARD_LADDER_SYNC=1 MOGUI_HOOK_FIRE_LOG="$T/sock.jsonl" MOGUI_GUARD_LADDER_STATE="$T/sock-state.json" "$@" \
    python3 "$T/sockrun.py" "$payload" "$T/stdout" "$T/stderr" bash "$S/hooks/$hook"
  local rc=$?
  echo "$rc" >"$T/rc"
  return "$rc"
}
sock_escalates() { # hook payload sid [env...] : three socket runs; 0 if a would-escalate row for sid appeared
  local hook="$1" payload="$2" sid="$3" i
  shift 3
  rm -f "$T/sock.jsonl" "$T/sock-state.json"
  for i in 1 2 3; do sock_hook "$hook" "$payload" "$@" >/dev/null 2>&1; done
  grep -Eq "\"verdict\": ?\"would-escalate\".*\"session_id\": ?\"$sid\"" "$T/sock.jsonl" 2>/dev/null
}
SSID="sock-$$"
SOCK_UP="{\"session_id\":\"$SSID\",\"prompt\":\"hi\"}"
if sock_escalates worker-block-warn.sh "$SOCK_UP" "$SSID" FAKE_LISTING="$BLOCKED_PANE" PATH="$T/bin:$PATH"; then
  ok "socket stdin: worker-block-warn captured session_id and wrote would-escalate"
else
  fail "socket stdin: worker-block-warn wrote no would-escalate row"
fi
grep -q "\"session_id\":\"$SSID\"" "$T/sock.jsonl" && ok "socket stdin: worker-block-warn row carries session_id" || fail "socket stdin: worker-block-warn row has an empty session_id"
# the socket run prints what the pipe run prints
sock_hook worker-block-warn.sh "$SOCK_UP" MOGUI_GUARD_LADDER_SHADOW=0 FAKE_LISTING="$BLOCKED_PANE" PATH="$T/bin:$PATH"; sock_out="$(sig)"
run_copy "$S/.." worker-block-warn.sh "$SOCK_UP" FAKE_LISTING="$BLOCKED_PANE" PATH="$T/bin:$PATH"; pipe_out="$(sig)"
[ "$sock_out" = "$pipe_out" ] && ok "socket stdin: output identical to the pipe run" || fail "socket stdin: output differs from the pipe run"

# session ids are sanitised: characters outside [A-Za-z0-9_-] are dropped before the row is written
DIRTY="{\"session_id\":\"ab/c d\",\"prompt\":\"hi\"}"
rm -f "$T/sock.jsonl"; sock_hook worker-block-warn.sh "$DIRTY" FAKE_LISTING="$BLOCKED_PANE" PATH="$T/bin:$PATH" >/dev/null 2>&1
grep -q '"session_id":"abcd"' "$T/sock.jsonl" && ok "session id: characters outside [A-Za-z0-9_-] are dropped" || fail "session id: not sanitised"
nul_id=$(bash -c '. "$1"; HOOK_PAYLOAD=$2; hook_keys_capture; printf %s "$HOOK_SESSION_ID"' _ "$S/lib/hook-fire-keys.sh" '{"session_id":null,"cwd":"/x"}')
[ -z "$nul_id" ] && ok "a null session_id reads as empty, not the next key" || fail "a null session_id read as '$nul_id'"

# no payload at all: no session id, no shadow row, same exit 0
printf '' | MOGUI_HOOK_FIRE_LOG="$T/nopay.jsonl" MOGUI_GUARD_LADDER_STATE="$T/nopay-state.json" bash "$S/hooks/worker-block-warn.sh" >/dev/null 2>&1 </dev/null
[ ! -e "$T/nopay-state.json" ] && ok "hook: no session id, no state file" || fail "hook: wrote state without a session id"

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
open_run() { # mode hook : prints seconds, or hung past 10 s; output in $T/open-<mode>.out/.err/.rc
  env PATH="$T/bin:$PATH" FAKE_LISTING="$BLOCKED_PANE" MOGUI_HOOK_FIRE_LOG="$T/open-$1-$2.jsonl" MOGUI_GUARD_LADDER_SHADOW=0 \
    python3 "$T/openrun.py" "$1" "$T/open-$1" "{\"session_id\":\"open-${2%.sh}\",\"prompt\":\"x\"}" bash "$S/hooks/$2"
}
open_sig() { cat "$T/open-$1.out" "$T/open-$1.err" "$T/open-$1.rc" 2>/dev/null | shasum | cut -c1-40; }
within3() { [ "$1" != hung ] && [ "$2" != hung ] && python3 -c 'import sys; sys.exit(0 if float(sys.argv[1]) < float(sys.argv[2]) + 3 else 1)' "$1" "$2"; }
for h in worker-block-warn succession-due; do
  [ -f "$S/hooks/$h.sh" ] || continue
  closed=$(open_run closed "$h.sh"); closed_sig=$(open_sig closed)
  held=$(open_run held "$h.sh"); held_sig=$(open_sig held)
  within3 "$held" "$closed" && ok "$h: a writer that keeps stdin open costs ${held} s against ${closed} s closed (bound: closed + 3)" || fail "$h: a writer that keeps stdin open held the hook (${held} s against ${closed} s closed)"
  [ "$held_sig" = "$closed_sig" ] && ok "$h: stdout, stderr and exit code are the same with stdin held open" || fail "$h: output differs when the writer keeps stdin open"
done
grep -q '"session_id":"open-worker-block-warn"' "$T/open-held-worker-block-warn.sh.jsonl" 2>/dev/null \
  && ok "worker-block-warn: the bounded read still gives the session_id" || fail "worker-block-warn: no session_id after the bounded read"

# noninterference by construction: a hook whose read is bounded must not read the payload, so a cut-short read can
# change only its fire-log row, never its output; only hooks that pass `whole` may read HOOK_PAYLOAD
for f in "$S"/hooks/*.sh; do
  grep -q 'hook_keys_capture' "$f" || continue
  if grep -v '^[[:space:]]*#' "$f" | grep -q 'HOOK_PAYLOAD'; then
    grep -q '^hook_keys_capture whole' "$f" && ok "$(basename "$f"): reads HOOK_PAYLOAD and captures it whole" || fail "$(basename "$f"): reads HOOK_PAYLOAD after a bounded read"
  fi
done

# time-mask: the shadow is detached, so a held state lock does not delay the hook. An orca body is
# a surface that only warns; a bd write is denied and logs verdict block, which the ladder does not take.
mkdir -p "$T/tm-state.json.lock"
t0=$(python3 -c 'import time;print(time.time())')
printf '%s' "$TM" | MOGUI_HOOK_FIRE_LOG="$T/tm.jsonl" MOGUI_GUARD_LADDER_STATE="$T/tm-state.json" MOGUI_TIME_MASK_OPS_ROOT="$T" bash "$S/hooks/time-mask-warn.sh" >/dev/null 2>&1
t1=$(python3 -c 'import time;print(time.time())')
elapsed=$(python3 -c "print(int(($t1 - $t0) * 1000))")
grep -q '"verdict": "warn"' "$T/tm.jsonl" || fail "time-mask: the hook did not warn, the lock row would be vacuous"
[ "$elapsed" -lt 1500 ] && ok "time-mask: lock held, hook wall time ${elapsed} ms (the lock wait is 2000 ms)" || fail "time-mask: hook waited ${elapsed} ms with the lock held"
rmdir "$T/tm-state.json.lock"

[ "$F" -eq 0 ] && echo "test-guard-ladder: all passed" || echo "test-guard-ladder: FAILED"
exit "$F"
