---
status: active
summary: checks harness wiring, hooks, tracker state, template drift, and required infrastructure
---

# Harness self-check (scripts/harness-selfcheck.sh)

## What this checks

The harness self-check answers one question: is every component this workspace claims to have actually reachable by the host? This prevents silent failures where files exist on disk but are not wired to the host discovery paths. One layer, `Twins:`, goes further and checks entry-file content, not just reachability — see below.

The check measures five harness layers; required infrastructure can report an informational state, while blocking gaps affect the exit code.

### Skills reachability
Verifies each skill directory under `skills/` is reachable at the workspace discovery path (`<workspace>/.claude/skills/<name>`) and contains the entry file the host expects (`SKILL.md`). A skill on disk but unwired or missing its entry file fails the check.

### Hooks wiring
Verifies each hook command referenced in the workspace settings file:
- The script exists and is executable
- It is referenced (wired) in the settings file

Also detects hook scripts under `scripts/hooks/` that exist but are not wired to any event, since an unwired guard is the failure this whole check exists for.

The SessionStart `tracker-check.sh` banner accepts an install-owned exception map in
`config/instance-runtime.json`. Add the top-level `intentionally_unwired_hooks`
object there. Keys may include or omit the `.sh` suffix, and values explain the decision:

```json
"intentionally_unwired_hooks": {
  "compact-rehydration-hook.sh": "the seat does not use compact rehydration"
}
```

The banner prints one `unwired by choice:` label followed by a `<hook>: <reason>` pair for each entry without
changing the verdict, while an unwired hook absent from the map remains `NOT WIRED`
and keeps the warning. This exception map affects the boot banner; the full
`harness-selfcheck.sh` hook inventory continues to report every unwired shell hook
so that the inventory remains an explicit wiring measurement.

### Tracker resolution
Confirms the tracker (`bd where`) resolves from the workspace root to the ops repository, and that `BEADS_DIR` (if set) points to the correct location. Reuses the logic from `scripts/hooks/tracker-check.sh`.

### Tracker Dolt remote (#438)
After `Tracker:` resolves, a second check always runs `bd dolt remote list` (a `sync.remote` key in `.beads/config.yaml` registers no Dolt remote, so config alone is never a pass) and probes a git remote with a bounded `git ls-remote <remote> 'refs/dolt/*'` (a `git+` prefix is stripped first). It never pushes and never sets a remote. Blocking lines: `no Dolt remote configured` (fix: `bd dolt push --yes`; when the config names a URL the line says `config names <url>, bd lists no remote`), `Dolt remote unreachable`, `Dolt remote has no refs/dolt/data` (never pushed), and `Dolt remote could not check` when `bd` or `.beads` cannot be read. A remote that is not a git remote (DoltHub https, `file://`, `aws://`, `gs://`, or a bare path) cannot be probed with `git ls-remote`, so it prints `INFO: Tracker: Dolt remote could not check (non-git Dolt remote: <scheme>)` and blocks nothing. A passing line says the remote has `refs/dolt/data` and that it was not compared with the local head; whether the remote is behind the local head is not measured.

### Seat lookup from Orca's live store (#336 item 4)
For a `folder:` workspace id the seat check reads the folder workspace registry from Orca's live store: the `payload` of the `folderWorkspaces` row in `profile_state_documents` inside `profile-state.db` (SQLite, opened read-only through a `mode=ro` URI; `scripts/test-seat-check.sh` covers this payload path). Orca stopped writing `orca-data.json` on 2026-10-12, so that file is read only when the database is absent or unreadable. `ORCA_STATE_DB_PATH` overrides the database path (default: beside `ORCA_DATA_PATH`). When neither store can be read the line reads `Seat: could not check (<cause>)`. That line halts a boot by design, like the other halting outcomes (`undecided`, `MISSEATED`, `AMBIGUOUS`): a seat that cannot be measured is as risky as a wrong one. The `Seat:` lines that do not halt are the success line (`sole workspace for the recorded path`) and `Seat: INFO: NOTICE`, which is printed after it when the workspace id changed but the path still matches the recorded seat. An id that is not in the registry reads `undecided (could not resolve ...)`, and two live workspaces on the recorded path read `AMBIGUOUS` and name both.

### Twins: entry-file agreement
`CLAUDE.md` and `AGENTS.md` are twins: a master hosted by Claude reads one, a master hosted by Codex reads the other, and they must carry the same card. The `Twins:` check, in `twins_probe()`, confirms three pairs stay byte-identical — the canonical pair under `workspace-card/`, the deployed `AGENTS.md` at the workspace root against its canonical copy, and this repository's own `CLAUDE.md`/`AGENTS.md` at its root. A diverged pair means a codex-hosted master boots with a different session card than a claude-hosted one, silently.

### Required infrastructure: ctx, code-review-graph (#317 stage 1)
Four tools are required infra for this workspace. Orca and beads already have pass/fail checks in this script, left unchanged: the `Orca:` line near its top exits 1 when the binary is absent from `PATH`, and `Tracker:` is the check documented above. `ctx` and `code-review-graph` each get one `Infra:` line here. A required-infra gap is blocking because a boot card that stops on non-zero must not read an unmeasurable check as a pass. A measured ctx version behind the latest version recorded by `ctx` is informational; the read-only `ctx upgrade status --format json` probe never performs an upgrade.

For each tool, the check stops at the first gap it finds (one reason per line):

1. **Runs.** For `ctx`, the CLI is on `PATH` and a cheap, bounded (10s via `timeout`/`gtimeout`, or a plain-bash watchdog on a host with neither, such as stock macOS), network-free read command succeeds (`ctx status --format json`). For `code-review-graph` (#317), the probe reads the launcher `command` and the pinned package spec (`args[0]`) for the `code-review-graph` entry from the configured worker servers file (`templates/mcp-servers.json`, the file worker sessions launch from, read through the `MCP_SERVERS_CONFIG` environment variable) and runs `<command> <spec> --version` — never a bare `code-review-graph` binary, since no worker session calls one directly. A master session instead merges this same entry into its own `.mcp.json`; this probe checks only that it is registered under that name (gap 2 below), not that its command or pin matches.
   A missing or unreadable servers file, or an entry with no `command`/`args`, is named by that reading, not folded into the launcher-absent case below.
   A shim error or non-zero exit from the version command reports its first line verbatim, or a fixed fallback reason when that line is empty; a launcher absent from `PATH` reports `launcher '<command>' absent from PATH`.
2. **Reachable from this host session.** Claude: a user-scope server (the top-level `mcpServers` in the file `CLAUDE_CONFIG_DIR` points an Orca profile's Claude CLI at) is always reachable. A project-scope server listed in `.mcp.json` additionally needs `enableAllProjectMcpServers` or `enabledMcpjsonServers` set in some settings file the session reads, and is rejected if **any** settings file (user `settings.json`, project `.claude/settings.json`, or project-local `.claude/settings.local.json`) lists it in `disabledMcpjsonServers` — a disabled entry wins regardless of which file sets it. Codex: an uncommented `[mcp_servers.<tool>]` table header in its `config.toml`. This never calls `claude mcp list`, which health-checks every server and is slow.

   **#328 follow-up (owner direction):** which side's registration counts is judged for the host actually
   running this check, not either host.
   This seat's own host resolves the same way `scripts/dispatch` resolves its master host runtime: an
   environment override, then a value recorded in `config/instance-runtime.json`, else unconfigured.
   A Claude-hosted seat with only a Codex registration (or the reverse) is still a gap: the line names which
   host it measured and which host actually has the registration — the exact false pass a 2026-11-17 seat
   postmortem measured, where the only registration was Codex's on a Claude-hosted master.
   An unconfigured host never reads as passing either, even when one side's registration is in fact
   reachable; the line instead names that the host is unmeasurable.
3. **Fresh and covering.**
   - `ctx`: every provider Orca's own agent-session index (`orca search --index-status --json`) reports sessions for among `claude` and `codex` must also appear in ctx's own indexed-providers list (`ctx status --format json`, `.daemon.jobs.*.progress.providers`). A missing provider is named, with the reason `ctx sources` prints for it when it prints one. An unreadable `ctx status` or `orca search --index-status` reports `undecided` rather than a vacuous pass.
   - `code-review-graph`: the operations repository and every product repository in the instance runtime configuration (the `product_repositories` array, or legacy `product_repo` string) must be registered and have a graph no older than the configured stale-day threshold (default 7). Read directly from the machine-wide registry and each expected repo's `.code-review-graph/graph.db` mtime, not through the CLI, which needs a per-repo cwd and is the exact tool a `Runs:` gap means may not run at all. A missing expected registration is named under "missing registration"; a missing path for an expected repository is named under "missing path". Invalid foreign entries are reported as `INFO` and ignored for the workspace grade, so another workspace cannot create a boot warning for this installation. A graph whose `nodes.file_path` holds an `.orca/` path (an indexed worker worktree) is named under "graph indexes .orca/ worker worktrees"; a graph database that cannot be read prints `INFO: ... could not check .orca/ paths`.

A passing line reads `Infra: <tool> OK ...`; a blocking gap reads `BLOCK: Infra: <tool> WARN <reason>`; a measured non-blocking condition reads `INFO:`.

### ctx upgrade state (#328, from the #317 seat postmortem)

A separate `Infra: ctx-upgrade` line, independent of the `ctx` line above: an install can run and be
correctly registered while stuck behind on an old release whose known failure modes are already closed
upstream — the actual root cause of the seat postmortem that opened #317, a `ctx upgrade status` stuck in
`State error` from a past DNS failure, with a newer release already available.

This reads only `ctx upgrade status --format json`, bounded by the same `INFRA_TIMEOUT_SECONDS` watchdog
as every other probe here — never `ctx upgrade check`, which hits the network and, on a host whose
`auto_upgrade.mode` is `apply`, can itself apply an upgrade; a bounded, read-only self-check must not have
that side effect. It warns when the status reports `error`, or when `current_version` is numerically
behind `state.latest_version` (compared as dotted integers, not strings). `latest_version` is whatever
release ctx's own background checker last recorded, so this can lag a release that shipped after that
last check; it is still the only network-free signal this probe has. A timeout or unparseable output is a
`WARN` naming that, never a vacuous `OK`.

#### Stage 2: default-on wiring (#317)

This check measures and grades the wiring; the wiring itself now ships by default. Onboarding Step 7's
"Required-infra MCP wiring" subsection merges the `code-review-graph` entry from `templates/mcp-servers.json`
into the workspace-root `.mcp.json`, names it in `enabledMcpjsonServers`, and registers every `{{REPO_LIST}}`
member into the multi-repo registry — the three things gap 2 and gap 3 above actually read. `dispatch.md`
covers the matching worker-side wiring (`--mcp-config` for Claude, an inline `-c mcp_servers.<name>={...}`
override for Codex). Triage a `WARN` on this line by its printed reason: gap 1 ("Runs") probes the pinned
launcher itself, so it only names a genuine launcher gap — the pin's package spec missing or the
`uvx`-style command absent from `PATH` — not the false positive a bare `code-review-graph` binary check
would raise on a correctly wired install that never installed that binary globally. A gap 2 or gap 3 reason after
onboarding has run points at one of the three wiring steps above instead.

## Running the check

```bash
bash scripts/harness-selfcheck.sh
```

## Exit codes

| Code | Meaning | Action |
|------|---------|--------|
| 0 | All components reachable; check names what was covered (counts) | All clear |
| 1 | Gap detected: skill unreachable, hook missing, script unwired, tracker misresolved, an entry-file pair diverged/undeployed, or a blocking (`BLOCK:`) warning on its own | Fix the gap; see details in output |
| 2 | Could not measure (an unreadable settings file, or the script could not cd to the workspace root); it wins over everything | Investigate blocker; rerun after fixing |
| 3 | A seat failure (misseated, undecided, ambiguous, or could not check); it wins over exit 1 and over blocking warnings | Halt the boot and report to the owner; see the boot card |

A passing line names the scope ("Skills: 3 reachable", "Hooks: 5 wired", "Tracker: resolves to..."). Exit 2 never prints a passing line. An `INFO:` line records a measured non-blocking condition and keeps the existing exit code. A `BLOCK:` line increments the blocking-warning count; the final exit is 1 when nothing else failed. A seat failure exits 3 even when a `BLOCK:` line is also present, and could-not-measure exits 2 before either.

## Important: reachability is not correctness

Skills, hooks, and the tracker are checked for **reachability only**. A reachable hook can still be wrong (bad path, wrong permissions, logic error). Proving a hook works requires feeding it a case it must reject. `Card:` and `Twins:` are the exception: they additionally validate entry-file content with a byte-for-byte comparison (`cmp -s`), because a reachable-but-stale or reachable-but-diverged card is exactly the silent failure those two checks exist to catch.

For self-test discipline and examples, see [Master Operations](../MASTER-OPERATIONS.md) section 8 (charted failure modes) and the existing hooks under `scripts/hooks/`.

## Template currency: retirements and unknown files

The `Template:` line's currency check (`scripts/template-check`, invoked at the
bottom of this script) compares the install against `MANIFEST.json`'s
required-files list. Two kinds of difference from that list do not count as
drift:

- **Files the install added.** `unknown_present` is still reported (count and
  list) but never fails the check. Installs accumulate contracts, lineage, and
  runbooks by design; the template only cares whether a required file is
  missing, not whether the install wrote extra ones.
- **Files the install retired on purpose.** List them in
  `config/template-retirements.json` (install-owned, gitignored, path
  overridable with `--retirements`): a JSON array of
  `{"path": "<manifest path>", "since": "<YYYY-MM-DD>", "why": "<one
  sentence>"}`. A listed path that is in the manifest is reported under
  `retired` instead of `absent_required`. A listed path that is not in the
  manifest is reported under `retirements_unknown` and does not fail either —
  it just means the retirement note is stale or premature. A malformed
  retirements file (bad JSON, wrong shape) is reported as
  `retirements_status: malformed` and does fail the check, the same as a
  genuinely missing required path.

The passing line reads `Template: <ver> (matches template <tver>)`, or
`Template: <ver> (matches template <tver>, M retired)` when `M` retirements
apply. The failing line reads `Template: <ver> (manifest=<status>, absent=N,
retired=M, unknown=K) — run Upgrade mode`, or `Template: <ver> (manifest=ok,
retirements=malformed) — run Upgrade mode` for a broken retirements file.

## Common gaps

### Skill discovered but SKILL.md missing
**Problem:** Skill directory exists but lacks `SKILL.md` entry file.
**Fix:** Add `SKILL.md` to the skill directory. See an existing skill (e.g., `skills/anti-slop/SKILL.md`) for format.

### Hook wired but script missing
**Problem:** Settings references a script path that does not exist.
**Fix:** Create the script at the referenced path, or update the settings to point to an existing script.

### Script present but not wired
**Problem:** Script exists in `scripts/hooks/` but no event in settings references it.
**Fix:** Either wire the script to an event in settings, or delete the script if it is not needed.

### Tracker does not resolve
**Problem:** `bd where` does not show `{{OPS_REPO}}/.beads`.
**Fix:** Check `BEADS_DIR` environment variable and `.beads/config` file. Run the tracker check hook (`scripts/hooks/tracker-check.sh`) for diagnosis.

## Self-test: three cases

This check was tested with:

1. **Pass with counts (exit 0):** All components reachable. Output names the scope.
2. **Detect unreachable skill (exit 1):** Skill directory on disk but missing entry file is detected as unreachable.
3. **Undecided on settings failure (exit 2):** When settings file is unreadable, exit 2 without printing a passing line.

`scripts/test-harness-selfcheck-infra.sh` covers the `Infra:` lines separately: all present/registered/covering/fresh (no `WARN`); ctx missing a provider Orca reports sessions for; a graph older than the staleness threshold; a workspace repository missing from the registry; a stale foreign registry entry ignored; a launcher absent from `PATH` (isolated from any real install elsewhere on the test host's own `PATH`); the plain-bash timeout fallback runs a quick command without blocking for the bound and still kills a slow one within it; a project-scope server disabled via `disabledMcpjsonServers` naming the settings file that disabled it; a commented-out Codex table header is not a registration; a Claude-hosted seat does not accept a Codex-only registration and the symmetric Codex-hosted case does not accept a Claude-only one; a Codex-hosted seat with its own registration is OK; and an unmeasurable host warns naming itself rather than guessing a pass from whichever side happens to be reachable.
The probe runs the launcher command named in the configured servers file; a launcher under a name the default fixture never uses proves it.
A missing servers file or one with no `code-review-graph` entry each get their own case, naming the file read.
`Infra: ctx-upgrade` is covered separately: a reported `State error`, a version numerically behind the
latest one `ctx upgrade check` last recorded, a timeout, unparseable output, and ctx absent from `PATH`.

The check does not modify the operations repository or the installation's own files. It can still write outside them. Its state root resolves from `MOGUI_STATE_DIR`, then `STATE_DIR`, then `~/.mogui`. The Orca release-state JSON (`orca-release-state.json`), lock (`orca-release-state.json.lock`), report (`orca-release-report.md`), and version record (`orca-version.txt`) all use that root. `ORCA_RELEASE_STATE` and `ORCA_RELEASE_REPORT` override the corresponding release files. Tests export scratch home, state, and report paths; the [release-state runbook](orca-release-state-machine.md#test-isolation) documents the CI guard.

The `uv` cache can also change when the code-review-graph probe runs through `uvx`. The memory curator's missing-heading I4 finding and an oversized `MEMORY.md` index are blocking warnings because the host would inject incomplete or unbounded memory; an oversized SessionStart output is informational because the host will cut it, and the message recommends a compact `.beads/PRIME.md`; other curator invariant findings remain informational for owner review.

Scope boundary for #349 and the sleeping-tab part of #336: this operations checkout has no instruction-path or sleeping-tab probe to change. The root `AGENTS.md` deployment failure named by #336 is covered by the existing `Twins:` check and its seat-check regression rows.

The check does not write these configuration files (`.mcp.json`, the Claude/Codex config files, and the
registry are all read, never written). It is not otherwise side-effect-free: `code-review-graph`'s
`Runs:` probe (gap 1 above) launches the pinned command with `--version`, and on a host with a cold `uv`
cache that first run downloads the package and populates that cache — a real filesystem write and real
network time, not merely a read. A `WARN` from that probe names a cold cache as the likely cause of a
timeout rather than leaving it as a bare "timed out" (#328).
