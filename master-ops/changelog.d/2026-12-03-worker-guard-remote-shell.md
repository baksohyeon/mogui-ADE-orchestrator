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
  local, gets there, `scp -r` into an existing directory is denied, and
  `rsync -K`, `scp -T`, a quoted `>`, a spaced file descriptor number, and a
  carriage return do not fit.
  Commands outside the grammar get the earlier check unchanged.
  Known limits: an `~/.ssh` config can set `ProxyCommand` or `LocalCommand`, and a
  host name that resolves to this machine only through DNS, a name the system
  resolver makes itself, `~/.ssh/config`, or
  one of this machine's network addresses runs its remote command here. OpenSSH also records new host keys
  in `~/.ssh/known_hosts`, outside the root.
- In every mode the guard runs every Python with `-I`, so a module file in the
  working directory or on `PYTHONPATH` is never imported; the parser body reaches
  Python on a process substitution instead of a `-c` argument, which Linux caps at
  128 KiB; and a parser result that is not exactly one whole `ALLOW` or `DENY`
  record is denied instead of allowed.
