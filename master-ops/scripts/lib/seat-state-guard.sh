#!/bin/bash
# Guard for release metadata written under a job's scratch home.
#   seat-state-guard.sh check <scratch-home> [label]
#
# Each shell-test job runs every test with HOME set to a scratch directory and MOGUI_STATE_DIR set to a directory beside
# it, never to <scratch-home>/.mogui. A test that honors MOGUI_STATE_DIR never touches <scratch-home>/.mogui; a test
# that ignores it writes orca-release-state.json or orca-version.txt under <scratch-home>/.mogui. The verdict reads only
# files the job's own processes can write: it never reads or checksums the real ~/.mogui, which every process on the
# machine shares.
#
# On a hit the file is named, <label> names the test that ran just before the check (or says it is unmeasured), the
# file is removed so the next check attributes only its own writes, and the exit code is 1.
set -eu

WATCHED_FILES=(orca-release-state.json orca-version.txt)

case "${1:-}" in
  check)
    scratch_home="${2:?usage: seat-state-guard.sh check <scratch-home> [label]}"
    label="${3:-unmeasured: the checks did not run between tests}"
    rc=0
    for name in "${WATCHED_FILES[@]}"; do
      path="$scratch_home/.mogui/$name"
      if [ -e "$path" ]; then
        echo "FAIL: a test wrote ~/.mogui/$name under the job's scratch HOME instead of honoring MOGUI_STATE_DIR (written by: $label)" >&2
        rm -f "$path"
        rc=1
      fi
    done
    [ "$rc" -eq 0 ] && echo "ok: no test wrote the release state under the scratch HOME"
    exit "$rc"
    ;;
  *)
    echo "usage: seat-state-guard.sh check <scratch-home> [label]" >&2
    exit 2
    ;;
esac
