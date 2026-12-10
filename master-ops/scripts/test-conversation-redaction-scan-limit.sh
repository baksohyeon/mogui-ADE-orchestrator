#!/usr/bin/env bash
# Verify the default scan quota reaches both GitHub list calls and the report.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCAN="$ROOT/scripts/conversation-redaction-scan"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
cat >"$WORK/bin/gh" <<'GH'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >>"$GH_ARGS_LOG"
if [ "${1:-}" = pr ] && [ "${2:-}" = list ]; then
  printf '%s\n' ''
elif [ "${1:-}" = issue ] && [ "${2:-}" = list ]; then
  printf '%s\n' ''
fi
GH
cat >"$WORK/bin/jq" <<'JQ'
#!/usr/bin/env bash
exit 0
JQ
chmod +x "$WORK/bin/gh" "$WORK/bin/jq"
out=$(PATH="$WORK/bin:$PATH" GH_ARGS_LOG="$WORK/args" "$SCAN" --repo test/test 2>&1)
rc=$?
[ "$rc" -eq 0 ] || { echo "FAIL: scan exited $rc: $out"; exit 1; }
grep -q 'Scanning test/test (limit: 30 each for PRs and issues)' <<<"$out" || { echo "FAIL: output omitted the default limit"; exit 1; }
grep -q '^pr list .*--limit 30' "$WORK/args" || { echo "FAIL: PR list did not receive --limit 30"; exit 1; }
grep -q '^issue list .*--limit 30' "$WORK/args" || { echo "FAIL: issue list did not receive --limit 30"; exit 1; }
echo "PASS: default limit 30 reaches PR and issue scans"
