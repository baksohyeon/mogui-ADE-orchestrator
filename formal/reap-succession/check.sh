#!/usr/bin/env bash
# Exit 0 only if every unpatched-*.cfg finds the violation of the invariant it
# names (TLC exit 12) and patched.cfg, which must name every one of those
# invariants, finds none (TLC exit 0).
#
# Defaults live here and nowhere else; override from the environment.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
jar="${TLA2TOOLS_JAR:-$HOME/.local/share/mise/installs/http-tla2tools/1.7.4/tla2tools.jar}"
java_tool="${TLA_JAVA_TOOL:-java@temurin-25}"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
tlc() { mise exec "$java_tool" -- java -cp "$jar" tlc2.TLC -cleanup -metadir "$work/m" \
          -config "$here/$1.cfg" "$here/ReapSuccession.tla" 2>&1; }
invariants() { sed -n 's/^INVARIANT[[:space:]]\{1,\}//p' "$1" | tr -d '\r'; }
fail=0

shopt -s nullglob
unpatched=("$here"/unpatched-*.cfg)
shopt -u nullglob
if [ ${#unpatched[@]} -eq 0 ]; then echo "FAIL: no unpatched-*.cfg found in $here"; exit 1; fi

# patched.cfg must check every invariant an unpatched config targets, or it
# could pass by checking nothing (TLC exits 0 when a config lists no INVARIANT).
for path in "${unpatched[@]}"; do
  for inv in $(invariants "$path"); do
    if ! invariants "$here/patched.cfg" | grep -qx "$inv"; then
      echo "[patched] FAIL: patched.cfg does not list INVARIANT $inv (named by $(basename "$path"))"; fail=1
    fi
  done
done

for path in "${unpatched[@]}"; do
  cfg="$(basename "$path" .cfg)"
  inv="$(invariants "$path")"
  if [ "$(printf '%s\n' "$inv" | grep -c .)" -ne 1 ]; then
    echo "[$cfg] FAIL: expected exactly one INVARIANT line, found: ${inv:-none}"; fail=1; continue
  fi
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
