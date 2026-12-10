---
status: active
summary: records the measured host runtime and harness inventory
---

# Host harness inventory (measured 2026-08-03)

What is actually wired on this machine, so nobody re-invents an existing layer.
Re-measure on host changes; this is a snapshot, not a spec.

| Layer | Where | Does |
|---|---|---|
| gsd v1.9.1 | `~/.claude/hooks/` (global) | context/token monitor: reads statusline bridge `/tmp/claude-ctx-{session}.json`, injects WARNING at 35% remaining / CRITICAL at 25% on PostToolUse/Stop/SubagentStop/PreCompact; plus prompt/read/workflow guards, commit validation |
| ponytail 4.8.4 | plugin hook (SessionStart) | restraint persona ("PONYTAIL MODE ACTIVE" banner) |
| superpowers 6.x | plugin hook (SessionStart) | skill-first mandate block |
| ecc | `~/.claude/ecc` (installed 2026-04-16) | produced the `~/.claude/rules/` ruleset |
| gstack | SessionStart + `~/.gstack/analytics/` | skill usage/duration/outcome telemetry |
| orca agent-hooks | all events, delegated `claude-hook.sh` | host-Orca integration |
| this instance (2026-08-03) | workspace `.claude/settings.json` → ops `scripts/hooks/` | role-state inject (every turn), orchestration inbox warn (UserPromptSubmit mailbox count + up to 3 truncated subjects, fail-open), product-path hard block for inline edits and Bash git write commands (logged override), bash trim-warn, tracker check + protections briefing, PreCompact memory reinject; dispatch gate + ledger + `scripts/workstream-render.sh` + `skills/dispatch-board`; Orca surface fingerprint check (`scripts/orca-surface-check.sh`) at boot detects appVersion/schema drift |
| Worker host diversity guard | ops `scripts/dispatch` + `~/.mogui/dispatch-ledger.jsonl` | advisory runtime collision warning, installed alternative runtime listing, and same-host audit records |
| Harness self-check (`scripts/harness-selfcheck.sh`) | harness reachability and state verification | checks Orca availability, skills, hooks, tracker, template currency, seat state, entry-file/card twins, and (since #317 stage 1) required infra (`ctx`, `code-review-graph`) as warning-only `Infra:` lines; exit 0 when all pass/fail checks pass, 1 when one of them detects drift or a gap, 2 when settings are unreadable; the `Infra:` lines never change the exit code; prevents silent wiring failures; records the installed `orca --version` to `~/.mogui/orca-version.txt` as a drift signal (see `docs/runbooks/orca-json.md`), the one file it writes |

Testability seam: `MOGUI_STATE_DIR`, an environment override, moves five state
files off `~/.mogui` (the dispatch ledger, the delivered-contract copies, the
gate's tickets, its known-roots file, and the event log). It does not move the
scripts root (code stays where it is), any runtime's trust state, or `$HOME`
itself; moving `$HOME` would move trust state with it, and a real-worker smoke
run would then fail on a trust dialog that production never shows. Unset or
empty, every one of those five defaults is exactly what it is today; set, it
must be an absolute path to an existing directory, checked before any state
operation, or the caller is refused with one line on stderr naming the
variable and the value. `mogui_log.py`'s `emit()` is the fail-open exception:
it writes that same stderr line and returns a fallback event dict instead of
refusing.
No script creates the directory. Production never sets this variable.

The master's bounded loop over `loop-ok` tracker items
(`scripts/loop-check`) reads a per-run progress file and the owner's stop
file (`STOP` beside it, or `--stop-file`), and nothing else: no tracker, no
`orca`, no `git`; `scripts/test-loop-check.sh` stubs all three to verify this.
State lives in one markdown file per run,
`docs/loop/<YYYY-MM-DD>-<name>.md` in ops. See the
[loop runbook](loop.md).

Division of labor: gsd owns context-total measurement; the instance layer owns
charter enforcement and dispatch provenance; gstack owns skill telemetry. No overlap
measured — check before adding anything to any of these lanes.

- 2026-08-03 measurement: `claude -p` from this worktree loads user-level `blame-agent` but not repository `skills/` entries, so same-name collision precedence is unresolved on that surface.
- Name policy for this harness: keep `blame-agent` as the default name. If a future collision measurement shows a concrete failure mode, a rename can only be proposed with that measurement and must wait for explicit owner approval before any file rename.
