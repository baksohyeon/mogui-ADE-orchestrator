# Promotion PR 4: skills and workspace card

Sources: earlier operations `origin/main` at `140baeba2ae80bcbc41830eb99d965c83fdaa8ed`; round-two operations PR #67 merge commit `5ba7a6928283133d08ac045ec3bee5c524f4e922`.

The target already contained the public versions of the anti-slop and workspace-card
machinery. The anti-slop asset uses generic public wording. The workspace card retains
placeholders for installation values. The promotion carried forward the newer postmortem
common clauses and the blame-agent corrective-action wording.

The public transform removes private paths and installation names, replaces them with
placeholders or public relative forms, generalizes session and process identities to roles
or generations, and omits instance history.

| Source hunk at the operations SHA | Disposition in the template | Reason or transform |
|---|---|---|
| `skills/anti-slop/SKILL.md:37-39` | Promoted as the existing generic public wording | The wording is generic and contains no installation-specific values. |
| `skills/blame-agent/SKILL.md:137-141` | Promoted to item 9 in `master-ops/skills/blame-agent/SKILL.md` | The item now names a corrective action and keeps the explanation generic. |
| `skills/postmortem/SKILL.md:5-9` | Promoted to the template frontmatter | Public trigger and argument-hint coverage is shared machinery. |
| `skills/postmortem/SKILL.md:16` | Promoted with the owner date removed | The five-question diagnostic rule is shared; the owner attribution is instance history. |
| `skills/postmortem/SKILL.md:36-38` | Promoted as the recurrence check | The check is a portable evidence rule; its wording is generalized. |
| `skills/postmortem/SKILL.md:44` | Promoted with the owner date removed | One document per incident is shared machinery. |
| `skills/postmortem/SKILL.md:172-174` | Promoted as generic metadata guidance | Storage-specific paths are generalized to document categories. |
| `skills/postmortem/SKILL.md:201` | Promoted to the hypothesis-writing rule | The explanation and cheap-signal ordering are shared diagnostic machinery. |
| `skills/postmortem/SKILL.md:345` | Promoted to the evidence rule for diagnostic skills | This is a portable evidence boundary. |
| `workspace-card/AGENTS.md:1-33` | Kept at the existing public template form | Placeholder, role, and gate wording already carries the public execution rules. |
| `workspace-card/CLAUDE.md:1-33` | Kept byte-identical with `AGENTS.md` | The public twin already contains the same transformed machinery. |
| `workspace-card/README.md:1-31` | Kept at the existing public template form | The deployment and link-base machinery is already promoted and generalized. |
| `skills/blame-agent/SKILL.md:20` | Left out | Explicit contract exclusion; the template's host-neutral adoption note remains unchanged. |
| `skills/postmortem/SKILL.md:321-333` | Left out | Operations-specific postmortem conventions, storage paths, and local gate policy do not ship in the template. |
| `workspace-card/README.md:33-37` | Left out | Explicit owner decision and card correction history are instance records. |
| Card source hunks containing persona, private paths, repository names, or measured local commands | Left out or generalized | Private paths, repository names, and measured local commands are omitted or replaced with placeholders or public relative forms. |
| Source wording superseded by the template's newer public blame schema | Left out | Retaining the newer template schema avoids downgrading public validation machinery. |
