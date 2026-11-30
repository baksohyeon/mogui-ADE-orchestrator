---
status: active
summary: closes a master session after saving mechanical memory views
---

# Session close

Before closing a master session, run the mechanical memory save from the
operations repository root:

```bash
{{RUNTIME_ROOT}}/scripts/memory-curate --apply
```

The command regenerates the index, curator-owned bd pointers, and marked host
copies. It does not choose contradictions, retirements, or demotions. Run
`--report <path>` separately when those owner decisions need review, and keep
the report with the session's acceptance evidence.

If the command exits 2, do not describe the save as clean. Record the
unmeasurable input and resolve the path or bd availability before the next
session-close attempt.
