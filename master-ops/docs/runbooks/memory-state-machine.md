---
status: active
summary: states, invariants and transitions for Git-backed memory curation
---

# Memory state machine

All `memory/...` paths in this runbook are relative to `{{OPS_REPO}}`.

### Entities

A **memory item**: one fact or rule, one body file `memory/<name>.md` with front matter
(`name`, `description`, `type: user|feedback|project|reference`, `tier: L0|L1|L2`, `status: active|superseded`,
`superseded_by` and `superseded_on` when superseded, `updated: YYYY-MM-DD`, `source`: the owner quote with its date,
or the incident or measurement the item came from). Superseding instead of deleting preserves the source record.
**Derived views**: `memory/MEMORY.md` (index), the bd pointer `bd remember --key <name>` (L0 and L1 only), and the host
copy (for Claude Code: the auto-memory directory, pointer files plus index).

### States of a memory item

| State | Meaning |
|---|---|
| S0 absent | no body |
| S1 written | body exists in Git, derived views not yet regenerated |
| S2 synced | body exists, index line, bd pointer (if L0/L1) and host copy all match the body |
| S3 drifted | body exists, at least one derived view differs, is missing, or extra |
| S4 superseded | `status: superseded`, `superseded_by` names an active item; no bd pointer, and the index does not list it |
| S5 orphan view | a derived view (bd key, index line, host file) exists with no body |
| S6 conflicted | two active bodies make claims that contradict (judgment; detected by heuristics, never auto-resolved) |

### Invariants

- I1 every active item has exactly one body in Git, and the body's `name` equals its file stem.
- I2 every derived view is reproducible from the bodies: regenerating it yields byte-identical output.
- I3 an index line is a pointer: link, title and a one-line hook, at most one line, no state paragraphs.
- I4 the always-loaded set fits every host's limit: the Git and marked host indexes each stay within 200 lines and
  25 KB; the SessionStart hook text follows bd's default output policy, whose configured `prime.max-memories` and
  `prime.max-memory-chars` keys apply with MCP adaptation. I4 checks every curator memory heading and reports a
  missing heading or an oversized `MEMORY.md` index as a blocking warning; output beyond the measured host inline size of 5,897 characters is an
  informational warning because the host will cut it, with a compact `.beads/PRIME.md` as the workflow-text remedy.
  I4 does not re-read the `prime.max-*` keys. L2 items are on-demand only and have no bd pointer.
- I5 session state is not memory: an item whose content is execution state (active tracks, in-flight PRs) with
  `updated` older than the installation's staleness window is flagged; the tracker holds execution state.
- I6 no orphan views (S5 unreachable after a curator run).
- I7 times in bodies are absolute and to the minute where a time is given (charter §7).
- I8 links resolve or are classified by `memory-link-check`.
- I9 an active item's `description` is an index hook of at most 280 UTF-8 bytes (`MAX_DESCRIPTION_BYTES`; the rule itself
  lives in the body). The index lists active items only; a superseded body stays on disk, and
  `superseded_by` names its active successor (which I1 requires). The link runs from the old body to the new one only,
  so find a superseded body by searching the Git bodies for `superseded_by: <successor name>`.

### Transitions

| From | Event | Actor | To | Guard / effect |
|---|---|---|---|---|
| S0 | write body | master or worker | S1 | front matter valid (else refused at check) |
| S1, S3 | `curate --apply` | curator | S2 | mechanical only: regenerate index, upsert/delete bd pointers, rewrite host copy; idempotent |
| S2 | body edited | master or owner | S3 | none; detected at next check |
| S2, S3 | supersede (set `status`, `superseded_by`) | master | S4 | `superseded_by` must name an active item (else check fails) |
| any | derived view edited by hand | anyone | S3 or S5 | detected at next check; `--apply` overwrites from bodies |
| S5 | `curate --apply` | curator | removed | bd key deleted only if it is listed in the curator ownership registry `memory-curator.keys`; otherwise reported |
| S2 | contradiction suspected | curator check | S6 report | never auto-changed; listed for the master with both bodies quoted |
| S6 | master or owner resolves | master | S2 or S4 | by editing bodies |

### Reachable invalid states and transitions, to verify with evidence

| ID | Bad state or transition | Evidence | Retry / concurrency angle |
|---|---|---|---|
| B1 | index over host cap, tail silently dropped | historical measurement 2026-11-29: 24,258 bytes against a historical 22,000-byte host cap | rerun after partial apply must converge |
| B2 | Git mirror missing items the host copy has | historical measurement 2026-11-29: 6 lines missing | apply after an interrupted write |
| B3 | session state living in memory and injected every boot | this seat: `active-tracks-20260803` in `bd prime` on 2026-11-30 | none |
| B4 | bd over budget, audit only, nobody prunes | this seat: 37 keys, 32,174 bytes vs 15 / 12 KB | none |
| B5 | contradiction between a memory and the charter | historical audit 2026-11-25: `low-risk-maintenance-autonomy.md` vs charter §3 | none |
| B6 | two sessions curate at once (succession overlap; Gen 2 measured two processes on one session) | Gen 2 lineage 2026-08-04 | lock required; second run must wait or refuse, never interleave bd writes |
| B7 | curator deletes a bd key it did not create (an owner's manual `bd remember`) | design risk | ownership registry required |
| B8 | apply interrupted between Git write and bd write | design risk | apply is ordered so a rerun repairs it: bodies are never written by apply; views are recomputed |

## Operation

`{{OPS_REPO}}/scripts/memory-curate` is the implementation of this state machine. `--check` is read-only, `--apply`
performs mechanical repair under a non-blocking lock, and `--report` produces owner-review proposals without changing
body meaning. `--apply-proposal` requires the owner's answer and date; `--migrate --dry-run` previews adoption from a
host copy or Beads values without writing either source.

## Ownership and limits

The curator owns bd keys listed in the `memory-curator.keys` Beads kv entry.
During an apply, the curator writes each eligible curator-rendered Beads value,
re-reads Beads, and then records only keys whose current value still matches
the rendered value in that JSON array; obsolete owned keys are pruned after
their values are removed. The marker line
`<!-- memory-curate: generated -->` identifies host files that the curator
may rewrite or remove. `MAX_INDEX_LINES` is 200 and `MAX_INDEX_BYTES` is
25,000; both constants apply to the Git index and the marked host index.

Two limits remain for follow-up:

- A write that succeeds before an interruption remains unclaimed on retry, so
  the retry can preserve an intervening owner value.
- The Beads re-read is a snapshot, so ownership recording does not form an
  atomic check-and-claim and a concurrent change can race after the re-read.

The master will open a follow-up issue to track these two limits.

### Accepted windows in `--apply`

Beads has no compare-and-set for memories, so the windows below cannot be closed from the curator's side; each one lasts as long as the `bd` calls between its two reads of Beads. `apply` re-reads Beads after the ownership claim is written and drops the claim of any key whose value no longer equals the rendered text (for an obsolete owned key, its value at the start of the apply), so an owner edit that lands after the curator's write and before that last read is preserved. An owner edit to an owned key that lands before the curator's write is overwritten by that write, and the later read cannot recover it.

| Window | What can happen | Silent overwrite of an owner value? |
|---|---|---|
| From the `bd memories` read at the start of an apply to the `bd remember <key>` of a key that read showed as missing, which includes the writes before it in the same apply | The owner creates the same key in that gap and the curator's value replaces it. | Yes, once, on the first write of a key. The owner's text is not recoverable from Beads. |
| From the last `bd memories` read of an apply to the end of that apply, for a key the curator still renders | The owner edits the owned key. The claim stays. | Yes, on the next `--apply`: the key is owned and its value differs from the rendered text, so the curator writes its value over the owner's edit. An owner who edits a curator-owned key right after an apply should run `--check` before the next `--apply`, or move the text into a Git body so the curator renders it. |
| From the last `bd memories` read of an apply to the `bd forget` of an obsolete owned key in the same apply | The owner edits the obsolete key. The apply still calls `bd forget`, then drops the claim. | Yes, in that same apply: the edit is deleted, not rewritten. |
| Between the re-read before the claim and the claim write | The owner edits the key. The re-read after the claim write sees it and removes the claim. | No. |

An owner edit to a key the curator does not own, made before an apply, is never overwritten: the apply preserves the key and prints `same-name unowned Beads memory preserved`. An edit to a key the curator owns is overwritten by the next `--apply`, except when it lands after the curator's write and before the last read of that apply, where the claim is dropped and the edit is preserved; the second row is the case that is overwritten.

During installation, an owner may set the Beads prime caps explicitly:

```console
$ cd "{{OPS_REPO}}" && bd config set prime.max-memories 15
$ cd "{{OPS_REPO}}" && bd config set prime.max-memory-chars 12000
```

These commands are optional. The curator reads the configured values for ordinary apply and proposal work.
The I4 check measures the text the bd SessionStart hook emits after bd applies its default output policy; it does not
re-read the `prime.max-*` keys. Missing headings and an oversized `MEMORY.md` index remain blocking warnings. Output longer than 5,897 characters is
an informational warning because the host will cut it; the message names the measured size and recommends a compact
`.beads/PRIME.md` for workflow text.
The curator exits 0 for clean or informational-only findings; exit 1 means a blocking WARN or an ordinary input refusal remains; exit 2 means the input could not be measured, a write failed, or `--apply-proposal` was used without `--answer` or `--answered-on`. Record INFO lines even when the exit code is 0.
