# Harden scratch-home cleanup and path validation

`scripts/with-scratch-home` stops and reaps the command's whole process group
on INT and TERM (when stdin is a terminal, job control is off and only the
command's pid is signalled), skips the mise fallback when `HOME` is unset, and refuses a
symlinked `.review` or `.review/scratch` with exit 2 before creating anything
behind the link.

The shell test covers unset `HOME`, both symlink cases, and TERM and INT exit
status, scratch cleanup, and child termination. It also resolves a relative
`HELPER` override against the caller's directory. Helper usage lives in the
Ops CI runbook, and contract conventions link to that document.

Promotes ops PR #201 at `8e19c2d0` into the template helper introduced by
PR #515, addressing its six review follow-ups.
