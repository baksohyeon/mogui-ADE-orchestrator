# Check worker remote destinations through ssh configuration and DNS

Worker `ssh`, `scp`, and `rsync` admissions apply local-name and address-class
checks, then require each resolved address's local bind attempt to fail with
`EADDRNOTAVAIL`. This machine's own public or NAT address can pass when it
is not assigned to a local interface and can still reach its sshd with a
usable key. `sftp`, including `sftp -b` and commands piped to it, and
`ssh-copy-id` are not parsed by this grammar.

Loopback, unspecified, link-local, multicast, IPv4-mapped local addresses,
this machine's interfaces, and ambiguous IPv4
translation ranges stay outside the grammar. Resolution errors and timeouts
fail closed.

The configuration query includes the command and transfer session so a
`Match command` or `Match sessiontype` rule can select the destination being
checked. `scp -R` stays outside the grammar, and configuration and DNS lookups
share a bounded budget. Existing local write-root checks still apply to
destinations and redirections. The runbook and deterministic regression rows
cover these host decisions.
