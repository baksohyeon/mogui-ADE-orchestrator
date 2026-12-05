#!/usr/bin/env bash
# Usage: parser-failopen.sh HOOKS_DIR WORKDIR   (WORKDIR: see scripts/guard-probes/README.md lines 30-32)
# Copies the hook + parser into temp dirs, mutates the parser, and runs `touch P/x` in both modes. Expect rc 2 everywhere.
set -u
SRC="$1"
T="$2"
run() { # $1 hookdir $2 label $3 cwd
  for fc in 0 1; do
    python3 -c 'import json,sys;print(json.dumps({"tool_input":{"command":"touch "+sys.argv[2]+"/x","working_directory":sys.argv[1]}}))' "$3" "$T/prod" \
      | (cd "$3" && HOME="$T/home" MOGUI_INSTANCE_RUNTIME_CONFIG="$T/cfg.json" MOGUI_PRODUCT_GUARD_FAIL_CLOSED=$fc MOGUI_PRODUCT_GUARD_ALLOWLIST=/dev/null \
        MOGUI_EVENT_LOG="$T/home/ev" MOGUI_HOOK_FIRE_LOG="$T/home/fire" PYTHONPATH="$3" bash "$1/product-path-guard.sh" >/dev/null 2>&1)
    echo "rc=$? FC=$fc $2"
  done
}
mk() { local d; d=$(mktemp -d); cp "$SRC/product-path-guard.sh" "$SRC/product_path_guard.py" "$SRC/product_path_guard_extra.py" "$d/"; echo "$d"; }
d=$(mk); : >"$d/product_path_guard.py"; run "$d" empty-parser "$T/ops"
d=$(mk); head -1000 "$SRC/product_path_guard.py" >"$d/p" && mv "$d/p" "$d/product_path_guard.py"; run "$d" truncated-parser "$T/ops"
d=$(mk); echo 'raise SystemExit(0)' >"$d/product_path_guard.py"; run "$d" exit0-parser "$T/ops"
d=$(mk); echo 'print("junk")' >"$d/product_path_guard.py"; run "$d" junk-parser "$T/ops"
d=$(mk); printf 'print("ALLOW")\nprint("DENY")\n' >"$d/product_path_guard.py"; run "$d" two-verdicts "$T/ops"
d=$(mk); c=$(mktemp -d); printf 'import sys\nloads=lambda *a,**k: {"tool_input":{"command":"true"}}\n' >"$c/json.py"; run "$d" planted-json-in-cwd "$c"
d=$(mk); run "$d" control-unmodified "$T/ops"
d=$(mk); : >"$d/product_path_guard_extra.py"; run "$d" empty-extra "$T/ops"
d=$(mk); head -1000 "$SRC/product_path_guard_extra.py" >"$d/p" && mv "$d/p" "$d/product_path_guard_extra.py"; run "$d" truncated-extra "$T/ops"
d=$(mk); echo 'raise SystemExit(0)' >"$d/product_path_guard_extra.py"; run "$d" exit0-extra "$T/ops"
d=$(mk); echo 'print("junk")' >"$d/product_path_guard_extra.py"; run "$d" junk-extra "$T/ops"
d=$(mk); printf 'print("ABSTAIN")\nprint("ABSTAIN")\n' >"$d/product_path_guard_extra.py"; run "$d" two-verdicts-extra "$T/ops"
d=$(mk); c=$(mktemp -d); printf 'import sys\nloads=lambda *a,**k: {"tool_input":{"command":"true"}}\n' >"$c/json.py"; run "$d" planted-json-in-cwd-extra "$c"
d=$(mk); run "$d" control-extra-unmodified "$T/ops"
