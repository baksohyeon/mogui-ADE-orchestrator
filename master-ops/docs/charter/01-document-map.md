# §1. Document Map

Maps current state and document ownership. See the index: [`../MASTER-OPERATIONS.md`](../MASTER-OPERATIONS.md).

Orca is REQUIRED infrastructure. Supervised dispatch = orca orchestration only. (charter rule since template v5)

The workspace master-operations SSOT is the charter index [`../MASTER-OPERATIONS.md`](../MASTER-OPERATIONS.md); this file is its Document Map section.

Document roles stay narrow; each surface keeps the other surfaces' content out:

- Charter section: states a rule and its reason.
- Runbook: describes one recurring procedure and its worker Brief.
- Skill: states when to fire and points to a runbook; carries its own method only when no runbook covers the operation.
- Workflow script: executes orchestration without serving as the prose procedure.
- Issue-tracker memory: holds a dated, unstable owner preference with no procedure content until it becomes a runbook default.

- Template version: `{{TEMPLATE_VERSION}}` (source: installed `MANIFEST.json`, filled at onboarding from the template version stamp)
- Operations repository: `{{OPS_REPO}}`
- Workspace root: `{{WORKSPACE_ROOT}}`
- Workspace repositories: `{{REPO_LIST}}`
- Append-only evidence: `docs/decisions/closed-decisions-and-facts.md`, `docs/lineage/MASTER-LINEAGE.md`
- Field cards: `docs/runbooks/succession-boot-card.md`
- Role state SSOT: `docs/runbooks/role-state.md`
- Review voice (public-surface prose): [Review voice](../runbooks/review-voice.md)
- Observability suite: `docs/observability/README.md` — attribution legend, integrity rules, and the blame / postmortem / travelog genres
- Execution state SSOT: the issue tracker selected during onboarding, reachable from `{{WORKSPACE_ROOT}}`
- Long-term planning and design SSOT: Git documents

Issue-tracker memory should contain only load-bearing rules and pointers. Keep it curated; do not turn it into a second copy of this document.

## §1.1 What is canonical: dev, SSOT, prod

This workspace is a recursive self-improvement system for its own harness. The master
maintains the harness it runs on, so the authoritative-copy question has one answer:

| Stage | Location | Role |
|---|---|---|
| dev | a local checkout of the operations repository | where the master works; a copy, never authoritative |
| **harness SSOT** | **operations repository `origin/main`** | **canonical for harness machinery and values. Disagreements on harness files resolve here** |
| prod | the template repository `origin/main` | the published template. Agent smoke tests run here in a `git worktree` |

Improvement is born in dev, from real incidents in real sessions. It is promoted to SSOT,
and from SSOT to prod. A local working tree that disagrees with `origin/main` is behind,
not ahead of, the record.

**The exception is values, not machinery.** The test is not which directory a file sits in.
It is whether the file records a fact about one machine or implements behaviour every
installation needs. A measured local fact stays. A guard, a check, or a wrapper goes.

| Instance-owned, stays in the seat | Machinery, must promote |
|---|---|
| `config/instance-runtime.json` and model values | `scripts/dispatch`, checks, wrappers, and hooks |
| absolute paths, session ids, and incident names | the rules and checks those incidents produced |

The operations repository is private and carries values that cannot cross into the public
template. Promotion therefore applies privacy transforms instead of copying records. The
path half is mechanical when substitutions run longest-path-first; de-instancing remains a
judgment. A round trip from the published template through installation and promotion should
leave no unintended diff.
