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
- Append-only evidence: `docs/decisions/closed-decisions-and-facts.md`, `docs/lineage/MASTER-LINEAGE.md`; `tests/test_text_audit_u2b.py::test_append_only_rule_accepts_appends_and_rejects_edits` proves the rule that rejects edits and deletions on a fixture repository, and `test_evidence_files_are_append_only_where_a_base_exists` applies it to both files wherever `origin/main` is available.
- Field cards: `docs/runbooks/succession-boot-card.md`
- Role state SSOT: `docs/runbooks/role-state.md`
- Review voice (public-surface prose): [Review voice](../runbooks/review-voice.md)
- Observability suite: `docs/observability/README.md` — attribution legend, integrity rules, and the blame / postmortem / travelog genres
- Execution state SSOT: the issue tracker selected during onboarding, reachable from `{{WORKSPACE_ROOT}}`
- Long-term planning and design SSOT: Git documents

Issue-tracker memory should contain only load-bearing rules and pointers. Keep it curated; do not turn it into a second copy of this document.

## §1.1 What is canonical: template and installation

The template is upstream for machinery that every installation receives. An installation
keeps its own values, including workspace paths, repository lists, runtime settings, and
session records; those values are not template drift.

| Surface | Role |
|---|---|
| template repository | canonical source for shipped machinery and its manifest |
| installed operations repository | rendered machinery plus installation-owned values |
| installed workspace | the repositories and runtime state selected during onboarding |

`template-apply` installs the template layer while preserving instance-owned paths.
`template-check` measures drift by reporting missing required template paths, invalid
retirements, and template comparison results. Exit 1 means the check completed with an
undetermined or drifted result, including a missing manifest, a missing required path,
invalid paths, malformed retirements, a version behind the template, or adoption notes
requiring action. Exit 2 means the check could not complete because an input was
unreadable or malformed, including a malformed manifest, invalid template version,
unreadable template, or unmeasurable comparison.
Template maintainers may develop changes in a private operations repository first, then
promote the template-shipped machinery after separating installation-owned values.
