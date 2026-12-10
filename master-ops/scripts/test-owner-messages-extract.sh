#!/usr/bin/env bash
# Fixture test for scripts/owner-messages-extract: owner lines are kept, each noise class is dropped.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TOOL="$ROOT/scripts/owner-messages-extract"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/owner-extract.XXXXXX")
trap 'rm -rf -- "${TMP:?}"' EXIT

MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"; export MISE_DATA_DIR  # scratch HOME must not reinstall tools
export HOME="$TMP/home"; mkdir -p "$HOME"   # keep a real ~/.claude out of the run
unset CLAUDE_CONFIG_DIR
CFG="$TMP/cfg"
WS="/fixture/ws"
DIR="$CFG/projects/-fixture-ws"
mkdir -p "$DIR" "$CFG/projects/-fixture-ws-other" "$CFG/projects/-fixture-wsx"
OUT="$TMP/out"

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

# One row per class. Kept rows carry the word KEEP; dropped rows carry DROP.
cat > "$DIR/aaaaaaaa-1111.jsonl" <<'EOF'
{"type":"assistant","timestamp":"2026-12-01T00:00:00Z","message":{"content":[{"type":"text","text":"HEAD-OF-LONG-REPLY "},{"type":"tool_use","name":"x"}]}}
{"type":"assistant","timestamp":"2026-12-01T00:00:01Z","message":{"content":[{"type":"text","text":"AGENT-SAID-ONE"}]}}
{"type":"user","timestamp":"2026-12-01T00:01:00Z","origin":{"kind":"human"},"message":{"content":"KEEP human string"}}
{"type":"user","timestamp":"2026-12-01T00:02:00Z","message":{"content":"KEEP legacy row without origin"}}
{"type":"user","timestamp":"2026-12-01T00:03:00Z","origin":{"kind":"human"},"message":{"content":[{"type":"text","text":"KEEP text beside image"},{"type":"image","source":{}}]}}
{"type":"user","timestamp":"2026-12-01T00:04:00Z","message":{"content":[{"type":"tool_result","tool_use_id":"t","content":"DROP tool result"}]}}
{"type":"user","timestamp":"2026-12-01T00:05:00Z","isMeta":true,"message":{"content":"DROP meta row"}}
{"type":"user","timestamp":"2026-12-01T00:06:00Z","isSidechain":true,"message":{"content":"DROP sidechain row"}}
{"type":"user","timestamp":"2026-12-01T00:07:00Z","origin":{"kind":"task-notification"},"message":{"content":"DROP task notification origin"}}
{"type":"user","timestamp":"2026-12-01T00:08:00Z","origin":{"kind":"peer"},"message":{"content":"DROP peer origin"}}
{"type":"user","timestamp":"2026-12-01T00:09:00Z","message":{"content":"<command-name>/loop</command-name> DROP command echo"}}
{"type":"user","timestamp":"2026-12-01T00:10:00Z","message":{"content":"<system-reminder>DROP reminder</system-reminder>"}}
{"type":"user","timestamp":"2026-12-01T00:11:00Z","origin":{"kind":"human"},"message":{"content":"You have 2 orchestration messages. DROP hook text"}}
{"type":"user","timestamp":"2026-12-01T00:12:00Z","origin":{"kind":"human"},"message":{"content":"\n\n<pasted_content id=\"1\">DROP only a paste</pasted_content id=\"1\">"}}
{"type":"user","timestamp":"2026-12-01T00:13:00Z","origin":{"kind":"human"},"message":{"content":"Please run this. You are working inside Orca, a multi-agent IDE. DROP kickoff"}}
{"type":"user","timestamp":"2026-12-01T00:14:00Z","origin":{"kind":"human"},"message":{"content":"   "}}
{"type":"user","timestamp":"2026-12-01T00:15:00Z","origin":{"kind":"human"},"message":{"content":"KEEP words <pasted_content id=\"2\">DROP-paste-body</pasted_content id=\"2\"> after"}}
not json at all
{"type":"user","timestamp":"2026-12-01T00:16:00Z","origin":{"kind":"human"},"message":{"content":"KEEP seventh"}}
EOF
# A resumed session repeats an earlier owner row in a new file: it must count once.
printf '%s\n' '{"type":"user","timestamp":"2026-12-01T00:16:00Z","origin":{"kind":"human"},"message":{"content":"KEEP seventh"}}' \
  > "$DIR/resumed-3333.jsonl"
printf '%s\n' '{"type":"user","timestamp":"2026-12-01T00:00:30Z","origin":{"kind":"human"},"message":{"content":"SIBLING must never be read"}}' \
  > "$CFG/projects/-fixture-ws-other/s.jsonl"
cp "$CFG/projects/-fixture-ws-other/s.jsonl" "$CFG/projects/-fixture-wsx/s.jsonl"

SUMMARY=$("$TOOL" --workspace "$WS" --config-dir "$CFG" --out "$OUT") || fail "extractor exit $?"
ALL=$(cat "$OUT"/slice-*.txt)

for want in "KEEP human string" "KEEP legacy row" "KEEP text beside image" "KEEP words" "KEEP seventh"; do
  grep -qF "$want" <<<"$ALL" || fail "missing kept line: $want"
done
if grep -qE 'DROP|SIBLING' <<<"$ALL"; then fail "a noise line or another workspace leaked: $(grep -E 'DROP|SIBLING' <<<"$ALL" | head -1)"; fi
grep -qF '[agent before]: AGENT-SAID-ONE' <<<"$ALL" || fail "agent text before the first owner line is missing"
grep -qF 'HEAD-OF-LONG-REPLY' <<<"$ALL" && fail "an earlier assistant row replaced the latest one"

# Counts: 5 kept in 3 slices (2,2,1); one drop per class; the bad line is counted.
for want in '"kept": 5' '"slices": [2, 2, 1]' '"tool_result": 1' '"meta": 1' '"sidechain": 1' \
            '"origin_task-notification": 1' '"origin_peer": 1' '"pasted_kickoff": 1' '"empty": 2' \
            '"system_notification": 3' '"bad_json": 1' '"duplicate": 1'; do
  grep -qF "$want" <<<"$SUMMARY" || fail "summary lacks $want: $SUMMARY"
done

# The agent-text window is the last 400 characters.
LONG=$(printf 'x%.0s' $(seq 1 500))
printf '%s\n' "{\"type\":\"assistant\",\"timestamp\":\"2026-12-02T00:00:00Z\",\"message\":{\"content\":\"START${LONG}END\"}}" \
  "{\"type\":\"user\",\"timestamp\":\"2026-12-02T00:01:00Z\",\"origin\":{\"kind\":\"human\"},\"message\":{\"content\":\"KEEP tail check\"}}" \
  > "$DIR/bbbbbbbb-2222.jsonl"
"$TOOL" --workspace "$WS" --config-dir "$CFG" --out "$OUT" --slices 1 >/dev/null || fail "second run exit $?"
LINE=$(grep -F '[agent before]: x' "$OUT/slice-1.txt" | head -1)
[ "$(printf '%s' "${LINE#\[agent before\]: }" | wc -c | tr -d ' ')" = 400 ] || fail "agent window is not 400 characters"
grep -qF 'END' <<<"$LINE" || fail "agent window is not the tail"
grep -qF 'START' <<<"$LINE" && fail "agent window kept the head"

# Exit codes: unknown workspace is 2, zero slices is 1.
set +e
"$TOOL" --workspace /fixture/nowhere --config-dir "$CFG" --out "$OUT" 2>/dev/null; rc=$?
[ "$rc" = 2 ] || fail "unknown workspace exited $rc, want 2"
"$TOOL" --workspace "$WS" --config-dir "$CFG" --out "$OUT" --slices 0 2>/dev/null; rc=$?
[ "$rc" = 1 ] || fail "--slices 0 exited $rc, want 1"
set -e

echo "PASS: owner-messages-extract"
