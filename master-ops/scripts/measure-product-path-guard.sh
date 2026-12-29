#!/bin/bash
# Report the guard's own verdict counts from the hook fire log, and the share it refused.
# The guard records one line per call (scripts/hooks/product-path-guard.sh); this reads them and nothing else.
set -u

LOG=${MOGUI_HOOK_FIRE_LOG:-$HOME/.mogui/hook-fire-log.jsonl}
python3 - "$LOG" <<'PY'
import json
import sys

path = sys.argv[1]
calls = 0
refused = 0
by_kind = {}
try:
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                continue
            if record.get("hook") != "product-path-guard":
                continue
            calls += 1
            kind = record.get("session_kind") or "unknown"
            by_kind.setdefault(kind, {"calls": 0, "refused": 0})
            by_kind[kind]["calls"] += 1
            if record.get("verdict") == "block":
                refused += 1
                by_kind[kind]["refused"] += 1
except OSError:
    pass

rate = f"{refused / calls * 100:.2f}% ({refused}/{calls})" if calls else "N/A (0/0; no guard calls)"
print(f"guard_calls={calls}")
print(f"guard_refusals={refused}")
print(f"refusal_rate={rate}")
for kind in sorted(by_kind):
    print(f"  {kind}: calls={by_kind[kind]['calls']} refused={by_kind[kind]['refused']}")
PY
