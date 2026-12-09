# Refuse backgrounded link-keeping worker transfers

Worker remote-shell checks now refuse a trailing `&` on a link-keeping
download. A leading brace or subshell group also keeps `ssh`, `scp`, and
`rsync` outside the direct-command grammar, including backgrounded groups.

Regression rows cover the three backgrounded rsync forms, a failed name
lookup, a timed-out lookup, and a command prefix attempting to switch the
resolver fixture. The fixture patches only a temporary parser copy; the
production hook has no test resolver switch. The runbook states the direct
grammar boundary and the requirement to verify that a host belongs elsewhere.
