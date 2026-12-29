# Upgrade — Bring A Founded Ops Repository Forward

Load rule: read this file only when the router's mode question answered **Upgrade**, or when the Founding guard routed here because an ops repository or lineage file already exists. Router: [`../ONBOARDING.md`](../ONBOARDING.md). This mode uses no other step file.

**Position and action:** the workspace already has an ops repository. Compare it to the current template manifest, show the owner exactly what would change, and apply only after explicit confirmation. Do not re-found. Do not touch instance-owned records.

**Standing block: do not spawn.** No new master terminal, no `master-succeed spawn`, no founding kickoff. If a check fails badly enough that a new master seems needed, that is a succession decision for the owner and the living master — not an upgrade outcome.

## Owner script (kind ELI5, adapt to the owner's language)

Where we are: this workspace was already set up, and the book the Master reads from may be behind the current template. What we do next: measure what is missing or unknown against the template's file list, show every path that would be written and why, then wait for a clear yes before writing anything. Paths the workspace owns for itself stay untouched by name: lineage, role state, operating cards, operations source of truth, closed decisions, succession card, boot comparison, self-check and compaction scripts, the session card's local extension, tracker data, local config, contracts. Provide the workspace root and ops repository path when those facts are not already available.

The two merge-ready configuration files are the only seed exceptions inside the local `config/` area. `template-apply` includes `config/merge-ready-stop-paths.txt` and `config/merge-ready-bots.txt` in the apply plan when they are absent, creates each missing file after confirmation, and preserves each existing file as instance-owned. Review their contents after the first copy because later upgrades do not overwrite them.

## Checklist

0. **Bootstrap the facts first**: ask the owner for the workspace root and ops repository path (or the operating card). Do not scan the disk for candidate workspaces. Do not substitute this orchestrator clone's paths. The ops-side `{{WORKSPACE_NAME}}`, `{{WORKSPACE_ROOT}}`, `{{OPS_REPO}}`, `{{MONITOR_NS}}`, `{{MODEL_ID}}`, and `{{REPO_LIST}}` values below mean values measured from that ops repository. `{{RUNTIME_ROOT}}` and `{{TEMPLATE_VERSION}}` come from the template clone.

1. **Locate the template**: the live ADE clone that carries the current skeleton (the one this router was loaded from is the default). Record its path as the template root. An install too old to contain `scripts/template-check` is still checkable by running the script from the template side:

```console
"{{RUNTIME_ROOT}}/master-ops/scripts/template-check" --ops "{{OPS_REPO}}" --template "{{RUNTIME_ROOT}}/master-ops"
```

When the ops repository already has the script:

```console
"{{OPS_REPO}}/scripts/template-check" --ops "{{OPS_REPO}}" --template "{{RUNTIME_ROOT}}/master-ops"
```

2. **Read the report**: the report states which set it produced (`install-manifest` alone, or `template-compare` when `--template` was given). Record installed version (or "undeterminable" when `MANIFEST.json` is absent), template version, absent required paths, and unknown present paths. A missing manifest is the expected shape for pre-manifest installs — continue by content presence, do not invent a version. A non-empty `advisories` key never means drift and never fails the check: it is advice about a seat-owned file the template never writes. The one advisory this version ships checks the install's own `config/gitleaks.toml` for the read-proof-token allowlist entry (`regexTarget = "secret"` with the anchored regex `^ack-[0-9a-f]{12}$` in a `[[allowlists]]` entry); when that entry is missing, the advisory carries the exact TOML block to paste in by hand. When the install instead still carries a legacy entry whose regexes mention the `ack-` token shape without that anchored `secret`-target form, the advisory says to replace that legacy entry with the block below, not paste the block in beside it: the old unanchored match-target regex keeps clearing any secret that merely contains the token as a substring.

```toml
[[allowlists]]
description = "read-proof acknowledgement token (ack-<12 hex>) is not a secret"
regexTarget = "secret"
regexes = [
  '''^ack-[0-9a-f]{12}$''',
]
```

A token written as a quoted key assignment, for example `access_token = "ack-<12 hex>"`, is flagged by the redaction scan even with this entry in place, because the assignment rule's secret is the whole assignment and not the bare token; this is intended, since a token belongs only in the worker's completion message and in no committed file.

### 2026-11-12 redaction rules file move

Include the organization rules file move to the workspace root as `.redaction-extra.txt`, the legacy symlink at `~/.config/redaction-extra.txt`, and the operations repository's own pre-push hook update in the dry-run plan. Inspect `REDACTION_EXTRA_PATTERNS` in the operator environment and hook, plus both the legacy file and any existing workspace-root file; when the explicit path is set, record the selected file, and when both default files exist and differ, pause and ask the owner to resolve the differences before replacing either file. After the owner explicitly approves these changes at step 4, move the file, leave the symlink for tools that still use the legacy location, and set `REDACTION_PROFILE=internal` in the operations repository's own pre-push hook so `workspace_` rules remain available to export checks and are skipped from the internal scan.

### 2026-11-16 required-infra MCP wiring (code-review-graph, #317 stage 2)

`template-apply` does not carry this: `{{WORKSPACE_ROOT}}/.mcp.json`, `enabledMcpjsonServers`, and the
multi-repo registry are instance-owned runtime state, the same reason the filled workspace descriptor is
never templated. A re-stamp that only runs `template-apply` leaves `.mcp.json` exactly as it was —
missing entirely on a seat that never ran this subsection before (measured 2026-11-17, #328) — because
copying template files is all `template-apply` does. After confirming the dry-run plan at step 4, also
walk the existing seat through the "Required-infra MCP wiring" subsection of `08-settings-and-skills.md`
Step 7 under its own host-edit approval: run `"{{RUNTIME_ROOT}}/master-ops/scripts/install-mcp-config" "{{WORKSPACE_ROOT}}"`
to merge the `code-review-graph` entry, confirm `enabledMcpjsonServers` names it with no conflicting
`disabledMcpjsonServers` entry, and register every `{{REPO_LIST}}` member and `{{OPS_REPO}}` (by its own
absolute path when it is not itself a `{{REPO_LIST}}` member) that is not already a path in
`~/.code-review-graph/registry.json`, the same registry file `scripts/harness-selfcheck.sh` reads directly.

3. **Dry-run apply (always first)**: print the exact file list and the reason for each path. No write yet. Pass the same eight measured `--placeholder` values as step 5; a dry run that omits them prints the missing-placeholder report and exits 2 by design, since a planned file still carries each unsupplied token.

The dry-run plan also shows the two merge-ready seed files when the install does not have them. Their plan reason says they are created only when absent; an existing file is reported as instance-owned and remains untouched.

```console
"{{RUNTIME_ROOT}}/master-ops/scripts/template-apply" --ops "{{OPS_REPO}}" --template "{{RUNTIME_ROOT}}/master-ops" --placeholder WORKSPACE_NAME="{{WORKSPACE_NAME}}" --placeholder WORKSPACE_ROOT="{{WORKSPACE_ROOT}}" --placeholder OPS_REPO="{{OPS_REPO}}" --placeholder MONITOR_NS="{{MONITOR_NS}}" --placeholder MODEL_ID="{{MODEL_ID}}" --placeholder REPO_LIST="{{REPO_LIST}}" --placeholder RUNTIME_ROOT="{{RUNTIME_ROOT}}" --placeholder TEMPLATE_VERSION="{{TEMPLATE_VERSION}}"
```

4. **Owner confirmation**: show the dry-run plan in the owner's language. Require an explicit confirmation before any write. There is no silent apply and no flag that skips confirmation on any run. If the owner declines, stop and leave the report.

### 2026-12-02 auto-compact window pin

Include this host edit in the dry-run plan with path
`{{WORKSPACE_ROOT}}/.claude/settings.json` and reason `pin the auto-compact
window at 1M for the existing master`. After the owner confirms the dry-run,
obtain the same separate host-edit approval used in `08-settings-and-skills.md`
before changing this file. If that approval is declined, print the merge below,
record the compact-window pin as pending, and leave the existing settings
unchanged.

After the owner confirms the host edit and before the upgraded master resumes,
merge this entry into the existing master's `.claude/settings.json` `env`
object, preserving unrelated entries. Create the `env` object when it is
absent:

```json
"CLAUDE_CODE_AUTO_COMPACT_WINDOW": "1000000"
```

The context monitor reads the statusline bridge and switches its
`threshold_tokens` denominator at once. Re-check every percentage threshold
configured for the previous window after this change, because those thresholds
now use the pinned 1M window. The succession monitor's 70-90% band therefore
uses 967000 effective tokens: 70% is about 677K and 90% about 870K.
`CLAUDE_CODE_AUTO_COMPACT_WINDOW` takes precedence over `/autocompact`, the
`--autocompact` flag, and the `autoCompactWindow`
setting; after removing this line, the `--autocompact` flag for that launch
takes precedence, followed by the window saved by `/autocompact` in
`modelSettings`, then `autoCompactWindow`, and finally `auto` when none is set.

### 2026-12-08 time-mask hook entry

Include `{{WORKSPACE_ROOT}}/.claude/settings.json` in the step 3 dry-run plan with the
reason `merge the time-mask warning hook into the existing PreToolUse array`. After the
owner confirms the dry-run at step 4, obtain the separate host-edit approval described in
`08-settings-and-skills.md` before changing this file.

`template-apply` copies `scripts/hooks/time-mask-warn.sh` and its Python modules, but it
leaves the existing `.claude/settings.json` hooks unchanged. Inspect the existing
`PreToolUse` array, remove duplicate copies of this exact matcher and command, and add one
copy only when the equivalent entry is absent:

```json
{"matcher": "Bash|Write|Edit", "hooks": [{"type": "command", "command": "bash \"{{OPS_REPO}}/scripts/hooks/time-mask-warn.sh\""}]}
```

Preserve unrelated hooks. Check that exactly one matching command remains:

```sh
TIME_MASK_COMMAND='bash "{{OPS_REPO}}/scripts/hooks/time-mask-warn.sh"'
count=$(jq --arg command "$TIME_MASK_COMMAND" '[.hooks.PreToolUse[]? | select(.matcher == "Bash|Write|Edit") | .hooks[]? | select(.type == "command" and .command == $command)] | length' "{{WORKSPACE_ROOT}}/.claude/settings.json")
[ "$count" -eq 1 ]
```

If the host-edit approval is declined, record the time-mask hook entry as pending and
leave the existing settings unchanged.

`docs/runbooks/succession-boot-card.md` is instance-owned and skipped by
`template-apply`; the installed card text remains the installer's to edit.

### Registering an intentionally removed template path

Register a path only when the installation removed that manifest path on
purpose. Do not register a missing path just to make a check pass. Wait for the
owner's explicit confirmation above before editing this instance-owned file.
`config/template-retirements.json` is a JSON array with this shape:

```json
[
  {
    "path": "path/to/intentionally-removed-file",
    "since": "2026-11-20",
    "why": "replace with the measured reason"
  }
]
```

When the file is absent, create the array. When it already exists, add or
update one object while preserving every other entry. The following command
does that merge; replace the obvious placeholder values with the measured
manifest path, date, and reason after confirmation:

```console
python3 - "{{OPS_REPO}}/config/template-retirements.json" <<'PY'
import json
import sys
from pathlib import Path

record = Path(sys.argv[1])
retired_path = "path/to/intentionally-removed-file"
entry = {
    "path": retired_path,
    "since": "2026-11-20",
    "why": "replace with the measured reason",
}
if record.exists():
    entries = json.loads(record.read_text(encoding="utf-8"))
    if not isinstance(entries, list):
        raise SystemExit(f"{record} must contain a JSON array")
else:
    entries = []
if any(not isinstance(item, dict) for item in entries):
    raise SystemExit(f"{record} contains a non-object retirement entry")
entries = [item for item in entries if item.get("path") != retired_path]
entries.append(entry)
record.parent.mkdir(parents=True, exist_ok=True)
record.write_text(json.dumps(entries, indent=2) + "\n", encoding="utf-8")
PY
```

`template-check` reads this file through its `--retirements` default. Before the
entry exists, a seeded install reports the path as required and absent:

```text
absent_required: 1
  - path/to/intentionally-removed-file
retired: 0
retirements_status: absent
```

After the file is written, the same check reports the path as retired, so the
path no longer contributes to `absent_required`. A confirmed
`template-apply --write` reads the same file and reports the path as
`skipped-as-retired`, so it remains absent. Other findings remain visible:

```text
absent_required: 0
retired: 1
  - path/to/intentionally-removed-file
retirements_status: ok
```

If the retirements file is unreadable or malformed, `template-apply --write`
refuses the write and names `config/template-retirements.json`.

5. **Write pass (only after confirmation)**: re-run with `--write` and type the confirmation phrase the tool demands. Placeholder substitution uses only the documented set from the router (`{{WORKSPACE_NAME}}`, `{{WORKSPACE_ROOT}}`, `{{OPS_REPO}}`, `{{MONITOR_NS}}`, `{{MODEL_ID}}`, `{{REPO_LIST}}`, `{{RUNTIME_ROOT}}`, `{{TEMPLATE_VERSION}}`). Add none. Prefer values already measured from the existing install. For example, repeat `--placeholder KEY=VALUE` for each measured value: `"{{RUNTIME_ROOT}}/master-ops/scripts/template-apply" --ops "{{OPS_REPO}}" --template "{{RUNTIME_ROOT}}/master-ops" --write --placeholder WORKSPACE_NAME="{{WORKSPACE_NAME}}" --placeholder WORKSPACE_ROOT="{{WORKSPACE_ROOT}}" --placeholder OPS_REPO="{{OPS_REPO}}" --placeholder MONITOR_NS="{{MONITOR_NS}}" --placeholder MODEL_ID="{{MODEL_ID}}" --placeholder REPO_LIST="{{REPO_LIST}}" --placeholder RUNTIME_ROOT="{{RUNTIME_ROOT}}" --placeholder TEMPLATE_VERSION="{{TEMPLATE_VERSION}}"`. The tool refuses the write, before the confirmation prompt, if any of these eight tokens remains in the substituted text of a planned, non-skipped file, including when a supplied value reintroduces it.

6. **Refusals by name**: the apply step must refuse, and report as such, for:
   - `docs/lineage/`
   - `AGENTS.md`
   - `CLAUDE.md`
   - `docs/MASTER-OPERATIONS.md`
   - `docs/decisions/closed-decisions-and-facts.md`
   - `docs/runbooks/boot-comparison-set.md`
   - `docs/runbooks/role-state.md`
   - `docs/runbooks/succession-boot-card.md`
   - `scripts/compaction-probe.sh`
   - `scripts/harness-selfcheck.sh`
   - `workspace-card/LOCAL.md`
   - `.beads/`
   - `config/` paths other than `config/merge-ready-stop-paths.txt` and `config/merge-ready-bots.txt`
   - `contracts/`
   - `docs/blame/` (this one from the manifest only, not the built-in list)
   - anything the manifest does not claim

   Per-file outcomes are one of: planned, written, skipped-as-instance-owned, skipped-as-retired, refused-not-in-manifest, error-invalid-path, error-missing-template-file. Dry-run prints `planned` for each template-layer path that would write; any `error-*` outcome fails the plan (nonzero exit) before confirmation. The `skipped-as-instance-owned` list comes from the template manifest's `instance_owned` key, the built-in list in `scripts/template_common.py`, or the existing merge-ready seed files; a manifest written before that key existed falls back to the built-in list, and the reason identifies the source. A registered retirement is `skipped-as-retired` in both dry-run and write results.

7. **Re-check**: run `template-check` again with `--template` and confirm the report_set is `template-compare`. A clean shape is the goal; remaining unknown paths that are deliberate local additions stay listed as unknown and are not deleted.

8. **Redeploy the session card**: if the write pass wrote `workspace-card/CLAUDE.md` or `workspace-card/AGENTS.md`, the copies at the workspace root are now behind, and the master keeps reading the old card. Compare each root copy to its ops copy and show the owner the difference. If a root copy carries sections of its own, move them into `{{OPS_REPO}}/workspace-card/LOCAL.md` first, because the copy replaces the root file. After an explicit confirmation, redeploy both:

```console
cp "{{OPS_REPO}}/workspace-card/CLAUDE.md" "{{WORKSPACE_ROOT}}/CLAUDE.md"
cp "{{OPS_REPO}}/workspace-card/AGENTS.md" "{{WORKSPACE_ROOT}}/AGENTS.md"
```

If the owner declines, say that the root card is stale and that `LOCAL.md` is not read until it is redeployed.

### Runbook structure adoption

The runbook index is instance-owned because an install may add its own runbooks. Show
this one-line edit in the dry-run plan and wait for the owner's explicit confirmation
before writing the installed `scripts/harness-selfcheck.sh`, then run the self-check:

```bash
"$OPS_DIR/scripts/runbook-index" --check || exit_code=1
```

Insert the line before the existing final `exit "$exit_code"` in
`scripts/harness-selfcheck.sh` so the check remains reachable.

Apply the gate support before contracts containing `runbooks:` or `runbooks_waived:`;
apply the wrapper support before enabling those keys in a contract. A partial upgrade
stops at the gate and leaves no worker with an unfixable Brief-injection failure.

## Report

State, in the owner's language: which report set was produced, installed vs template version, how many paths were written, how many were refused as instance-owned, how many unknown local paths remain, and whether the workspace-root card was redeployed. Then stop; Upgrade has no spawn and no further steps.
