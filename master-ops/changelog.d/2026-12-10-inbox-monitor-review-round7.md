# Harden inbox monitoring and poll guidance

- Validate inbox message ids, create missing seen-file directories, use the
  platform temporary directory, report each malformed message once while
  polling continues, and flush each wake line before recording its id as seen.
- Restore the poll warning hook runbook and align loop recovery guidance with
  inbox-drain exit behavior.
