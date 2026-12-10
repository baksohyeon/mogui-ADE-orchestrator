#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

cat >"$WORK/orca" <<'ORCA'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$ORCA_CALLS"

if [ "$1 $2" = "orchestration check" ]; then
  printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"msg_working","type":"escalation","from":"term_working","subject":"Worker is waiting on a prompt"},{"id":"msg_prompt","type":"escalation","from":"term_prompt","subject":"Worker is waiting on a prompt"},{"id":"msg_unknown","type":"escalation","from":"term_unknown","subject":"Worker is waiting on a prompt"},{"id":"msg_answered","type":"escalation","from":"term_answered","subject":"Worker is waiting on a prompt"},{"id":"msg_badbytes","type":"escalation","from":"term_badbytes","subject":"Worker is waiting on a prompt"},{"id":"msg_other","type":"worker_done","from":"term_other","subject":"Worker finished"}]}}'
  exit 0
fi

if [ "$1 $2 $3" = "terminal read --terminal" ]; then
  handle="$4"
  case "$handle" in
    term_working)
      printf '%s\n' '{"ok":true,"result":{"terminal":{"tail":["Working (19m · esc to interrupt"]}}}'
      ;;
    term_prompt)
      printf '%s\n' '{"ok":true,"result":{"terminal":{"tail":["Do you want to proceed?", "1. Yes"]}}}'
      ;;
    term_unknown)
      exit 1
      ;;
    term_answered)
      printf '%s' '{"ok":true,"result":{"terminal":{"tail":["Do you want to proceed?","1. Yes"'
      for i in $(seq 1 20); do printf ',"ran step %s"' "$i"; done
      printf '%s\n' ',"Working (3m · esc to interrupt"]}}}'
      ;;
    term_badbytes)
      printf '\377\376 not utf-8\n'
      ;;
    *)
      printf '%s\n' '{"ok":true,"result":{"terminal":{"tail":["unrelated output"]}}}'
      ;;
  esac
  exit 0
fi

echo "unexpected orca call: $*" >&2
exit 1
ORCA
chmod +x "$WORK/orca"

seen="$WORK/seen"
monitor="${INBOX_MONITOR:-$ROOT/scripts/inbox-monitor}"
ORCA_CALLS="$WORK/calls" PATH="$WORK:$PATH" python3 "$monitor" \
  --run run_test --seen-file "$seen" --once >"$WORK/out"

grep -Fq 'inbox: msg_working escalation term_working Worker is waiting on a prompt pane=working' "$WORK/out"
grep -Fq 'inbox: msg_prompt escalation term_prompt Worker is waiting on a prompt pane=prompt' "$WORK/out"
grep -Fq 'inbox: msg_unknown escalation term_unknown Worker is waiting on a prompt pane=unknown' "$WORK/out"
grep -Fq 'inbox: msg_answered escalation term_answered Worker is waiting on a prompt pane=working' "$WORK/out"
grep -Fq 'inbox: msg_badbytes escalation term_badbytes Worker is waiting on a prompt pane=unknown' "$WORK/out"
grep -Fqx 'inbox: msg_other worker_done term_other Worker finished' "$WORK/out"

[ "$(grep -c '^inbox:' "$WORK/out")" -eq 6 ]
[ "$(grep -c '^terminal read --terminal' "$WORK/calls")" -eq 5 ]
echo "inbox-monitor regression tests passed"
