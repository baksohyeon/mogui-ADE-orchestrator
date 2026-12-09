# Worker mode refuses sftp and ssh-copy-id

The remote-shell grammar parses only `ssh`, `scp` and `rsync`, so an `sftp` batch
could write a local path outside the write root unseen. Worker mode now refuses
a segment whose command word is `sftp` or `ssh-copy-id`, in any letter case,
also behind `command`, `exec`, `env`, `nice`, `timeout`, `sudo`, a backslash, an
absolute path or a variable holding the name. The refusal also holds right after
`{`, `(`, `!`, `if`, `then`, `else`, `elif`, `do`, `while` and `until`, and inside
a function body. Wrappers that run a command without parsing it (`setsid`,
`watch`, `find -exec`, `env -S`, a name split across a variable) are not
chased, and the runbook says so. Master-mode verdicts do not change. Promotes
ops #197.
