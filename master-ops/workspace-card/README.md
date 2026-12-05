# Workspace session card

`CLAUDE.md` and `AGENTS.md` in this directory are byte-identical **canonical** master session cards — the files the agent host reads at the workspace root to learn who the master is, what its execution rule is, and how requests route to skills. The copies at the workspace root are **deployments** of them, placed there because that is where the agent host reads them from.

This is not the ops repository's own agent instruction file pair (`CLAUDE.md` / `AGENTS.md` at the ops repository root). Those files describe how an agent works *inside* the ops repository. This card is the workspace-root session card. It is also not the owner-facing operating card printed in onboarding step 10.

Owner decision, 2026-08-05: the card lives here (in the ops repository after install; in the Stage 1 skeleton as `workspace-card/`) and onboarding deploys a copy to the workspace root. The workspace root is a container for the product checkouts and is not itself a git repository, so a card kept only at the root is versioned nowhere, backed up nowhere, and shipped to a fresh install nowhere. That was the measured state until this directory existed.

## Editing

Edit both canonical files here (or in the ops repository's `workspace-card/CLAUDE.md` and `AGENTS.md` after install), keeping them byte-identical, then redeploy to the workspace root. Never edit a root copy alone: it is a deployment, and the next deployment overwrites it.

From the workspace root, after the card's installation values are filled (onboarding step 05 does this):

```bash
cp "<ops-repo>/workspace-card/CLAUDE.md" "<workspace-root>/CLAUDE.md"
cp "<ops-repo>/workspace-card/AGENTS.md" "<workspace-root>/AGENTS.md"
```

Angle-bracket slots are filled by hand at redeploy time; this README carries no double-brace template placeholders, because step 03 copies it into the ops repository and step 05 asserts that no such placeholder remains there.

Onboarding step 05 deploys the filled card. Reverify check 7 compares the two and **reports drift only** — it does not silently redeploy. There is no harness self-check script for this pair in the template; the reverify entry is the check.

## Card path base

All relative paths on the card resolve from the **workspace root**, because that is where the card is read. The rendered card substitutes the installation's absolute ops-repository path for the `<ops-repo>` slot in its `workspace-card/LOCAL.md` path. A link written relative to this storage directory would break the moment the file is deployed. This is the one place in the repository where the working-directory rule in [contract conventions](../docs/runbooks/contract-conventions.md) points somewhere other than the file's own home, and it is deliberate.

When editing, verify each link by resolving it from the workspace root (with the card's installation values already filled), not from this directory.

## Local extension

An installation that needs sections of its own in the card (duties the owner gives this master, a reply language and tone) writes them to `<ops-repo>/workspace-card/LOCAL.md` from the workspace root, not into this pair. The card tells the master to read that file after the card when it exists; its additions never override a rule on the card. Without the file, the card reads exactly as before. Facts that already have a home stay there: the seat path and workspace id belong to role state (see [What is not here](#what-is-not-here)), and `LOCAL.md` points at them like the card does.

The pointer reaches the master only through the deployed card. After an upgrade rewrites this pair, redeploy both files to the workspace root (Upgrade step 8 does this with the owner's confirmation); until then the root copy has no pointer and `LOCAL.md` is not read.

The file is instance-owned: `template-apply` refuses it by name, so a template upgrade that rewrites this pair leaves it alone. It lives next to the card, inside the ops repository, so it is versioned and backed up with the rest of the install; the template ships no copy and the manifest does not claim it. It is not deployed to the workspace root: the deployed card points at it in the ops repository, so there is still one copy to edit. The pointer is plain prose: an include would need syntax that some agent hosts reading `AGENTS.md` do not support, and the pair must stay byte-identical. Write no double-curly-brace placeholder token into `LOCAL.md`: `template-apply` never substitutes this file, and the reverify placeholder check scans the whole ops repository and reads any hit as an installation error.

## Where does an addition go?

| Addition | Home | Use it for |
| --- | --- | --- |
| Card | `<ops-repo>/workspace-card/CLAUDE.md` and `<ops-repo>/workspace-card/AGENTS.md` | Rules every master and dispatched worker receives. |
| `LOCAL.md` | `<ops-repo>/workspace-card/LOCAL.md` | Installation-specific additions that do not override the card. |
| Role state | `<ops-repo>/docs/runbooks/role-state.md` | Current seat path, workspace ID, and role facts. |
| `MASTER-OPERATIONS.md` | `<ops-repo>/docs/MASTER-OPERATIONS.md` | Durable operating procedures and architecture. |
| Memory | `<ops-repo>/memory/` | Cross-session facts and decisions curated into tracker and host copies. |

## What is not here

Instance-specific values that already have a home stay in their home. The seat path and workspace id belong to [role state](../docs/runbooks/role-state.md); operating rules belong to [Master Operations](../docs/MASTER-OPERATIONS.md). The card points at those files instead of restating them, so each fact has one place to be corrected. Product-repository test commands are measured from each product repository's own CI, not baked into this template card.
