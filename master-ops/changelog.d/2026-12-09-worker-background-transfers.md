# Apply the bare verdict to grouped worker transfers

Paired worker `rsync` payloads receive the same verdict inside a brace group,
a subshell, and groups nested in either order. A single foreground transfer
is admitted. A trailing `&`, a later write after `;` or `&&`, a pipe into
`tee`, `-K -r`, and `command` or `exec` prefixes are refused in the paired
rows. The transfer uses the bare grammar's own option and prefix checks.
Quoted closing delimiters that name later commands remain visible as commands.

Regression rows also cover alternate link-keeping flags, a group after
`true`, a later background command, quoted closing delimiters, a failed name
lookup, a timed-out lookup, and a command prefix attempting to switch the
resolver fixture. The fixture patches only a temporary parser copy; the
production hook has no test resolver switch. The runbook states the direct
grammar boundary and the requirement to verify that a host belongs elsewhere.
