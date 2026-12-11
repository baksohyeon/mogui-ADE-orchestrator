#!/usr/bin/env bash
# Runs every TLC configuration. Exit 0 only when each unpatched configuration
# finds a violation of its named invariant and each patched one finds none.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
jar="${TLA2TOOLS_JAR:-$HOME/.local/share/mise/installs/http-tla2tools/1.7.4/tla2tools.jar}"
out="${CHECK_OUT_DIR:-$(mktemp -d)}"
mkdir -p "$out"
status=0

# TLC output goes to $out/<cfg>.log; TLC's own exit code is returned.
run() {
  local cfg="$1" meta rc
  meta="$(mktemp -d)"
  mise exec java@temurin-25 -- java -cp "$jar" tlc2.TLC -deadlock -workers 1 \
    -metadir "$meta" -config "$here/$cfg.cfg" "$here/DispatchGate.tla" \
    >"$out/$cfg.log" 2>&1
  rc=$?
  rm -rf "$meta"
  return "$rc"
}

expect_violation() { # cfg invariant
  local rc
  run "$1"; rc=$?
  if [ "$rc" -ne 12 ] || ! grep -q "Invariant $2 is violated" "$out/$1.log"; then
    echo "FAIL $1: expected TLC to violate $2 (exit 12), got exit $rc"; status=1
  else
    echo "ok   $1: violates $2 ($(grep -c '^State [0-9]' "$out/$1.log") state trace)"
  fi
}

expect_clean() { # cfg
  local rc
  run "$1"; rc=$?
  if [ "$rc" -ne 0 ] || ! grep -q "No error has been found" "$out/$1.log"; then
    echo "FAIL $1: expected a clean pass, got exit $rc"; status=1
  else
    echo "ok   $1: $(grep 'distinct states found' "$out/$1.log")"
  fi
}

# unpatched.cfg lists every invariant; TLC stops at the first one it breaks.
run unpatched; rc=$?
if [ "$rc" -ne 12 ]; then echo "FAIL unpatched: no violation (exit $rc)"; status=1
else echo "ok   unpatched: $(grep 'Invariant .* is violated' "$out/unpatched.log")"; fi
expect_violation unpatched-fanout FanoutCap                   # BUG-01
expect_violation unpatched-split-brain NoLiveWorkerUnclaimed  # BUG-19a
expect_violation unpatched-registry NoSplitSettlement         # BUG-06
expect_clean patched
expect_clean patched-cap2
echo "logs: $out"
exit "$status"
