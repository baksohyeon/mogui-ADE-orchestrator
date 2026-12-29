#!/bin/bash
# dispatch --terminal refuses a reused claude pane whose newest worktree
# transcript names a model other than the tier's, before task-create and the claim.
# Whole-script runs with a stub gate, a stub orca and a stub model-identity-probe
# that prints the real probe's text formats (OK / DRIFT: <id>=<n> / <none> /
# transcript_error), since the real one lives in the orchestrator checkout.
#
# usage: test-dispatch-reused-pane-model.sh [DISPATCH_FILE]
#   DISPATCH_FILE  dispatch to test instead of the sibling one (the fail-before
#                  run points it at a copy of origin/main's dispatch)
set -u

CWD_BEFORE="$(ls -A)"
here=$(cd "$(dirname "$0")" && pwd)
dispatch=${1:-$here/dispatch}
REFUSE_EXIT=6
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
F=0
ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*" >&2; F=1; }

fixture="$work/master-ops"
fake_bin="$work/bin"
state="$work/state"
policy="$work/policy.json"
rules="$fixture/rules/standing-rules.md"
gate="$work/dispatch-gate"
pane_wt="$work/pane-wt"
home="$work/home"
probe="$work/scripts/model-identity-probe"
mkdir -p "$fixture/scripts/lib" "$fixture/rules" "$fake_bin" "$home" "$state" "$work/scripts"
: > "$state/dispatch-ledger.jsonl"
cp "$here/lib/orca_json.py" "$fixture/scripts/lib/orca_json.py"
cp "$here/mogui_log.py" "$fixture/scripts/mogui_log.py"
cp "$here/approval-prompt-markers.txt" "$fixture/scripts/approval-prompt-markers.txt"
printf '\n' > "$rules"
printf '{"tiers":{"efficient":["claude-sonnet-5-5"],"top":["claude-opus-5-5"]}}\n' > "$policy"
cp "$here/fixtures/fake-dispatch-gate" "$gate"
chmod +x "$gate"
# dispatch carries {{RUNTIME_ROOT}} placeholders: point the gate and the probe at the fixture.
sed -e "s|^GATE=.*|GATE=$gate|" -e "s|^PROBE_BIN=.*|PROBE_BIN=$probe|" -e "s|^RUNTIME_SCRIPTS=.*|RUNTIME_SCRIPTS=$work/scripts|" "$dispatch" > "$fixture/scripts/dispatch"
chmod +x "$fixture/scripts/dispatch"
# A --worktree dispatch runs the claude pre-trust step before launch; stub it as trusted.
printf '#!/bin/sh\necho "Summary: trusted 1"\n' > "$work/scripts/claude-worker-pretrust"
chmod +x "$work/scripts/claude-worker-pretrust"
git init -q "$pane_wt"
git -C "$pane_wt" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
printf -- '---\ntier: efficient\n---\n# efficient contract\n' > "$work/eff.md"

# Stub probe: the real probe's output for --transcript FILE --expect ID.
cat > "$probe" <<'EOF'
#!/bin/bash
file="" expect=""
while [ $# -gt 0 ]; do
  case "$1" in --transcript) file=$2; shift 2;; --expect) expect=$2; shift 2;; *) shift;; esac
done
if [ ! -f "$file" ]; then echo "MODEL-PROBE DRIFT: transcript_error=missing — act"; exit 2; fi
ids=$(grep -o '"model":"[^"]*"' "$file" | cut -d'"' -f4)
if [ -z "$ids" ]; then echo "MODEL-PROBE DRIFT: <none> — act"; exit 2; fi
if [ "$(printf '%s\n' "$ids" | grep -vxc "$expect")" = 0 ]; then
  n=$(printf '%s\n' "$ids" | wc -l | tr -d ' ')
  echo "MODEL-PROBE OK $expect $n/$n"; exit 0
fi
echo "MODEL-PROBE DRIFT: $(printf '%s\n' "$ids" | sort | uniq -c | awk '{printf "%s%s=%s", s, $2, $1; s=", "}') — act"
exit 2
EOF
chmod +x "$probe"

cat > "$fake_bin/orca" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$ORCA_LOG"
case "$1:$2" in
  orchestration:task-create) printf '{"ok":true,"result":{"taskId":"task_test"}}\n';;
  orchestration:dispatch) printf '{"ok":true,"result":{"dispatchId":"ctx_test"}}\n';;
  orchestration:dispatch-show) printf '{"ok":true,"result":{"status":"completed"}}\n';;
  terminal:show) printf '{"result":{"terminal":{"handle":"term_pane","worktreePath":"%s"}}}\n' "$PANE_WT";;
  terminal:list) printf '{"result":{"terminals":[{"handle":"term_pane","worktreePath":"%s"}]}}\n' "$PANE_WT";;
  terminal:read) printf 'unknown\n';;
  *) printf '{}\n';;
esac
EOF
chmod +x "$fake_bin/orca"
pinned_python=$("${MOGUI_PYTHON:-python3}" -c 'import sys; print(sys.executable)') \
  || { echo "cannot resolve the interpreter to pin" >&2; exit 2; }
printf '#!/bin/sh\nexec "%s" "$@"\n' "$pinned_python" > "$fake_bin/python3"
chmod +x "$fake_bin/python3"
printf '#!/bin/bash\nexit 0\n' > "$fake_bin/sleep"
# dispatch refuses a launch without bd on PATH (the required-infra check); the runner may not have it installed.
printf '#!/bin/bash\nexit 0\n' > "$fake_bin/bd"
chmod +x "$fake_bin/sleep" "$fake_bin/bd"

transcript_dir="$home/.claude/projects/$(printf '%s' "$pane_wt" | sed 's|[/.]|-|g')"

# set_transcript MODEL_ID...: the pane's newest transcript, one assistant message per id.
set_transcript() {
  rm -rf "$transcript_dir"
  [ $# -gt 0 ] || return 0
  mkdir -p "$transcript_dir"
  local id
  for id in "$@"; do
    printf '{"type":"assistant","message":{"role":"assistant","model":"%s"}}\n' "$id" >> "$transcript_dir/session.jsonl"
  done
}

# run_dispatch EXTRA_ARG...: stdout+stderr in $out, exit code in $status.
run_dispatch() {
  : > "$work/orca.log"
  : > "$work/gate.log"
  out=$(env -i PATH="$fake_bin:$PATH" HOME="$home" ORCA_LOG="$work/orca.log" PANE_WT="$pane_wt" \
    MOGUI_OPS_REPO="$fixture" MOGUI_RUNTIME_ROOT="$work" MOGUI_STATE_DIR="$state" \
    DISPATCH_STANDING_RULES="$rules" FAKE_GATE_LOG="$work/gate.log" \
    bash "$fixture/scripts/dispatch" --contract "$work/eff.md" --runtime claude \
    --terminal term_pane --spec test-spec --tier-policy "$policy" \
    --no-card "reused pane model coverage" "$@" 2>&1)
  status=$?
}

reached() { grep -qE "$1" "$work/orca.log"; }

# (a) the pane runs Opus, the efficient tier's model is Sonnet: refused before anything is created.
set_transcript claude-opus-5-5 claude-opus-5-5
run_dispatch
if [ "$status" -eq "$REFUSE_EXIT" ] \
    && printf '%s\n' "$out" | grep -q 'measured=claude-opus-5-5 expected=claude-sonnet-5-5' \
    && printf '%s\n' "$out" | grep -q 'transcript=session.jsonl' \
    && printf '%s\n' "$out" | grep -q 'Dispatch to a new pane' \
    && ! reached 'task-create|orchestration dispatch|terminal send' \
    && ! grep -qw register "$work/gate.log"; then
  ok "(a) opus transcript on an efficient-tier dispatch: exit $status, nothing created or injected"
else
  fail "(a) rc=$status (want $REFUSE_EXIT) calls=$(tr '\n' ';' < "$work/orca.log") out=$(printf '%s' "$out" | tail -4)"
fi

# (b) the pane already runs the tier's model: dispatch proceeds.
set_transcript claude-sonnet-5-5
run_dispatch
if [ "$status" -eq 0 ] && reached 'task-create' && reached 'orchestration dispatch' \
    && ! printf '%s\n' "$out" | grep -q 'not measured before delivery'; then
  ok "(b) sonnet transcript: dispatch proceeds (exit $status)"
else
  fail "(b) rc=$status calls=$(tr '\n' ';' < "$work/orca.log") out=$(printf '%s' "$out" | tail -4)"
fi

# (c) no transcript: today's path, plus one line saying the model was not measured.
set_transcript
run_dispatch
if [ "$status" -eq 0 ] && reached 'task-create' && reached 'orchestration dispatch' \
    && [ "$(printf '%s\n' "$out" | grep -c 'reused pane model · not measured before delivery')" = 1 ]; then
  ok "(c) no transcript: dispatch proceeds (exit $status) with one not-measured line"
else
  fail "(c) rc=$status calls=$(tr '\n' ';' < "$work/orca.log") out=$(printf '%s' "$out" | tail -4)"
fi

# (d) --check-only runs the same check.
set_transcript claude-opus-5-5
run_dispatch --check-only
if [ "$status" -eq "$REFUSE_EXIT" ] && printf '%s\n' "$out" | grep -q 'measured=claude-opus-5-5'; then
  ok "(d) --check-only with the opus transcript: exit $status"
else
  fail "(d) rc=$status (want $REFUSE_EXIT) out=$(printf '%s' "$out" | tail -4)"
fi

# (e) two transcripts in the folder, the newer on the tier's model and the older on another:
# the newest-file scope applies (a sibling pane's file can pass), and the file name is printed.
set_transcript claude-opus-5-5
mv "$transcript_dir/session.jsonl" "$transcript_dir/older-opus.jsonl"
touch -t 202001010000 "$transcript_dir/older-opus.jsonl"
printf '{"type":"assistant","message":{"role":"assistant","model":"claude-sonnet-5-5"}}\n' > "$transcript_dir/newer-sonnet.jsonl"
run_dispatch
if [ "$status" -eq 0 ] && reached 'task-create' \
    && printf '%s\n' "$out" | grep -q 'measured claude-sonnet-5-5 in newer-sonnet.jsonl' \
    && ! printf '%s\n' "$out" | grep -q 'older-opus'; then
  ok "(e) newer sonnet and older opus transcripts: proceeds (exit $status) and names newer-sonnet.jsonl"
else
  fail "(e) rc=$status out=$(printf '%s' "$out" | grep 'reused pane' | tr '\n' ';')"
fi

# (f) a reused pane with no --worktree and a transcript on the tier's model: step 5 scopes the
# registered probe to the pane's own transcript folder instead of reporting the model unavailable.
set_transcript claude-sonnet-5-5
run_dispatch
register_line=$(grep -w register "$work/gate.log" | head -1)
if [ "$status" -eq 0 ] \
    && printf '%s\n' "$register_line" | grep -q -- "--model-probe-cmd" \
    && printf '%s\n' "$register_line" | grep -qF "$transcript_dir" \
    && ! printf '%s\n' "$out" | grep -q 'model=unavailable'; then
  ok "(f) reused pane, no --worktree: register probe scoped to the pane transcript folder (exit $status)"
else
  fail "(f) rc=$status register=$register_line out=$(printf '%s' "$out" | grep -i 'probe' | tr '\n' ';')"
fi

# (g) Claude Code writes <synthetic> assistant entries (for example on API errors): one next to the
# tier's model is not a different model.
set_transcript claude-sonnet-5-5 '<synthetic>' claude-sonnet-5-5
run_dispatch
if [ "$status" -eq 0 ] && reached 'task-create' && ! printf '%s\n' "$out" | grep -q 'synthetic'; then
  ok "(g) tier model plus a <synthetic> entry: dispatch proceeds (exit $status)"
else
  fail "(g) rc=$status out=$(printf '%s' "$out" | tail -4)"
fi

# (h) a dated id (MODEL-YYYYMMDD) is the listed alias's own model; any other suffix is not.
set_transcript claude-sonnet-5-5-20251001
run_dispatch
if [ "$status" -eq 0 ] && reached 'task-create'; then
  ok "(h) dated transcript id on the alias --model: dispatch proceeds (exit $status)"
else
  fail "(h) rc=$status out=$(printf '%s' "$out" | tail -4)"
fi
for other in claude-sonnet-5-5-2025 claude-sonnet-5-5-20251001x claude-sonnet-5-5-latest; do
  set_transcript claude-sonnet-5-5 "$other"
  run_dispatch
  if [ "$status" -eq "$REFUSE_EXIT" ] && printf '%s\n' "$out" | grep -qF "measured=$other" && ! reached 'task-create'; then
    ok "(h) $other is another model: exit $status"
  else
    fail "(h) $other rc=$status (want $REFUSE_EXIT) out=$(printf '%s' "$out" | tail -4)"
  fi
done

# (i) another model next to the tier's model and a <synthetic> entry still refuses.
set_transcript claude-sonnet-5-5 '<synthetic>' claude-opus-5-5
run_dispatch
if [ "$status" -eq "$REFUSE_EXIT" ] && printf '%s\n' "$out" | grep -q 'measured=claude-opus-5-5' \
    && ! printf '%s\n' "$out" | grep -q 'measured=.*synthetic' && ! reached 'task-create'; then
  ok "(i) tier model, <synthetic> and opus: exit $status, only opus named"
else
  fail "(i) rc=$status (want $REFUSE_EXIT) out=$(printf '%s' "$out" | tail -4)"
fi

# (j) mgm-ig9i.10: --worktree names the pane's own checkout by another path while the pane's folder
# holds the tier's model and that other path holds another model. The pane is measured, so the
# dispatch proceeds, the register probe names the pane's folder, and no MODEL_PROBE_FAILED appears.
pane_link="$work/pane-link"
ln -s "$pane_wt" "$pane_link"
link_dir="$home/.claude/projects/$(printf '%s' "$pane_link" | sed 's|[/.]|-|g')"
mkdir -p "$link_dir"
printf '{"type":"assistant","message":{"role":"assistant","model":"claude-opus-5-5"}}\n' > "$link_dir/session.jsonl"
set_transcript claude-sonnet-5-5
run_dispatch --worktree "path:$pane_link"
register_line=$(grep -w register "$work/gate.log" | head -1)
if [ "$status" -eq 0 ] && reached 'task-create' \
    && printf '%s\n' "$out" | grep -q 'measured claude-sonnet-5-5' \
    && printf '%s\n' "$register_line" | grep -qF "$transcript_dir" \
    && ! printf '%s\n' "$register_line" | grep -qF "$link_dir" \
    && ! printf '%s\n' "$out" | grep -q 'MODEL_PROBE_FAILED'; then
  ok "(j) --worktree elsewhere, sonnet pane: proceeds (exit $status), register names the pane folder, no MODEL_PROBE_FAILED"
else
  fail "(j) rc=$status register=$(printf '%s' "$register_line" | grep -o 'model-probe-cmd[^-]*') out=$(printf '%s' "$out" | grep -E 'reused pane|MODEL_PROBE' | tr '\n' ';')"
fi

# (k) the mirror: the pane runs opus while --worktree names a checkout whose folder holds sonnet.
printf '{"type":"assistant","message":{"role":"assistant","model":"claude-sonnet-5-5"}}\n' > "$link_dir/session.jsonl"
set_transcript claude-opus-5-5
run_dispatch --worktree "path:$pane_link"
if [ "$status" -eq "$REFUSE_EXIT" ] \
    && printf '%s\n' "$out" | grep -q 'measured=claude-opus-5-5 expected=claude-sonnet-5-5' \
    && ! reached 'task-create|orchestration dispatch'; then
  ok "(k) --worktree elsewhere, opus pane: exit $status, the pane's model is the one measured"
else
  fail "(k) rc=$status (want $REFUSE_EXIT) out=$(printf '%s' "$out" | grep 'reused pane' | tr '\n' ';')"
fi

# (l) the pane's directory is gone: the check falls back to --worktree, and that path's model decides.
printf '{"type":"assistant","message":{"role":"assistant","model":"claude-opus-5-5"}}\n' > "$link_dir/session.jsonl"
set_transcript claude-sonnet-5-5
run_dispatch_with_pane_path() {
  local pane_path="$1"; shift
  : > "$work/orca.log"
  : > "$work/gate.log"
  out=$(env -i PATH="$fake_bin:$PATH" HOME="$home" ORCA_LOG="$work/orca.log" PANE_WT="$pane_path" \
    MOGUI_OPS_REPO="$fixture" MOGUI_RUNTIME_ROOT="$work" MOGUI_STATE_DIR="$state" \
    DISPATCH_STANDING_RULES="$rules" FAKE_GATE_LOG="$work/gate.log" \
    bash "$fixture/scripts/dispatch" --contract "$work/eff.md" --runtime claude \
    --terminal term_pane --spec test-spec --tier-policy "$policy" \
    --no-card "reused pane model coverage" "$@" 2>&1)
  status=$?
}
run_dispatch_with_pane_path "$work/no-such-pane-wt" --worktree "path:$pane_link"
if [ "$status" -eq "$REFUSE_EXIT" ] \
    && printf '%s\n' "$out" | grep -q 'measured=claude-opus-5-5' \
    && ! reached 'task-create'; then
  ok "(l) a pane path that is not a directory falls back to --worktree: exit $status, that path's model decides"
else
  fail "(l) rc=$status out=$(printf '%s' "$out" | grep -E 'reused pane|refused' | tr '\n' ';')"
fi

CWD_AFTER="$(ls -A)"
[ "$CWD_BEFORE" = "$CWD_AFTER" ] || fail "the run added files to the working directory"
exit "$F"
