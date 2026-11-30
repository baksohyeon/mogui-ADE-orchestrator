---
status: active
summary: records the current master role, lock, and transition rules
---

# Role State

Current Role: (not booted; declare on first master start)
Role Lock: ENABLED
# Optional: Execution rule: Proposal -> Approval -> Execution.; it replaces the class rule for this installation; hard stops stay in force. See charter §3.
Frozen: all other roles
Unlock: explicit user instruction only

- Generation: 0 (set to 1 on first boot)
- Last transition: none
- Update rule: update only on role switch immediately after Proposal -> Approval, or during succession boot. Git history is the transition audit trail.

Allowed roles:

- Architecture
- Research
- Reference Implementation
- Feature Implementation
- Release / Operations
- Incident Response
- Maintenance
