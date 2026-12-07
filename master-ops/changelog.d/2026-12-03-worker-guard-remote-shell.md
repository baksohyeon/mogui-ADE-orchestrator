- The product-path guard in worker mode admits `ssh`, `scp`, and `rsync` commands
  that fit a narrow grammar: `-i`/`-F` files and the `ssh` remote command are not
  local write targets, `host:path` operands are remote, and local operands and
  redirections outside the root stay denied. The grammar needs the bare command
  name with nothing earlier in the command that could rebind it (such as a `PATH`
  assignment, `hash`, or an expansion like `$((PATH=1))`), a host that is not
  `localhost`, a loopback address, or this machine's name, and a `-F` file whose `~` the shell expands. Every
  word, the `ssh` remote command's too, must be one the shell leaves unchanged
  outside quotes, so zsh `=cmd`, `=(...)`, and glob qualifiers do not fit. An
  `scp` copy into a directory also checks the name each source, remote or
  local, gets there, `scp -r` is denied when that name is already a directory
  there, and `rsync -K`, `rsync -R`, `scp -T`, a quoted `>`, a spaced file descriptor
  number, a carriage return, and an `scp://` path with `%` or `+` do not fit.
  An `rsync` into a local destination that keeps links fits only with one
  plain source and as the last segment, and the grammar does not apply after a
  `cd` whose operand bash may look up in `CDPATH` or holds `..`, after `cd -`, or after a
  command an exported bash function takes.
  Commands outside the grammar get the earlier check unchanged.
  Known limits: an `~/.ssh` config can set `ProxyCommand` or `LocalCommand`, and a
  host name that resolves to this machine only through DNS, a name the system
  resolver makes itself, `~/.ssh/config`, or
  one of this machine's network addresses runs its remote command here. OpenSSH also records new host keys
  in `~/.ssh/known_hosts`, outside the root. The guard reads `cd -` as a
  directory named `-` and does not follow `CDPATH`, for every command.
