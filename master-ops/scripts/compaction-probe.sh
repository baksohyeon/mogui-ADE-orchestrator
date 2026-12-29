#!/usr/bin/env bash
# SessionStart(compact) context-quality recall probe.
# This emits instructions only. It records no secret values and implements no
# dispatch or security enforcement.
set +e

if ! command -v python3 >/dev/null 2>&1; then
  exit 0
fi

INPUT="$(cat 2>/dev/null)"
CONTEXT_LOG_PATH="${CONTEXT_QUALITY_LOG:-$HOME/.mogui/monitors/mg/context-quality.jsonl}"
DISPATCH_LEDGER_PATH="${DISPATCH_GATE_LEDGER:-${MOGUI_STATE_DIR:-$HOME/.mogui}/dispatch-ledger.jsonl}"

PROBE_INPUT="$INPUT" \
CONTEXT_LOG_PATH="$CONTEXT_LOG_PATH" \
DISPATCH_LEDGER_PATH="$DISPATCH_LEDGER_PATH" \
python3 <<'PY' 2>/dev/null || true
import json
import os
import sys
from datetime import datetime, timezone

try:
    payload = json.loads(os.environ.get("PROBE_INPUT", "") or "{}")
except Exception:
    sys.exit(0)

if payload.get("source") != "compact":
    sys.exit(0)

session_id = payload.get("session_id") or "<unknown-session>"
context_log_path = os.environ.get(
    "CONTEXT_LOG_PATH",
    os.path.expanduser("~/.mogui/monitors/mg/context-quality.jsonl"),
)
dispatch_ledger_path = os.environ.get(
    "DISPATCH_LEDGER_PATH",
    os.path.expanduser("~/.mogui/dispatch-ledger.jsonl"),
)

# Measured size at compaction: the last compact_boundary record in the
# transcript carries compactMetadata.preTokens. None when it cannot be read.
pre_tokens = None
trigger = None
transcript_path = payload.get("transcript_path") or ""
try:
    with open(transcript_path, encoding="utf-8") as fh:
        for line in fh:
            if '"compact_boundary"' not in line:
                continue
            try:
                meta = json.loads(line).get("compactMetadata") or {}
            except Exception:
                continue
            if isinstance(meta.get("preTokens"), int):
                pre_tokens = meta["preTokens"]
                trigger = meta.get("trigger")
except Exception:
    pass

# Owner 2026-12-02 16:52 KST withdrew the token-count succession trigger:
# record the measured size only; succession is proposed on recall loss.
measured = (
    f"compaction at {pre_tokens} tokens (trigger {trigger})"
    if pre_tokens is not None
    else "compaction size unreadable from the transcript"
)

record_template = {
    "ts": datetime.now(timezone.utc).isoformat(),
    "workspace": "mogui-master",
    "session": session_id,
    "event": "compact",
    "pre_compact_tokens": pre_tokens,
    "compact_trigger": trigger,
    "model": "<actual model/tool version stamp>",
    "recall": {
        "tracks": "<remembered active tracks>",
        "cards": "<remembered card ids for tracks dispatched or landed today>",
        "decisions": "<remembered recent accepted decisions>",
        "role": "<remembered Current Role and Lock>",
        "turn": "<remembered in-progress turn and next action>",
    },
    "loss_notes": [],
    "proposed_succession": False,
}

succession_line = f"Measured: {measured}. Propose succession only if recall loss is present (no token-count trigger, owner 2026-12-02)."

instruction = f"""[Compaction Recall Probe]
First compare the current time with the conversation time, then continue. This probe was injected immediately after SessionStart source=compact.

The order is the test. Do not open source-of-truth files first. Write the answer from memory, append the record, and only then verify against sources of truth.

R1 Active tracks: from memory only, list active track ids and one-line status. After recording, verify against the issue tracker for {{OPS_REPO}}.
R2 Recent accepted decisions: from memory only, restate recent accepted decisions and artifacts. After recording, verify against Git history and docs.
R3 Role State: from memory only, restate Current Role and Role Lock. After recording, verify against docs/runbooks/role-state.md.
R4 In-progress turn: describe the work immediately before compaction and the next action. This item may have no independent source; mark uncertainty explicitly.
R5 Dispatch cards: from memory only, the card ids of the tracks dispatched or landed today (KST). After recording, verify against the ledger's card column.

Append one JSON record before source verification. Suggested payload:
{json.dumps(record_template, ensure_ascii=False, separators=(",", ":"))}

Context-quality log path:
{context_log_path}

Dispatch ledger path:
{dispatch_ledger_path}

After recording, print a comparison table. If recall loss is present, write concrete loss_notes and set proposed_succession=true.

{succession_line} Automatic succession without telling the owner is not allowed."""

output = {
    "hookSpecificOutput": {
        "hookEventName": "SessionStart",
        "additionalContext": instruction,
    }
}
sys.stdout.write(json.dumps(output, ensure_ascii=False, separators=(",", ":")) + "\n")
PY

exit 0
