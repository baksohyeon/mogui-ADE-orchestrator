#!/usr/bin/env bash
# Focused shell coverage for dispatch tracker-card resolution.
set -u

S="$(cd "$(dirname "$0")" && pwd)"
DISPATCH="$S/dispatch"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
CALLER_CWD="$(pwd -P)"
SNAPSHOT_ROOT="$T/exercised-cwd"
mkdir -p "$SNAPSHOT_ROOT"
cd "$SNAPSHOT_ROOT" || exit 1
CFG="$T/instance-runtime.json"
ACTOR_JSON='{"tracker_dispatch_actor":"fixed-dispatch","tracker_dispatch_actor_aliases":["old-dispatch"]}'
BD_LOG="$T/bd.log"
F=0

snapshot_cwd() {
  local root="$1" entry digest snapshot
  snapshot="$T/snapshot-$$.txt"
  : > "$snapshot" || return 1
  while IFS= read -r -d '' entry; do
    if [ -f "$entry" ]; then
      digest="$(shasum -a 256 "$entry")" || {
        printf 'snapshot: failed to hash %s\n' "$entry" >&2
        return 1
      }
      printf 'file %s %s\n' "$entry" "${digest%% *}" >> "$snapshot"
    elif [ -d "$entry" ]; then
      printf 'dir %s\n' "$entry" >> "$snapshot"
    fi
  done < <(find "$root" -mindepth 1 -print0)
  LC_ALL=C sort "$snapshot"
}

CWD_BEFORE="$(snapshot_cwd "$SNAPSHOT_ROOT")" || {
  echo 'FAIL: could not snapshot the isolated working directory before dispatch' >&2
  exit 1
}
CALLER_BEFORE="$(snapshot_cwd "$CALLER_CWD")" || {
  echo 'FAIL: could not snapshot the caller working directory before dispatch' >&2
  exit 1
}

ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*" >&2; F=1; }
extract_function() {
  name="$1"
  awk -v start="$name() {" '$0 == start {found=1} found {print; if ($0 == "}" && NR > 1) exit}' "$DISPATCH"
}
make_harness() {
  mode="$1"
  {
    printf 'set -u\n'
    printf 'CONTRACT="%s"\n' "$T/contract.md"
    printf 'DEFAULT_DISPATCH_ACTOR=dispatch\nDISPATCH_ACTOR=$DEFAULT_DISPATCH_ACTOR\n'
    printf 'CHECK_ONLY=0 CARD="" CARD_REASON="" CARD_CLAIMED=0 CARD_REUSED=0 CARD_ARG_SET=0 NO_CARD_REASON="" NO_CARD_ARG_SET=0 PARENT="" PARENT_ARG_SET=0 PARENT_VALIDATED=0 TRACKER_PARENT_REQUIRED_ERROR="✗ --parent is required when neither --card nor --no-card is supplied" SHA=contract-sha TASK=task-test TERMINAL="" WORKTREE=path:%s LEDGER="%s" DISPATCH_ACTOR_ALIASES=() DISPATCH_GIT_USER_ACTOR=""\n' "$T/dispatch-worktree" "$T/dispatch-ledger.jsonl"
    printf 'CARD_LOG="%s"; export CARD_LOG\n' "$BD_LOG"
    # The pane stub reads PANE_WORKTREE, so a caller's value must not reach a harness that does not set it.
    printf 'PANE_WORKTREE=""; export PANE_WORKTREE\n'
    printf 'PATH="%s:$PATH"\n' "$T/bin"
    printf 'CONTRACT="%s"\n' "$T/contract.md"
    extract_function contract_h1_title
    extract_function tracker_card_id
    extract_function tracker_card_display
    extract_function tracker_json_object
    extract_function validate_tracker_parent
    extract_function reuse_tracker_card_from_pane
    extract_function validate_tracker_selection
    extract_function terminal_worktree_path
    extract_function terminal_worktree_identity
    extract_function validate_reused_worktree_alignment
    extract_function resolve_dispatch_worktree_path
    extract_function tracker_worktree_path_note
    extract_function bd_show_split
    extract_function tracker_actor_from_config
    extract_function resolve_dispatch_actor
    extract_function tracker_holder_from_card
    extract_function tracker_holder_is_migration_alias
    extract_function tracker_write
    extract_function append_tracker_task_note
    extract_function resolve_tracker_card
    extract_function release_tracker_claim
    extract_function fail_after_tracker_claim
    extract_function ledger_locked_command
    extract_function record_claim_failure_reason
    case "$mode" in
      card)
        printf 'CARD="existing-1"; CARD_ARG_SET=1\nresolve_tracker_card\nprintf "CARD=%%s REASON=%%s\\n" "$CARD" "$CARD_REASON"\n';;
      no-card)
        printf 'NO_CARD_REASON="owner-approved-gap"; NO_CARD_ARG_SET=1\nresolve_tracker_card\nprintf "CARD=%%s REASON=%%s\\n" "$CARD" "$CARD_REASON"\n';;
      auto)
        printf 'resolve_tracker_card\nprintf "CARD=%%s REASON=%%s\\n" "$CARD" "$CARD_REASON"\n';;
      auto-trim)
        printf 'PARENT="epic-1"; PARENT_ARG_SET=1; BD_ID_MODE=whitespace; export BD_ID_MODE\nresolve_tracker_card\nprintf "CARD=%%s REASON=%%s\\n" "$CARD" "$CARD_REASON"\n';;
      auto-invalid)
        printf 'PARENT="epic-1"; PARENT_ARG_SET=1; BD_ID_MODE=invalid; export BD_ID_MODE\nresolve_tracker_card\nprintf "CARD=%%s REASON=%%s\\n" "$CARD" "$CARD_REASON"\n';;
      claim-fail)
        printf 'PARENT="epic-1"; PARENT_ARG_SET=1; BD_CLAIM_MODE=fail; export BD_CLAIM_MODE\nresolve_tracker_card\nprintf "CARD=%%s REASON=%%s\\n" "$CARD" "$CARD_REASON"\n';;
      parent-valid)
        printf 'PARENT="epic-1"; PARENT_ARG_SET=1\nresolve_tracker_card\nprintf "CARD=%%s REASON=%%s\\n" "$CARD" "$CARD_REASON"\n';;
      terminal-parent)
        printf 'PARENT="epic-1"; PARENT_ARG_SET=1; TERMINAL="term-parent"; WORKTREE=""; REUSED_TERMINAL_WORKTREE_PATH="%s"\nresolve_tracker_card\nprintf "CARD=%%s REASON=%%s\\n" "$CARD" "$CARD_REASON"\n' "$T/terminal-worktree";;
      parent-null-status)
        printf 'PARENT="epic-null"; PARENT_ARG_SET=1; BD_SHOW_MODE=null-status; export BD_SHOW_MODE\nresolve_tracker_card\n';;
      parent-warning)
        printf 'PARENT="epic-warn"; PARENT_ARG_SET=1; BD_SHOW_MODE=epic-warning; export BD_SHOW_MODE\nresolve_tracker_card\nprintf "CARD=%%s REASON=%%s\\n" "$CARD" "$CARD_REASON"\n';;
      terminal-selector-conflict)
        printf 'PARENT="epic-1"; PARENT_ARG_SET=1; TERMINAL="pane-a"; WORKTREE="path:%s/selected-worktree"; PANE_WORKTREE="%s/pane-worktree"; export PANE_WORKTREE\nresolve_tracker_card\n' "$T" "$T";;
      terminal-pane-unset)
        printf 'PARENT="epic-1"; PARENT_ARG_SET=1; TERMINAL="pane-a"; WORKTREE="path:%s/selected-worktree"\nresolve_tracker_card\n' "$T";;
      terminal-orca-bin)
        printf 'PARENT="epic-1"; PARENT_ARG_SET=1; TERMINAL="pane-a"; WORKTREE="path:%s/selected-worktree"; PANE_WORKTREE="%s/pane-worktree"; ORCA_BIN="%s/bin/orca-bin"; ORCA_BIN_ONLY=1; export PANE_WORKTREE ORCA_BIN ORCA_BIN_ONLY\nresolve_tracker_card\n' "$T" "$T" "$T";;
      terminal-identity-orca-bin)
        printf 'TERMINAL="pane-a"; WORKTREE="id:worktree-id"; RUNTIME=codex; ORCA_BIN="%s/bin/orca-identity"; ORCA_BIN_ONLY=1; export ORCA_BIN ORCA_BIN_ONLY\nvalidate_reused_worktree_alignment\nprintf "UNMEASURED=%%s\\n" "$REUSED_WORKTREE_ALIGNMENT_UNMEASURED"\n' "$T";;
      terminal-unmeasured)
        printf 'PARENT="epic-1"; PARENT_ARG_SET=1; TERMINAL="pane-a"; WORKTREE="path:%s/selected-worktree"; PANE_WORKTREE=""; export PANE_WORKTREE\nresolve_tracker_card\n' "$T";;
      selector-unresolved)
        printf 'PARENT="epic-1"; PARENT_ARG_SET=1; WORKTREE="id:wt-unknown"\nresolve_tracker_card\n';;
      parent-non-epic)
        printf 'PARENT="task-1"; PARENT_ARG_SET=1; BD_SHOW_MODE=task; export BD_SHOW_MODE\nresolve_tracker_card\n';;
      parent-closed)
        printf 'PARENT="epic-closed"; PARENT_ARG_SET=1; BD_SHOW_MODE=closed; export BD_SHOW_MODE\nresolve_tracker_card\n';;
      missing-parent)
        printf 'resolve_tracker_card || exit $?\n';;
      follow-up)
        printf 'TERMINAL="term-followup"; printf '\''{"decision":"ALLOW","pane":"term-followup","card":"tk-followup"}\\n'\'' > "$LEDGER"\nvalidate_tracker_selection\nresolve_tracker_card\nprintf "CARD=%%s REUSED=%%s\\n" "$CARD" "$CARD_REUSED"\n';;
      follow-up-latest-no-card)
        printf 'TERMINAL="term-followup"; printf '\''{"decision":"ALLOW","pane":"term-followup","card":"tk-old"}\\n{"decision":"ALLOW","pane":"term-followup","card_reason":"planned gap"}\\n'\'' > "$LEDGER"\nvalidate_tracker_selection\n';;
      follow-up-closed)
        printf 'TERMINAL="term-followup"; printf '\''{"decision":"ALLOW","pane":"term-followup","card":"tk-closed"}\\n'\'' > "$LEDGER"\nBD_SHOW_MODE=closed; export BD_SHOW_MODE\nvalidate_tracker_selection\n';;
      follow-up-no-status)
        printf 'TERMINAL="term-followup"; printf '\''{"decision":"ALLOW","pane":"term-followup","card":"tk-no-status"}\\n'\'' > "$LEDGER"\nBD_SHOW_MODE=no-status; export BD_SHOW_MODE\nvalidate_tracker_selection\n';;
      follow-up-open-warning)
        printf 'TERMINAL="term-followup"; printf '\''{"decision":"ALLOW","pane":"term-followup","card":"tk-open-warning"}\\n'\'' > "$LEDGER"\nBD_SHOW_MODE=open-warning; export BD_SHOW_MODE\nvalidate_tracker_selection\nresolve_tracker_card\nprintf "CARD=%%s REUSED=%%s\\n" "$CARD" "$CARD_REUSED"\n';;
      follow-up-closed-warning)
        printf 'TERMINAL="term-followup"; printf '\''{"decision":"ALLOW","pane":"term-followup","card":"tk-closed-warning"}\\n'\'' > "$LEDGER"\nBD_SHOW_MODE=closed-warning; export BD_SHOW_MODE\nvalidate_tracker_selection\n';;
      no-alias-failure)
        printf 'CARD="tk-auto1"; CARD_CLAIMED=1; BD_HOLDER=unrelated; export BD_HOLDER\ntracker_write update "$CARD" --claim >/dev/null 2>&1 || fail_after_tracker_claim "task-create failed" 3\n';;
      id-selector)
        printf 'WORKTREE="id:worktree-id"; ORCA_BIN=orca; export WORKTREE ORCA_BIN\nprintf "PATH=%%s\\n" "$(tracker_worktree_path_note)"\n';;
      worker-actor)
        extract_function shell_quote
        extract_function codex_mcp_servers_args
        extract_function runtime_command
        printf 'MODEL=gpt-5.5 CODEX_REASONING_EFFORT=xhigh CODEX_MIGRATION_ACK=notice.model_migrations=ack CODEX_BYPASS_FLAG= CODEX_SHARED_GIT_DIR= MCP_SERVERS_CONFIG=/dev/null WORKER_ACTOR=worker-codex-task-test\nprintf "%%s\\n" "$(runtime_command codex)"\n';;
      actor-flow)
        printf 'printf '\''%%s\\n'\'' %q > %q\n' "$ACTOR_JSON" "$CFG"
        printf 'INSTANCE_RUNTIME_CONFIG=%q; resolve_dispatch_actor\n' "$CFG"
        printf 'BEADS_ACTOR=master-gen42; PARENT="epic-1"; PARENT_ARG_SET=1; resolve_tracker_card\n'
        printf 'PARENT=""; PARENT_ARG_SET=0; PARENT_VALIDATED=0; CARD=""\n'
        printf 'BEADS_ACTOR=master-gen43; TERMINAL=term-followup; printf '\''{"pane":"term-followup","card":"tk-auto1"}\\n'\'' > "$LEDGER"; validate_tracker_selection; resolve_tracker_card; TASK=followup; append_tracker_task_note\n'
        printf 'printf "CARD=%%s ACTOR=%%s REUSED=%%s\\n" "$CARD" "$DISPATCH_ACTOR" "$CARD_REUSED"\n';;
      actor-migration)
        printf 'printf '\''%%s\\n'\'' %q > %q\n' "$ACTOR_JSON" "$CFG"
        printf 'INSTANCE_RUNTIME_CONFIG=%q; resolve_dispatch_actor; DISPATCH_GIT_USER_ACTOR=git-user; BD_HOLDER=git-user; export BD_HOLDER\n' "$CFG"
        printf 'tracker_write update tk-auto1 --claim\n';;
      actor-migration-warning)
        printf 'printf '\''%%s\\n'\'' %q > %q\n' "$ACTOR_JSON" "$CFG"
        printf 'INSTANCE_RUNTIME_CONFIG=%q; resolve_dispatch_actor; DISPATCH_GIT_USER_ACTOR=git-user; BD_HOLDER=git-user; BD_SHOW_WARN=1; export BD_HOLDER BD_SHOW_WARN\n' "$CFG"
        printf 'tracker_write update tk-auto1 --claim\n';;
      actor-unrelated)
        printf 'printf '\''%%s\\n'\'' %q > %q\n' "$ACTOR_JSON" "$CFG"
        printf 'INSTANCE_RUNTIME_CONFIG=%q; resolve_dispatch_actor; DISPATCH_GIT_USER_ACTOR=git-user; BD_HOLDER=unrelated; export BD_HOLDER\n' "$CFG"
        printf 'tracker_write update tk-auto1 --claim\n';;
      actor-show-fail)
        printf 'printf '\''%%s\\n'\'' %q > %q\n' "$ACTOR_JSON" "$CFG"
        printf 'INSTANCE_RUNTIME_CONFIG=%q; resolve_dispatch_actor; DISPATCH_GIT_USER_ACTOR=git-user; BD_HOLDER=git-user; BD_SHOW_FAIL=1; export BD_HOLDER BD_SHOW_FAIL\n' "$CFG"
        printf 'tracker_write update tk-auto1 --claim\n';;
      task-note)
        printf 'CARD="tk-note"\nappend_tracker_task_note\nprintf "CARD=%%s\\n" "$CARD"\n';;
      task-note-fail)
        printf 'CARD="tk-note"; BD_NOTE_MODE=fail; export BD_NOTE_MODE\nappend_tracker_task_note\nprintf "CARD=%%s\\n" "$CARD"\n';;
      task-note-no-bd)
        printf 'CARD="tk-note"; PATH="%s"; export PATH\nappend_tracker_task_note\nprintf "CARD=%%s\\n" "$CARD"\n' "$T/no-bd-bin";;
      release)
        printf 'CARD="tk-auto1"; CARD_CLAIMED=1\nfail_after_tracker_claim "task-create failed" 3\n';;
      record-reason)
        printf 'LEDGER="%s" LEDGER_LOCK="%s" DISP=disp-test CARD_REASON="claim failed"\n' "$T/reason-ledger.jsonl" "$T/reason-ledger.lock"
        printf 'record_claim_failure_reason\ncat "$LEDGER"\n';;
      register-stdin)
        printf 'LEDGER="%s" LEDGER_LOCK="%s" REGISTER_GATE="%s"\nledger_locked_command "$REGISTER_GATE" register --ledger "$LEDGER"\n' "$T/register-ledger.jsonl" "$T/register-ledger.lock" "$T/register-gate";;
      placement)
        extract_function record_dispatch_placement
        printf 'CHECK_ONLY=0 LEDGER="%s" LEDGER_LOCK="%s" DISP=disp-placement TERMINAL=term-placement WORKTREE=folder:folder-placement RUNTIME=claude\nrecord_dispatch_placement\ncat "$LEDGER"\n' "$T/placement-ledger.jsonl" "$T/placement-ledger.lock";;
      agy-placement)
        extract_function record_dispatch_placement
        printf 'DISPATCH_AGY_SESSION_ROOT="%s/home/.gemini/antigravity-cli/brain"; export DISPATCH_AGY_SESSION_ROOT\n' "$T"
        printf 'mkdir -p "%s/home/.gemini/antigravity-cli/brain/agy-conversation/.system_generated/logs"\nHOME="%s/home"; export HOME\nprintf '"'"'%%s\\n'"'"' "$CONTRACT" > "%s/home/.gemini/antigravity-cli/brain/agy-conversation/.system_generated/logs/transcript_full.jsonl"\nAGY_BRAIN_BEFORE="" CHECK_ONLY=0 LEDGER="%s" LEDGER_LOCK="%s" DISP=disp-agy TERMINAL=term-placement WORKTREE=folder:folder-placement RUNTIME=agy\nrecord_dispatch_placement\ncat "$LEDGER"\n' "$T" "$T" "$T" "$T/agy-ledger.jsonl" "$T/agy-ledger.lock";;
      codex-rollout)
        extract_function snapshot_codex_rollouts
        extract_function codex_rollout_session_for_worktree
        extract_function new_rollout_since
        printf 'mkdir -p "%s/rollouts"\nprintf '"'"'%%s\\n'"'"' '"'"'{"type":"session_meta","payload":{"id":"old","cwd":"%s/wt-target"}}'"'"' > "%s/rollouts/old.jsonl"\nbefore=$(snapshot_codex_rollouts "%s/rollouts/*.jsonl")\nprintf '"'"'%%s\\n'"'"' '"'"'{"type":"session_meta","payload":{"id":"target-session","cwd":"%s/wt-target"}}'"'"' > "%s/rollouts/new-target.jsonl"\nprintf '"'"'%%s\\n'"'"' '"'"'{"type":"session_meta","payload":{"id":"other-session","cwd":"%s/wt-other"}}'"'"' > "%s/rollouts/new-other.jsonl"\nnew_rollout_since "$before" "%s/rollouts/*.jsonl" "%s/wt-target"\nprintf '"'"'rollout=%%s session=%%s reason=%%s\\n'"'"' "$CODEX_ROLLOUT" "$CODEX_ROLLOUT_SESSION_ID" "$CODEX_ROLLOUT_REASON"\n' "$T" "$T" "$T" "$T" "$T" "$T" "$T" "$T" "$T" "$T";;
      check-only)
        printf 'CHECK_ONLY=1\n';;
      check-only-parent)
        printf 'CHECK_ONLY=1; PARENT="epic-1"; PARENT_ARG_SET=1\nvalidate_tracker_selection\nprintf "PARENT_VALIDATED=%%s\\n" "$PARENT_VALIDATED"\n';;
    esac
  } > "$T/harness-$mode.sh"
  chmod +x "$T/harness-$mode.sh"
}

cat > "$T/contract.md" <<'EOF'
# feat: card-backed dispatch

Body.
EOF
mkdir -p "$T/bin"
# Pin the interpreter the harness snippets run. Some fixtures override HOME, and a
# shim then looks for its install under the new HOME or falls back to an old system Python.
PINNED_PYTHON="$("${MOGUI_PYTHON:-python3}" -c 'import sys; print(sys.executable)')" \
  || { echo "cannot resolve the interpreter to pin" >&2; exit 2; }
printf '#!/bin/sh\nexec "%s" "$@"\n' "$PINNED_PYTHON" > "$T/bin/python3"
chmod +x "$T/bin/python3"
mkdir -p "$T/no-bd-bin"
cat > "$T/bin/bd" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CARD_LOG"
stub_actor=""
stub_previous=""
for stub_arg in "$@"; do
  if [ "$stub_previous" = "--actor" ]; then
    stub_actor="$stub_arg"
  fi
  stub_previous="$stub_arg"
done
case "$1" in
  where) exit 0;;
  recall)
    if [ "${2:-}" = "${BD_SHAPE_PRESENT_KEY:-}" ]; then
      printf '%s\n' "${BD_SHAPE_VALUE:-shape-value}"
      exit 0
    fi
    printf 'No memory with key "%s"\n' "$2" >&2
    exit 1;;
  memories)
    if [ "${2:-}" = --json ]; then
      printf '{\n  "memories": {\n    "%s": "%s"\n  }\n}\n' "${BD_SHAPE_PRESENT_KEY:-shape-key}" "${BD_SHAPE_VALUE:-shape-value}"
      exit 0
    fi
    exit 1;;
  kv)
    if [ "${2:-}" = get ] && [ "${3:-}" = "${BD_SHAPE_ABSENT_KEY:-}" ]; then
      printf '%s (not set)\n' "$3" >&2
      exit 1
    fi
    exit 1;;
  show)
    if [ "${BD_SHOW_WARN:-}" = 1 ]; then
      printf 'warning: informational stderr from bd show\n' >&2
    fi
    if [ "${BD_SHOW_FAIL:-}" = 1 ]; then
      printf 'bd show failed for %s\n' "$2" >&2
      exit 1
    fi
    case "${BD_SHOW_MODE:-}" in
      task) printf '[\n  {"id":"%s","issue_type":"task","status":"open"}\n]\n' "$2";;
      closed) printf '[\n  {"id":"%s","issue_type":"epic","status":"closed"}\n]\n' "$2";;
      null-status) printf '[\n  {"id":"%s","issue_type":"epic","status":null}\n]\n' "$2";;
      epic-warning)
        printf 'warning: informational stderr from bd show\n' >&2
        printf '[\n  {"id":"%s","issue_type":"epic","status":"open"}\n]\n' "$2";;
      open-warning)
        printf 'warning: informational stderr from bd show\n' >&2
        printf '[\n  {"id":"%s","issue_type":"task","status":"open"}\n]\n' "$2";;
      no-status) printf '[\n  {"id":"%s","issue_type":"task"}\n]\n' "$2";;
      closed-warning)
        printf 'warning: informational stderr from bd show\n' >&2
        printf '[\n  {"id":"%s","issue_type":"task","status":"closed"}\n]\n' "$2";;
      *)
        if [ "$2" = epic-1 ]; then
          printf '[\n  {"id":"epic-1","issue_type":"epic","status":"open"}\n]\n'
        elif [ -n "${BD_HOLDER:-}" ]; then
          printf '[\n  {"id":"%s","issue_type":"task","status":"open","assignee":"%s"}\n]\n' "$2" "$BD_HOLDER"
        else
          printf '[\n  {"id":"%s","issue_type":"task","status":"open","notes":"existing note"}\n]\n' "$2"
        fi
        ;;
    esac
    exit 0;;
  create)
    if [ "${BD_ID_MODE:-}" = invalid ]; then
      printf '[\n  {"id":"not a card"}\n]\n'
    elif [ "${BD_ID_MODE:-}" = whitespace ]; then
      printf '[\n  {"id":"  tk-auto1  "}\n]\n'
    else
      printf '[\n  {"id":"tk-auto1"}\n]\n'
    fi
    exit 0;;
  unclaim)
    if [ -n "${BD_HOLDER:-}" ] && [ "$stub_actor" != "$BD_HOLDER" ]; then
      printf 'issue claimed by a different actor: %s is held by %s\n' "$2" "$BD_HOLDER" >&2
      exit 1
    fi
    exit 0;;
  update)
    if [ -n "${BD_HOLDER:-}" ] && [ "$stub_actor" != "$BD_HOLDER" ]; then
      printf 'issue claimed by a different actor: %s is held by %s\n' "$2" "$BD_HOLDER" >&2
      exit 1
    fi
    if [ "$3" = "--claim" ] && [ "${BD_CLAIM_MODE:-}" = fail ]; then
      exit 1
    fi
    if [ "$3" = "--append-notes" ] && [ "${BD_NOTE_MODE:-}" = fail ]; then
      exit 1
    fi
    exit 0;;
esac
exit 1
EOF
chmod +x "$T/bin/bd"
cat > "$T/bin/orca" <<'EOF'
#!/usr/bin/env bash
if [ "$1:$2:$3" = "terminal:list:--json" ]; then
  if [ "${ORCA_BIN_ONLY:-}" = 1 ]; then
    printf '{"result":{"terminals":[{"handle":"term-placement","worktreePath":"%s"}]}}\n' "${PLACEMENT_WORKTREE:-}"
  elif [ -n "${PANE_WORKTREE:-}" ]; then
    printf '{"result":{"terminals":[{"handle":"pane-a","worktreePath":"%s"}]}}\n' "$PANE_WORKTREE"
  else
    printf '{"result":{"terminals":[{"handle":"term-placement","worktreePath":"%s"}]}}\n' "$PLACEMENT_WORKTREE"
  fi
  exit 0
fi
if [ "$1:$2" = "terminal:list" ] && [ "$3" = "--worktree" ]; then
  printf '{"result":{"terminals":[]}}\n'
  exit 0
fi
if [ "$1:$2:$3" = "worktree:list:--json" ]; then
  printf '{"result":{"worktrees":[{"id":"worktree-id","path":"%s"}]}}\n' "$ID_SELECTOR_WORKTREE"
  exit 0
fi
if [ "$1:$2" = "terminal:show" ]; then
  printf '{"result":{"terminal":{"worktreePath":"%s"}}}\n' "${PANE_WORKTREE:-}"
  exit 0
fi
if [ "$1:$2" = "terminal:send" ]; then
  exit 0
fi
printf '{}\n'
EOF
chmod +x "$T/bin/orca"
cat > "$T/bin/orca-bin" <<'EOF'
#!/usr/bin/env bash
if [ "$1:$2:$3" = "terminal:list:--json" ]; then
  printf '{"result":{"terminals":[{"handle":"pane-a","worktreePath":"%s"}]}}\n' "$PANE_WORKTREE"
  exit 0
fi
exec "$(dirname "$0")/orca" "$@"
EOF
chmod +x "$T/bin/orca-bin"
cat > "$T/bin/orca-identity" <<'EOF'
#!/usr/bin/env bash
if [ "$1:$2:$3" = "terminal:list:--json" ]; then
  printf '{"result":{"terminals":[{"handle":"pane-a","worktreeId":"worktree-id"}]}}\n'
  exit 0
fi
exec "$(dirname "$0")/orca" "$@"
EOF
chmod +x "$T/bin/orca-identity"

make_harness card
out=$(bash "$T/harness-card.sh")
[ "$out" = "CARD=existing-1 REASON=" ] && [ ! -s "$BD_LOG" ] \
  && ok "--card uses the supplied id without tracker calls" \
  || fail "--card case: $out"

: > "$BD_LOG"
make_harness no-card
out=$(bash "$T/harness-no-card.sh")
[ "$out" = "CARD= REASON=owner-approved-gap" ] && [ ! -s "$BD_LOG" ] \
  && ok "--no-card records the supplied reason without tracker calls" \
  || fail "--no-card case: $out"

: > "$BD_LOG"
make_harness missing-parent
status=0
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-missing-parent.sh" 2>&1) || status=$?
if [ "$status" -eq 2 ] && printf '%s' "$out" | grep -q -- '--parent is required' \
    && [ ! -s "$BD_LOG" ]; then
  ok "missing parent refuses before tracker creation"
else
  fail "missing-parent case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness parent-valid
status=0
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-parent-valid.sh") || status=$?
if [ "$status" -eq 0 ] && [ "$out" = "CARD=tk-auto1 REASON=" ] \
    && grep -Fxq 'show epic-1 --json' "$BD_LOG" \
    && grep -Fq "create feat: card-backed dispatch -t task -p 2 --parent epic-1 --notes contract_sha=contract-sha; worktree_path=$T/dispatch-worktree --json --actor dispatch" "$BD_LOG" \
    && grep -Fxq 'update tk-auto1 --claim --actor dispatch' "$BD_LOG"; then
  ok "valid epic parent creates and claims a child card with metadata"
else
  fail "parent-create case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness terminal-parent
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-terminal-parent.sh")
if [ "$out" = "CARD=tk-auto1 REASON=" ] \
    && grep -Fq "create feat: card-backed dispatch -t task -p 2 --parent epic-1 --notes contract_sha=contract-sha; worktree_path=$T/terminal-worktree --json --actor dispatch" "$BD_LOG"; then
  ok "terminal-only dispatch records the measured pane worktree in card notes"
else
  fail "terminal worktree note case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness parent-non-epic
status=0
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-parent-non-epic.sh" 2>&1) || status=$?
if [ "$status" -eq 2 ] && printf '%s' "$out" | grep -q 'must be an epic' && ! grep -q 'create ' "$BD_LOG"; then
  ok "non-epic parent refuses before card creation"
else
  fail "non-epic parent case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness parent-closed
status=0
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-parent-closed.sh" 2>&1) || status=$?
if [ "$status" -eq 2 ] && printf '%s' "$out" | grep -q 'is closed' && ! grep -q 'create ' "$BD_LOG"; then
  ok "closed epic parent refuses before card creation"
else
  fail "closed parent case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness parent-null-status
status=0
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-parent-null-status.sh" 2>&1) || status=$?
if [ "$status" -eq 2 ] && printf '%s' "$out" | grep -q 'has no status' && ! grep -q 'create ' "$BD_LOG"; then
  ok "epic parent with a null status refuses before card creation"
else
  fail "null-status parent case: rc=$status out=$out calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness parent-warning
status=0
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-parent-warning.sh" 2>/dev/null) || status=$?
if [ "$status" -eq 0 ] && [ "$out" = "CARD=tk-auto1 REASON=" ] && grep -Fq 'create ' "$BD_LOG"; then
  ok "parent lookup reads JSON from stdout when bd warns on stderr"
else
  fail "parent warning case: rc=$status out=$out calls=$(tr '\n' ';' < "$BD_LOG")"
fi

mkdir -p "$T/pane-worktree" "$T/selected-worktree"
: > "$BD_LOG"
make_harness terminal-selector-conflict
CARD_LOG="$BD_LOG" bash "$T/harness-terminal-selector-conflict.sh" >/dev/null 2>&1
if grep -Fq "worktree_path=$T/pane-worktree --json" "$BD_LOG" \
    && ! grep -Fq "$T/selected-worktree" "$BD_LOG"; then
  ok "card notes record the measured pane worktree, not a conflicting path selector"
else
  fail "terminal-selector conflict case: calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness terminal-orca-bin
CARD_LOG="$BD_LOG" bash "$T/harness-terminal-orca-bin.sh" >/dev/null 2>&1
if grep -Fq "worktree_path=$T/pane-worktree --json" "$BD_LOG" \
    && ! grep -Fq "$T/selected-worktree" "$BD_LOG"; then
  ok "card notes use the configured Orca binary for pane worktree measurement"
else
  fail "terminal-orca-bin case: calls=$(tr '\n' ';' < "$BD_LOG")"
fi

make_harness terminal-identity-orca-bin
out=$(bash "$T/harness-terminal-identity-orca-bin.sh")
if [ "$out" = "UNMEASURED=0" ]; then
  ok "reused-worktree alignment uses the configured Orca binary for identity measurement"
else
  fail "terminal-identity-orca-bin case: $out"
fi

: > "$BD_LOG"
make_harness terminal-unmeasured
CARD_LOG="$BD_LOG" bash "$T/harness-terminal-unmeasured.sh" >/dev/null 2>&1
if grep -Fq -e "contract_sha=contract-sha; worktree_path= --json" "$BD_LOG"; then
  ok "card notes leave the worktree path empty when the pane cannot be measured"
else
  fail "terminal-unmeasured case: calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness terminal-pane-unset
CARD_LOG="$BD_LOG" PANE_WORKTREE="$T/pane-worktree" bash "$T/harness-terminal-pane-unset.sh" >/dev/null 2>&1
if grep -Fq -e "contract_sha=contract-sha; worktree_path= --json" "$BD_LOG"; then
  ok "an inherited PANE_WORKTREE does not change placement in a harness that does not set it"
else
  fail "terminal-pane-unset case: calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness selector-unresolved
CARD_LOG="$BD_LOG" bash "$T/harness-selector-unresolved.sh" >/dev/null 2>&1
if grep -Fq -e "contract_sha=contract-sha; worktree_path= --json" "$BD_LOG" \
    && ! grep -Fq 'id:wt-unknown' "$BD_LOG"; then
  ok "card notes never record an unresolved worktree selector"
else
  fail "selector-unresolved case: calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness follow-up
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-follow-up.sh")
if [ "$out" = "CARD=tk-followup REUSED=1" ] && grep -Fxq 'show tk-followup --json' "$BD_LOG"; then
  ok "follow-up dispatch reuses the pane's newest ledger card"
else
  fail "follow-up case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness follow-up-latest-no-card
status=0
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-follow-up-latest-no-card.sh" 2>&1) || status=$?
if [ "$status" -eq 2 ] && printf '%s' "$out" | grep -q -- '--parent is required' && [ ! -s "$BD_LOG" ]; then
  ok "follow-up uses the newest no-card ledger record"
else
  fail "follow-up latest no-card case: rc=$status out=$out calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness follow-up-closed
status=0
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-follow-up-closed.sh" 2>&1) || status=$?
if [ "$status" -eq 2 ] && printf '%s' "$out" | grep -q -- '--parent is required' \
    && grep -Fq 'show tk-closed --json' "$BD_LOG"; then
  ok "follow-up refuses a closed newest card"
else
  fail "follow-up closed case: rc=$status out=$out calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness follow-up-no-status
status=0
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-follow-up-no-status.sh" 2>&1) || status=$?
if [ "$status" -eq 2 ] && printf '%s' "$out" | grep -q -- '--parent is required' \
    && grep -Fq 'show tk-no-status --json' "$BD_LOG"; then
  ok "follow-up refuses a card with no readable status"
else
  fail "follow-up no-status case: rc=$status out=$out calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness follow-up-closed-warning
status=0
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-follow-up-closed-warning.sh" 2>&1) || status=$?
if [ "$status" -eq 2 ] && printf '%s' "$out" | grep -q -- '--parent is required' \
    && printf '%s' "$out" | grep -q 'warning: informational stderr from bd show' \
    && grep -Fq 'show tk-closed-warning --json' "$BD_LOG"; then
  ok "follow-up parses tracker JSON from stdout when bd warns on stderr"
else
  fail "follow-up closed-warning case: rc=$status out=$out calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness follow-up-open-warning
status=0
out=$(bash "$T/harness-follow-up-open-warning.sh" 2>/dev/null) || status=$?
if [ "$status" -eq 0 ] && [ "$out" = "CARD=tk-open-warning REUSED=1" ] \
    && grep -Fxq 'show tk-open-warning --json' "$BD_LOG"; then
  ok "follow-up reuses an open card when bd warns on stderr (stdout is read)"
else
  fail "follow-up open-warning case: rc=$status out=$out calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness no-alias-failure
status=0
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-no-alias-failure.sh" 2>&1) || status=$?
if [ "$status" -eq 3 ] \
    && printf '%s' "$out" | grep -q 'task-create failed · tracker claim release failed · card=tk-auto1' \
    && grep -Fxq 'unclaim tk-auto1 --actor dispatch' "$BD_LOG"; then
  ok "no-alias tracker failure reaches the claim-release handler under /bin/bash"
else
  fail "no-alias failure case: rc=$status out=$out calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness id-selector
status=0
out=$(ID_SELECTOR_WORKTREE="$T/id-selector-worktree" bash "$T/harness-id-selector.sh" 2>&1) || status=$?
if [ "$status" -eq 0 ] \
    && printf '%s' "$out" | grep -Fq "PATH=$T/id-selector-worktree" \
    && ! printf '%s' "$out" | grep -q 'id:worktree-id'; then
  ok "id worktree selector resolves to a path for card notes"
else
  fail "id selector case: rc=$status out=$out"
fi

set +e
out=$(bash "$DISPATCH" --contract "$T/contract.md" --spec parser --worktree "path:$T/unused" \
  --parent epic-1 --card card-1 2>&1)
status=$?
set -u
if [ "$status" -eq 2 ] && printf '%s' "$out" | grep -q -- '--parent cannot be combined'; then
  ok "--parent with --card refuses before dispatch side effects"
else
  fail "parent-plus-card case: rc=$status out=$out"
fi

make_harness worker-actor
out=$(bash "$T/harness-worker-actor.sh")
if printf '%s' "$out" | grep -q 'shell_environment_policy.set.BEADS_ACTOR' \
    && printf '%s' "$out" | grep -q 'worker-codex-task-test'; then
  ok "codex launch carries the measured worker Beads actor"
else
  fail "worker actor case: $out"
fi

actor_prompt='Export BEADS_ACTOR=worker-<your runtime>-<your Task ID from the preamble> in your shell before running bd.'
if grep -Fq "$actor_prompt" "$DISPATCH"; then
  ok "worker prompt always assigns the task-scoped Beads actor"
else
  fail "worker prompt does not require assigning the task-scoped Beads actor"
fi
mutant_prompt=${actor_prompt/Export BEADS_ACTOR=/If BEADS_ACTOR is unset, export BEADS_ACTOR=}
if grep -Fq "$mutant_prompt" "$DISPATCH"; then
  fail "worker actor prompt mutant survived"
else
  ok "worker actor prompt rejects the unset-only wording mutant"
fi

: > "$BD_LOG"
make_harness actor-flow
out=$(BEADS_ACTOR=master-gen42 bash "$T/harness-actor-flow.sh")
if [ "$out" = "CARD=tk-auto1 ACTOR=fixed-dispatch REUSED=1" ] \
    && [ "$(grep -c '^create ' "$BD_LOG")" -eq 1 ] \
    && grep -Fxq 'show tk-auto1 --json' "$BD_LOG" \
    && grep -Fxq 'create feat: card-backed dispatch -t task -p 2 --parent epic-1 --notes contract_sha=contract-sha; worktree_path='$T'/dispatch-worktree --json --actor fixed-dispatch' "$BD_LOG" \
    && grep -Fxq 'update tk-auto1 --claim --actor fixed-dispatch' "$BD_LOG" \
    && grep -Fxq 'update tk-auto1 --append-notes orchestration_task=followup --actor fixed-dispatch' "$BD_LOG" \
    && ! grep -q 'master-gen4' "$BD_LOG"; then
  ok "dispatch uses one configured actor across successive caller actors, and the follow-up reuses the pane card"
else
  fail "fixed dispatch actor case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness actor-migration
status=0
out=$(bash "$T/harness-actor-migration.sh") || status=$?
if [ "$status" -eq 0 ] && [ "$out" = "" ] \
    && grep -Fxq 'update tk-auto1 --claim --actor fixed-dispatch' "$BD_LOG" \
    && grep -Fxq 'update tk-auto1 --claim --actor git-user' "$BD_LOG"; then
  ok "git-user holder is retried once through the migration alias"
else
  fail "git-user migration case: rc=$status out=$out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness actor-migration-warning
status=0
out=$(bash "$T/harness-actor-migration-warning.sh" 2>/dev/null) || status=$?
if [ "$status" -eq 0 ] \
    && grep -Fxq 'update tk-auto1 --claim --actor fixed-dispatch' "$BD_LOG" \
    && grep -Fxq 'update tk-auto1 --claim --actor git-user' "$BD_LOG"; then
  ok "a bd show warning on stderr does not skip the holder migration retry"
else
  fail "migration warning case: rc=$status out=$out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness actor-unrelated
status=0
out=$(bash "$T/harness-actor-unrelated.sh" 2>&1) || status=$?
if [ "$status" -ne 0 ] \
    && grep -Fxq 'update tk-auto1 --claim --actor fixed-dispatch' "$BD_LOG" \
    && [ "$(grep -c '^update tk-auto1 --claim ' "$BD_LOG")" -eq 1 ]; then
  ok "unrelated holder is not retried"
else
  fail "unrelated holder case: rc=$status out=$out calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness actor-show-fail
status=0
out=$(bash "$T/harness-actor-show-fail.sh" 2>&1) || status=$?
if [ "$status" -ne 0 ] \
    && printf '%s' "$out" | grep -q 'issue claimed by a different actor: tk-auto1 is held by git-user' \
    && [ "$(grep -c '^update tk-auto1 --claim ' "$BD_LOG")" -eq 1 ]; then
  ok "bd show failure preserves the original refusal and skips retry"
else
  fail "bd show failure case: rc=$status out=$out calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness task-note
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-task-note.sh")
if [ "$out" = "CARD=tk-note" ] \
    && grep -Fq 'update tk-note --append-notes orchestration_task=task-test --actor dispatch' "$BD_LOG"; then
  ok "task-create appends the orchestration task to the card notes"
else
  fail "task-note case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness task-note-fail
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-task-note-fail.sh" 2>&1)
if printf '%s' "$out" | grep -q '^CARD=tk-note$' \
    && printf '%s' "$out" | grep -q 'task note append failed; continuing dispatch'; then
  ok "task-note failure warns without aborting the task"
else
  fail "task-note failure case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness task-note-no-bd
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-task-note-no-bd.sh" 2>&1)
if printf '%s' "$out" | grep -q '^CARD=tk-note$' \
    && printf '%s' "$out" | grep -q 'task note append failed; continuing dispatch'; then
  ok "a --card dispatch continues when bd is unavailable after task creation"
else
  fail "task-note no-bd case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness check-only-parent
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-check-only-parent.sh")
if [ "$out" = "PARENT_VALIDATED=1" ] && grep -Fxq 'show epic-1 --json' "$BD_LOG"; then
  ok "check-only validates an explicit parent"
else
  fail "check-only parent case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"
fi

: > "$BD_LOG"
make_harness auto-trim
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-auto-trim.sh")
[ "$out" = "CARD=tk-auto1 REASON=" ] \
  && grep -Fxq 'update tk-auto1 --claim --actor dispatch' "$BD_LOG" \
  && ok "auto-create trims a valid tracker id before claiming" \
  || fail "trimmed-id case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"

: > "$BD_LOG"
make_harness auto-invalid
out=$(CARD_LOG="$BD_LOG" bash "$T/harness-auto-invalid.sh")
[ "$out" = "CARD= REASON=tracker create returned no id" ] \
  && ! grep -Fq ' --claim' "$BD_LOG" \
  && ok "auto-create rejects an unusable tracker id before claiming" \
  || fail "invalid-id case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"

: > "$BD_LOG"
make_harness claim-fail
out=$(BD_CALL_LOG="$BD_LOG" bash "$T/harness-claim-fail.sh")
[ "$out" = "CARD=tk-auto1 REASON=claim failed" ] \
  && grep -Fxq 'update tk-auto1 --claim --actor dispatch' "$BD_LOG" \
  && ok "claim failure keeps the created id and records the failure" \
  || fail "claim-fail case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"

: > "$T/reason-ledger.jsonl"
printf '{"decision":"ALLOW","job_id":"disp-test","card":"tk-auto1"}\n' > "$T/reason-ledger.jsonl"
make_harness record-reason
out=$(bash "$T/harness-record-reason.sh")
printf '%s' "$out" | grep -q '"card":"tk-auto1"' \
  && printf '%s' "$out" | grep -q '"card_reason":"claim failed"' \
  && ok "claim failure keeps the card id and adds the separate reason to the register row" \
  || fail "record-reason case: $out"

cat > "$T/register-gate" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${REGISTER_LOG:?}"
printf '{"allow":true}\n'
EOF
chmod +x "$T/register-gate"
: > "$T/register-ledger.jsonl"
make_harness register-stdin
register_out=$(REGISTER_LOG="$T/register.log" python3 - "$T/harness-register-stdin.sh" <<'PY'
import subprocess
import sys

proc = subprocess.Popen(
    ["bash", sys.argv[1]],
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    stderr=subprocess.STDOUT,
    text=True,
)
try:
    output = proc.communicate(timeout=3)[0]
except subprocess.TimeoutExpired:
    proc.kill()
    output = proc.communicate()[0]
    print(output, end="")
    raise SystemExit("register path blocked on inherited stdin")
print(output, end="")
if proc.returncode != 0:
    raise SystemExit(proc.returncode)
PY
)
printf '%s' "$register_out" | grep -q '"allow":true' \
  && grep -Fxq "register --ledger $T/register-ledger.jsonl" "$T/register.log" \
  && ok "register path returns while terminal-like stdin remains open" \
  || fail "register stdin case: $register_out"

make_harness placement
: > "$T/placement-ledger.jsonl"
git init --quiet --initial-branch=placement-branch "$T/placement-worktree"
placement_git_common_dir=$(git -C "$T/placement-worktree" rev-parse --path-format=absolute --git-common-dir)
placement_out=$(PLACEMENT_WORKTREE="$T/placement-worktree" bash "$T/harness-placement.sh")
if printf '%s' "$placement_out" | grep -q '"worktree_selector":"folder:folder-placement"' \
    && printf '%s' "$placement_out" | grep -Fq '"worktree_path":"'$T'/placement-worktree"' \
    && printf '%s' "$placement_out" | grep -q '"worktree_branch":"placement-branch"' \
    && printf '%s' "$placement_out" | grep -Fq '"git_common_dir":"'$placement_git_common_dir'"' \
    && ! printf '%s' "$placement_out" | grep -q 'id:folder:folder-placement'; then
  ok "record_dispatch_placement preserves the selector and Git placement"
else
  fail "placement selector case: $placement_out"
fi

make_harness agy-placement
: > "$T/agy-ledger.jsonl"
agy_out=$(bash "$T/harness-agy-placement.sh")
if printf '%s' "$agy_out" | grep -q '"agent_session_id":"agy-conversation"'; then
  ok "record_dispatch_placement records the new Antigravity brain conversation"
else
  fail "agy placement case: $agy_out"
fi

make_harness codex-rollout
codex_rollout_out=$(bash "$T/harness-codex-rollout.sh")
if printf '%s' "$codex_rollout_out" | grep -q 'session=target-session' \
    && printf '%s' "$codex_rollout_out" | grep -q 'new-target.jsonl'; then
  ok "new_rollout_since scopes Codex session metadata to the worktree cwd"
else
  fail "codex rollout scope case: $codex_rollout_out"
fi

: > "$BD_LOG"
make_harness release
out=$(BD_CALL_LOG="$BD_LOG" bash "$T/harness-release.sh" 2>&1 || true)
printf '%s' "$out" | grep -q 'task-create failed · tracker claim released · card=tk-auto1' \
  && grep -Fxq 'unclaim tk-auto1 --actor dispatch' "$BD_LOG" \
  && ok "post-claim failure releases the tracker claim" \
  || fail "release case: $out; calls=$(tr '\n' ';' < "$BD_LOG")"

: > "$BD_LOG"
make_harness check-only
bash "$T/harness-check-only.sh"
[ ! -s "$BD_LOG" ] && ok "helper harness check-only does not create or claim a card" \
  || fail "helper check-only called bd: $(tr '\n' ';' < "$BD_LOG")"

# Exercise the production wrapper's own --check-only branch. This renders the
# template placeholders and replaces only its external gate with a deterministic
# fake; the branch is therefore not reproduced by this test harness.
mkdir -p "$T/ops/scripts" "$T/runtime/scripts" "$T/state" "$T/harness" "$T/config"
printf '{"master_host_runtime":"codex"}\n' > "$T/config/instance-runtime.json"
mkdir -p "$T/harness/lib"
cp "$S/lib/orca_json.py" "$T/harness/lib/orca_json.py"
cp "$S/mogui_log.py" "$T/harness/mogui_log.py"
printf '{"tiers":{"efficient":["claude-haiku-4-5-20251001"],"top":[]}}\n' > "$T/ops/model-tier-policy.json"
printf '# production check-only fixture\n' > "$T/contract-production.md"
cat > "$T/runtime/scripts/dispatch-gate" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${GATE_CALLS:-/dev/null}"
for arg in "$@"; do
  if [ "$arg" = lock-path ]; then
    printf '%s\n' "${MOGUI_STATE_DIR:?}/dispatch-ledger.lock"
    exit 0
  fi
done
# dispatch uses these two answers as paths, so they must stay under the fixture tree.
case " $* " in
  *" session-root "*) printf '%s\n' "$(dirname "$0")/../sessions"; exit 0 ;;
esac
if [ "${GATE_SETTLE_FAIL:-}" = 1 ]; then
  for arg in "$@"; do
    if [ "$arg" = settle ]; then
      printf '{"allow":false,"reason":"NO_MATCHING_TICKET"}\n'
          exit 2
    fi
  done
fi
printf '{"allow":true,"contract_sha":"0123456789abcdef"}\n'
EOF
chmod +x "$T/runtime/scripts/dispatch-gate"
cp "$T/runtime/scripts/dispatch-gate" "$T/ops/scripts/dispatch-gate"
chmod +x "$T/ops/scripts/dispatch-gate"
cat > "$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$T/bin/claude"
cp "$S/approval-prompt-markers.txt" "$T/harness/approval-prompt-markers.txt"
sed -e "s|{{OPS_REPO}}|$T/ops|g" -e "s|{{RUNTIME_ROOT}}|$T/runtime|g" \
  "$DISPATCH" > "$T/harness/dispatch-production"
chmod +x "$T/harness/dispatch-production"
: > "$BD_LOG"
out=$(MOGUI_OPS_REPO="$T/ops" MOGUI_RUNTIME_ROOT="$T/runtime" \
  MOGUI_STATE_DIR="$T/state" CARD_LOG="$BD_LOG" \
  GATE_CALLS="$T/unused-gate-calls" \
  DISPATCH_STANDING_RULES="$S/../rules/standing-rules.md" PATH="$T/bin:$PATH" \
  bash "$T/harness/dispatch-production" \
    --contract "$T/contract-production.md" --spec production-check-only \
    --runtime claude --model claude-haiku-4-5-20251001 \
    --tier-policy "$T/ops/model-tier-policy.json" \
    --worktree "path:$T/unused" --parent epic-1 --check-only 2>&1)
status=$?
if [ "$status" -eq 0 ] \
    && printf '%s\n' "$out" | grep -q 'card=not-created(check-only)' \
    && grep -Fxq 'show epic-1 --json' "$BD_LOG" \
    && ! grep -Eq '^(create|update|unclaim) ' "$BD_LOG"; then
  ok "production --check-only skips tracker-card creation"
else
  fail "production --check-only case: rc=$status out=$out calls=$(tr '\n' ';' < "$BD_LOG")"
fi

event_ledger="$T/state/dispatch-ledger.jsonl"
event_status=0
event_out=$(MOGUI_STATE_DIR="$T/state" DISPATCH_STANDING_RULES="$S/../rules/standing-rules.md" \
  PATH="$T/bin:$PATH" bash "$T/harness/dispatch-production" \
  --ledger-event resume_attempt --dispatch-id disp-event --worktree folder:event \
  --worktree-path "$T/event-worktree" --session-id agy-event \
  --search-query agy-event --result resumed 2>&1) || event_status=$?
if [ "$event_status" -eq 0 ] && [ -s "$event_ledger" ] && grep -q '"kind":"resume_attempt"' "$event_ledger" \
    && grep -q '"resume_result":"resumed"' "$event_ledger" \
    && grep -q '"job_id":"disp-event"' "$event_ledger" \
    && grep -q '"worktree_selector":"folder:event"' "$event_ledger" \
    && grep -Fq '"worktree_path":"'$T'/event-worktree"' "$event_ledger" \
    && grep -q '"agent_session_id":"agy-event"' "$event_ledger" \
    && grep -q '"resume_query":"agy-event"' "$event_ledger"; then
  ok "--ledger-event writes resume_attempt to the configured temporary ledger"
else
  fail "ledger-event case: rc=$event_status out=$event_out ledger=$(cat "$event_ledger" 2>/dev/null || true)"
fi
gate_calls="$T/gate-calls"
done_status=0
settle_call=""
done_out=$(MOGUI_OPS_REPO="$T/ops" MOGUI_RUNTIME_ROOT="$T/runtime" \
  MOGUI_STATE_DIR="$T/state" GATE_CALLS="$gate_calls" DISPATCH_STANDING_RULES="$S/../rules/standing-rules.md" \
  PATH="$T/bin:$PATH" bash "$T/harness/dispatch-production" \
  --ledger-event worker_done --dispatch-id disp-no-runtime 2>&1) || done_status=$?
settle_call=$(grep ' settle --dispatch-id disp-no-runtime' "$gate_calls" 2>/dev/null || true)
if [ "$done_status" -eq 0 ] \
    && [ -n "$settle_call" ] \
    && ! printf '%s\n' "$settle_call" | grep -q -- '--runtime'; then
  ok "worker_done ledger-event settles without a runtime"
else
  fail "worker_done without runtime case: rc=$done_status out=$done_out gate=$(cat "$gate_calls" 2>/dev/null || true)"
fi
failure_ledger="$T/state/dispatch-ledger.jsonl"
failure_status=0
failure_out=$(MOGUI_OPS_REPO="$T/ops" MOGUI_RUNTIME_ROOT="$T/runtime" \
  MOGUI_STATE_DIR="$T/state" GATE_CALLS="$gate_calls" GATE_SETTLE_FAIL=1 \
  DISPATCH_STANDING_RULES="$S/../rules/standing-rules.md" PATH="$T/bin:$PATH" \
  bash "$T/harness/dispatch-production" \
  --ledger-event worker_done --dispatch-id unknown-settlement 2>&1) || failure_status=$?
# A settle failure exits 4: a caller (scripts/inbox-drain) that only reads
# the exit status must not take an unsettled round for a settled one. The row is
# still recorded, marked settle_failed, so the same call retries the settle.
if [ "$failure_status" -eq 4 ] \
    && printf '%s\n' "$failure_out" | grep -qF 'settlement failed (gate exit 2, reported as 4); recording the event' \
    && grep -Eq '"job_id":"unknown-settlement".*"kind":"worker_done".*"settle_failed":true' "$failure_ledger"; then
  ok "settle failure still records the worker_done event and exits 4"
else
  fail "settle failure event case: rc=$failure_status out=$failure_out ledger=$(cat "$failure_ledger" 2>/dev/null || true)"
fi
printf '{}\n' > "$T/session-record.jsonl"
record_status=0
record_out=$(MOGUI_OPS_REPO="$T/ops" MOGUI_RUNTIME_ROOT="$T/runtime" \
  MOGUI_STATE_DIR="$T/state" DISPATCH_STANDING_RULES="$S/../rules/standing-rules.md" \
  PATH="$T/bin:$PATH" bash "$T/harness/dispatch-production" \
  --ledger-event worker_done --dispatch-id disp-record-without-runtime \
  --session-record "$T/session-record.jsonl" 2>&1) || record_status=$?
if [ "$record_status" -ne 0 ] && printf '%s\n' "$record_out" | grep -qF -- '--session-record requires --runtime'; then
  ok "worker_done rejects a session record without a runtime"
else
  fail "worker_done accepted a session record without runtime: rc=$record_status out=$record_out"
fi
set +e
MOGUI_OPS_REPO="$T/ops" MOGUI_RUNTIME_ROOT="$T/runtime" \
  MOGUI_STATE_DIR="$T/state" DISPATCH_STANDING_RULES="$S/../rules/standing-rules.md" \
  PATH="$T/bin:$PATH" bash "$T/harness/dispatch-production" \
  --ledger-event resume_attempt --dispatch-id disp-event --result failed >/dev/null 2>&1
event_failed_status=$?
set -u
[ "$event_failed_status" -ne 0 ] \
  && ok "--ledger-event refuses a failed resume without a reason" \
  || fail "ledger-event accepted a failed resume without a reason"
set +e
MOGUI_OPS_REPO="$T/ops" MOGUI_RUNTIME_ROOT="$T/runtime" \
  MOGUI_STATE_DIR="$T/state" DISPATCH_STANDING_RULES="$S/../rules/standing-rules.md" \
  PATH="$T/bin:$PATH" bash "$T/harness/dispatch-production" \
  --ledger-event redispatched_after_resume_failure --dispatch-id disp-event --reason "   " >/dev/null 2>&1
event_blank_status=$?
set -u
[ "$event_blank_status" -ne 0 ] \
  && ok "--ledger-event refuses a whitespace-only redispatch reason" \
  || fail "ledger-event accepted a whitespace-only redispatch reason"

production_failure_case() {
  mode="$1"
  work="$T/production-$mode"
  mkdir -p "$work/ops/scripts" "$work/runtime/scripts" "$work/state" "$work/harness" "$work/config"
  printf '{"master_host_runtime":"codex"}\n' > "$work/config/instance-runtime.json"
  printf '{"tiers":{"efficient":["claude-haiku-4-5-20251001"],"top":[]}}\n' > "$work/ops/model-tier-policy.json"
  printf '# production failure fixture\n' > "$work/contract.md"
  cat > "$work/runtime/scripts/dispatch-gate" <<'EOF'
#!/usr/bin/env bash
register=0
for arg in "$@"; do
  if [ "$arg" = lock-path ]; then
    printf '%s\n' "${MOGUI_STATE_DIR:?}/dispatch-ledger.lock"
    exit 0
  fi
  [ "$arg" = register ] && register=1
done
case " $* " in
  *" session-root "*) printf '%s\n' "$(dirname "$0")/../sessions"; exit 0 ;;
esac
if [ "$GATE_MODE" = gate-failure ] && [ "$register" = 1 ]; then
  printf '{"allow":false,"reason":"INVALID_REQUEST"}\n'
else
  printf '{"allow":true,"contract_sha":"0123456789abcdef"}\n'
fi
EOF
  chmod +x "$work/runtime/scripts/dispatch-gate"
  cp "$work/runtime/scripts/dispatch-gate" "$work/ops/scripts/dispatch-gate"
  chmod +x "$work/ops/scripts/dispatch-gate"
  cat > "$work/orca" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = orchestration ] && [ "$2" = task-create ]; then
  if [ "$ORCA_MODE" = task-failure ]; then
    printf '{}\n'
  else
    printf '{"ok":true,"result":{"task":{"id":"task-test"}}}\n'
  fi
  exit 0
fi
if [ "$1" = orchestration ] && [ "$2" = dispatch ]; then
  printf '{"ok":true,"result":{"dispatch":{"id":"disp-test"}}}\n'
  exit 0
fi
if [ "$1" = orchestration ] && [ "$2" = worker-show ]; then
  printf '{"ok":true,"result":{}}\n'
  exit 0
fi
if [ "$1" = orchestration ] && [ "$2" = dispatch-show ]; then
  printf '{"ok":true,"result":{"dispatch":{"id":"disp-test","status":"dispatched"}}}\n'
  exit 0
fi
if [ "$1" = terminal ] && [ "$2" = list ]; then
  printf '{"result":{"terminals":[{"handle":"term_test","worktreeId":"repo:test"}]}}\n'
  exit 0
fi
if [ "$1" = terminal ] && [ "$2" = send ]; then
  exit 0
fi
if [ "$1" = terminal ] && [ "$2" = read ]; then
  count=0
  [ -f "$ORCA_READ_COUNT" ] && count=$(<"$ORCA_READ_COUNT")
  count=$((count + 1))
  printf '%s\n' "$count" > "$ORCA_READ_COUNT"
  if [ "$ORCA_MODE" = delivery-failure ] && [ "$count" -ge 2 ]; then
    printf 'rate limit\n'
  else
    printf 'claude >\n'
  fi
  exit 0
fi
exit 1
EOF
  chmod +x "$work/orca"
  cat > "$work/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod +x "$work/sleep"
  cp "$S/approval-prompt-markers.txt" "$work/harness/approval-prompt-markers.txt"
  mkdir -p "$work/harness/lib"
  cp "$S/lib/orca_json.py" "$work/harness/lib/orca_json.py"
  cp "$S/mogui_log.py" "$work/harness/mogui_log.py"
  sed -e "s|{{OPS_REPO}}|$work/ops|g" -e "s|{{RUNTIME_ROOT}}|$work/runtime|g" \
    "$DISPATCH" > "$work/harness/dispatch"
  chmod +x "$work/harness/dispatch"
  : > "$work/bd.log"
  : > "$work/read-count"
  : > "$work/state/dispatch-ledger.jsonl"
  set +e
  out=$(ORCA_MODE="$mode" GATE_MODE="$mode" ORCA_READ_COUNT="$work/read-count" \
    MOGUI_OPS_REPO="$work/ops" MOGUI_RUNTIME_ROOT="$work/runtime" \
    MOGUI_STATE_DIR="$work/state" CARD_LOG="$work/bd.log" \
    DISPATCH_STANDING_RULES="$S/../rules/standing-rules.md" \
    PATH="$work:$T/bin:$PATH" bash "$work/harness/dispatch" \
      --contract "$work/contract.md" --spec "$mode" \
      --runtime claude --model claude-haiku-4-5-20251001 \
      --tier-policy "$work/ops/model-tier-policy.json" \
      --terminal term_test --parent epic-1 2>&1)
  status=$?
  set -u
  if [ "$mode" = task-failure ]; then
    expected=3
  elif [ "$mode" = gate-failure ]; then
    expected=4
  else
    expected=5
  fi
  if [ "$mode" != task-failure ]; then
    # The worker was injected: its card stays claimed (the split-brain fix).
    if [ "$status" -eq "$expected" ] \
        && printf '%s\n' "$out" | grep -q 'tracker claim kept (the worker is live) · card=tk-auto1' \
        && ! grep -Fq 'unclaim' "$work/bd.log"; then
      ok "$mode keeps the claimed tracker card while the worker is live"
    else
      fail "$mode keep case: rc=$status out=$out calls=$(tr '\n' ';' < "$work/bd.log")"
    fi
  elif [ "$status" -eq "$expected" ] \
      && printf '%s\n' "$out" | grep -q 'tracker claim released · card=tk-auto1' \
      && grep -Fxq 'unclaim tk-auto1 --actor dispatch' "$work/bd.log"; then
    ok "$mode releases the claimed tracker card"
  else
    fail "$mode release case: rc=$status out=$out calls=$(tr '\n' ';' < "$work/bd.log")"
  fi
}

production_failure_case task-failure
production_failure_case gate-failure
production_failure_case delivery-failure

# Production failure fixtures run from isolated harnesses; snapshot file contents as well as
# entries so a future dispatch write cannot be hidden by an unchanged directory listing.
CWD_AFTER="$(snapshot_cwd "$SNAPSHOT_ROOT")" || {
  echo 'FAIL: could not snapshot the isolated working directory after dispatch' >&2
  exit 1
}
[ "$CWD_BEFORE" = "$CWD_AFTER" ] && ok "the run leaves the working directory unchanged" \
  || fail "the run changed the working directory snapshot: before=$(printf '%s' "$CWD_BEFORE") after=$(printf '%s' "$CWD_AFTER")"
CALLER_AFTER="$(snapshot_cwd "$CALLER_CWD")" || {
  echo 'FAIL: could not snapshot the caller working directory after dispatch' >&2
  exit 1
}
[ "$CALLER_BEFORE" = "$CALLER_AFTER" ] && ok "the caller working directory remains unchanged" \
  || fail "the run changed the caller working directory snapshot: before=$(printf '%s' "$CALLER_BEFORE") after=$(printf '%s' "$CALLER_AFTER")"

[ "$F" -eq 0 ] && echo "test-dispatch-card: OK" || { echo "test-dispatch-card: FAILED" >&2; exit 1; }
