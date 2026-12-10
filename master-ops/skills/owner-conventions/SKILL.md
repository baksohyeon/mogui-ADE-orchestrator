---
name: owner-conventions
description: "Use to turn an owner's own session history into a mode skill: mine recurring conventions from their typed messages, check them against the installation's written rules, and draft two competing mode skills for the owner and a blind evaluation to choose between. Triggers: \"mine my conventions\", \"refresh the owner mode skill\", \"what do I keep correcting\"."
---

# Owner conventions

The procedure that turns what an owner repeatedly says into a short mode skill. It is the installation-neutral counterpart to pstack `automate-me`: that skill interviews one person; this one mines a workspace's recorded messages and holds the result against the rules already written down. Nothing in it names an owner, a seat or a product, so the procedure ports unchanged. Evidence and rules stay in the installation.

## Inputs

- One workspace root: the directory the owner's sessions ran in.
- The installation's written rules: memory bodies, runbooks, the root instruction file.
- A scratch directory for slices and drafts that is not committed.

## Flow

1. **Extract.** Run `scripts/owner-messages-extract --workspace <root> --out <scratch> [--slices 3]`. It reads only that workspace's own transcript directory and, within it, only rows whose recorded `cwd` is the workspace or a path under it (a sibling that shares the lossy directory name is counted as `other_workspace`). It keeps only messages the owner typed (tool results, meta rows, sidechains, system notifications, pasted kickoffs, rows of the wrong shape and repeated history from resumed sessions are dropped and counted), puts the last 400 characters of agent text before each, and writes `slice-1.txt` to `slice-N.txt` in time order. It deletes any `slice-*.txt` already in `--out` first, so keep each workspace's slices in a directory of their own and mine only the files of the latest run. Read the JSON summary: `kept`, per-class `dropped`, `config_roots` (the roots it read) and `unsupported_hosts`. If the owner also worked in an unsupported host, say so in the report; that evidence is missing, not absent. Exit 2 means no transcript directory, 3 means no owner message.
2. **Mine, one slice per read-only subagent.** Each subagent reads only its slice and returns recurring conventions: a rule in one line, the moment it fires, and two to five verbatim quotes with the `###` header line of each. A correction after an agent action outranks an unprompted wish. No subagent sees another slice or the written rules, so agreement across slices is independent.
3. **Keep what repeats.** A convention survives only when it has evidence in two or more slices. List the one-slice leftovers separately as weak candidates; never promote them.
4. **Cross-check against the written rules.** For each survivor, search the installation's memory and rule files.
   - Evidenced and unwritten: a **gap**.
   - Written and evidenced: **covered**; note the file.
   - Written and never evidenced in any slice: a **prune candidate**. Say the evidence window, because a rule for a rare event can be sound and silent.
5. **Split by enforcement.** Mark each survivor as checkable (a script, hook or test can decide it) or judgment. Checkable ones become checks, not prose; a rule the owner repeated after it was written is evidence that prose failed. Only judgment goes into the skill.
6. **Draft two competing mode skills of different shapes.** One as a rule list ordered by how often the owner corrected it. One as per-moment checks: what to ask at the start of a task, before a report, before a merge, after a failure. Each stays short, uses the owner's own words where a quote carries the rule, and lists its evidence slices in an appendix kept outside the skill file.
7. **Hand both on.** Give both drafts, the gap list and the prune candidates to the owner, and queue both for the blind evaluation as candidate conditions. Do not pick one by opinion, and do not delete a written rule on this evidence alone; deletion waits for the evaluation's pre-registered prune rule.

## Rules

- The extractor never reads another workspace's directory. Do not widen `--workspace` to a parent to gather more.
- Quote the owner; do not paraphrase a convention into a rule the owner did not say. Where the quotes disagree, report the disagreement.
- Re-run on a new window by passing the same workspace and comparing against the last drafts; the cross-check in step 4 is the part that ages fastest.
- The slices contain private words. Keep them in the scratch directory and out of commits, pull requests and chat.
