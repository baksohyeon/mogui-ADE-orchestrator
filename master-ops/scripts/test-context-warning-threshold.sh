#!/usr/bin/env bash
# Exercise the GSD context monitor against the usable threshold of a pinned 1M window.
set -u

hook="${GSD_CONTEXT_MONITOR_HOOK:-}"
if [ -z "$hook" ] && [ -n "${HOME:-}" ] && [ -f "$HOME/.claude/hooks/gsd-context-monitor.js" ]; then
  hook="$HOME/.claude/hooks/gsd-context-monitor.js"
fi

if [ -z "$hook" ] || [ ! -f "$hook" ]; then
  echo "SKIP: GSD context monitor hook not found"
  exit 0
fi
if ! command -v node >/dev/null 2>&1; then
  echo "SKIP: node is unavailable for the GSD context monitor hook"
  exit 0
fi

used="${1:-700000}"
cwd="${2:-$PWD}"
if ! [[ "$used" =~ ^[0-9]+$ ]]; then
  echo "FAIL: used token count must be an integer" >&2
  exit 1
fi

# The statusline bridge reports the 1M window minus the 33K reserve.
threshold="${TH:-967000}"
sid="00000000-test-4000-8000-$(printf '%012d' "$$")"
tmp_dir="$(node -e 'process.stdout.write(require("os").tmpdir())')"
metrics="$tmp_dir/claude-ctx-$sid.json"
warned="$tmp_dir/claude-ctx-$sid-warned.json"
cleanup() {
  rm -f "$metrics" "$warned"
}
trap cleanup EXIT

remaining=$((100 - (used * 100 + threshold / 2) / threshold))
now="$(date +%s)"
printf '{"session_id":"%s","remaining_percentage":%d,"used_pct":%d,"used_tokens":%d,"threshold_tokens":%d,"timestamp":%d}\n' \
  "$sid" "$remaining" $((100 - remaining)) "$used" "$threshold" "$now" > "$metrics"

out="$(printf '{"session_id":"%s","cwd":"%s","hook_event_name":"PostToolUse","tool_name":"Bash"}\n' \
  "$sid" "$cwd" | node "$hook")"
summary="$(printf '%s\n' "$out" | grep -Eo 'Usage at [0-9]+%[^.]*\.|CRITICAL|WARNING' | head -2 | tr '\n' ' ')"
echo "used=$used rem=$remaining cwd=$cwd -> $summary"
