# Worker mode refuses sftp and ssh-copy-id

The remote-shell grammar parses only `ssh`, `scp` and `rsync`, so an `sftp` batch
could write a local path outside the write root unseen. Worker mode now refuses
a segment whose command word is `sftp` or `ssh-copy-id`, also behind `command`,
`exec`, `env`, `nice`, `timeout`, `sudo`, a backslash, an absolute path or a
variable holding the name. Master-mode verdicts do not change. Promotes ops #197.
