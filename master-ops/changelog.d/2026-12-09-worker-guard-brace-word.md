# Check a trailing `}` operand in worker transfers like any other name

The worker guard read a `}` at the end of a `scp` or `rsync` command as a group
closer even when no group was open, so `scp host:/srv/a }` skipped the check on
the local destination. A `}` symlink pointing outside the write root was then
admitted as a destination.

A `}` now closes a group only in command position: first in the group, after a
`)`, or after another closing `}`. Anywhere else it is an ordinary operand and
goes through the same local-operand checks as any other name. A `}` link
outside the root is refused, a `}` directory inside it keeps its verdict, and
grouped forms such as `{ scp host:/srv/a out; }` and `{ (scp host:/srv/a out) }`
are unchanged.
