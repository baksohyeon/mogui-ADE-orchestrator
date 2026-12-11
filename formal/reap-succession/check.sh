#!/usr/bin/env bash
# Exit 0 only if every unpatched config finds its violation (TLC exit 12) and
# the patched config finds none (TLC exit 0).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
jar="${TLA2TOOLS_JAR:-$HOME/.local/share/mise/installs/http-tla2tools/1.7.4/tla2tools.jar}"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
tlc() { mise exec java@temurin-25 -- java -cp "$jar" tlc2.TLC -cleanup -metadir "$work/m" \
          -config "$here/$1.cfg" "$here/ReapSuccession.tla" 2>&1; }
fail=0
for bug in unpatched-bug07:NoUnrelatedClose unpatched-bug09:NoProtectedBranchDeleted unpatched-bug14:LockMutex; do
  cfg="${bug%%:*}"; inv="${bug##*:}"
  out="$(tlc "$cfg")"; rc=$?
  printf '%s\n' "$out" | grep -E "states generated|Invariant .* is violated|^State [0-9]+:" | sed "s/^/[$cfg] /"
  if [ $rc -eq 12 ] && grep -q "Invariant $inv is violated" <<<"$out"; then
    echo "[$cfg] OK: violation found (rc=$rc)"
  else echo "[$cfg] FAIL: expected $inv violation, rc=$rc"; fail=1; fi
done
out="$(tlc patched)"; rc=$?
printf '%s\n' "$out" | grep -E "states generated|Model checking completed|Invariant .* is violated" | sed "s/^/[patched] /"
if [ $rc -eq 0 ]; then echo "[patched] OK: no violation (rc=0)"; else echo "[patched] FAIL: rc=$rc"; fail=1; fi
exit $fail
