# Clarify monitor warnings and hook setup

- Deduplicate malformed inbox warnings within a monitor run and report seen-file
  read failures as one-line failed waits.
- Narrow chained pull request polling warnings to `gh pr view` and show the
  portable hook registration shape in the runbook.
