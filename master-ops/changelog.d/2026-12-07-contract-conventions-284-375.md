# Contract conventions owner questions, judgment checklist, and prior measurements

Clause 17 in `docs/runbooks/contract-conventions.md` now clarifies that a
tooling constraint alone requires asking the owner while defer or drop requires
an additional reason, requires research and design deliverables to end with a
`Questions for the owner` list, and adds a four-point reviewer checklist (#284).
Clause 25 adds the `[prose]` prior-measurements rule requiring baseline searches
and path-and-date citations before re-measuring (#375), updates the grade
distribution and prose backlog, and extends
`scripts/test-contract-conventions-grade.sh` with regression and failability
checks. Existing installations should re-run `template-apply` to receive the
updated runbook and regression script.
