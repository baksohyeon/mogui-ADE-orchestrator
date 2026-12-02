#!/usr/bin/env bash
# Assert the GSD context monitor boundaries for a pinned 1M window.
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

WINDOW_TOKENS=967000
WARNING_REMAINING=30
CRITICAL_REMAINING=10
scratch="$(mktemp -d)"
fixture="$scratch/project"
mkdir -p "$fixture/.planning"
printf '{"hooks":{"context_warning_threshold":%d,"context_critical_threshold":%d}}\n' \
  "$WARNING_REMAINING" "$CRITICAL_REMAINING" > "$fixture/.planning/config.json"
cleanup() {
  rm -rf "$scratch"
}
trap cleanup EXIT

run_monitor() {
  local used="$1" sid metrics warned remaining now out rc
  if ! [[ "$used" =~ ^[0-9]+$ ]]; then
    echo "FAIL: used token count must be an integer" >&2
    return 1
  fi

  sid="00000000-test-4000-8000-$(printf '%012d' "$$")-$used"
  metrics="$(node -e 'process.stdout.write(require("os").tmpdir())')/claude-ctx-$sid.json"
  warned="$(node -e 'process.stdout.write(require("os").tmpdir())')/claude-ctx-$sid-warned.json"
  remaining=$((100 - (used * 100 + WINDOW_TOKENS / 2) / WINDOW_TOKENS))
  now="$(date +%s)"
  printf '{"session_id":"%s","remaining_percentage":%d,"used_pct":%d,"used_tokens":%d,"threshold_tokens":%d,"timestamp":%d}\n' \
    "$sid" "$remaining" $((100 - remaining)) "$used" "$WINDOW_TOKENS" "$now" > "$metrics"

  out="$(printf '{"session_id":"%s","cwd":"%s","hook_event_name":"PostToolUse","tool_name":"Bash"}\n' \
    "$sid" "$fixture" | node "$hook")"
  rc=$?
  rm -f "$metrics" "$warned"
  if [ "$rc" -ne 0 ]; then
    echo "FAIL: hook exited $rc for used=$used" >&2
    return "$rc"
  fi
  printf '%s' "$out"
}

assert_boundary() {
  local used="$1" expected="$2" label="$3" out
  out="$(run_monitor "$used")" || return 1
  case "$expected" in
    NONE)
      if printf '%s' "$out" | grep -Eq 'WARNING|CRITICAL'; then
        echo "FAIL: used=$used expected no warning" >&2
        return 1
      fi
      ;;
    WARNING)
      if ! printf '%s' "$out" | grep -q 'WARNING' || printf '%s' "$out" | grep -q 'CRITICAL'; then
        echo "FAIL: used=$used expected WARNING" >&2
        return 1
      fi
      ;;
    CRITICAL)
      if ! printf '%s' "$out" | grep -q 'CRITICAL'; then
        echo "FAIL: used=$used expected CRITICAL" >&2
        return 1
      fi
      ;;
    *)
      echo "FAIL: unknown expected result $expected" >&2
      return 1
      ;;
  esac
  echo "used=$used result=$label"
}

assert_boundary 650000 NONE "no warning" || exit 1
assert_boundary 680000 WARNING "WARNING" || exit 1
assert_boundary 880000 CRITICAL "CRITICAL" || exit 1
echo "PASS: context-warning boundaries use 967000 tokens with remaining thresholds 30/10"
