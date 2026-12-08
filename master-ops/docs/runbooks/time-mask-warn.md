# Time-mask warn hook (`scripts/hooks/time-mask-warn.sh`)

The owner decision on 2026-12-07 is warn-only: a minute-fuzzed
time in newly written text is reported and logged; **it never blocks the write**. This
is the `PreToolUse(Bash|Write|Edit)` hook for docs, bd writes, orca message bodies, and
memory files. The shared pattern module is used by the hook and contains one copy of the
regular expressions.

## What it checks

- **Bash**: the text a command writes through `bd comments add`, `bd close --reason`/`-r`,
  `bd create` (positional title, `--title`, `--description`/`-d`), `bd update` (`--notes`,
  `--append-notes`, `--description`/`-d`), `bd remember`, and `orca orchestration
  send`/`reply` bodies (`--body`, `--text`, and `--body-file` content when the named file
  is readable and under the scan size cap below). Parsing is best-effort: the command
  line is tokenized with `shlex` and split on `; && || | ( ) <newline>` into segments, so
  a `bd`/`orca` call on a line after another command is still its own segment. A leading
  `VAR=value` env prefix and an absolute path to the `bd`/`orca` binary are both
  recognized. A command outside this shape continues without a warning. A command
  the tokenizer can't parse (an unbalanced quote, for example) is split at shell
  separators so independently parseable segments still receive a check; the malformed
  segment is skipped and the hook prints one `time-mask-warn: skipped (ValueError)` notice
  to stderr for that segment.
- **Write**: new content for a file under `memory/` or `docs/`, judged by the path
  relative to the operations repository root (resolved from this hook's own file
  location, not the caller's cwd, so a master-seat session whose cwd is the workspace
  root is checked the same as a worker's). Only a line that is byte-identical to one
  already in the file is exempt: republishing an unchanged file is silent, but quoting a
  masked time with different surrounding text (a blockquote prefix, for example) is a
  different line and still warns, and so does copying the file to a new path.
- **Edit**: only `new_string`, for a file under `memory/` or `docs/` (same root rule as
  Write). `old_string` itself is never read, but text moved or quoted out of it is still
  part of `new_string`, so an edit that moves or quotes an existing masked time still
  warns.

A finding is a masked clock (`13:3x`, `13:Mx`, `13:xx`), an approximate form (`~13:30`,
`about 13:30`, `13시쯤`), or the Korean masked-minute form (`17시 2x분`).

## Pattern reuse

The colon-form pattern and the English/Korean approximate forms come from
`scripts/hooks/time_mask_patterns.py` (`TIME_PATTERNS`). The masked-minute value
(`MASKED_MINUTE_FRAGMENT`) is defined once in that module, and the hook builds the
Korean masked-minute form (`N시 Mx분`) from the same fragment.

## Channel

Claude Code surfaces an exit-0 hook's stderr only through its own debug logging, not to
the operator's live terminal and not to the agent; this hook still writes one line per
finding (capped to the first 5, plus a count of the rest) there, matching the other warn
hooks in `scripts/hooks/`. To reach the agent, a finding exits 0 with one JSON object on
stdout: `{"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": "..."}}`.
No `permissionDecision` or `decision` key is ever set, so the call always proceeds
through the normal permission flow; `additionalContext` is the only field used. A clean
call prints nothing on stdout. Every call, warned or not, logs one event line to the
shared hook fire log (`MOGUI_HOOK_FIRE_LOG`, defaulting to the user's hook-fire log),
using the same keys as `bash-bare-cd-warn.sh`. Any error fails open (exit 0, nothing on
stdout); the one exception is a one-line diagnostic to stderr, not silence.

## Wiring

This hook is for installers, so it is wired the way the other `PreToolUse` warn hooks in
`scripts/hooks/` are: through the `PreToolUse` fragment in
`onboarding/08-settings-and-skills.md`, which onboarding merges into a fresh install's
host settings alongside `bash-bare-cd-warn.sh`, `bash-poll-warn.sh`, and
`bash-output-trim-warn.sh`:

```json
{"matcher": "Bash|Write|Edit", "hooks": [{"type": "command", "command": "bash \"<ops-repo>/scripts/hooks/time-mask-warn.sh\""}]}
```

`scripts/test-hook-paths.sh` checks that every shipped `scripts/hooks/*.sh` file is
referenced by the onboarding fragment or named in an explicit exclusion. This hook is
referenced by the fragment, so a fresh install receives it with the other default-on
warn hooks. The template's own host settings stay untouched by this change.

`MOGUI_PYTHON` overrides the interpreter (default `python3`); if it names an interpreter
that isn't on `PATH`, the wrapper falls back to `python3`, and if neither runs it still
exits 0 without scanning that call while reporting the skipped check to stderr.

A Bash command, an `orca orchestration send`/`reply` `--body-file`, Write `content`, or Edit
`new_string` longer than `MAX_SCAN_CHARS` (200,000 characters, `scripts/hooks/time_mask_warn.py`)
is not scanned: it fails open with no finding, to bound tokenizing and read cost for one hook call.
Printed findings are capped to the first 5 plus a count of the rest, for the same
reason.

## Measured latency

Median of 20 runs of `scripts/hooks/time-mask-warn.sh` on a typical Bash payload
(`bd update bd-123 --claim --notes "working on the dispatch review now"`), timing the
full wrapper invocation with `time.perf_counter()` around it, measured on this worktree
2026-12-07: **115ms** (min 111ms, max 128ms), almost entirely Python interpreter
startup. This is environment-dependent: a faster-starting interpreter (for example one
managed by `mise` or `pyenv`) can bring it under 50ms.

## Check

`bash scripts/test-time-mask-warn.sh` runs one row per surface with a masked time
(warns, exit 0, no block decision) and its exact-minute counterpart (silent), a
brand-new `memory/` file, a file that already held the masked time (silent), an Edit
whose `old_string` holds the masked time but `new_string` doesn't (silent), a
Korean-hour row, a path outside `memory/`/`docs/` (silent), a malformed payload (exit 0,
silent), the same `memory/`/`docs/` Edit under both an ops-root and a master-workspace-
root session cwd, a non-string cwd, a broken pattern module, a bad `MOGUI_PYTHON`, the
newer `bd` forms (positional title, `-d`, `-r`, a later line, an env prefix, an absolute
path), an oversized command that is skipped, a large under-cap command timed to finish
quickly, a findings-count cap, a fire-log line actually written, and a mutant per surface
that disables only that surface, with a control row on a different surface that still
warns so a broken mutant can't pass vacuously. A further mutant forces a block decision
into the hook's own output and one disables its logging, each shown to make the
corresponding row fail.
