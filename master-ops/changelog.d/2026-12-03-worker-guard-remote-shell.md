- The product-path guard in worker mode admits `ssh`, `scp`, and `rsync` commands
  that fit a narrow grammar: `-i`/`-F` files and the `ssh` remote command are not
  local write targets, `host:path` operands are remote, local sources and input
  redirections are read, and a local destination or a writing redirection
  outside the root stays denied. The grammar needs the bare command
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
  `cd` whose operand bash may look up in `CDPATH` or holds `..`, after `cd -`,
  after a `cd` that does not lead its list (after `&&` or `||`, also on the
  next line, before `||`, in a pipeline, `|&` included, or in the background),
  or after a command an exported bash function takes. In worker mode an
  `ssh`, `scp`, or `rsync` segment outside the grammar is denied. In every
  mode, a `cd` that does not lead its list makes the extra pass check the rest
  of the command from both working directories the shell may be in.
  Known limits: an `~/.ssh` config can set `ProxyCommand` or `LocalCommand`, and a
  host name that resolves to this machine only through DNS, a name the system
  resolver makes itself, `~/.ssh/config`, or
  one of this machine's network addresses runs its remote command here. OpenSSH also records new host keys
  in `~/.ssh/known_hosts`, outside the root. An alias or function from the
  user's shell profile can change what a command that fits runs. Inside an
  interpreter `-c` string or an `eval` body, an `ssh`, `scp`, or `rsync`
  segment gets the older token check instead of the grammar, and that check
  does not deny a bare `..` destination. The guard reads `cd -` as a
  directory named `-` and does not follow `CDPATH`, for every command.
