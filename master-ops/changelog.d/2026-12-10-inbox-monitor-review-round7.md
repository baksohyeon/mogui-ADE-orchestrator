# Harden inbox monitoring and poll guidance

- Validate inbox message ids, create missing seen-file directories, use the
  platform temporary directory, and cover keepalive and stderr handling in the
  regression suite.
- Restore the poll warning hook runbook and align loop recovery guidance with
  inbox-drain exit behavior.
