---
status: active
summary: closes a master session after saving mechanical memory views
---

# Session close

Before closing a master session, run the mechanical memory save from the
workspace root:

```bash
{{OPS_REPO}}/scripts/memory-curate --apply --memory-dir "{{OPS_REPO}}/memory" --config "{{OPS_REPO}}/config/instance-runtime.json"
```

The command regenerates the index, curator-owned bd pointers, and marked host
copies. It does not choose contradictions, retirements, or demotions. It can
overwrite a bd memory edit made while the previous apply was finishing: after
editing a curator-owned bd key right after an apply, copy the edit into its
Git body before the next apply; `--check` reports the difference but does not
keep the edit. Run
`--report <path>` separately when those owner decisions need review, and keep
the report with the session's acceptance evidence.

Exit 0 means the post-apply check is clean or has informational-only findings;
record any INFO lines and continue. Exit 1 means blocking violations remain,
such as unresolved links, invalid front matter, or a same-name Beads memory
the curator will not overwrite; record each listed violation and do not
describe the save as clean. Exit 2 means an input could not be measured, such
as a bad path, unavailable bd, or a curation lock held by another process;
record the unmeasurable input and resolve it, or wait for the lock, before the
next session-close attempt.
