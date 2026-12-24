### Fixed

- `master-succeed boot` printed by-hand retire texts without the duplicate re-check that its own close runs at the last gate. Every such text now names the full `check-duplicates` command with this run's values before the retire, and names a rerun of boot as the first choice. The parent-directory sync note, the resume age limit on the old-record text, and the no `--ack` warning where a request may be outstanding now say what is true.
