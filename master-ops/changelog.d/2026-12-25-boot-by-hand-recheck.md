# Boot names the duplicate re-check before every by-hand retire

Every text that `master-succeed boot` prints to offer a by-hand retire now names the full `master-succeed check-duplicates` command with this run's values before the retire line, says to retire only when it reports no duplicate, and names a rerun of boot as the first choice. Before, those texts offered the retire with no re-check, while boot's own close re-checks duplicates at the last gate.

Three texts also say what is true now. The parent-directory sync note says the new record directory may not survive a crash. The old-record text says a rerun resumes only while the request is younger than `--resume-max-age`. The texts for an old, aged or unreadable record carry the warning to run no `orca orchestration check --ack` while the predecessor is alive. No exit code and no step order change.
