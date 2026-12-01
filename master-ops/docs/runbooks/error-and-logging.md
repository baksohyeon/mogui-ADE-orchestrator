---
status: active
summary: defines the hook-fire and event log split, the event schema, and fail-open logging
---

# Error and logging boundaries

The hook-fire log and event log remain separate. Existing hooks keep writing
`~/.mogui/hook-fire-log.jsonl` with its stable fields (`ts`, `hook`, `event`,
`cwd`, `runtime_hint`, `session_kind`) so `scripts/hook-coverage-report` remains
compatible. New decision emitters write `~/.mogui/event-log.jsonl` instead.

## Standard event schema

Each event is one JSON line with fixed, value-free metadata: `ts`, `level`,
`event`, `component`, `session_kind`, `runtime_hint`, `outcome`, `evidence`,
`reason`, `command_class`, `target_scope`, and `tool_kind`. `event` is a logical event name, not a hook lifecycle label. Raw
commands, absolute paths, credentials, and other values are forbidden; emit
command names and target classifications only.

## Bash hook emitter

`mg_emit` is fail-open: directory creation and append failures must never change
the guard decision.

```bash
mg_emit() {
  local level="$1" event="$2" outcome="$3" reason="$4"
  local command_class="${5:-}" target_scope="${6:-}"
  # Serialize all fields with json.dumps; append failure is always || true.
  python3 ... "$level" "$event" "$outcome" "$reason" "$command_class" "$target_scope" \
    >> "$HOME/.mogui/event-log.jsonl" 2>/dev/null || true
}
```

The product-path guard uses the logical event name `product_path_guard` and
records only classes such as `guarded_target`, `read_only_command`, and
`unresolved_target`.

## Operational error contract

The runtime uses five severity levels, `fatal`, `error`, `warn`, `notice`,
and `info`, with `debug` available for probe data. RFC 5424 section 6.2.1 maps them as `fatal`
to Critical (2), `error` to Error (3), `warn` to Warning (4), `notice` to Notice (5), `info` as
an abbreviation for Informational (6), and `debug` to Debug (7). Severity describes importance.
It does not choose the process exit code.

The process contract has three outcomes:

| Exit | Meaning | Caller action |
|---:|---|---|
| 0 | measured and clean | proceed |
| 1 | measured and a finding was detected | reject or repair |
| 2 | measurement was unavailable or undecidable | fail closed and escalate |

Unexpected exceptions resolve to 2. A pipeline must not hide the exit code of the gate process.
An observation append may fail open, while a decision that cannot be measured fails closed.

The two logs stay separate. The fire log answers whether a hook fired. The event log answers
what decision was made, from which evidence, and with which outcome. A fire-log event keeps
`ts`, `hook`, `event`, `cwd`, `runtime_hint`, and `session_kind`. A decision event keeps the
fixed schema described above.

## Emitter and probe invariants

Every emitter is fail open. Directory creation and append failures return control to the
original guard decision. Every gate prints a human summary derived from its structured event;
the human line is not the source record. Callers pass `evidence` explicitly and use one of
`configured`, `intended`, `observed`, or `unknown`; `mogui_log.emit()` defaults an omitted value
to `observed`, so omission is not an honest runtime confirmation. Runtime confirmation is
required before using `observed`.

The fixed event line always writes the scrubbed `msg` field, including when the caller leaves it
empty. This field is part of the emitted record and is not an authorization to add arbitrary
unscrubbed values.

Every probe validates output as well as exit status. A command that exits 0 but prints no fact
is `undetermined` and returns 2. Prefer a documented subcommand that must exist, such as
`status --json`, to an assumed version flag. This prevents a usage banner or GUI launch from
being read as a passing measurement.

When adding a gate, verify the following invariants: outcomes are limited to 0, 1, and 2;
unexpected exceptions return 2; event outcome and exit code agree; evidence is honest; append
is fail open; decision is fail closed; secrets are represented by class only; and the human
summary is derived from the event record.
