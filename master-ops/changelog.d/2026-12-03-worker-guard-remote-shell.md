- The product-path guard in worker mode admits `ssh`, `scp`, and `rsync` commands
  that fit a narrow grammar: `-i`/`-F` files and the `ssh` remote command are not
  local write targets, `host:path` operands are remote, and local operands and
  redirections outside the root stay denied. Commands outside the grammar get the
  earlier check unchanged.
  Known limits: an `~/.ssh` config can set `ProxyCommand` or `LocalCommand`, and a
  host that resolves to this machine runs its remote command here.
- In every mode the guard's parser is read from file descriptor 3 instead of a
  `-c` argument, which Linux caps at 128 KiB, and an empty or malformed parser
  result is denied instead of allowed.
