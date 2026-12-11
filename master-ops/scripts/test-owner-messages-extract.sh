#!/usr/bin/env bash
# Fixture test for scripts/owner-messages-extract: owner lines are kept, each noise class is dropped.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TOOL="$ROOT/scripts/owner-messages-extract"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/owner-extract.XXXXXX")
trap 'rm -rf -- "${TMP:?}"' EXIT

MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-${HOME:-/nonexistent}/.local/share}/mise}"; export MISE_DATA_DIR  # scratch HOME must not reinstall tools
export HOME="$TMP/home"; mkdir -p "$HOME"   # keep a real ~/.claude out of the run
unset CLAUDE_CONFIG_DIR
CFG="$TMP/cfg"
WS="/fixture/ws"
PROJECTS="$CFG/projects"
DIR="$PROJECTS/-fixture-ws"
OTHER_DIR="$PROJECTS/-fixture-ws-other"   # a sibling whose slug extends this one
PREFIX_DIR="$PROJECTS/-fixture-wsx"       # a sibling whose name extends this one
mkdir -p "$DIR" "$OTHER_DIR" "$PREFIX_DIR"
OUT="$TMP/out"
HUMAN='"origin":{"kind":"human"}'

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
  > "$OTHER_DIR/s.jsonl"
cp "$OTHER_DIR/s.jsonl" "$PREFIX_DIR/s.jsonl"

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

# Item 1: well-formed JSON of the wrong shape is counted and the run goes on.
SHAPE_DIR="$PROJECTS/-fixture-shape"; mkdir -p "$SHAPE_DIR"
{
  echo '[1,2]'
  echo '{"type":"user","timestamp":"2026-12-03T00:01:00Z","message":"oops"}'
  echo '{"type":"user","timestamp":null,"message":{"content":"NULL-TS must not be kept"}}'
  echo ''
  echo "{\"type\":\"user\",\"timestamp\":\"2026-12-03T00:02:00Z\",$HUMAN,\"message\":{\"content\":\"KEEP after odd rows\"}}"
} > "$SHAPE_DIR/s.jsonl"
SHAPE=$("$TOOL" --workspace /fixture/shape --config-dir "$CFG" --out "$TMP/shape-out") || fail "odd-shape rows crashed the run (exit $?)"
for want in '"kept": 1' '"bad_shape": 3'; do
  grep -qF "$want" <<<"$SHAPE" || fail "shape summary lacks $want: $SHAPE"
done
grep -qF '"bad_json"' <<<"$SHAPE" && fail "a blank line was counted as bad_json: $SHAPE"

# Item 2: fewer slices on a re-run leave no earlier slice behind.
"$TOOL" --workspace "$WS" --config-dir "$CFG" --out "$TMP/stale" --slices 4 >/dev/null || fail "stale run 1 exit $?"
"$TOOL" --workspace "$WS" --config-dir "$CFG" --out "$TMP/stale" --slices 2 >/dev/null || fail "stale run 2 exit $?"
[ "$(ls "$TMP/stale" | tr '\n' ' ')" = "slice-1.txt slice-2.txt " ] || fail "stale slices left behind: $(ls "$TMP/stale" | tr '\n' ' ')"

# Item 3: a transcript of only noise rows exits 3 and still prints the summary.
NOISE_DIR="$PROJECTS/-fixture-noise"; mkdir -p "$NOISE_DIR"
printf '%s\n' '{"type":"user","timestamp":"2026-12-04T00:00:00Z","isMeta":true,"message":{"content":"DROP meta"}}' \
  '{"type":"user","timestamp":"2026-12-04T00:01:00Z","message":{"content":[{"type":"tool_result","content":"DROP"}]}}' > "$NOISE_DIR/s.jsonl"
set +e
NOISE=$("$TOOL" --workspace /fixture/noise --config-dir "$CFG" --out "$TMP/noise-out"); rc=$?
set -e
[ "$rc" = 3 ] || fail "noise-only transcript exited $rc, want 3"
grep -qF '"kept": 0' <<<"$NOISE" || fail "noise summary lacks kept 0: $NOISE"

# Item 4: /fixture/a/b-c and /fixture/a/b.c share one slug; only cwd under the workspace is kept.
COLLIDE_DIR="$PROJECTS/-fixture-a-b-c"; mkdir -p "$COLLIDE_DIR"
for entry in "00:01 /fixture/a/b-c KEEP at root" "00:02 /fixture/a/b-c/sub KEEP inside" \
             "00:03 /fixture/a/b.c DROP sibling dot" "00:04 /fixture/a/b-cd DROP sibling prefix"; do
  read -r ts cwd text <<<"$entry"
  printf '%s\n' "{\"type\":\"user\",\"timestamp\":\"2026-12-05T$ts:00Z\",\"cwd\":\"$cwd\",$HUMAN,\"message\":{\"content\":\"$text\"}}"
done > "$COLLIDE_DIR/s.jsonl"
COLLIDE=$("$TOOL" --workspace /fixture/a/b-c --config-dir "$CFG" --out "$TMP/collide-out") || fail "collision run exit $?"
for want in '"kept": 2' '"other_workspace": 2'; do
  grep -qF "$want" <<<"$COLLIDE" || fail "collision summary lacks $want: $COLLIDE"
done
if grep -qF 'DROP' "$TMP"/collide-out/slice-*.txt; then fail "a sibling workspace's row was kept"; fi

# Item 5: a repeated meta row counts once, the summary names the config roots, and typed words
# beside a pasted kickoff survive.
MISC_DIR="$PROJECTS/-fixture-misc"; mkdir -p "$MISC_DIR"
META='{"type":"user","timestamp":"2026-12-06T00:00:00Z","isMeta":true,"message":{"content":"DROP meta"}}'
printf '%s\n' "$META" "{\"type\":\"user\",\"timestamp\":\"2026-12-06T00:01:00Z\",$HUMAN,\"message\":{\"content\":\"KEEP typed beside <pasted_content id=\\\"1\\\">You are working inside Orca</pasted_content id=\\\"1\\\">\"}}" > "$MISC_DIR/a.jsonl"
printf '%s\n' "$META" > "$MISC_DIR/b.jsonl"
MISC=$("$TOOL" --workspace /fixture/misc --config-dir "$CFG" --out "$TMP/misc-out") || fail "misc run exit $?"
for want in '"meta": 1' '"duplicate": 0' '"kept": 1'; do
  grep -qF "$want" <<<"$MISC" || fail "misc summary lacks $want: $MISC"
done
grep -qE '"config_roots": \["[^"]*/cfg"\]' <<<"$MISC" || fail "summary does not name the config root read: $MISC"
grep -qF 'KEEP typed beside' "$TMP/misc-out/slice-1.txt" || fail "typed words beside a pasted kickoff were dropped"

# Item 6: rows without a cwd cannot be checked; they are kept and counted in the summary.
grep -qF '"no_cwd": 5' <<<"$SUMMARY" || fail "summary does not count kept rows without cwd: $SUMMARY"
grep -qF '"no_cwd": 0' <<<"$COLLIDE" || fail "rows with a cwd were counted as no_cwd: $COLLIDE"

# Item 7: --out is owner-only (0700) and slices are 0600, including ones left by an earlier run.
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
PRIV="$TMP/private/out"
"$TOOL" --workspace "$WS" --config-dir "$CFG" --out "$PRIV" >/dev/null || fail "private run exit $?"
[ "$(mode "$PRIV")" = 700 ] || fail "--out mode is $(mode "$PRIV"), want 700"
for f in "$PRIV"/slice-*.txt; do [ "$(mode "$f")" = 600 ] || fail "$f mode is $(mode "$f"), want 600"; done
chmod 755 "$PRIV"; "$TOOL" --workspace "$WS" --config-dir "$CFG" --out "$PRIV" >/dev/null || fail "tighten run exit $?"
[ "$(mode "$PRIV")" = 700 ] || fail "existing --out was not tightened: $(mode "$PRIV")"

# Item 7b: write_private() rejects symlinks with O_NOFOLLOW, failing with nonzero exit and clear message.
SYMLINK_TEST="$TMP/symlink-test"
mkdir -p "$SYMLINK_TEST"
OUTSIDE="$SYMLINK_TEST/outside.txt"
echo "sensitive data" > "$OUTSIDE"
SYMLINK_PATH="$SYMLINK_TEST/slice-1.txt"
ln -sf "$OUTSIDE" "$SYMLINK_PATH"
set +e
python3 -c 'import importlib.machinery as M, importlib.util as U, sys
from pathlib import Path
l = M.SourceFileLoader("ome", sys.argv[1]); m = U.module_from_spec(U.spec_from_loader("ome", l)); l.exec_module(m)
m.write_private(Path(sys.argv[2]), "x")' "$TOOL" "$SYMLINK_PATH" 2>"$SYMLINK_TEST/stderr.txt"; symlink_rc=$?
set -e
[ "$symlink_rc" -ne 0 ] || fail "write_private followed a symlink (rc 0)"
[ "$(cat "$OUTSIDE")" = "sensitive data" ] || fail "outside file was modified through the symlink"
grep -qF 'cannot open' "$SYMLINK_TEST/stderr.txt" || fail "no rejection message: $(cat "$SYMLINK_TEST/stderr.txt")"
! grep -q Traceback "$SYMLINK_TEST/stderr.txt" || fail "write_private crashed instead of exiting: $(cat "$SYMLINK_TEST/stderr.txt")"

# Item 8: a workspace whose path holds an underscore resolves to the all-dash directory name
# Claude Code writes (every non-alphanumeric character becomes a dash).
UNDER_DIR="$PROJECTS/-fixture-under-score"; mkdir -p "$UNDER_DIR"
printf '%s\n' "{\"type\":\"user\",\"timestamp\":\"2026-12-07T00:01:00Z\",\"cwd\":\"/fixture/under_score\",$HUMAN,\"message\":{\"content\":\"KEEP underscore\"}}" > "$UNDER_DIR/s.jsonl"
"$TOOL" --workspace /fixture/under_score --config-dir "$CFG" --out "$TMP/under-out" >/dev/null || fail "underscore workspace exit $?"

# Exit codes: unknown workspace is 2, zero slices is 1.
set +e
"$TOOL" --workspace /fixture/nowhere --config-dir "$CFG" --out "$OUT" 2>/dev/null; rc=$?
[ "$rc" = 2 ] || fail "unknown workspace exited $rc, want 2"
"$TOOL" --workspace "$WS" --config-dir "$CFG" --out "$OUT" --slices 0 2>/dev/null; rc=$?
[ "$rc" = 1 ] || fail "--slices 0 exited $rc, want 1"
set -e

echo "PASS: owner-messages-extract"
