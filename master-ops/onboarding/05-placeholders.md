# 05 — Replace Template Placeholders (Step 4)

Load rule: read this file only when Step 4 begins. Router: [`../ONBOARDING.md`](../ONBOARDING.md). Next file after Verify passes: `06-tracker.md`.

**Position and action:** Step 4 begins with the skeleton in place: replace every placeholder with confirmed or measured local facts, then deploy the filled workspace session card to the workspace root.

**Why/caution:** Keep product-specific rules in product repositories and keep the ops repository's own agent instruction pair (`CLAUDE.md` and `AGENTS.md` at the ops repository root) byte-identical unless the user accepts host-specific divergence. That pair is a different file from `workspace-card/CLAUDE.md` (canonical session card) and from the deployed root `CLAUDE.md` (deployment of that card). The master reads the root card at boot, so deployment happens in this step — after placeholders are gone, and well before the spawn step (`09-spawn.md`).

## Owner script (kind ELI5, adapt to the owner's language)

Where we are: the ops repository skeleton exists, and the earlier steps recorded the owner's confirmed names and choices. What we do next: fill the remaining placeholders from those facts and local measurements, place the master's session card at the workspace root so the host can read it when the master boots, then verify. Pause to ask only if a required value was never decided — do not advance with an open token.

## Run

1. Fill `{{RUNTIME_ROOT}}` from the current repository root and `{{TEMPLATE_VERSION}}` from the single-line `master-ops/TEMPLATE-VERSION`; do not ask for either (`tests/test_text_audit_u2b.py::test_template_version_is_one_nonempty_line`). Pass `{{OPS_REPO}}/docs/MASTER-OPERATIONS.md` as `master-bootstrap-live --charter-pointer "Operations SSOT: {{OPS_REPO}}/docs/MASTER-OPERATIONS.md"`. Include every file under the ops repository that still carries `{{...}}`, including both files in `workspace-card/`. Add no placeholders.

2. **Placeholder rule:** every `{{...}}` token in the ops repository must receive a confirmed or measured value in this step. The workspace session card is ordinary filled content — do not leave tokens in `workspace-card/`, do not special-case the assertion to ignore it, and **do not record a deferral** for any remaining token. An undecided value stops this step; ask, then fill. Never delete a placeholder to silence a check.

`scripts/template-apply` enforces the rule for these eight registered placeholders only: a write refuses, before the confirmation prompt, if any of `{{WORKSPACE_NAME}}`, `{{WORKSPACE_ROOT}}`, `{{OPS_REPO}}`, `{{MONITOR_NS}}`, `{{MODEL_ID}}`, `{{REPO_LIST}}`, `{{RUNTIME_ROOT}}`, or `{{TEMPLATE_VERSION}}` remains in the substituted text of a planned, non-skipped file, including when a supplied value reintroduces it. Any other `{{...}}` text in a planned file is outside this guard; the `rg` scan in Verify below is what catches that.

3. Deploy the filled session card to the workspace root under both host-recognized names (overwrite both root copies; the ops repository files remain canonical). This is a Run action that happens after fill and before Verify — Verify's session-card `cmp` expects both root files to already exist:

```console
$ cp "{{OPS_REPO}}/workspace-card/CLAUDE.md" "{{WORKSPACE_ROOT}}/CLAUDE.md" && cp "{{OPS_REPO}}/workspace-card/AGENTS.md" "{{WORKSPACE_ROOT}}/AGENTS.md" && echo deployed
deployed
```

The root file is outside every git repository. Links inside the card resolve from the workspace root, not from `workspace-card/` — see [workspace-card README](../workspace-card/README.md).

4. Keep the card out of product sessions. Claude Code loads every ancestor `CLAUDE.md` (and `AGENTS.md` too when Project instructions is set to read both), so a session the owner opens inside a product checkout under the root also loads the master's card. `claudeMdExcludes` has no cwd condition, so it cannot go in user settings without also hiding the card from the master. Write it per product checkout instead, in `<repo>/.claude/settings.local.json` (merge with any existing keys), listing both root files by absolute path; the master's root session still loads the card. Entries are globs, so escape any `[`, `]`, `*`, or `?` in the root path. A hand-made `settings.local.json` is not gitignored automatically; make sure the product repo ignores it so the absolute paths are never committed:

```json
{"claudeMdExcludes": ["{{WORKSPACE_ROOT}}/CLAUDE.md", "{{WORKSPACE_ROOT}}/AGENTS.md"]}
```

## Verify

Run after the fill and deploy above. Each line must exit 0; the trailing `&& echo …` prints only on success and does not mask a failed check:

```console
$ ! rg --hidden -g '!.git/**' -g '!.beads/**' '\{\{[^}]+\}\}' "{{OPS_REPO}}" && echo clean
clean
$ cmp "{{OPS_REPO}}/CLAUDE.md" "{{OPS_REPO}}/AGENTS.md" && echo match
match
$ cmp "{{OPS_REPO}}/workspace-card/CLAUDE.md" "{{OPS_REPO}}/workspace-card/AGENTS.md" && cmp "{{WORKSPACE_ROOT}}/CLAUDE.md" "{{OPS_REPO}}/workspace-card/CLAUDE.md" && cmp "{{WORKSPACE_ROOT}}/AGENTS.md" "{{OPS_REPO}}/workspace-card/AGENTS.md" && echo match
match
```

- The first check: **no** `{{...}}` remains anywhere under `{{OPS_REPO}}` (including `workspace-card/`). No deferral list.
- The first `cmp` is the **ops repository agent instruction pair** only (root `CLAUDE.md` vs `AGENTS.md` inside `{{OPS_REPO}}`).
- The second `cmp` sequence first checks the **canonical workspace-card pair**, then checks both deployed root copies against their matching canonical files. Never cross-compare those two pairs.

Also verify each product checkout's `.claude/settings.local.json` lists both root card files under `claudeMdExcludes` and is git-ignored, and that no source workspace's private names were copied accidentally.

## If fail

- `rg` still finds `{{...}}` tokens: fill each from the confirmed facts, or stop and ask for the missing decision. Do not record a deferral. Do not delete a placeholder to silence the check. Do not deploy (or re-deploy only after a clean fill).
- ops-pair `cmp` shows `CLAUDE.md` and `AGENTS.md` differ: if the divergence is byte-only formatting, re-unify to one common block in both files; if a substantive line exists in only one file, stop and ask whether host-specific divergence is intended.
- canonical workspace-card `cmp` fails: stop before redeploying, re-sync `workspace-card/CLAUDE.md` and `workspace-card/AGENTS.md` to one intended canonical card, then rerun the byte-identity test and Verify. Do not copy either divergent canonical file to the workspace root.
- session-card `cmp` fails or either root file is missing: redeploy with the `cp` commands in Run from the filled canonical files; do not invent root-only edits.
