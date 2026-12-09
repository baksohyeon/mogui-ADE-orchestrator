# Run commands under a worktree-local scratch home

`scripts/with-scratch-home <command>` runs a command under a scratch `HOME`
inside the worktree's `.review/scratch/`, places `TMPDIR` below it, preserves
`MISE_DATA_DIR`, removes the scratch directory on exit, INT or TERM, and passes
through the command's status. The helper handles cleanup.

The shell test covers status, cleanup after success, failure and TERM,
environment values, and stdin. Contract conventions and the Ops CI runbook
name the helper. Promotes ops PR #198 and addresses template issue #501;
existing installs can apply the template update to receive the helper, test
and runbooks.
