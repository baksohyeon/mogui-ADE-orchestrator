---
status: active
summary: records the current master role, lock, and transition rules
---

# Role State

Current Role: (not booted; declare on first master start)
Role Lock: ENABLED
Frozen: all other roles
Unlock: explicit user instruction only

An installation may add a line beginning with the words `Execution rule` followed by a colon to replace the class rule; hard stops stay in force; see charter §3. The override applies only on the owner's explicit instruction; hard stops and their owner escalation still apply after it.

- Generation: 0 (set to 1 on first boot)
- Last transition: none
- Update rule: update only on role switch immediately after the proposal has been approved, or during succession boot. Git history is the transition audit trail.

Allowed roles:

- Architecture
- Research
- Reference Implementation
- Feature Implementation
- Release / Operations
- Incident Response
- Maintenance
